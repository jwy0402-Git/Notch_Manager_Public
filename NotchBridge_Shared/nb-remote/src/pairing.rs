//! 원격 최초 등록 — 일회용 코드 + SPAKE2 + 양쪽 상호 승인(입출력 없는 상태 기계).
//!
//! 1. Mac이 서버에서 nameplate(2~4자리)를 받아 코드 `NN-XXXX-XXXX`를 보여 준다(뒤 8자리는 기기에서 만든 난수).
//! 2. Windows에서 코드를 입력하면 같은 nameplate로 이어지고, 두 기기가 코드 전체를 비밀번호로 SPAKE2를 돈다.
//!    서버는 nameplate만 알고 비밀번호를 모르며, nameplate는 한 번만 claim되므로 추측은 코드당 1회다.
//! 3. 같은 세션 키로 봉인해 기기 정보(이름·플랫폼·TLS 지문)를 주고받는다. 코드가 틀리면 여기서 열리지 않는다.
//! 4. 두 화면에 같은 확인 코드(SAS)를 보여 주고, **양쪽 사용자가 모두 승인**해야 끝난다.
//! 5. 페어링 비밀 K = HKDF(세션 키, 두 지문) — 전송하지 않고 양쪽이 같은 값을 계산한다.

use base64::Engine;
use hkdf::Hkdf;
use rand::Rng;
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use spake2::{Ed25519Group, Identity, Password, Spake2};

use crate::crypto::{PairKey, Sealer};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PairIdentity {
    pub alias: String,
    pub model: String,
    /// "macos" | "windows"
    pub platform: String,
    /// LocalSend TLS 인증서 SHA-256(대문자 hex) — 이후 mTLS 신뢰의 기준.
    pub fingerprint: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PairCode {
    pub nameplate: String,
    pub secret: String,
}

impl PairCode {
    /// nameplate에 8자리 난수를 붙인다.
    pub fn generate(nameplate: &str) -> Self {
        let mut rng = rand::rngs::OsRng;
        let secret: String = (0..8).map(|_| char::from(b'0' + rng.gen_range(0..10u8))).collect();
        Self { nameplate: nameplate.to_string(), secret }
    }

    pub fn display(&self) -> String {
        format!("{}-{}-{}", self.nameplate, &self.secret[..4], &self.secret[4..])
    }

    /// 숫자 묶음 사이의 구분자(`-`·공백)는 자유. 앞 묶음이 nameplate, 나머지 8자리가 비밀.
    pub fn parse(input: &str) -> Option<Self> {
        let groups: Vec<&str> = input.split(|c: char| !c.is_ascii_digit()).filter(|g| !g.is_empty()).collect();
        let (first, rest) = groups.split_first()?;
        let secret: String = rest.concat();
        (nb_signal_proto::is_nameplate(first) && secret.len() == 8).then(|| Self { nameplate: first.to_string(), secret })
    }

    fn password(&self) -> Vec<u8> {
        format!("notchbridge-pair|{}|{}", self.nameplate, self.secret).into_bytes()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Role {
    /// 코드를 보여 준 쪽(nameplate 소유).
    Owner,
    /// 코드를 입력한 쪽.
    Joiner,
}

impl Role {
    fn tag(self) -> &'static str {
        match self {
            Role::Owner => "owner",
            Role::Joiner => "joiner",
        }
    }
    fn other(self) -> Role {
        match self {
            Role::Owner => Role::Joiner,
            Role::Joiner => Role::Owner,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PairEvent {
    /// 상대에게 보낼 PakeMsg 데이터.
    Send(String),
    /// 사용자에게 확인 코드와 상대 정보를 보여 주고 승인을 받는다.
    Verify { peer: PairIdentity, sas: String },
    /// 양쪽 모두 승인 — 신뢰 등록.
    Done { peer: PairIdentity, key: PairKey },
    Failed(String),
}

#[derive(Serialize, Deserialize)]
#[serde(tag = "k", rename_all = "snake_case")]
enum Frame {
    Pake { m: String },
    Id { s: String },
    Confirm { s: String },
}

#[derive(Serialize, Deserialize)]
struct Decision {
    accept: bool,
}

pub struct PairingSession {
    role: Role,
    me: PairIdentity,
    spake: Option<Spake2<Ed25519Group>>,
    outbound: Vec<u8>,
    session_key: Option<Vec<u8>>,
    peer: Option<PairIdentity>,
    mine: Option<bool>,
    theirs: Option<bool>,
    finished: bool,
}

impl PairingSession {
    pub fn new(role: Role, code: &PairCode, me: PairIdentity) -> Self {
        Self::with_password(role, code.password(), me)
    }

    /// 사전 설정 등록 — 비밀번호를 1회용 등록 비밀에서 유도한다([`crate::provision::EnrollSecret::pake_password`]).
    pub fn with_password(role: Role, password: Vec<u8>, me: PairIdentity) -> Self {
        let (spake, outbound) =
            Spake2::<Ed25519Group>::start_symmetric(&Password::new(password), &Identity::new(b"notchbridge-pair-v1"));
        Self { role, me, spake: Some(spake), outbound, session_key: None, peer: None, mine: None, theirs: None, finished: false }
    }

    pub fn is_finished(&self) -> bool {
        self.finished
    }

    /// 상대가 nameplate에 들어온 뒤 호출 — 첫 SPAKE2 메시지.
    pub fn start(&mut self) -> Vec<PairEvent> {
        vec![PairEvent::Send(frame(&Frame::Pake { m: b64(&self.outbound) }))]
    }

    pub fn on_data(&mut self, data: &str) -> Vec<PairEvent> {
        if self.finished {
            return vec![];
        }
        let Ok(incoming) = serde_json::from_str::<Frame>(data) else { return self.fail("malformed pairing message") };
        match incoming {
            Frame::Pake { m } => {
                let (Some(spake), Ok(inbound)) = (self.spake.take(), unb64(&m)) else {
                    return self.fail("unexpected key exchange");
                };
                let Ok(key) = spake.finish(&inbound) else { return self.fail("key exchange failed") };
                self.session_key = Some(key);
                let sealed = self.sealer().seal(&aad("id", self.role), &serde_json::to_vec(&self.me).unwrap());
                vec![PairEvent::Send(frame(&Frame::Id { s: sealed }))]
            }
            Frame::Id { s } => {
                if self.session_key.is_none() || self.peer.is_some() {
                    return self.fail("unexpected identity");
                }
                // 코드가 다르면 세션 키가 달라 여기서 열리지 않는다.
                let Ok(plain) = self.sealer().open(&aad("id", self.role.other()), &s) else {
                    return self.fail("code mismatch");
                };
                let Ok(peer) = serde_json::from_slice::<PairIdentity>(&plain) else { return self.fail("bad identity") };
                if peer.fingerprint.eq_ignore_ascii_case(&self.me.fingerprint) || peer.fingerprint.len() != 64 {
                    return self.fail("invalid peer fingerprint");
                }
                let sas = self.sas(&peer);
                self.peer = Some(peer.clone());
                vec![PairEvent::Verify { peer, sas }]
            }
            Frame::Confirm { s } => {
                if self.peer.is_none() {
                    return self.fail("unexpected confirmation");
                }
                let Ok(plain) = self.sealer().open(&aad("confirm", self.role.other()), &s) else {
                    return self.fail("bad confirmation");
                };
                let Ok(decision) = serde_json::from_slice::<Decision>(&plain) else { return self.fail("bad confirmation") };
                self.theirs = Some(decision.accept);
                self.settle()
            }
        }
    }

    /// 이 기기 사용자의 승인·거부.
    pub fn decide(&mut self, accept: bool) -> Vec<PairEvent> {
        if self.finished || self.peer.is_none() || self.mine.is_some() {
            return vec![];
        }
        self.mine = Some(accept);
        let sealed = self.sealer().seal(&aad("confirm", self.role), &serde_json::to_vec(&Decision { accept }).unwrap());
        let mut events = vec![PairEvent::Send(frame(&Frame::Confirm { s: sealed }))];
        events.extend(self.settle());
        events
    }

    fn settle(&mut self) -> Vec<PairEvent> {
        match (self.mine, self.theirs) {
            (Some(false), _) => self.fail("rejected on this device"),
            (_, Some(false)) => self.fail("rejected on the other device"),
            (Some(true), Some(true)) => {
                self.finished = true;
                let peer = self.peer.clone().expect("peer known before confirmation");
                vec![PairEvent::Done { key: self.pair_key(&peer), peer }]
            }
            _ => vec![],
        }
    }

    fn fail(&mut self, reason: &str) -> Vec<PairEvent> {
        self.finished = true;
        vec![PairEvent::Failed(reason.to_string())]
    }

    fn sealer(&self) -> Sealer {
        Sealer::from_key(expand(self.session_key.as_deref().unwrap_or(&[]), b"notchbridge/pair-seal/v1"))
    }

    fn sorted_fps(&self, peer: &PairIdentity) -> String {
        let mut fps = [self.me.fingerprint.to_ascii_uppercase(), peer.fingerprint.to_ascii_uppercase()];
        fps.sort();
        fps.join("|")
    }

    fn sas(&self, peer: &PairIdentity) -> String {
        let info = format!("notchbridge/sas/v1|{}", self.sorted_fps(peer));
        let bytes = expand(self.session_key.as_deref().unwrap_or(&[]), info.as_bytes());
        let n = u64::from_be_bytes(bytes[..8].try_into().unwrap()) % 100_000_000;
        let digits = format!("{n:08}");
        format!("{} {}", &digits[..4], &digits[4..])
    }

    fn pair_key(&self, peer: &PairIdentity) -> PairKey {
        let info = format!("notchbridge/pair-key/v1|{}", self.sorted_fps(peer));
        PairKey::from_bytes(expand(self.session_key.as_deref().unwrap_or(&[]), info.as_bytes()))
    }
}

fn expand(ikm: &[u8], info: &[u8]) -> [u8; 32] {
    let mut out = [0u8; 32];
    Hkdf::<Sha256>::new(None, ikm).expand(info, &mut out).expect("valid length");
    out
}

fn aad(kind: &str, sender: Role) -> Vec<u8> {
    format!("nb-pair|{kind}|{}", sender.tag()).into_bytes()
}

fn frame(f: &Frame) -> String {
    serde_json::to_string(f).unwrap()
}

fn b64(b: &[u8]) -> String {
    base64::engine::general_purpose::STANDARD.encode(b)
}

fn unb64(s: &str) -> Result<Vec<u8>, base64::DecodeError> {
    base64::engine::general_purpose::STANDARD.decode(s)
}
