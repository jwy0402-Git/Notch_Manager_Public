//! NotchBridge Native Remote Connectivity — 클라이언트(Windows Agent와 Mac helper가 공유).
//!
//! 전송 프로토콜(LocalSend v2.2 mTLS)과 네트워크 경로를 분리한다. 이 crate는 **경로만** 만든다:
//! 서로 다른 네트워크의 신뢰 기기 사이에 WebRTC DataChannel(P2P 우선, 안 되면 TURN 중계)을 열고,
//! 그 위로 상대 기기의 LocalSend 포트까지 TCP를 터널링한다. 파일·승인·무결성은 기존 LocalSend 엔진이 그대로 처리한다.

pub mod agent;
pub mod backoff;
pub mod crypto;
pub mod enroll;
pub mod pairing;
pub mod peer;
pub mod provision;
pub mod signal;
pub mod tunnel;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("crypto: {0}")]
    Crypto(&'static str),
    #[error("signaling: {0}")]
    Signal(String),
    #[error("webrtc: {0}")]
    WebRtc(String),
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
}
