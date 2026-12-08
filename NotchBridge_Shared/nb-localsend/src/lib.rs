//! LocalSend v2.2(mTLS) 송수신 엔진 — NotchBridge for Windows용.
//!
//! Mac Swift 엔진(`Notch_ManagementCore/NotchBridge`)과 같은 계약·같은 규칙을 Rust로 구현한다:
//! mTLS(클라이언트 인증서 필수, 지문 신뢰), 승인 후 세션 토큰, staging → 크기·SHA-256 확인 → 원자적 확정,
//! 같은 전송 상태 이름. 네트워크 경로(LAN·원격 터널)는 이 엔진 밖에서 주소 후보로만 들어온다.

pub mod cleanup;
pub mod client;
pub mod discovery;
pub mod dto;
pub mod filename;
pub mod folder;
pub mod identity;
pub mod message;
pub mod pull;
mod receive;
mod send;
pub mod server;
pub mod service;
pub mod source;
pub mod staging;
pub mod tls;
pub mod transfer;
pub mod trust;
pub mod display;
pub mod usblink;
pub mod workspace;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("identity: {0}")]
    Identity(String),
    #[error("tls: {0}")]
    Tls(String),
    #[error("network: {0}")]
    Network(String),
    #[error("rejected by receiver: {code} (HTTP {status})")]
    Rejected { code: &'static str, status: u16 },
    #[error("protocol: {0}")]
    Protocol(String),
    #[error("{0}")]
    Local(&'static str),
    #[error("port conflict: {0}")]
    PortConflict(String),
    #[error("size mismatch")]
    SizeMismatch,
    #[error("checksum mismatch")]
    ChecksumMismatch,
    #[error("aborted")]
    Aborted,
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
}
