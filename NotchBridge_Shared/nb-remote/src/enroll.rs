//! 사전 설정 등록(Enrollment) — 입출력 없는 상태 기계. Mac helper([`EnrollHost`])와 Windows Agent([`EnrollClient`])가 쓴다.
//!
//! 기존 [`PairingSession`]을 그대로 쓰고 비밀번호만 1회용 등록 비밀 S에서 유도한다. 프레임은 전송 수단과 무관한 문자열이다.
//! - 같은 LAN: Windows가 Mac HTTPS `POST /api/notchbridge/v1/enroll`로 보내고 폴링으로 받는다(Mac은 TLS 클라이언트 지문을 함께 넘김).
//! - 다른 네트워크: S에서 유도한 room으로 주고받는다.
//!
//! S 상태 규칙(Mac이 판정 기준):
//! - 대기 → 진행 중(S당 세션 하나) → 사용됨(Windows 지문 X) / 거부됨.
//! - 사용됨: 같은 S로 같은 X가 다시 오면 Mac 승인 없이 다시 등록해 K를 갱신한다(승인 직후 Windows가 끊긴 경우 복구). 다른 지문은 거부.
//! - Mac 사용자가 거부하면 그 S는 무효. 만료는 Mac 시계로만 판정한다.
//! - Windows는 상대 신원 지문이 사전 설정된 Mac일 때만 자동으로 승인한다.

use std::collections::HashMap;

use crate::crypto::PairKey;
use crate::pairing::{PairEvent, PairIdentity, PairingSession, Role};
use crate::provision::{EnrollSecret, Provisioning};

/// 진행 중 세션이 이 시간 동안 조용하면 새 세션이 대신할 수 있다(앞 세션의 기기가 끊긴 경우).
pub const STALE_SESSION_SECS: u64 = 120;
const MAX_SESSIONS: usize = 4;
const MAX_FRAMES_PER_CALL: usize = 8;
const MAX_FRAME_LEN: usize = 16 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Transport {
    Lan,
    Remote,
}

impl Transport {
    pub fn as_str(self) -> &'static str {
        match self {
            Transport::Lan => "lan",
            Transport::Remote => "remote",
        }
    }
}

/// Mac이 helper에 넘기는 사전 설정 한 건(비밀 포함 — 로그에 쓰지 않는다).
#[derive(Debug, Clone)]
pub struct HostProvision {
    pub id: String,
    pub secret: EnrollSecret,
    pub expires_at: u64,
    /// 이미 등록에 쓴 Windows 지문(사용됨).
    pub used_by: Option<String>,
    pub rejected: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HostEvent {
    /// 상대에게 보낼 프레임(LAN: 다음 폴링 응답, 원격: room 전송).
    Frames { session: String, frames: Vec<String> },
    /// Mac 사용자에게 확인 코드와 상대 정보를 보여 주고 승인을 받는다.
    Verify { id: String, session: String, peer: PairIdentity, sas: String, transport: Transport },
    /// 등록 완료 — 상대 지문 신뢰 + 페어링 키 저장, 사전 설정은 "사용됨(지문)".
    Enrolled { id: String, session: String, peer: PairIdentity, key: PairKey, renewal: bool },
    Failed { id: String, session: String, reason: String },
}

struct Session {
    id: String,
    transport: Transport,
    tls_fp: Option<String>,
    pairing: PairingSession,
    last_activity: u64,
    awaiting_user: bool,
}

pub struct EnrollHost {
    me: PairIdentity,
    provisions: HashMap<String, HostProvision>,
    sessions: HashMap<String, Session>,
}

impl EnrollHost {
    pub fn new(me: PairIdentity) -> Self {
        Self { me, provisions: HashMap::new(), sessions: HashMap::new() }
    }

    /// 사전 설정 목록을 바꾼다. 목록에서 빠진 등록의 세션은 끝낸다.
    pub fn set_provisions(&mut self, list: Vec<HostProvision>) -> Vec<HostEvent> {
        self.provisions = list.into_iter().map(|p| (p.id.to_ascii_lowercase(), p)).collect();
        let gone: Vec<String> = self.sessions.iter().filter(|(_, s)| !self.provisions.contains_key(&s.id)).map(|(k, _)| k.clone()).collect();
        gone.into_iter().filter_map(|k| self.end(&k, "provisioning withdrawn")).collect()
    }

    /// 원격 등록용 room을 열어 둘 사전 설정(만료·거부 제외).
    pub fn room_provisions(&self, now: u64) -> Vec<(String, PairKey)> {
        self.provisions.values().filter(|p| !p.rejected && now < p.expires_at).map(|p| (p.id.clone(), p.secret.room_key())).collect()
    }

    pub fn is_accepting(&self, id: &str, now: u64) -> bool {
        self.provisions.get(&id.to_ascii_lowercase()).is_some_and(|p| !p.rejected && now < p.expires_at)
    }

    /// 상대 프레임을 처리한다. `tls_fp`는 LAN(HTTPS)에서 TLS 클라이언트 인증서 지문.
    pub fn on_frames(
        &mut self,
        session: &str,
        id: &str,
        transport: Transport,
        tls_fp: Option<&str>,
        frames: Vec<String>,
        now: u64,
    ) -> Vec<HostEvent> {
        let id = id.to_ascii_lowercase();
        let fail = |reason: &str| vec![HostEvent::Failed { id: id.clone(), session: session.to_string(), reason: reason.into() }];
        if frames.len() > MAX_FRAMES_PER_CALL || frames.iter().any(|f| f.len() > MAX_FRAME_LEN) {
            return fail("frame limit");
        }
        let Some(prov) = self.provisions.get(&id).cloned() else { return fail("unknown enrollment") };
        if prov.rejected {
            return fail("enrollment rejected");
        }
        if now >= prov.expires_at {
            return fail("provisioning expired");
        }
        if let (Some(used), Some(fp)) = (&prov.used_by, tls_fp)
            && !used.eq_ignore_ascii_case(fp) {
                return fail("enrollment already used by another device");
            }
        let mut events = Vec::new();
        if let Some(existing) = self.sessions.get(session) {
            if existing.id != id || existing.transport != transport {
                return fail("session mismatch");
            }
            if let (Some(bound), Some(fp)) = (&existing.tls_fp, tls_fp)
                && !bound.eq_ignore_ascii_case(fp) {
                    return fail("session bound to another client");
                }
        } else {
            // S당 진행 중 세션 하나 — 조용한(끊긴) 세션만 대신할 수 있다.
            let active: Vec<String> = self.sessions.iter().filter(|(_, s)| s.id == id).map(|(k, _)| k.clone()).collect();
            for key in active {
                let s = &self.sessions[&key];
                if s.awaiting_user || now.saturating_sub(s.last_activity) < STALE_SESSION_SECS {
                    return fail("enrollment busy");
                }
                events.extend(self.end(&key, "replaced by a newer session"));
            }
            if self.sessions.len() >= MAX_SESSIONS {
                return fail("too many enrollment sessions");
            }
            let mut pairing = PairingSession::with_password(Role::Owner, prov.secret.pake_password(&id), self.me.clone());
            let first = pairing.start();
            self.sessions.insert(
                session.to_string(),
                Session { id: id.clone(), transport, tls_fp: tls_fp.map(str::to_ascii_uppercase), pairing, last_activity: now, awaiting_user: false },
            );
            events.extend(self.translate(session, first));
        }
        for frame in frames {
            let Some(s) = self.sessions.get_mut(session) else { break };
            s.last_activity = now;
            let out = s.pairing.on_data(&frame);
            events.extend(self.translate(session, out));
        }
        merge_frames(events)
    }

    /// Mac 사용자의 결정(진행 중 세션 하나에 적용).
    pub fn decide(&mut self, id: &str, accept: bool) -> Vec<HostEvent> {
        let id = id.to_ascii_lowercase();
        let Some(key) = self.sessions.iter().find(|(_, s)| s.id == id && s.awaiting_user).map(|(k, _)| k.clone()) else {
            return vec![];
        };
        let s = self.sessions.get_mut(&key).expect("present");
        s.awaiting_user = false;
        let out = s.pairing.decide(accept);
        if !accept
            && let Some(p) = self.provisions.get_mut(&id) {
                p.rejected = true;
            }
        merge_frames(self.translate(&key, out))
    }

    fn translate(&mut self, session: &str, events: Vec<PairEvent>) -> Vec<HostEvent> {
        let mut out = Vec::new();
        for event in events {
            let Some(s) = self.sessions.get(session) else { break };
            let id = s.id.clone();
            match event {
                PairEvent::Send(frame) => out.push(HostEvent::Frames { session: session.into(), frames: vec![frame] }),
                PairEvent::Verify { peer, sas } => {
                    // LAN: 봉인 신원의 지문이 TLS 클라이언트 인증서 지문과 같아야 한다.
                    if let Some(bound) = &s.tls_fp
                        && !bound.eq_ignore_ascii_case(&peer.fingerprint) {
                            out.extend(self.end(session, "identity does not match TLS certificate"));
                            break;
                        }
                    let used = self.provisions.get(&id).and_then(|p| p.used_by.clone());
                    match used {
                        Some(fp) if fp.eq_ignore_ascii_case(&peer.fingerprint) => {
                            // 이미 승인한 같은 기기 — 다시 묻지 않고 K를 갱신한다.
                            let s = self.sessions.get_mut(session).expect("present");
                            let more = s.pairing.decide(true);
                            out.extend(self.translate(session, more));
                        }
                        Some(_) => {
                            out.extend(self.end(session, "enrollment already used by another device"));
                            break;
                        }
                        None => {
                            let s = self.sessions.get_mut(session).expect("present");
                            s.awaiting_user = true;
                            let transport = s.transport;
                            out.push(HostEvent::Verify { id, session: session.into(), peer, sas, transport });
                        }
                    }
                }
                PairEvent::Done { peer, key } => {
                    let renewal = self.provisions.get(&id).and_then(|p| p.used_by.clone()).is_some();
                    if let Some(p) = self.provisions.get_mut(&id) {
                        p.used_by = Some(peer.fingerprint.to_ascii_uppercase());
                    }
                    self.sessions.remove(session);
                    out.push(HostEvent::Enrolled { id, session: session.into(), peer, key, renewal });
                }
                PairEvent::Failed(reason) => {
                    self.sessions.remove(session);
                    out.push(HostEvent::Failed { id, session: session.into(), reason });
                }
            }
        }
        out
    }

    fn end(&mut self, session: &str, reason: &str) -> Option<HostEvent> {
        let s = self.sessions.remove(session)?;
        Some(HostEvent::Failed { id: s.id, session: session.into(), reason: reason.into() })
    }
}

/// 같은 세션으로 연달아 나온 프레임을 한 묶음으로(폴링 응답·room 전송 횟수를 줄인다).
fn merge_frames(events: Vec<HostEvent>) -> Vec<HostEvent> {
    let mut out: Vec<HostEvent> = Vec::new();
    for e in events {
        if let (HostEvent::Frames { session, frames }, Some(HostEvent::Frames { session: last, frames: acc })) = (&e, out.last_mut())
            && last == session {
                acc.extend(frames.iter().cloned());
                continue;
            }
        out.push(e);
    }
    out
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ClientStatus {
    /// 프레임을 주고받는 중.
    Exchanging,
    /// Mac 사용자의 승인을 기다리는 중(양쪽 화면에 같은 확인 코드).
    AwaitingMac { sas: String },
    Done { peer: PairIdentity, key: PairKey },
    Failed(String),
}

/// Windows 쪽 등록 — 사전 설정된 Mac 지문일 때만 자동 승인한다.
pub struct EnrollClient {
    prov: Provisioning,
    pairing: PairingSession,
    status: ClientStatus,
    pub session: String,
}

impl EnrollClient {
    pub fn new(prov: Provisioning, me: PairIdentity) -> Self {
        let pairing = PairingSession::with_password(Role::Joiner, prov.secret.pake_password(&prov.enrollment_id), me);
        let mut raw = [0u8; 16];
        rand::RngCore::fill_bytes(&mut rand::rngs::OsRng, &mut raw);
        Self { prov, pairing, status: ClientStatus::Exchanging, session: hex::encode(raw) }
    }

    pub fn enrollment_id(&self) -> &str {
        &self.prov.enrollment_id
    }

    pub fn status(&self) -> &ClientStatus {
        &self.status
    }

    /// 첫 프레임(SPAKE2 메시지).
    pub fn start(&mut self) -> Vec<String> {
        let events = self.pairing.start();
        self.apply(events)
    }

    /// Mac 프레임을 처리하고 보낼 프레임을 돌려준다.
    pub fn on_frames(&mut self, frames: &[String]) -> Vec<String> {
        let mut out = Vec::new();
        for f in frames {
            if matches!(self.status, ClientStatus::Done { .. } | ClientStatus::Failed(_)) {
                break;
            }
            let events = self.pairing.on_data(f);
            out.extend(self.apply(events));
        }
        out
    }

    /// 전송 수단이 실패를 알린 경우(Mac이 거부·만료·사용됨을 응답).
    pub fn fail(&mut self, reason: &str) {
        // 이미 끝난 상태(완료·먼저 확인한 실패 원인)는 덮어쓰지 않는다.
        if matches!(self.status, ClientStatus::Exchanging | ClientStatus::AwaitingMac { .. }) {
            self.status = ClientStatus::Failed(reason.into());
        }
    }

    fn apply(&mut self, events: Vec<PairEvent>) -> Vec<String> {
        let mut out = Vec::new();
        let mut queue: std::collections::VecDeque<PairEvent> = events.into();
        while let Some(event) = queue.pop_front() {
            match event {
                PairEvent::Send(frame) => out.push(frame),
                PairEvent::Verify { peer, sas } => {
                    if self.prov.is_target(&peer.fingerprint) {
                        self.status = ClientStatus::AwaitingMac { sas };
                        queue.extend(self.pairing.decide(true));
                    } else {
                        queue.extend(self.pairing.decide(false));
                        self.status = ClientStatus::Failed("peer is not the provisioned Mac".into());
                    }
                }
                PairEvent::Done { peer, key } => self.status = ClientStatus::Done { peer, key },
                PairEvent::Failed(reason) => {
                    if !matches!(self.status, ClientStatus::Failed(_)) {
                        self.status = ClientStatus::Failed(reason);
                    }
                }
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::provision::{Target, DEFAULT_LIFETIME_SECS};

    const MAC_FP: &str = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
    const WIN_FP: &str = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB";
    const OTHER_FP: &str = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC";

    fn ident(fp: &str, platform: &str) -> PairIdentity {
        PairIdentity { alias: platform.into(), model: platform.into(), platform: platform.into(), fingerprint: fp.into() }
    }

    fn provisioning(now: u64) -> Provisioning {
        let target = Target { device_id: MAC_FP.into(), alias: "MacBook Pro".into(), fingerprint: MAC_FP.into(), port: 53317, lan_hosts: vec![], protocol: 1 };
        Provisioning::issue(target, None, now, DEFAULT_LIFETIME_SECS).unwrap()
    }

    fn host_for(p: &Provisioning, mac_fp: &str) -> EnrollHost {
        let mut host = EnrollHost::new(ident(mac_fp, "macos"));
        host.set_provisions(vec![HostProvision { id: p.enrollment_id.clone(), secret: p.secret.clone(), expires_at: p.expires_at, used_by: None, rejected: false }]);
        host
    }

    /// LAN 폴링을 흉내 낸다: 클라이언트 프레임 → host → host 프레임 → 클라이언트, 끝날 때까지.
    fn pump(host: &mut EnrollHost, client: &mut EnrollClient, tls: &str, now: u64, approve: Option<bool>) -> Vec<HostEvent> {
        let mut log = Vec::new();
        let mut outbound = client.start();
        for _ in 0..12 {
            let events = host.on_frames(&client.session.clone(), client.enrollment_id(), Transport::Lan, Some(tls), std::mem::take(&mut outbound), now);
            let mut inbound = Vec::new();
            for e in &events {
                match e {
                    HostEvent::Frames { frames, .. } => inbound.extend(frames.clone()),
                    HostEvent::Failed { reason, .. } => client.fail(reason),
                    _ => {}
                }
            }
            let verify = events.iter().any(|e| matches!(e, HostEvent::Verify { .. }));
            log.extend(events);
            outbound = client.on_frames(&inbound);
            if verify
                && let Some(accept) = approve {
                    for e in host.decide(client.enrollment_id(), accept) {
                        match &e {
                            HostEvent::Frames { frames, .. } => outbound.extend(client.on_frames(frames)),
                            HostEvent::Failed { reason, .. } => client.fail(reason),
                            _ => {}
                        }
                        log.push(e);
                    }
                }
            if matches!(client.status(), ClientStatus::Done { .. } | ClientStatus::Failed(_)) && outbound.is_empty() {
                break;
            }
        }
        log
    }

    #[test]
    fn lan_enrollment_mac_approves_both_get_same_key() {
        let p = provisioning(1_000);
        let mut host = host_for(&p, MAC_FP);
        let mut client = EnrollClient::new(p.clone(), ident(WIN_FP, "windows"));
        let log = pump(&mut host, &mut client, WIN_FP, 1_000, Some(true));
        let verify_sas = log.iter().find_map(|e| match e { HostEvent::Verify { sas, peer, .. } => { assert_eq!(peer.fingerprint, WIN_FP); Some(sas.clone()) } _ => None }).expect("mac asked");
        let host_key = log.iter().find_map(|e| match e { HostEvent::Enrolled { key, renewal, .. } => { assert!(!renewal); Some(key.clone()) } _ => None }).expect("enrolled");
        match client.status() {
            ClientStatus::Done { peer, key } => {
                assert_eq!(peer.fingerprint, MAC_FP);
                assert_eq!(key, &host_key);
            }
            other => panic!("client not done: {other:?}"),
        }
        assert!(!verify_sas.is_empty());
        // 같은 S·같은 Windows 지문 재시도 → Mac 승인 없이 새 K(renewal)
        let mut again = EnrollClient::new(p.clone(), ident(WIN_FP, "windows"));
        let log2 = pump(&mut host, &mut again, WIN_FP, 1_100, None);
        assert!(!log2.iter().any(|e| matches!(e, HostEvent::Verify { .. })), "no second prompt");
        assert!(log2.iter().any(|e| matches!(e, HostEvent::Enrolled { renewal: true, .. })));
        assert!(matches!(again.status(), ClientStatus::Done { .. }));
        // 다른 Windows 지문은 사용된 S로 등록할 수 없다
        let mut thief = EnrollClient::new(p, ident(OTHER_FP, "windows"));
        let log3 = pump(&mut host, &mut thief, OTHER_FP, 1_200, Some(true));
        assert!(log3.iter().any(|e| matches!(e, HostEvent::Failed { reason, .. } if reason.contains("another device"))));
        assert!(matches!(thief.status(), ClientStatus::Failed(_)));
    }

    #[test]
    fn mac_reject_invalidates_secret() {
        let p = provisioning(1_000);
        let mut host = host_for(&p, MAC_FP);
        let mut client = EnrollClient::new(p.clone(), ident(WIN_FP, "windows"));
        pump(&mut host, &mut client, WIN_FP, 1_000, Some(false));
        assert!(matches!(client.status(), ClientStatus::Failed(_)));
        assert!(!host.is_accepting(&p.enrollment_id, 1_001));
        let mut retry = EnrollClient::new(p, ident(WIN_FP, "windows"));
        let log = pump(&mut host, &mut retry, WIN_FP, 1_002, Some(true));
        assert!(log.iter().any(|e| matches!(e, HostEvent::Failed { reason, .. } if reason == "enrollment rejected")));
    }

    #[test]
    fn wrong_mac_and_identity_mismatch_and_expiry_fail() {
        let p = provisioning(1_000);
        // Windows가 기대한 Mac이 아니면(다른 지문의 Mac이 같은 S를 가진 경우) Windows가 거부
        let mut impostor = host_for(&p, OTHER_FP);
        let mut client = EnrollClient::new(p.clone(), ident(WIN_FP, "windows"));
        pump(&mut impostor, &mut client, WIN_FP, 1_000, Some(true));
        assert_eq!(client.status(), &ClientStatus::Failed("peer is not the provisioned Mac".into()));
        // TLS 클라이언트 지문과 봉인 신원이 다르면 Mac이 거부
        let mut host = host_for(&p, MAC_FP);
        let mut client = EnrollClient::new(p.clone(), ident(WIN_FP, "windows"));
        let log = pump(&mut host, &mut client, OTHER_FP, 1_000, Some(true));
        assert!(log.iter().any(|e| matches!(e, HostEvent::Failed { reason, .. } if reason.contains("TLS certificate"))));
        assert!(!log.iter().any(|e| matches!(e, HostEvent::Verify { .. })), "mismatch never reaches the user");
        // 만료는 Mac 시계로 판정
        let mut host = host_for(&p, MAC_FP);
        let mut late = EnrollClient::new(p.clone(), ident(WIN_FP, "windows"));
        let log = pump(&mut host, &mut late, WIN_FP, p.expires_at, Some(true));
        assert!(log.iter().any(|e| matches!(e, HostEvent::Failed { reason, .. } if reason == "provisioning expired")));
    }

    #[test]
    fn one_active_session_per_secret_and_stale_takeover() {
        let p = provisioning(1_000);
        let mut host = host_for(&p, MAC_FP);
        let mut first = EnrollClient::new(p.clone(), ident(WIN_FP, "windows"));
        pump(&mut host, &mut first, WIN_FP, 1_000, None); // Mac 승인 대기에서 멈춤
        assert!(matches!(first.status(), ClientStatus::AwaitingMac { .. }));
        let mut second = EnrollClient::new(p.clone(), ident(WIN_FP, "windows"));
        let ev = host.on_frames(&second.session.clone(), &p.enrollment_id, Transport::Lan, Some(WIN_FP), second.start(), 1_010);
        assert!(ev.iter().any(|e| matches!(e, HostEvent::Failed { reason, .. } if reason == "enrollment busy")));
        // 승인 대기 중인 세션은 오래돼도 대신하지 않는다(사용자가 보고 있는 창)
        let ev = host.on_frames(&second.session.clone(), &p.enrollment_id, Transport::Lan, Some(WIN_FP), vec![], 1_000 + STALE_SESSION_SECS + 1);
        assert!(ev.iter().any(|e| matches!(e, HostEvent::Failed { reason, .. } if reason == "enrollment busy")));
        // 사용자 거부 대신 철회(목록에서 빠짐)하면 세션이 끝난다
        let ev = host.set_provisions(vec![]);
        assert!(ev.iter().any(|e| matches!(e, HostEvent::Failed { reason, .. } if reason == "provisioning withdrawn")));
    }

    #[test]
    fn session_is_bound_to_first_tls_client() {
        let p = provisioning(1_000);
        let mut host = host_for(&p, MAC_FP);
        let mut client = EnrollClient::new(p.clone(), ident(WIN_FP, "windows"));
        let s = client.session.clone();
        host.on_frames(&s, &p.enrollment_id, Transport::Lan, Some(WIN_FP), client.start(), 1_000);
        let ev = host.on_frames(&s, &p.enrollment_id, Transport::Lan, Some(OTHER_FP), vec![], 1_001);
        assert!(ev.iter().any(|e| matches!(e, HostEvent::Failed { reason, .. } if reason == "session bound to another client")));
        let ev = host.on_frames("x", "ffffffffffffffffffffffffffffffff", Transport::Lan, Some(WIN_FP), vec![], 1_001);
        assert!(ev.iter().any(|e| matches!(e, HostEvent::Failed { reason, .. } if reason == "unknown enrollment")));
    }
}
