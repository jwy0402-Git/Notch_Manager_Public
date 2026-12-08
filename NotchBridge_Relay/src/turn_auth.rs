//! TURN 임시 자격(TURN REST API 방식, coturn `use-auth-secret`과 같은 규칙).
//!
//! username = "<만료 unix 초>:nb", credential = base64(HMAC-SHA1(secret, username)).
//! 서버는 자격을 저장하지 않는다 — 들어온 username으로 다시 계산해 확인하고, 만료되면 거부한다.
//! 같은 secret을 coturn에 넣으면 이 서버의 Signaling과 외부 coturn을 섞어 쓸 수 있다.

use base64::Engine;
use hmac::{Hmac, Mac};
use sha1::Sha1;

#[derive(Clone)]
pub struct TurnIssuer {
    secret: Vec<u8>,
    pub urls: Vec<String>,
    pub realm: String,
    pub ttl_secs: u64,
}

impl TurnIssuer {
    pub fn new(secret: Vec<u8>, urls: Vec<String>, realm: impl Into<String>, ttl_secs: u64) -> Self {
        Self { secret, urls, realm: realm.into(), ttl_secs }
    }

    pub fn issue(&self, unix_now: u64) -> (String, String) {
        let username = format!("{}:nb", unix_now + self.ttl_secs);
        let credential = self.password_for(&username);
        (username, credential)
    }

    pub fn password_for(&self, username: &str) -> String {
        let mut mac = Hmac::<Sha1>::new_from_slice(&self.secret).expect("hmac accepts any key length");
        mac.update(username.as_bytes());
        base64::engine::general_purpose::STANDARD.encode(mac.finalize().into_bytes())
    }

    /// 만료 전이고 형식이 맞으면 비밀번호를 돌려준다(TURN 서버 인증 콜백용).
    pub fn verify(&self, username: &str, unix_now: u64) -> Option<String> {
        let expiry: u64 = username.split(':').next()?.parse().ok()?;
        if expiry <= unix_now || expiry > unix_now + self.ttl_secs + 60 {
            return None;
        }
        Some(self.password_for(username))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn issued_credentials_verify_until_expiry() {
        let issuer = TurnIssuer::new(b"secret".to_vec(), vec!["turn:x:3478".into()], "nb", 600);
        let (user, cred) = issuer.issue(1_000);
        assert_eq!(user, "1600:nb");
        assert_eq!(issuer.verify(&user, 1_500).as_deref(), Some(cred.as_str()));
        assert_eq!(issuer.verify(&user, 1_600), None, "expired");
        assert_eq!(issuer.verify("garbage", 1_000), None);
        assert_eq!(issuer.verify("999999999:nb", 1_000), None, "expiry too far in the future");
    }

    #[test]
    fn different_secret_gives_different_password() {
        let a = TurnIssuer::new(b"a".to_vec(), vec![], "nb", 600);
        let b = TurnIssuer::new(b"b".to_vec(), vec![], "nb", 600);
        assert_ne!(a.password_for("1:nb"), b.password_for("1:nb"));
    }
}
