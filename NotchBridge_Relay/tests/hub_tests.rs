//! Signaling 상태 기계 — 입출력 없이 규칙만 확인한다.

use std::time::{Duration, Instant};

use nb_signal_proto::{ClientMessage, ErrorCode, RoomJoin, ServerMessage, PROTOCOL_VERSION};
use notchbridge_relay::hub::{Action, Hub, Policy};
use notchbridge_relay::turn_auth::TurnIssuer;

fn policy(turn: bool, key: Option<&str>) -> Policy {
    Policy {
        access_key: key.map(str::to_string),
        stun_urls: vec!["stun:relay.test:3478".into()],
        turn: turn.then(|| TurnIssuer::new(b"0123456789abcdef".to_vec(), vec!["turn:relay.test:3478?transport=udp".into()], "nb", 600)),
        nameplate_ttl: Duration::from_secs(600),
    }
}

fn hello(key: Option<&str>) -> ClientMessage {
    ClientMessage::Hello { v: PROTOCOL_VERSION, client: "test".into(), access_key: key.map(str::to_string) }
}

const ROOM: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
const MAC: &str = "11111111111111111111111111111111";
const WIN: &str = "22222222222222222222222222222222";
const EVE: &str = "33333333333333333333333333333333";

fn join(room: &str, member: &str) -> ClientMessage {
    ClientMessage::Join { rooms: vec![RoomJoin { room: room.into(), member: member.into() }] }
}

fn sent_to(actions: &[Action], id: u64) -> Vec<ServerMessage> {
    actions.iter().filter_map(|a| match a { Action::Send(to, m) if *to == id => Some(m.clone()), _ => None }).collect()
}

fn error_code(actions: &[Action], id: u64) -> Option<ErrorCode> {
    sent_to(actions, id).into_iter().find_map(|m| match m { ServerMessage::Error { code, .. } => Some(code), _ => None })
}

fn setup(hub: &mut Hub, p: &Policy, ids: &[u64]) {
    for &id in ids {
        hub.connect(id);
        hub.handle(id, hello(None), Instant::now(), 0, p);
    }
}

#[test]
fn hello_is_required_and_version_and_key_checked() {
    let p = policy(false, Some("k"));
    let mut hub = Hub::default();
    hub.connect(1);
    let a = hub.handle(1, join(ROOM, MAC), Instant::now(), 0, &p);
    assert_eq!(error_code(&a, 1), Some(ErrorCode::Unauthorized));
    assert!(a.contains(&Action::Close(1)));

    hub.connect(2);
    let a = hub.handle(2, ClientMessage::Hello { v: 99, client: "x".into(), access_key: Some("k".into()) }, Instant::now(), 0, &p);
    assert_eq!(error_code(&a, 2), Some(ErrorCode::UnsupportedVersion));

    hub.connect(3);
    let a = hub.handle(3, hello(Some("wrong")), Instant::now(), 0, &p);
    assert_eq!(error_code(&a, 3), Some(ErrorCode::Unauthorized));

    hub.connect(4);
    let a = hub.handle(4, hello(Some("k")), Instant::now(), 0, &p);
    assert!(matches!(sent_to(&a, 4).first(), Some(ServerMessage::Welcome { turn: false, .. })));
}

#[test]
fn two_members_see_presence_and_third_device_is_refused() {
    let p = policy(false, None);
    let mut hub = Hub::default();
    setup(&mut hub, &p, &[1, 2, 3]);
    let a = hub.handle(1, join(ROOM, MAC), Instant::now(), 0, &p);
    assert_eq!(sent_to(&a, 1), vec![ServerMessage::Presence { room: ROOM.into(), peers: 0 }]);
    let a = hub.handle(2, join(ROOM, WIN), Instant::now(), 0, &p);
    assert_eq!(sent_to(&a, 2), vec![ServerMessage::Presence { room: ROOM.into(), peers: 1 }]);
    assert_eq!(sent_to(&a, 1), vec![ServerMessage::Presence { room: ROOM.into(), peers: 1 }]);
    let a = hub.handle(3, join(ROOM, EVE), Instant::now(), 0, &p);
    assert_eq!(error_code(&a, 3), Some(ErrorCode::RoomFull));
}

#[test]
fn reconnect_of_same_device_replaces_old_connection() {
    let p = policy(false, None);
    let mut hub = Hub::default();
    setup(&mut hub, &p, &[1, 2, 5]);
    hub.handle(1, join(ROOM, MAC), Instant::now(), 0, &p);
    hub.handle(2, join(ROOM, WIN), Instant::now(), 0, &p);
    // 같은 Windows 기기가 새 연결(5)로 다시 들어온다 — room_full이 아니다
    let a = hub.handle(5, join(ROOM, WIN), Instant::now(), 0, &p);
    assert_eq!(error_code(&a, 5), None);
    let a = hub.handle(1, ClientMessage::Send { room: ROOM.into(), data: "x".into() }, Instant::now(), 0, &p);
    assert_eq!(sent_to(&a, 5), vec![ServerMessage::Msg { room: ROOM.into(), data: "x".into() }]);
    assert!(sent_to(&a, 2).is_empty(), "old connection no longer receives");
}

#[test]
fn send_goes_only_to_the_other_member() {
    let p = policy(false, None);
    let mut hub = Hub::default();
    setup(&mut hub, &p, &[1, 2, 3]);
    hub.handle(1, join(ROOM, MAC), Instant::now(), 0, &p);
    let a = hub.handle(1, ClientMessage::Send { room: ROOM.into(), data: "sealed".into() }, Instant::now(), 0, &p);
    assert_eq!(error_code(&a, 1), Some(ErrorCode::PeerAbsent));
    hub.handle(2, join(ROOM, WIN), Instant::now(), 0, &p);
    let a = hub.handle(1, ClientMessage::Send { room: ROOM.into(), data: "sealed".into() }, Instant::now(), 0, &p);
    assert_eq!(sent_to(&a, 2), vec![ServerMessage::Msg { room: ROOM.into(), data: "sealed".into() }]);
    assert!(sent_to(&a, 1).is_empty());
    let a = hub.handle(3, ClientMessage::Send { room: ROOM.into(), data: "spoof".into() }, Instant::now(), 0, &p);
    assert_eq!(error_code(&a, 3), Some(ErrorCode::BadRequest), "non-member cannot inject");
}

#[test]
fn turn_credentials_need_present_peer_and_configured_turn() {
    let mut hub = Hub::default();
    let p = policy(true, None);
    setup(&mut hub, &p, &[1, 2]);
    hub.handle(1, join(ROOM, MAC), Instant::now(), 0, &p);
    let a = hub.handle(1, ClientMessage::Turn { room: ROOM.into() }, Instant::now(), 1000, &p);
    assert_eq!(error_code(&a, 1), Some(ErrorCode::PeerAbsent));
    hub.handle(2, join(ROOM, WIN), Instant::now(), 0, &p);
    let a = hub.handle(1, ClientMessage::Turn { room: ROOM.into() }, Instant::now(), 1000, &p);
    match sent_to(&a, 1).first() {
        Some(ServerMessage::TurnCreds { username, ttl, urls, .. }) => {
            assert_eq!(username, "1600:nb");
            assert_eq!(*ttl, 600);
            assert_eq!(urls.len(), 1);
        }
        other => panic!("expected creds, got {other:?}"),
    }
    let no_turn = policy(false, None);
    let a = hub.handle(1, ClientMessage::Turn { room: ROOM.into() }, Instant::now(), 1000, &no_turn);
    assert_eq!(error_code(&a, 1), Some(ErrorCode::TurnUnavailable));
}

#[test]
fn pairing_nameplate_is_single_use_and_forwards_messages() {
    let p = policy(false, None);
    let mut hub = Hub::default();
    setup(&mut hub, &p, &[1, 2, 3]);
    let a = hub.handle(1, ClientMessage::PakeOpen, Instant::now(), 0, &p);
    let np = match sent_to(&a, 1).first() {
        Some(ServerMessage::PakeOpened { nameplate, expires_in }) => {
            assert_eq!(*expires_in, 600);
            nameplate.clone()
        }
        other => panic!("{other:?}"),
    };
    assert!(nb_signal_proto::is_nameplate(&np));
    let a = hub.handle(2, ClientMessage::PakeClaim { nameplate: np.clone() }, Instant::now(), 0, &p);
    assert_eq!(sent_to(&a, 1), vec![ServerMessage::PakePeer { nameplate: np.clone() }]);
    let a = hub.handle(3, ClientMessage::PakeClaim { nameplate: np.clone() }, Instant::now(), 0, &p);
    assert_eq!(error_code(&a, 3), Some(ErrorCode::NameplateTaken), "a code can be tried only once");
    let a = hub.handle(2, ClientMessage::PakeMsg { nameplate: np.clone(), data: "spake".into() }, Instant::now(), 0, &p);
    assert_eq!(sent_to(&a, 1), vec![ServerMessage::PakeMsg { nameplate: np.clone(), data: "spake".into() }]);
    let a = hub.handle(3, ClientMessage::PakeMsg { nameplate: np.clone(), data: "x".into() }, Instant::now(), 0, &p);
    assert_eq!(error_code(&a, 3), Some(ErrorCode::NameplateUnknown), "outsider cannot inject");
    let a = hub.disconnect(1);
    assert!(matches!(sent_to(&a, 2).first(), Some(ServerMessage::PakeClosed { .. })));
}

#[test]
fn nameplates_expire() {
    let p = Policy { nameplate_ttl: Duration::from_secs(1), ..policy(false, None) };
    let mut hub = Hub::default();
    setup(&mut hub, &p, &[1, 2]);
    let start = Instant::now();
    let a = hub.handle(1, ClientMessage::PakeOpen, start, 0, &p);
    let Some(ServerMessage::PakeOpened { nameplate, .. }) = sent_to(&a, 1).into_iter().next() else { panic!() };
    let a = hub.sweep(start + Duration::from_secs(2));
    assert!(matches!(sent_to(&a, 1).first(), Some(ServerMessage::PakeClosed { reason, .. }) if reason == "expired"));
    let a = hub.handle(2, ClientMessage::PakeClaim { nameplate }, start + Duration::from_secs(2), 0, &p);
    assert_eq!(error_code(&a, 2), Some(ErrorCode::NameplateUnknown));
}

#[test]
fn disconnect_tells_the_other_member() {
    let p = policy(false, None);
    let mut hub = Hub::default();
    setup(&mut hub, &p, &[1, 2]);
    hub.handle(1, join(ROOM, MAC), Instant::now(), 0, &p);
    hub.handle(2, join(ROOM, WIN), Instant::now(), 0, &p);
    let a = hub.disconnect(2);
    assert_eq!(sent_to(&a, 1), vec![ServerMessage::Presence { room: ROOM.into(), peers: 0 }]);
    assert_eq!(hub.connection_count(), 1);
}

#[test]
fn malformed_rooms_and_limits() {
    let p = policy(false, None);
    let mut hub = Hub::default();
    setup(&mut hub, &p, &[1]);
    let a = hub.handle(1, join("not-hex", MAC), Instant::now(), 0, &p);
    assert_eq!(error_code(&a, 1), Some(ErrorCode::BadRequest));
    let rooms: Vec<RoomJoin> = (0..33).map(|i| RoomJoin { room: format!("{i:064x}"), member: MAC.into() }).collect();
    let a = hub.handle(1, ClientMessage::Join { rooms }, Instant::now(), 0, &p);
    assert_eq!(error_code(&a, 1), Some(ErrorCode::TooManyRooms));
    assert_eq!(hub.room_count(), 0);
}
