//! 페어링 비밀 K에서 유도하는 값과 Signaling 봉인.
//!
//! - room ID   = HKDF-SHA256(K, info="notchbridge/room/v1")         → 서버가 두 기기를 잇는 불투명 주소
//! - member 태그 = HMAC-SHA256(K, "notchbridge/member/v1" ‖ TLS 지문)[..16] → 같은 기기 재접속 식별(서버는 누구인지 모름)
//! - 봉인 키     = HKDF-SHA256(K, info="notchbridge/signal/v1")       → XChaCha20-Poly1305(24바이트 무작위 nonce)
//!
//! 봉인의 AAD에 room과 보낸 쪽 member를 넣어, 서버가 다른 room·다른 방향으로 옮겨 붙여도 열리지 않게 한다.

use base64::Engine;
use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use rand::RngCore;
use sha2::Sha256;

use crate::Error;

/// 두 기기가 공유하는 32바이트 페어링 비밀. Debug에 값을 내보내지 않는다.
#[derive(Clone, PartialEq, Eq)]
pub struct PairKey([u8; 32]);

impl std::fmt::Debug for PairKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("PairKey(…)")
    }
}

impl PairKey {
    pub fn from_bytes(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }

    pub fn random() -> Self {
        let mut b = [0u8; 32];
        rand::rngs::OsRng.fill_bytes(&mut b);
        Self(b)
    }

    pub fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }

    pub fn to_base64(&self) -> String {
        base64::engine::general_purpose::STANDARD.encode(self.0)
    }

    pub fn from_base64(s: &str) -> Result<Self, Error> {
        let raw = base64::engine::general_purpose::STANDARD.decode(s.trim()).map_err(|_| Error::Crypto("key encoding"))?;
        let bytes: [u8; 32] = raw.try_into().map_err(|_| Error::Crypto("key length"))?;
        Ok(Self(bytes))
    }

    fn expand(&self, info: &[u8]) -> [u8; 32] {
        let hk = Hkdf::<Sha256>::new(None, &self.0);
        let mut out = [0u8; 32];
        hk.expand(info, &mut out).expect("32 bytes is a valid HKDF length");
        out
    }

    pub fn room_id(&self) -> String {
        hex::encode(self.expand(b"notchbridge/room/v1"))
    }

    pub fn member_tag(&self, tls_fingerprint: &str) -> String {
        let mut mac = <Hmac<Sha256> as Mac>::new_from_slice(&self.0).expect("hmac key");
        mac.update(b"notchbridge/member/v1");
        mac.update(tls_fingerprint.to_ascii_uppercase().as_bytes());
        hex::encode(&mac.finalize().into_bytes()[..16])
    }

    pub fn sealer(&self) -> Sealer {
        Sealer { cipher: XChaCha20Poly1305::new(&self.expand(b"notchbridge/signal/v1").into()) }
    }
}

pub struct Sealer {
    cipher: XChaCha20Poly1305,
}

impl Sealer {
    pub fn from_key(key: [u8; 32]) -> Self {
        Self { cipher: XChaCha20Poly1305::new(&key.into()) }
    }

    /// nonce(24) ‖ 암호문 → base64.
    pub fn seal(&self, aad: &[u8], plaintext: &[u8]) -> String {
        let mut nonce = [0u8; 24];
        rand::rngs::OsRng.fill_bytes(&mut nonce);
        let ct = self
            .cipher
            .encrypt(XNonce::from_slice(&nonce), Payload { msg: plaintext, aad })
            .expect("xchacha20poly1305 encryption does not fail for in-memory buffers");
        let mut out = Vec::with_capacity(24 + ct.len());
        out.extend_from_slice(&nonce);
        out.extend_from_slice(&ct);
        base64::engine::general_purpose::STANDARD.encode(out)
    }

    pub fn open(&self, aad: &[u8], sealed: &str) -> Result<Vec<u8>, Error> {
        let raw = base64::engine::general_purpose::STANDARD.decode(sealed).map_err(|_| Error::Crypto("sealed encoding"))?;
        if raw.len() < 24 + 16 {
            return Err(Error::Crypto("sealed too short"));
        }
        let (nonce, ct) = raw.split_at(24);
        self.cipher
            .decrypt(XNonce::from_slice(nonce), Payload { msg: ct, aad })
            .map_err(|_| Error::Crypto("authentication failed"))
    }
}

/// 봉인 AAD: 방향을 묶는다(room ‖ 보낸 member).
pub fn signal_aad(room: &str, sender_member: &str) -> Vec<u8> {
    format!("nb-signal|{room}|{sender_member}").into_bytes()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn derivations_are_stable_and_distinct() {
        let k = PairKey::from_bytes([7u8; 32]);
        assert_eq!(k.room_id().len(), 64);
        assert_eq!(k.room_id(), PairKey::from_bytes([7u8; 32]).room_id());
        assert_ne!(k.room_id(), PairKey::from_bytes([8u8; 32]).room_id());
        let a = k.member_tag("aa".repeat(32).as_str());
        let b = k.member_tag("AA".repeat(32).as_str());
        assert_eq!(a, b, "fingerprint case does not matter");
        assert_eq!(a.len(), 32);
        assert_ne!(a, k.member_tag("bb".repeat(32).as_str()));
        assert!(nb_signal_proto::is_room_id(&k.room_id()));
        assert!(nb_signal_proto::is_member_tag(&a));
    }

    #[test]
    fn seal_open_and_tamper_detection() {
        let k = PairKey::random();
        let s = k.sealer();
        let aad = signal_aad("room", "me");
        let sealed = s.seal(&aad, b"v=0 sdp");
        assert_eq!(s.open(&aad, &sealed).unwrap(), b"v=0 sdp");
        // 다른 방향·다른 room으로 옮기면 열리지 않는다
        assert!(s.open(&signal_aad("room", "other"), &sealed).is_err());
        assert!(s.open(&signal_aad("room2", "me"), &sealed).is_err());
        // 다른 키
        assert!(PairKey::random().sealer().open(&aad, &sealed).is_err());
        // 한 바이트 변조
        let mut raw = base64::engine::general_purpose::STANDARD.decode(&sealed).unwrap();
        let last = raw.len() - 1;
        raw[last] ^= 1;
        assert!(s.open(&aad, &base64::engine::general_purpose::STANDARD.encode(raw)).is_err());
        // 같은 평문도 매번 다른 암호문
        assert_ne!(s.seal(&aad, b"x"), s.seal(&aad, b"x"));
    }

    #[test]
    fn key_base64_round_trip_and_debug_hides_value() {
        let k = PairKey::random();
        assert_eq!(PairKey::from_base64(&k.to_base64()).unwrap(), k);
        assert!(PairKey::from_base64("short").is_err());
        assert_eq!(format!("{k:?}"), "PairKey(…)");
    }
}
