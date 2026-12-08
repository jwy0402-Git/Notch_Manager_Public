//! 개인용 설치의 자동 등록(다른 네트워크) — 자체 Relay + 실제 Mac helper(등록 room 대기) ↔ Windows Agent 코어(등록 room 참가).
//!
//! LAN 후보가 없는 사전 설정(주소 힌트 없음·탐색 끔)이라 Windows는 곧바로 원격 등록 room으로 간다. Mac 승인은 시험이 helper에
//! `enroll_decide`로 보낸다. 모두 127.0.0.1 — 실제 NAT·인터넷·Windows OS는 증명하지 않는다.

use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::Arc;
use std::time::Duration;

use nb_remote::provision::{Provisioning, Remote, Target};
use notchbridge_windows::core::{Core, CoreEvent, CoreOptions};
use notchbridge_windows::enroll::EnrollView;
use notchbridge_windows::store::{ProvisionLoad, Store};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, Lines};
use tokio::process::{Child, ChildStdout, Command as Proc};

const WAIT: Duration = Duration::from_secs(60);
const MAC_FP: &str = "ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789";

fn helper_path() -> Option<PathBuf> {
    let p = Path::new(env!("CARGO_MANIFEST_DIR")).join("../target/debug/notchbridge-remote");
    if !p.exists() && std::env::var_os("NB_REQUIRE_HARNESS").is_some() {
        panic!("notchbridge-remote missing — run NotchBridge_Shared/interop/run-host-tests.sh");
    }
    p.exists().then_some(p)
}

struct Helper {
    child: Child,
    lines: Lines<BufReader<ChildStdout>>,
}

impl Helper {
    fn spawn(path: &Path) -> Self {
        // 진단: NB_HELPER_STDERR=<파일>이면 helper 로그(RUST_LOG)를 그 파일로 받는다.
        let stderr = match std::env::var("NB_HELPER_STDERR") {
            Ok(path) => Stdio::from(std::fs::File::create(path).unwrap()),
            Err(_) => Stdio::null(),
        };
        let mut child = Proc::new(path).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(stderr).kill_on_drop(true).spawn().unwrap();
        let lines = BufReader::new(child.stdout.take().unwrap()).lines();
        Self { child, lines }
    }

    async fn send(&mut self, v: serde_json::Value) {
        self.child.stdin.as_mut().unwrap().write_all(format!("{v}\n").as_bytes()).await.unwrap();
    }

    async fn event(&mut self, name: &str) -> serde_json::Value {
        tokio::time::timeout(WAIT, async {
            loop {
                let l = self.lines.next_line().await.unwrap().expect("helper exited");
                let v: serde_json::Value = serde_json::from_str(&l).unwrap();
                if std::env::var_os("NB_TRACE").is_some() {
                    eprintln!("[helper] {v}");
                }
                if v["event"] == name {
                    return v;
                }
                assert_ne!(v["event"], "enroll_failed", "unexpected enroll failure: {v}");
            }
        })
        .await
        .unwrap_or_else(|_| panic!("timeout waiting for helper event {name}"))
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn remote_enrollment_through_relay_room() {
    let Some(helper_bin) = helper_path() else { return eprintln!("SKIP: notchbridge-remote not built") };
    let _ = env_logger::builder().is_test(true).try_init();
    let relay = notchbridge_relay::start(notchbridge_relay::RelayConfig::default()).await.unwrap();
    let url = format!("ws://{}", relay.signal_addr);

    // Mac helper: 서버 연결 + 사전 설정 한 건으로 등록 room 대기
    let mut helper = Helper::spawn(&helper_bin);
    helper.event("ready").await;
    helper
        .send(serde_json::json!({
            "cmd": "start", "server": {"url": url}, "local_port": 9,
            "identity": {"alias": "MacBook Pro", "model": "Mac", "platform": "macos", "fingerprint": MAC_FP}
        }))
        .await;
    loop {
        let s = helper.event("signal").await;
        if s["state"] == "connected" {
            break;
        }
    }
    let target = Target { device_id: MAC_FP.into(), alias: "MacBook Pro".into(), fingerprint: MAC_FP.into(), port: 53317, lan_hosts: vec![], protocol: 1 };
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs();
    let prov = Provisioning::issue(target, Some(Remote { url: url.clone(), cert_sha256: None }), now, 3600).unwrap();
    helper
        .send(serde_json::json!({"cmd": "provisions", "list": [{"id": prov.enrollment_id, "secret": prov.secret.to_base64(), "expires_at": prov.expires_at}]}))
        .await;

    // Windows: 사전 설정만 둔 새 데이터 폴더(서버 주소는 사전 설정에서 들어간다)
    let win_dir = std::env::temp_dir().join(format!("nbw-enroll-remote-{:x}", rand::random::<u64>()));
    std::fs::create_dir_all(&win_dir).unwrap();
    std::fs::write(win_dir.join("provisioning.json"), prov.to_json()).unwrap();
    let store = Arc::new(Store::open(win_dir.clone()).unwrap());
    let (core, rx) = Core::start(store.clone(), CoreOptions { bind: "127.0.0.1".parse().unwrap(), ports: vec![0], discovery: false }).await.unwrap();
    assert_eq!(core.provision_load, ProvisionLoad::Applied);
    assert_eq!(store.settings().server_url.as_deref(), Some(url.as_str()));

    // NB_TRACE: Windows 쪽 상태를 그대로 보여 준다(진단용).
    let mut rx = {
        let (tx, fwd) = tokio::sync::mpsc::unbounded_channel();
        let mut src = rx;
        tokio::spawn(async move {
            while let Some(e) = src.recv().await {
                if std::env::var_os("NB_TRACE").is_some() {
                    match &e {
                        CoreEvent::Signal { state, detail } => eprintln!("[win] signal {state:?} {detail:?}"),
                        CoreEvent::Enrollment(v) => eprintln!("[win] enrollment {v:?}"),
                        _ => {}
                    }
                }
                let _ = tx.send(e);
            }
        });
        fwd
    };
    let verify = helper.event("enroll_verify").await;
    assert_eq!(verify["transport"], "remote");
    assert_eq!(verify["peer"]["fingerprint"], core.service.snapshot().local_fingerprint);
    helper.send(serde_json::json!({"cmd": "enroll_decide", "id": prov.enrollment_id, "accept": true})).await;
    let enrolled = helper.event("enrolled").await;

    let mut views = vec![];
    tokio::time::timeout(WAIT, async {
        while let Some(e) = rx.recv().await {
            if let CoreEvent::Enrollment(v) = e {
                views.push(v.clone());
                if matches!(v, EnrollView::Enrolled { .. } | EnrollView::Failed { retrying: false, .. }) {
                    break;
                }
            }
        }
    })
    .await
    .expect("enrollment finished");
    assert!(matches!(views.last(), Some(EnrollView::Enrolled { .. })), "{views:?}");
    assert!(!views.iter().any(|v| matches!(v, EnrollView::Failed { .. })), "first attempt joins the room even when it starts before the server connection: {views:?}");
    let sas = views.iter().find_map(|v| match v { EnrollView::AwaitingMac { sas, via } if via == "remote" => Some(sas.clone()), _ => None });
    assert_eq!(sas.as_deref(), verify["sas"].as_str(), "same confirmation code over the relay room");
    assert_eq!(enrolled["key"], store.pair_keys().get(MAC_FP).expect("key stored").to_base64(), "same pairing key");
    assert!(core.service.trust_store().is_trusted(MAC_FP));
    assert!(store.pending_enrollment().is_none());
}
