//! Thunderbolt·USB4 케이블 링크(v0.1.3 B12) — 실제 케이블 없이 확인할 수 있는 것만.
//! (1) 같은 기기가 케이블 주소와 사내망 주소로 함께 보이면 케이블 주소를 먼저 쓴다(주소가 번갈아 바뀌지 않는다).
//! (2) 탐색 알림을 인터페이스를 지정해 보낼 수 있고, 같은 그룹에 가입한 다른 소켓이 받는다.

use std::net::{Ipv4Addr, SocketAddr, UdpSocket};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use nb_localsend::discovery::Discovery;
use nb_localsend::dto::{Announcement, DeviceType};
use nb_localsend::identity::Identity;
use nb_localsend::service::{Event, Service, ServiceConfig};
use tokio::sync::mpsc::UnboundedReceiver;

fn temp(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("nb-cable-{name}-{:x}", rand::random::<u64>()));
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

#[tokio::test]
async fn cable_address_comes_first_even_after_the_lan_address_is_seen() {
    let (dir_a, dir_b) = (temp("a"), temp("b"));
    let (mac, _ra) = service(&dir_a, "Mac").await;
    let (pc, _rb) = service(&dir_b, "PC").await;
    // "127.0.0.1"은 케이블(USB4) 어댑터로 닿고, "localhost"는 사내망으로 닿는다고 본다.
    pc.set_route_classifier(Some(Arc::new(|host: &str| if host == "127.0.0.1" { "usb".to_string() } else { "local".to_string() })));
    let port = mac.port().unwrap();
    pc.add_device("127.0.0.1", port).await.unwrap();
    // 나중에 같은 Mac이 사내망 주소로 보인다(마지막으로 본 주소가 바뀐다).
    pc.add_device("localhost", port).await.unwrap();
    let list = pc.endpoints_for(&mac.local_fingerprint());
    assert_eq!(list.first().map(|e| (e.host.as_str(), e.route.as_str())), Some(("127.0.0.1", "usb")), "{list:?}");
    assert!(list.iter().any(|e| e.host == "localhost" && e.route == "local"), "사내망 주소는 다음 후보로 남는다: {list:?}");
    // 케이블로 보인 적이 없으면 순서는 그대로다.
    let (other, _ro) = service(&temp("c"), "Other").await;
    other.add_device("localhost", port).await.unwrap();
    assert_eq!(other.endpoints_for(&mac.local_fingerprint()).first().map(|e| e.route.clone()), Some("local".into()));
}

/// 이 Mac의 루프백이 아닌 IPv4 주소(패킷은 보내지 않는다). 없으면 None.
fn local_ipv4() -> Option<Ipv4Addr> {
    let s = UdpSocket::bind("0.0.0.0:0").ok()?;
    s.connect("192.0.2.1:9").ok()?;
    match s.local_addr().ok()? {
        SocketAddr::V4(v4) if !v4.ip().is_loopback() && !v4.ip().is_unspecified() => Some(*v4.ip()),
        _ => None,
    }
}

#[tokio::test]
async fn announcement_sent_on_a_named_interface_reaches_a_member_of_the_group() {
    let Some(ip) = local_ipv4() else {
        eprintln!("skip: no non-loopback IPv4 interface");
        return;
    };
    // 이 환경이 멀티캐스트를 보낼 수 없으면(샌드박스·macOS 로컬 네트워크 권한 → EHOSTUNREACH) 건너뛴다 — 실기로 확인한다.
    let probe = UdpSocket::bind("0.0.0.0:0").unwrap();
    if let Err(e) = probe.send_to(b"probe", "224.0.0.167:9") {
        eprintln!("skip: multicast is not available here ({e})");
        return;
    }
    let port = 40000 + (rand::random::<u16>() % 20000);
    let (Ok(a), Ok(b)) = (Discovery::bind(port), Discovery::bind(port)) else {
        eprintln!("skip: could not bind test port {port}");
        return;
    };
    b.join(&[ip]);
    let got: Arc<Mutex<Vec<String>>> = Arc::default();
    let sink = got.clone();
    let _listen = b.listen(move |a, _host| sink.lock().unwrap().push(a.alias));
    let announcement = Announcement {
        alias: "cable-test".into(),
        version: "2.1".into(),
        device_model: None,
        device_type: Some(DeviceType::Desktop),
        fingerprint: "AA".into(),
        port: 1,
        protocol: "https".into(),
        download: Some(false),
        announce: true,
    };
    for _ in 0..20 {
        assert!(a.send_on(&announcement, &[ip]).await, "send on {ip}");
        tokio::time::sleep(Duration::from_millis(100)).await;
        if !got.lock().unwrap().is_empty() {
            return;
        }
    }
    panic!("announcement on {ip} was not received");
}
