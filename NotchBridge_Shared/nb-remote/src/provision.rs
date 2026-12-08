//! 개인용 설치 파일의 사전 설정(Provisioning) — `notchbridge.provisioning/v1`.
//!
//! Mac NotchManager가 만들고, Windows 설치 파일에 넣어 Windows Agent가 첫 실행 때 읽는다.
//! - 공개 정보: 대상 Mac의 TLS 지문(신원), 이름, 포트, LAN 주소 힌트, 원격 서버 주소·인증서 고정값.
//! - 비밀: 1회용 등록 비밀 S(32바이트)와 만료 시각. Mac 개인키·페어링 키 K·장기 서버 접근 키는 넣지 않는다.
//!
//! 등록은 기존 [`crate::pairing::PairingSession`]을 그대로 쓰고 비밀번호만 S에서 유도한다.
//! 같은 LAN에서는 Mac HTTPS로, 다른 네트워크에서는 S에서 유도한 room으로 프레임을 주고받는다.
//! 주소는 힌트일 뿐이고 신뢰는 고정 지문으로만 판정한다.

use base64::Engine;
use hkdf::Hkdf;
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::Sha256;

use crate::crypto::PairKey;

pub const SCHEMA: &str = "notchbridge.provisioning/v1";
/// 사전 설정 형식 버전(설치 파일 manifest의 "Provisioning Schema Version").
pub const SCHEMA_VERSION: u32 = 1;
/// 기본 유효기간 72시간 — Mac 승인 필수 · 1회 사용 · Mac 시계가 판정 기준.
pub const DEFAULT_LIFETIME_SECS: u64 = 72 * 3600;
const MAX_LIFETIME_SECS: u64 = 14 * 24 * 3600;
const MAX_HINTS: usize = 16;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum ProvisionError {
    #[error("not a NotchBridge provisioning file")]
    Schema,
    #[error("invalid provisioning field: {0}")]
    Field(&'static str),
    #[error("provisioning expired")]
    Expired,
}

/// 1회용 등록 비밀 — Debug·직렬화 오류 메시지에 값을 내보내지 않는다.
#[derive(Clone, PartialEq, Eq)]
pub struct EnrollSecret([u8; 32]);

impl std::fmt::Debug for EnrollSecret {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("EnrollSecret(…)")
    }
}

impl EnrollSecret {
    pub fn random() -> Self {
        let mut b = [0u8; 32];
        rand::rngs::OsRng.fill_bytes(&mut b);
        Self(b)
    }

    pub fn to_base64(&self) -> String {
        base64::engine::general_purpose::STANDARD.encode(self.0)
    }

    pub fn from_base64(s: &str) -> Result<Self, ProvisionError> {
        let raw = base64::engine::general_purpose::STANDARD.decode(s.trim()).map_err(|_| ProvisionError::Field("enrollment.secret"))?;
        let bytes: [u8; 32] = raw.try_into().map_err(|_| ProvisionError::Field("enrollment.secret"))?;
        Ok(Self(bytes))
    }

    fn expand(&self, info: &str) -> [u8; 32] {
        let mut out = [0u8; 32];
        Hkdf::<Sha256>::new(None, &self.0).expand(info.as_bytes(), &mut out).expect("32 bytes is a valid HKDF length");
        out
    }

    /// `PairingSession` 비밀번호 — 등록 ID에 묶는다.
    pub fn pake_password(&self, enrollment_id: &str) -> Vec<u8> {
        let mut pw = format!("notchbridge-enroll|{}|", enrollment_id.to_ascii_lowercase()).into_bytes();
        pw.extend_from_slice(&self.expand("notchbridge/enroll-pake/v1"));
        pw
    }

    /// 원격 등록용 room 키. room ID·member 태그·봉인은 기존 [`PairKey`] 규칙을 그대로 쓴다.
    pub fn room_key(&self) -> PairKey {
        PairKey::from_bytes(self.expand("notchbridge/enroll-room/v1"))
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Target {
    /// 안정 기기 ID — 현재는 TLS 지문과 같다(인증서를 바꾸면 다시 등록해야 한다).
    pub device_id: String,
    pub alias: String,
    /// LocalSend TLS 인증서 SHA-256(대문자 hex 64자) — 신뢰의 유일한 기준.
    pub fingerprint: String,
    pub port: u16,
    /// `<호스트>.local`·만들 당시 LAN IP. 연결 시도 순서의 힌트일 뿐 신뢰에는 쓰지 않는다.
    #[serde(default)]
    pub lan_hosts: Vec<String>,
    /// NotchBridge 원격 프로토콜 버전(호환 범위 확인용).
    pub protocol: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Remote {
    pub url: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cert_sha256: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct EnrollmentWire {
    id: String,
    secret: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Wire {
    schema: String,
    config_version: u32,
    created_at: u64,
    expires_at: u64,
    target: Target,
    #[serde(default)]
    remote: Option<Remote>,
    enrollment: EnrollmentWire,
    policy: String,
}

/// 검증을 마친 사전 설정.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Provisioning {
    pub config_version: u32,
    pub created_at: u64,
    pub expires_at: u64,
    pub target: Target,
    pub remote: Option<Remote>,
    pub enrollment_id: String,
    pub secret: EnrollSecret,
}

impl Provisioning {
    /// 새 사전 설정(시험·도구용 — 실제 발급은 Mac 앱이 같은 형식으로 한다).
    pub fn issue(target: Target, remote: Option<Remote>, now: u64, lifetime_secs: u64) -> Result<Self, ProvisionError> {
        let mut id = [0u8; 16];
        rand::rngs::OsRng.fill_bytes(&mut id);
        let p = Self {
            config_version: 1,
            created_at: now,
            expires_at: now + lifetime_secs,
            target,
            remote,
            enrollment_id: hex::encode(id),
            secret: EnrollSecret::random(),
        };
        p.validate()?;
        Ok(p)
    }

    pub fn parse(json: &str) -> Result<Self, ProvisionError> {
        let wire: Wire = serde_json::from_str(json).map_err(|_| ProvisionError::Schema)?;
        if wire.schema != SCHEMA {
            return Err(ProvisionError::Schema);
        }
        if wire.policy != "single-target" {
            return Err(ProvisionError::Field("policy"));
        }
        let p = Self {
            config_version: wire.config_version,
            created_at: wire.created_at,
            expires_at: wire.expires_at,
            target: wire.target,
            remote: wire.remote,
            enrollment_id: wire.enrollment.id.to_ascii_lowercase(),
            secret: EnrollSecret::from_base64(&wire.enrollment.secret)?,
        };
        p.validate()?;
        Ok(p)
    }

    pub fn to_json(&self) -> String {
        let wire = Wire {
            schema: SCHEMA.into(),
            config_version: self.config_version,
            created_at: self.created_at,
            expires_at: self.expires_at,
            target: self.target.clone(),
            remote: self.remote.clone(),
            enrollment: EnrollmentWire { id: self.enrollment_id.clone(), secret: self.secret.to_base64() },
            policy: "single-target".into(),
        };
        serde_json::to_string_pretty(&wire).expect("serializable")
    }

    /// 비밀을 뺀 공개 부분(설정 파일·진단·로그에 써도 되는 값).
    pub fn public_summary(&self) -> serde_json::Value {
        serde_json::json!({
            "schema_version": SCHEMA_VERSION,
            "config_version": self.config_version,
            "target": self.target,
            "remote": self.remote.as_ref().map(|r| serde_json::json!({ "url": r.url, "cert_sha256": r.cert_sha256 })),
            "enrollment_id": self.enrollment_id,
            "expires_at": self.expires_at,
        })
    }

    pub fn is_expired(&self, now: u64) -> bool {
        now >= self.expires_at
    }

    /// 상대 신원이 사전 설정된 Mac인지 — 지문만 비교한다(이름·주소 무시).
    pub fn is_target(&self, fingerprint: &str) -> bool {
        normalize_fp(fingerprint).as_deref() == Some(self.target.fingerprint.as_str())
    }

    fn validate(&self) -> Result<(), ProvisionError> {
        let t = &self.target;
        if normalize_fp(&t.fingerprint).as_deref() != Some(t.fingerprint.as_str()) {
            return Err(ProvisionError::Field("target.fingerprint"));
        }
        if t.device_id.is_empty() || t.device_id.len() > 128 {
            return Err(ProvisionError::Field("target.device_id"));
        }
        if t.alias.trim().is_empty() || t.alias.chars().count() > 64 || t.alias.chars().any(char::is_control) {
            return Err(ProvisionError::Field("target.alias"));
        }
        if t.port == 0 {
            return Err(ProvisionError::Field("target.port"));
        }
        if t.lan_hosts.len() > MAX_HINTS || t.lan_hosts.iter().any(|h| !valid_host(h)) {
            return Err(ProvisionError::Field("target.lan_hosts"));
        }
        if self.enrollment_id.len() != 32 || !self.enrollment_id.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(ProvisionError::Field("enrollment.id"));
        }
        if self.expires_at <= self.created_at || self.expires_at - self.created_at > MAX_LIFETIME_SECS {
            return Err(ProvisionError::Field("expires_at"));
        }
        if let Some(r) = &self.remote {
            let url_ok = r.url.starts_with("wss://") || r.url.starts_with("ws://127.0.0.1") || r.url.starts_with("ws://localhost");
            if !url_ok || r.url.len() > 512 {
                return Err(ProvisionError::Field("remote.url"));
            }
            if let Some(pin) = &r.cert_sha256 {
                let hexed: String = pin.chars().filter(|c| *c != ':').collect();
                if hexed.len() != 64 || !hexed.bytes().all(|b| b.is_ascii_hexdigit()) {
                    return Err(ProvisionError::Field("remote.cert_sha256"));
                }
            }
        }
        Ok(())
    }
}

/// 지문을 대문자 hex 64자로 — 형식이 아니면 None.
pub fn normalize_fp(fp: &str) -> Option<String> {
    let s: String = fp.chars().filter(|c| *c != ':' && !c.is_whitespace()).collect();
    (s.len() == 64 && s.bytes().all(|b| b.is_ascii_hexdigit())).then(|| s.to_ascii_uppercase())
}

fn valid_host(h: &str) -> bool {
    !h.is_empty() && h.len() <= 253 && h.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b':' | b'%'))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn target() -> Target {
        Target {
            device_id: "A".repeat(64),
            alias: "MacBook Pro".into(),
            fingerprint: "A".repeat(64),
            port: 53317,
            lan_hosts: vec!["MacBook-Pro.local".into(), "192.168.0.10".into()],
            protocol: 1,
        }
    }

    #[test]
    fn round_trip_and_secret_is_not_in_debug() {
        let p = Provisioning::issue(target(), None, 1_000, DEFAULT_LIFETIME_SECS).unwrap();
        let back = Provisioning::parse(&p.to_json()).unwrap();
        assert_eq!(back, p);
        assert!(!format!("{p:?}").contains(&p.secret.to_base64()));
        assert!(!p.public_summary().to_string().contains(&p.secret.to_base64()));
        assert!(p.is_target(&"a".repeat(64)));
        assert!(!p.is_target(&"B".repeat(64)));
        assert!(!p.is_expired(1_000 + DEFAULT_LIFETIME_SECS - 1));
        assert!(p.is_expired(1_000 + DEFAULT_LIFETIME_SECS));
    }

    #[test]
    fn rejects_bad_fields() {
        let good = Provisioning::issue(target(), None, 1_000, 3600).unwrap();
        let json: serde_json::Value = serde_json::from_str(&good.to_json()).unwrap();
        let cases: Vec<(&str, serde_json::Value)> = vec![
            ("/schema", "other/v1".into()),
            ("/policy", "multi".into()),
            ("/target/fingerprint", "1234".into()),
            ("/target/fingerprint", "a".repeat(64).into()), // 대문자 정규형만
            ("/target/alias", "".into()),
            ("/target/port", 0.into()),
            ("/target/lan_hosts", serde_json::json!(["bad host"])),
            ("/enrollment/id", "xyz".into()),
            ("/enrollment/secret", "c2hvcnQ=".into()),
            ("/expires_at", 999.into()),
            ("/expires_at", (1_000 + MAX_LIFETIME_SECS + 1).into()),
        ];
        for (ptr, value) in cases {
            let mut j = json.clone();
            *j.pointer_mut(ptr).unwrap() = value;
            assert!(Provisioning::parse(&j.to_string()).is_err(), "{ptr} must be rejected");
        }
        for url in ["http://relay.example", "ws://relay.example:8443"] {
            let r = Remote { url: url.into(), cert_sha256: None };
            assert!(Provisioning::issue(target(), Some(r), 1_000, 3600).is_err(), "{url}");
        }
        let r = Remote { url: "wss://relay.example:8443".into(), cert_sha256: Some("ab:".repeat(32)) };
        assert!(Provisioning::issue(target(), Some(r), 1_000, 3600).is_ok());
    }

    #[test]
    fn derivations_are_bound_to_secret_and_id() {
        let a = EnrollSecret::random();
        let b = EnrollSecret::random();
        assert_ne!(a.pake_password("00"), a.pake_password("01"));
        assert_ne!(a.pake_password("00"), b.pake_password("00"));
        assert_eq!(a.room_key().room_id(), a.room_key().room_id());
        assert_ne!(a.room_key().room_id(), b.room_key().room_id());
    }
}
