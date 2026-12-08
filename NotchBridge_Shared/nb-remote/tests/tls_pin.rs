//! 자체 서명 서버 인증서 + 클라이언트 인증서 고정(`cert_sha256`) — 배포 키트(NotchBridge_Relay/deploy/setup-relay.sh)와
//! 같은 openssl 명령으로 인증서를 만들고, 같은 파이프라인으로 고정값을 계산해 실제 wss 접속을 확인한다.
//! openssl 명령이 없으면 SKIP을 출력하고 통과한다(이 시험이 검증하는 것은 키트의 명령과 클라이언트의 대조 방식).

use std::path::Path;
use std::process::Command as Proc;
use std::time::Duration;

use nb_remote::agent::{self, AgentConfig, AgentEvent, SignalState};
use nb_remote::pairing::PairIdentity;
use nb_remote::signal::ServerConfig;
use notchbridge_relay::RelayConfig;
use tokio::sync::mpsc::UnboundedReceiver;

fn openssl_cert(dir: &Path) -> bool {
    // setup-relay.sh와 같은 인자(공인 IP 자리에 127.0.0.1).
    let ok = Proc::new("openssl")
        .args(["req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-days", "3650"])
        .args(["-subj", "/CN=notchbridge-relay", "-addext", "subjectAltName=IP:127.0.0.1"])
        .arg("-keyout")
        .arg(dir.join("key.pem"))
        .arg("-out")
        .arg(dir.join("cert.pem"))
        .output()
        .map(|o| o.status.success())
        .unwrap_or(false);
    ok && dir.join("cert.pem").exists()
}

/// setup-relay.sh의 고정값 계산과 같은 파이프라인.
fn openssl_pin(cert: &Path) -> String {
    let script = format!("openssl x509 -in '{}' -outform DER | openssl dgst -sha256 -hex | awk '{{print $NF}}'", cert.display());
    let out = Proc::new("sh").args(["-c", &script]).output().expect("sh");
    String::from_utf8(out.stdout).unwrap().trim().to_string()
}

fn start(url: String, pin: Option<String>) -> UnboundedReceiver<AgentEvent> {
    let (_agent, rx) = agent::spawn(AgentConfig {
        server: Some(ServerConfig { url, access_key: Some("deploy-kit-key".into()), cert_sha256: pin }),
        identity: PairIdentity { alias: "pin".into(), model: "test".into(), platform: "windows".into(), fingerprint: "A".repeat(64) },
        local_service: "127.0.0.1:9".parse().unwrap(),
        force_relay: false,
        idle_timeout: Duration::from_secs(300),
        client_name: "tls-pin".into(),
    });
    std::mem::forget(_agent); // 시험 동안 살아 있게
    rx
}

async fn first_outcome(rx: &mut UnboundedReceiver<AgentEvent>) -> SignalState {
    tokio::time::timeout(Duration::from_secs(20), async {
        loop {
            match rx.recv().await {
                Some(AgentEvent::Signal { state: s @ (SignalState::Connected | SignalState::Offline), .. }) => return s,
                Some(_) => {}
                None => return SignalState::Offline,
            }
        }
    })
    .await
    .expect("signal outcome in time")
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn self_signed_relay_with_pinned_client() {
    let dir = std::env::temp_dir().join(format!("nb-tls-pin-{:x}", rand::random::<u64>()));
    std::fs::create_dir_all(&dir).unwrap();
    if !openssl_cert(&dir) {
        println!("SKIP: openssl not available — deploy-kit certificate path not exercised");
        return;
    }
    let pin = openssl_pin(&dir.join("cert.pem"));
    assert_eq!(pin.len(), 64, "pin is SHA-256 hex: {pin:?}");
    let relay = notchbridge_relay::start(RelayConfig {
        tls: Some((dir.join("cert.pem"), dir.join("key.pem"))),
        access_key: Some("deploy-kit-key".into()),
        ..Default::default()
    })
    .await
    .expect("relay with openssl-made EC key");
    let url = format!("wss://127.0.0.1:{}/v1/signal", relay.signal_addr.port());

    // 맞는 고정값(소문자 그대로, 그리고 대문자·콜론 표기)이면 접속된다.
    assert_eq!(first_outcome(&mut start(url.clone(), Some(pin.clone()))).await, SignalState::Connected);
    let colon: Vec<String> = pin.to_ascii_uppercase().as_bytes().chunks(2).map(|c| String::from_utf8(c.to_vec()).unwrap()).collect();
    assert_eq!(first_outcome(&mut start(url.clone(), Some(colon.join(":")))).await, SignalState::Connected);

    // 틀린 고정값·고정값 없음(자체 서명은 OS 신뢰 저장소로 확인 불가)은 접속되지 않는다.
    let mut wrong = pin.clone().into_bytes();
    wrong[0] = if wrong[0] == b'0' { b'1' } else { b'0' };
    assert_eq!(first_outcome(&mut start(url.clone(), Some(String::from_utf8(wrong).unwrap()))).await, SignalState::Offline);
    assert_eq!(first_outcome(&mut start(url, None)).await, SignalState::Offline);

    relay.shutdown().await;
    let _ = std::fs::remove_dir_all(&dir);
}
