//! 텍스트 메시지(v0.1.3 B11) — 같은 Mac의 Rust 엔진 두 개로 확인한다(루프백 mTLS).
//! 원문 보존(공통 벡터 전부), 저장 뒤 확인 응답, 중복 방지, 신뢰하지 않은 기기 거부, 가져가기(대기 목록), 상대가 꺼져 있을 때.

use std::path::{Path, PathBuf};
use std::time::Duration;

use nb_localsend::dto::DeviceType;
use nb_localsend::identity::Identity;
use nb_localsend::message::{self, Direction, MessageRecord, MessageState};
use nb_localsend::service::{Device, Event, Service, ServiceConfig};
use tokio::sync::mpsc::UnboundedReceiver;

fn temp(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("nb-message-{name}-{:x}", rand::random::<u64>()));
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

async fn service(dir: &Path, alias: &str) -> (Service, UnboundedReceiver<Event>) {
    let (tx, rx) = tokio::sync::mpsc::unbounded_channel();
    let config = ServiceConfig {
        alias: alias.into(),
        device_model: "Test".into(),
        data_dir: dir.join("data"),
        receive_root: dir.join("recv"),
        ports: vec![0],
        bind: "127.0.0.1".parse().unwrap(),
        discovery: false,
        approval_timeout: Duration::from_secs(20),
    };
    let name = format!("NotchBridge {alias}");
    let identity = tokio::task::spawn_blocking(move || Identity::generate(&name)).await.unwrap().unwrap();
    (Service::start(config, identity, tx).await.unwrap(), rx)
}

fn device(of: &Service, alias: &str) -> Device {
    Device {
        fingerprint: of.local_fingerprint(),
        alias: alias.into(),
        device_model: None,
        device_type: Some(DeviceType::Desktop),
        address: "127.0.0.1".into(),
        port: of.port().unwrap(),
        last_seen_secs_ago: None,
        trusted: true,
        revoked: false,
    }
}

async fn settled(service: &Service, id: &str) -> MessageRecord {
    for _ in 0..300 {
        if let Some(r) = service.message(id).filter(|r| !matches!(r.state, MessageState::Connecting | MessageState::Sending)) {
            return r;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("message {id} did not settle");
}

#[derive(serde::Deserialize)]
struct Vector {
    name: String,
    body: String,
    sha256: String,
}
#[derive(serde::Deserialize)]
struct Vectors {
    vectors: Vec<Vector>,
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn every_shared_vector_arrives_byte_for_byte_and_is_acknowledged_after_it_is_stored() {
    let root = temp("vectors");
    let (pc, _pc_rx) = service(&root.join("pc"), "Windows PC").await;
    let (mac, mut mac_rx) = service(&root.join("mac"), "MacBook").await;
    pc.trust(&device(&mac, "MacBook"), Some("macos"));
    mac.trust(&device(&pc, "Windows PC"), Some("windows"));
    let vectors: Vectors = serde_json::from_str(include_str!("../../contracts/message_vectors.json")).unwrap();
    for v in &vectors.vectors {
        let id = pc.send_message(v.body.clone(), Some(v.name.clone()), &mac.local_fingerprint()).unwrap();
        let sent = settled(&pc, &id).await;
        assert_eq!(sent.state, MessageState::ReceivedAndPersisted, "{}: {:?}", v.name, sent.error);
        assert_eq!(sent.route.as_deref(), Some("local"));
        let got = mac.message(&id).expect("stored on the receiver");
        assert_eq!(got.body.as_bytes(), v.body.as_bytes(), "{}", v.name);
        assert_eq!((got.sha256.as_str(), got.direction, got.state), (v.sha256.as_str(), Direction::Incoming, MessageState::Received), "{}", v.name);
        assert_eq!(got.peer_alias, "Windows PC");
        assert_eq!(got.title.as_deref(), Some(v.name.as_str()));
    }
    // 받은 쪽에 이벤트가 한 건씩 왔다(본문 포함 — 알림은 화면 쪽이 줄여 보인다).
    let mut events = 0;
    while let Ok(event) = mac_rx.try_recv() {
        if matches!(event, Event::MessageReceived(_)) {
            events += 1;
        }
    }
    assert_eq!(events, vectors.vectors.len());
    // 다시 열어도 원문 그대로다.
    let file: Vec<MessageRecord> = serde_json::from_slice(&std::fs::read(root.join("mac/data/messages.json")).unwrap()).unwrap();
    assert_eq!(file.len(), vectors.vectors.len());
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn retry_does_not_duplicate_and_untrusted_or_revoked_senders_are_refused() {
    let root = temp("retry");
    let (pc, _a) = service(&root.join("pc"), "Windows PC").await;
    let (mac, _b) = service(&root.join("mac"), "MacBook").await;
    pc.trust(&device(&mac, "MacBook"), Some("macos"));
    // Mac이 PC를 신뢰하지 않는다 → 저장하지 않고 거부.
    let id = pc.send_message("신뢰 전".into(), None, &mac.local_fingerprint()).unwrap();
    let refused = settled(&pc, &id).await;
    assert_eq!((refused.state, refused.error.as_deref()), (MessageState::Failed, Some("UNTRUSTED_DEVICE")));
    assert!(mac.messages().is_empty());

    mac.trust(&device(&pc, "Windows PC"), Some("windows"));
    assert!(pc.retry_message(&id));
    assert_eq!(settled(&pc, &id).await.state, MessageState::ReceivedAndPersisted);
    assert_eq!(mac.messages().len(), 1);
    // 같은 id를 다시 보내도(확인 응답을 못 받은 경우의 재시도) 한 번만 저장된다.
    let dto = message::MessageDto { version: 1, id: id.clone(), body: "신뢰 전".into(), bytes: "신뢰 전".len() as u64, sha256: message::sha256_hex("신뢰 전"), title: None, created_at: 1, sender_alias: "x".into() };
    let again = pc.client().post_json_path("127.0.0.1", mac.port().unwrap(), &mac.local_fingerprint(), message::MESSAGES_PATH, &dto, Duration::from_secs(10)).await.unwrap();
    let ack: message::AckDto = serde_json::from_slice(&again.body).unwrap();
    assert!(again.status == 200 && ack.persisted && ack.duplicate);
    assert_eq!(mac.messages().len(), 1);
    // 같은 id에 다른 본문 → 거부(기존 본문은 그대로).
    let mut forged = dto.clone();
    forged.body = "바뀐 본문".into();
    forged.bytes = forged.body.len() as u64;
    forged.sha256 = message::sha256_hex(&forged.body);
    let conflict = pc.client().post_json_path("127.0.0.1", mac.port().unwrap(), &mac.local_fingerprint(), message::MESSAGES_PATH, &forged, Duration::from_secs(10)).await.unwrap();
    assert_eq!(conflict.status, 409);
    assert_eq!(mac.message(&id).unwrap().body, "신뢰 전");
    // 해시가 맞지 않는 본문 → 422, 상한 초과 → 413(잘라서 받지 않는다).
    let mut tampered = dto.clone();
    tampered.id = "aaaaaaaa-0000-4000-8000-000000000001".into();
    tampered.sha256 = "0".repeat(64);
    assert_eq!(pc.client().post_json_path("127.0.0.1", mac.port().unwrap(), &mac.local_fingerprint(), message::MESSAGES_PATH, &tampered, Duration::from_secs(10)).await.unwrap().status, 422);
    assert!(matches!(pc.send_message("a".repeat(message::MAX_TEXT_BYTES + 1), None, &mac.local_fingerprint()), Err(nb_localsend::Error::Local("MESSAGE_TOO_LARGE"))));
    // 신뢰 해제 뒤에는 거부.
    mac.revoke(&pc.local_fingerprint());
    let after = pc.send_message("해제 뒤".into(), None, &mac.local_fingerprint()).unwrap();
    assert_eq!(settled(&pc, &after).await.error.as_deref(), Some("UNTRUSTED_DEVICE"));
    assert_eq!(mac.messages().len(), 1);
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn an_unreachable_peer_fails_or_waits_in_the_outbox_until_it_is_pulled_and_acknowledged() {
    let root = temp("pull");
    let (mac, _a) = service(&root.join("mac"), "MacBook").await;
    let (pc, _b) = service(&root.join("pc"), "Windows PC").await;
    // Mac이 아는 PC 주소는 닫힌 포트다(들어오는 연결이 막힌 PC).
    let mut blocked = device(&pc, "Windows PC");
    blocked.port = 1;
    mac.trust(&blocked, Some("windows"));
    pc.trust(&device(&mac, "MacBook"), Some("macos"));

    let failed = mac.send_message("닿지 않음".into(), None, &pc.local_fingerprint()).unwrap();
    assert_eq!(settled(&mac, &failed).await.error.as_deref(), Some("DEVICE_OFFLINE"));

    mac.set_message_outbox(true);
    let body = "가져가기로 받는 글\n\t둘째 줄 ";
    let queued = mac.send_message(body.into(), None, &pc.local_fingerprint()).unwrap();
    assert_eq!(settled(&mac, &queued).await.state, MessageState::Queued);
    // PC가 Mac에 먼저 접속해 가져간다 → 저장 → 확인 → Mac 쪽이 "받음"으로 바뀐다.
    let pulled = pc.pull_messages("127.0.0.1", mac.port().unwrap(), &mac.local_fingerprint(), "local", Duration::from_secs(10)).await.unwrap();
    assert_eq!(pulled, 1);
    assert_eq!(pc.message(&queued).unwrap().body, body);
    assert_eq!(pc.message(&queued).unwrap().route.as_deref(), Some("local-pull"));
    let acked = mac.message(&queued).unwrap();
    assert_eq!((acked.state, acked.route.as_deref()), (MessageState::ReceivedAndPersisted, Some("local-pull")));
    // 다시 확인해도 새로 받는 것이 없다.
    assert_eq!(pc.pull_messages("127.0.0.1", mac.port().unwrap(), &mac.local_fingerprint(), "local", Duration::from_secs(10)).await.unwrap(), 0);
    assert_eq!(pc.messages().len(), 1);
    // 대기 중인 것은 취소할 수 있고, 취소한 것은 목록에 나오지 않는다.
    let cancelled = mac.send_message("취소할 글".into(), None, &pc.local_fingerprint()).unwrap();
    assert_eq!(settled(&mac, &cancelled).await.state, MessageState::Queued);
    assert!(mac.cancel_message(&cancelled));
    assert_eq!(pc.pull_messages("127.0.0.1", mac.port().unwrap(), &mac.local_fingerprint(), "local", Duration::from_secs(10)).await.unwrap(), 0);
    // 기록 지우기는 메시지 기록만 지운다.
    assert_eq!(mac.remove_messages(std::slice::from_ref(&failed)), vec![failed]);
    let _ = std::fs::remove_dir_all(root);
}

/// USB 경로 표기(v0.1.3 B11): 플랫폼이 "이 주소는 USB 네트워크"라고 가르면 기록에 "usb"로 남는다(받는 쪽도 자기 분류기로 같은 일을 한다).
/// 전송·인증은 같은 네트워크와 같다(같은 mTLS·같은 신뢰 확인). 가르는 것이 없으면 "local".
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_usb_network_address_is_recorded_as_usb() {
    let root = temp("usb");
    let (pc, _a) = service(&root.join("pc"), "Windows PC").await;
    let (phone, _b) = service(&root.join("phone"), "Galaxy").await;
    pc.trust(&device(&phone, "Galaxy"), Some("android"));
    phone.trust(&device(&pc, "Windows PC"), Some("windows"));
    assert!(nb_localsend::service::is_lan_route("usb") && nb_localsend::service::is_lan_route("local") && !nb_localsend::service::is_lan_route("remote-direct"));
    pc.set_route_classifier(Some(std::sync::Arc::new(|host: &str| if host == "127.0.0.1" { "usb".to_string() } else { "local".to_string() })));
    assert_eq!(pc.endpoints_for(&phone.local_fingerprint())[0].route, "usb");
    let id = pc.send_message("USB로 보낸 글".into(), None, &phone.local_fingerprint()).unwrap();
    let sent = settled(&pc, &id).await;
    assert_eq!((sent.state, sent.route.as_deref()), (MessageState::ReceivedAndPersisted, Some("usb")));
    // 엉뚱한 값을 돌려주는 분류기는 무시한다(원격 표기를 흉내 낼 수 없다).
    pc.set_route_classifier(Some(std::sync::Arc::new(|_: &str| "remote-direct".to_string())));
    assert_eq!(pc.endpoints_for(&phone.local_fingerprint())[0].route, "local");
    let _ = std::fs::remove_dir_all(root);
}
