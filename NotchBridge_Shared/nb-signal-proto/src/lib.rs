//! NotchBridge Signaling 전송 형식 (v1).
//!
//! 서버와 클라이언트가 공유하는 유일한 코드다. 서버는 이 형식으로 **연결 정보만** 중개한다.
//! - `room`: 두 기기가 페어링 비밀 K에서 각자 유도한 불투명 ID(64 hex). 서버는 K를 모르므로 누가 누구와 짝인지 알 수 없다.
//! - `data`: 기기끼리 K로 봉인한 암호문(base64). 서버는 내용(SDP·ICE 후보·기기 이름)을 읽거나 바꿀 수 없다.
//! - `pake_*`: 일회용 등록 코드의 앞부분(nameplate)으로 두 기기를 잠시 이어 SPAKE2 메시지를 넘긴다. 코드 전체는 서버에 오지 않는다.
//!
//! 파일 데이터는 이 채널로 오가지 않는다(크기 제한 64KB) — 파일은 WebRTC P2P(또는 TURN 암호문 중계)로만 간다.

use serde::{Deserialize, Serialize};

pub const PROTOCOL_VERSION: u32 = 1;
/// 연결 하나가 들어갈 수 있는 room 수(신뢰 기기 수 상한).
pub const MAX_ROOMS_PER_CONNECTION: usize = 32;
/// WebSocket 메시지 하나의 최대 크기. SDP·후보 봉인본은 수 KB다.
pub const MAX_MESSAGE_BYTES: usize = 64 * 1024;
/// room 하나에 동시에 있을 수 있는 서로 다른 기기 수.
pub const MAX_MEMBERS_PER_ROOM: usize = 2;

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
pub struct RoomJoin {
    pub room: String,
    /// 같은 기기가 다시 접속하면 이전 연결을 대신한다(K에서 유도한 기기별 태그, 32 hex).
    pub member: String,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
#[serde(tag = "t", rename_all = "snake_case")]
pub enum ClientMessage {
    Hello {
        v: u32,
        client: String,
        /// 배포별 접근 키(선택). 서버 설정에 키가 있으면 일치해야 한다 — 내 기기만 쓰는 사설 서버용.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        access_key: Option<String>,
    },
    Join { rooms: Vec<RoomJoin> },
    Leave { rooms: Vec<String> },
    /// 같은 room의 다른 기기에게 봉인 데이터를 넘긴다.
    Send { room: String, data: String },
    /// TURN 임시 자격 요청 — 같은 room에 상대가 있을 때만 발급한다.
    Turn { room: String },
    /// 등록 코드용 nameplate 할당.
    PakeOpen,
    PakeClaim { nameplate: String },
    PakeMsg { nameplate: String, data: String },
    PakeClose { nameplate: String },
    Ping,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Eq)]
#[serde(tag = "t", rename_all = "snake_case")]
pub enum ServerMessage {
    Welcome {
        v: u32,
        /// STUN URL(예: `stun:relay.example:3478`). 비어 있으면 서버가 STUN을 제공하지 않는다.
        stun: Vec<String>,
        /// TURN 중계를 제공하는지.
        turn: bool,
    },
    /// room에 지금 있는 다른 기기 수(0 또는 1).
    Presence { room: String, peers: u32 },
    Msg { room: String, data: String },
    TurnCreds { room: String, urls: Vec<String>, username: String, credential: String, ttl: u64 },
    PakeOpened { nameplate: String, expires_in: u64 },
    /// nameplate에 상대가 들어왔다(코드 입력 측이 claim).
    PakePeer { nameplate: String },
    PakeMsg { nameplate: String, data: String },
    PakeClosed { nameplate: String, reason: String },
    Error { code: ErrorCode, message: String },
    Pong,
}

#[derive(Serialize, Deserialize, Debug, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ErrorCode {
    UnsupportedVersion,
    Unauthorized,
    BadRequest,
    RoomFull,
    TooManyRooms,
    RateLimited,
    PeerAbsent,
    TurnUnavailable,
    NameplateUnknown,
    NameplateTaken,
    MessageTooLarge,
}

/// 64자리 소문자 hex(SHA-256 크기).
pub fn is_room_id(s: &str) -> bool {
    s.len() == 64 && s.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// 32자리 소문자 hex.
pub fn is_member_tag(s: &str) -> bool {
    s.len() == 32 && s.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// nameplate는 2~4자리 숫자(사람이 코드 앞에 입력).
pub fn is_nameplate(s: &str) -> bool {
    (2..=4).contains(&s.len()) && s.bytes().all(|b| b.is_ascii_digit())
}

impl ClientMessage {
    pub fn to_json(&self) -> String {
        serde_json::to_string(self).expect("client message serializes")
    }
}

impl ServerMessage {
    pub fn to_json(&self) -> String {
        serde_json::to_string(self).expect("server message serializes")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn client_messages_use_snake_case_tag() {
        let m = ClientMessage::Join { rooms: vec![RoomJoin { room: "a".repeat(64), member: "b".repeat(32) }] };
        let json = m.to_json();
        assert!(json.contains("\"t\":\"join\""), "{json}");
        assert_eq!(serde_json::from_str::<ClientMessage>(&json).unwrap(), m);
        assert_eq!(serde_json::from_str::<ClientMessage>(r#"{"t":"pake_open"}"#).unwrap(), ClientMessage::PakeOpen);
    }

    #[test]
    fn hello_access_key_is_optional() {
        let m: ClientMessage = serde_json::from_str(r#"{"t":"hello","v":1,"client":"x"}"#).unwrap();
        assert_eq!(m, ClientMessage::Hello { v: 1, client: "x".into(), access_key: None });
        assert!(!m.to_json().contains("access_key"));
    }

    #[test]
    fn server_error_round_trips() {
        let m = ServerMessage::Error { code: ErrorCode::RoomFull, message: "full".into() };
        let json = m.to_json();
        assert!(json.contains("\"code\":\"room_full\""), "{json}");
        assert_eq!(serde_json::from_str::<ServerMessage>(&json).unwrap(), m);
    }

    #[test]
    fn validators() {
        assert!(is_room_id(&"0123456789abcdef".repeat(4)));
        assert!(!is_room_id(&"0123456789ABCDEF".repeat(4)));
        assert!(!is_room_id("abc"));
        assert!(is_member_tag(&"ab".repeat(16)));
        assert!(!is_member_tag(&"zz".repeat(16)));
        assert!(is_nameplate("37") && is_nameplate("1234"));
        assert!(!is_nameplate("7") && !is_nameplate("12345") && !is_nameplate("1a"));
    }

    #[test]
    fn unknown_tag_is_rejected() {
        assert!(serde_json::from_str::<ClientMessage>(r#"{"t":"exec","cmd":"rm"}"#).is_err());
    }
}
