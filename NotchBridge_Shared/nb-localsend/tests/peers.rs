//! Android ↔ Windows 피어 규칙(v0.1.3 B3) — 같은 Mac의 Rust 엔진 두 개로 확인한다(Android 앱 자체는 Kotlin 시험·실기가 맡는다).
//! - 처음 보는 기기는 신뢰(페어링)해야 받는다: "이번만 받기"는 거절, "신뢰하고 받기"는 받고 신뢰 기록(플랫폼 표시 포함)을 남긴다.
//! - 개인용 설치(지정 Mac)도 사용자가 신뢰한 다른 기기(Galaxy)에서 받는다. 지정 Mac은 기본 대상·가져가기 대상으로 남는다.
//! - 가져가기 대상에 신뢰한 Android가 들어가고, 기본 게이트웨이 후보는 신뢰한 Android에만 붙는다.

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use nb_localsend::dto::{platform_hint, DeviceType};
use nb_localsend::identity::Identity;
use nb_localsend::service::{Decision, Device, Event, Service, ServiceConfig};
use nb_localsend::transfer::{Record, State};
use tokio::sync::mpsc::UnboundedReceiver;

fn temp(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("nb-peers-{name}-{:x}", rand::random::<u64>()));
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

async fn service(dir: &Path, alias: &str, model: &str, bind: &str) -> (Service, UnboundedReceiver<Event>) {
    let (tx, rx) = tokio::sync::mpsc::unbounded_channel();
    let config = ServiceConfig {
        alias: alias.into(),
        device_model: model.into(),
        data_dir: dir.join("data"),
        receive_root: dir.join("recv"),
        ports: vec![0],
        bind: bind.parse().unwrap(),
        discovery: false,
        approval_timeout: Duration::from_secs(20),
    };
    let name = format!("NotchBridge {alias}");
    let identity = tokio::task::spawn_blocking(move || Identity::generate(&name)).await.unwrap().unwrap();
    (Service::start(config, identity, tx).await.unwrap(), rx)
}

fn device(of: &Service, alias: &str, device_type: Option<DeviceType>) -> Device {
    Device {
        fingerprint: of.local_fingerprint(),
        alias: alias.into(),
        device_model: None,
        device_type,
        address: "127.0.0.1".into(),
        port: of.port().unwrap(),
        last_seen_secs_ago: None,
        trusted: true,
        revoked: false,
    }
}

async fn incoming(rx: &mut UnboundedReceiver<Event>) -> nb_localsend::service::IncomingRequest {
    tokio::time::timeout(Duration::from_secs(20), async {
        loop {
            if let Some(Event::Incoming(r)) = rx.recv().await {
                return r;
            }
        }
    })
    .await
    .expect("approval prompt")
}

async fn finished(rx: &mut UnboundedReceiver<Event>, id: &str) -> Record {
    tokio::time::timeout(Duration::from_secs(30), async {
        loop {
            if let Some(Event::Updated(s)) = rx.recv().await
                && let Some(r) = s.transfers.iter().find(|r| r.id == id)
                && matches!(r.state, State::Completed | State::Failed | State::Cancelled)
            {
                return r.clone();
            }
        }
    })
    .await
    .expect("finished")
}

#[test]
fn platform_hints() {
    assert_eq!(platform_hint(Some(DeviceType::Mobile), Some("SM-S938N")), Some("android"));
    assert_eq!(platform_hint(Some(DeviceType::Mobile), Some("iPhone15,2")), Some("ios"));
    assert_eq!(platform_hint(Some(DeviceType::Desktop), Some("MacBook Pro")), Some("macos"));
    assert_eq!(platform_hint(Some(DeviceType::Desktop), Some("Windows")), Some("windows"));
    assert_eq!(platform_hint(None, None), None);
}

/// 루프백은 원격 터널로 보므로 미신뢰 기기는 승인 창 없이 거부된다 — 이 시험은 사설 LAN 주소가 필요하다.
/// 이 Mac의 사설 IPv4가 없으면 SKIP.
fn private_lan_ip() -> Option<String> {
    let socket = std::net::UdpSocket::bind("0.0.0.0:0").ok()?;
    socket.connect("10.255.255.255:9").ok()?;
    let ip = socket.local_addr().ok()?.ip();
    nb_localsend::server::is_private_lan(ip).then(|| ip.to_string())
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn unknown_device_must_be_trusted_to_send_and_personal_mode_accepts_trusted_galaxy() {
    let Some(ip) = private_lan_ip() else { return eprintln!("SKIP: no private LAN address") };
    let root = temp("pairing");
    // "Windows"(개인용 설치: 지정 Mac 있음, 처음 보는 기기는 신뢰해야 받음)와 "Galaxy"(보내는 쪽)
    let (windows, mut win_rx) = service(&root.join("win"), "Windows PC", "Windows", &ip).await;
    let (galaxy, mut gal_rx) = service(&root.join("gal"), "Galaxy S25", "SM-S938N", &ip).await;
    windows.set_single_peer(Some("AB".repeat(32)));
    windows.set_require_pairing(true);
    let mut win_dev = device(&windows, "Windows PC", Some(DeviceType::Desktop));
    win_dev.address = ip.clone();
    galaxy.trust(&win_dev, Some("windows"));
    let file = root.join("photo.jpg");
    std::fs::write(&file, vec![7u8; 30_000]).unwrap();

    // 1) 처음 보는 Galaxy → 승인 창(미신뢰). "이번만 받기"는 거절로 처리된다.
    let first = galaxy.send(vec![file.clone()], &windows.local_fingerprint()).unwrap();
    let req = incoming(&mut win_rx).await;
    assert!(!req.trusted, "unknown device prompt (single-target mode no longer blocks silently)");
    windows.resolve_incoming(&req.id, Decision::Accept);
    let r = finished(&mut gal_rx, &first).await;
    assert_eq!(r.state, State::Failed);
    assert_eq!(r.error.as_deref(), Some("CONNECTION_REJECTED"));
    assert!(!windows.trust_store().is_trusted(&galaxy.local_fingerprint()));
    assert_eq!(std::fs::read_dir(root.join("win/recv")).map(|d| d.flatten().filter(|e| e.path().is_file()).count()).unwrap_or(0), 0, "rejected → no file");

    // 2) "신뢰하고 받기" → 받고, 플랫폼 표시(android)와 함께 신뢰 기록
    let second = galaxy.send(vec![file.clone()], &windows.local_fingerprint()).unwrap();
    let req = incoming(&mut win_rx).await;
    windows.resolve_incoming(&req.id, Decision::TrustAndAccept);
    assert_eq!(finished(&mut gal_rx, &second).await.state, State::Completed);
    let trusted = windows.trust_store().get(&galaxy.local_fingerprint()).expect("trusted after pairing");
    // 플랫폼 표시는 보낸 쪽 register 정보에서 짐작한다. 이 시험의 "Galaxy"는 Rust 엔진이라 deviceType이 desktop이다
    // (실제 Android 앱은 mobile을 보낸다 → "android", platform_hints 시험).
    assert_eq!(trusted.platform.as_deref(), platform_hint(Some(DeviceType::Desktop), Some("SM-S938N")));
    assert_eq!(trusted.last_address.as_deref(), Some(ip.as_str()));

    // 3) 이후에는 신뢰한 기기 — 개인용 설치여도 받는다(매번 승인, 자동 받기는 기본 꺼짐)
    let third = galaxy.send(vec![file.clone()], &windows.local_fingerprint()).unwrap();
    let req = incoming(&mut win_rx).await;
    assert!(req.trusted);
    windows.resolve_incoming(&req.id, Decision::Accept);
    assert_eq!(finished(&mut gal_rx, &third).await.state, State::Completed);

    // 4) 신뢰 해제 → 다음 전송은 승인 창 없이 거부
    windows.revoke(&galaxy.local_fingerprint());
    let fourth = galaxy.send(vec![file], &windows.local_fingerprint()).unwrap();
    let r = finished(&mut gal_rx, &fourth).await;
    assert_eq!(r.state, State::Failed);
    assert!(windows.snapshot().pending.is_none());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn pull_targets_include_trusted_android_and_gateway_candidate_only_for_android() {
    let root = temp("targets");
    let (windows, _rx) = service(&root.join("win"), "Windows PC", "Windows", "127.0.0.1").await;
    let mac = "11".repeat(32);
    let galaxy = "22".repeat(32);
    let other = "33".repeat(32);
    let mk = |fp: &str, port: u16| Device { fingerprint: fp.into(), alias: fp[..4].into(), device_model: None, device_type: None, address: "10.0.0.9".into(), port, last_seen_secs_ago: None, trusted: true, revoked: false };
    windows.trust(&mk(&mac, 53317), Some("macos"));
    windows.trust(&mk(&galaxy, 53318), Some("android"));
    windows.trust(&mk(&other, 53317), None);
    windows.set_single_peer(Some(mac.clone()));
    let mut targets = windows.pull_targets();
    targets.sort();
    assert_eq!(targets, vec![mac.clone(), galaxy.clone()], "target Mac + trusted Android; unknown LocalSend devices are not polled");

    windows.set_gateway_provider(Some(Arc::new(|| vec!["192.168.43.1".parse().unwrap(), "8.8.8.8".parse().unwrap()])));
    let g = windows.endpoints_for(&galaxy);
    assert!(g.iter().any(|e| e.host == "192.168.43.1" && e.port == 53318), "hotspot gateway at the Galaxy's port: {g:?}");
    assert!(!g.iter().any(|e| e.host == "8.8.8.8"), "public gateways are never candidates");
    assert!(windows.endpoints_for(&mac).iter().all(|e| e.host != "192.168.43.1"), "only Android gets the gateway candidate");
    windows.revoke(&galaxy);
    assert!(windows.endpoints_for(&galaxy).iter().all(|e| e.host != "192.168.43.1"));
    assert_eq!(windows.pull_targets(), vec![mac]);
}
