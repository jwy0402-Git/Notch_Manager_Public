//! 기기 TLS 신원 — Mac(`BridgeIdentityFactory`)·Android(`IdentityGenerator`)와 같은 인증서 프로필.
//!
//! RSA-2048 자체 서명 X.509 v3, basicConstraints critical CA:FALSE, keyUsage critical(digitalSignature·keyEncipherment),
//! EKU serverAuth+clientAuth, SAN 없음(상대는 바뀌는 IP로 접속하고 신원은 지문으로만 확인), 유효기간 −1일 ~ +10년.
//! 지문 = 인증서 DER의 SHA-256(대문자 hex). 이 지문이 신뢰의 유일한 기준이다(이름·IP로 신뢰하지 않는다).

use rand::RngCore;
use rcgen::{CertificateParams, DistinguishedName, DnType, ExtendedKeyUsagePurpose, IsCa, KeyPair, KeyUsagePurpose, SerialNumber};
use rsa::pkcs8::EncodePrivateKey;
use sha2::{Digest, Sha256};
use time::{Duration, OffsetDateTime};

use crate::Error;

#[derive(Clone)]
pub struct Identity {
    pub certificate_der: Vec<u8>,
    /// PKCS#8 DER. 디스크에 둘 때는 플랫폼 보호(Windows DPAPI 등)를 거친다 — 이 타입은 평문으로 들고 있다.
    pub private_key_der: Vec<u8>,
    pub fingerprint: String,
}

impl std::fmt::Debug for Identity {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Identity({})", self.fingerprint)
    }
}

pub fn fingerprint(der: &[u8]) -> String {
    hex::encode_upper(Sha256::digest(der))
}

/// 화면 확인용 짧은 코드(앞 8자, 4자씩) — Mac `BridgeFingerprint.shortCode`와 같다.
pub fn short_code(fingerprint: &str) -> String {
    let head: String = fingerprint.to_ascii_uppercase().chars().take(8).collect();
    if head.len() < 8 {
        return head;
    }
    format!("{} {}", &head[..4], &head[4..])
}

pub fn matches(a: &str, b: &str) -> bool {
    a.len() == 64 && a.eq_ignore_ascii_case(b)
}

impl Identity {
    pub fn generate(common_name: &str) -> Result<Self, Error> {
        let mut rng = rand::rngs::OsRng;
        let rsa_key = rsa::RsaPrivateKey::new(&mut rng, 2048).map_err(|e| Error::Identity(e.to_string()))?;
        let pkcs8 = rsa_key.to_pkcs8_der().map_err(|e| Error::Identity(e.to_string()))?;
        let der = pkcs8.as_bytes().to_vec();
        let key_pair = KeyPair::from_pkcs8_der_and_sign_algo(&der.as_slice().into(), &rcgen::PKCS_RSA_SHA256)
            .map_err(|e| Error::Identity(e.to_string()))?;

        let mut params = CertificateParams::default();
        let mut dn = DistinguishedName::new();
        dn.push(DnType::CommonName, common_name);
        params.distinguished_name = dn;
        params.subject_alt_names = vec![];
        params.is_ca = IsCa::ExplicitNoCa;
        params.key_usages = vec![KeyUsagePurpose::DigitalSignature, KeyUsagePurpose::KeyEncipherment];
        params.extended_key_usages = vec![ExtendedKeyUsagePurpose::ServerAuth, ExtendedKeyUsagePurpose::ClientAuth];
        let now = OffsetDateTime::now_utc();
        params.not_before = now - Duration::days(1);
        params.not_after = now + Duration::days(365 * 10);
        let mut serial = [0u8; 16];
        rng.fill_bytes(&mut serial);
        serial[0] &= 0x7F; // 양수
        serial[0] |= 0x01; // 앞자리 0 제거 방지
        params.serial_number = Some(SerialNumber::from_slice(&serial));
        let cert = params.self_signed(&key_pair).map_err(|e| Error::Identity(e.to_string()))?;
        let certificate_der = cert.der().to_vec();
        Ok(Self { fingerprint: fingerprint(&certificate_der), certificate_der, private_key_der: der })
    }

    pub fn from_parts(certificate_der: Vec<u8>, private_key_der: Vec<u8>) -> Self {
        Self { fingerprint: fingerprint(&certificate_der), certificate_der, private_key_der }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn short_code_matches_mac_format() {
        assert_eq!(short_code(&"ab12cd34".repeat(8)), "AB12 CD34");
        assert!(matches(&"a".repeat(64), &"A".repeat(64)));
        assert!(!matches("abc", "abc"));
    }
}
