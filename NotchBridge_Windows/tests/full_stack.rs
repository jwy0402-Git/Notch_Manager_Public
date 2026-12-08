//! 전체 경로 시험(호스트 격리) — 실제 Mac Swift 엔진 + Mac helper 역할 원격 Agent ↔ Windows Agent 코어.
//!
//! 자체 Relay(Signaling·STUN·TURN)를 이 프로세스에 띄우고, 코드 페어링 → 양쪽 승인 → WebRTC 터널 위 LocalSend(mTLS)로
//! Windows → Mac, Mac → Windows 파일을 보내 SHA-256을 대조한다. 모두 127.0.0.1 — 실제 NAT·인터넷·Windows OS는 증명하지 않는다.
//! Swift 하네스(`target/interop/bridge-interop`)가 없으면 SKIP을 출력한다.

use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::Arc;
use std::time::Duration;

use nb_localsend::service::Decision;
use nb_localsend::transfer::State;
use nb_remote::agent::SignalState;
use notchbridge_relay::{RelayConfig, TurnSettings};
use notchbridge_windows::core::{Core, CoreEvent, CoreOptions, PairingView};
use notchbridge_windows::store::{Settings, Store};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, Lines};
use tokio::process::{Child, ChildStdout, Command as Proc};
use tokio::sync::mpsc::UnboundedReceiver;

const WAIT: Duration = Duration::from_secs(90);

fn harness() -> Option<PathBuf> {
    let p = Path::new(env!("CARGO_MANIFEST_DIR")).join("../target/interop/bridge-interop");
    let helper = helper_path();
    let ok = p.exists() && helper.exists();
    if !ok && std::env::var_os("NB_REQUIRE_HARNESS").is_some() {
        panic!("interop harness or notchbridge-remote missing — run NotchBridge_Shared/interop/run-host-tests.sh");
    }
    ok.then_some(p)
}

fn helper_path() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../target/debug/notchbridge-remote")
}

/// 실제 Mac helper 바이너리(JSON 줄 stdin/stdout) — Swift 컨트롤러가 기대는 계약을 그대로 쓴다.
struct Helper {
    child: Child,
    lines: Lines<BufReader<ChildStdout>>,
}

impl Helper {
    fn spawn() -> Self {
        // 진단: NB_HELPER_STDERR=<파일>이면 helper 로그(RUST_LOG)를 그 파일로 받는다.
        let stderr = match std::env::var("NB_HELPER_STDERR") {
            Ok(path) => Stdio::from(std::fs::File::create(path).unwrap()),
            Err(_) => Stdio::null(),
        };
        let mut child = Proc::new(helper_path()).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(stderr).kill_on_drop(true).spawn().unwrap();
        let lines = BufReader::new(child.stdout.take().unwrap()).lines();
        Self { child, lines }
    }

    async fn send(&mut self, v: serde_json::Value) {
        let line = format!("{v}\n");
        self.child.stdin.as_mut().unwrap().write_all(line.as_bytes()).await.unwrap();
    }

    async fn event(&mut self, name: &str, pred: impl Fn(&serde_json::Value) -> bool) -> serde_json::Value {
        tokio::time::timeout(WAIT, async {
            loop {
                let l = self.lines.next_line().await.unwrap().expect("helper exited");
                let v: serde_json::Value = serde_json::from_str(&l).expect("helper prints JSON lines only");
                if v["event"] == name && pred(&v) {
                    return v;
                }
            }
        })
        .await
        .unwrap_or_else(|_| panic!("timeout waiting for helper event {name}"))
    }
}

fn temp(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("nbw-full-{name}-{:x}", rand::random::<u64>()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

fn sha(p: &Path) -> String {
    hex::encode(Sha256::digest(std::fs::read(p).unwrap()))
}

async fn line_with(lines: &mut Lines<BufReader<ChildStdout>>, prefix: &str) -> String {
    tokio::time::timeout(WAIT, async {
        loop {
            let l = lines.next_line().await.unwrap().expect("harness exited");
            if l.starts_with(prefix) {
                return l;
            }
        }
    })
    .await
    .unwrap_or_else(|_| panic!("timeout waiting for {prefix}"))
}

fn spawn(cli: &Path, args: &[&str]) -> (Child, Lines<BufReader<ChildStdout>>) {
    let mut c = Proc::new(cli).args(args).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).kill_on_drop(true).spawn().unwrap();
    let l = BufReader::new(c.stdout.take().unwrap()).lines();
    (c, l)
}

async fn core_event<T>(rx: &mut UnboundedReceiver<CoreEvent>, mut f: impl FnMut(&CoreEvent) -> Option<T>) -> T {
    tokio::time::timeout(WAIT, async {
        loop {
            let e = rx.recv().await.expect("core alive");
            if let Some(t) = f(&e) {
                return t;
            }
        }
    })
    .await
    .expect("core event in time")
}

struct Stack {
    _relay: notchbridge_relay::RelayHandle,
    mac_engine: Child,
    mac_out: Lines<BufReader<ChildStdout>>,
    mac_fp: String,
    helper: Helper,
    win: Core,
    win_rx: UnboundedReceiver<CoreEvent>,
    win_dir: PathBuf,
    mac_dir: PathBuf,
}

async fn stack(cli: &Path, force_relay: bool) -> Stack {
    let relay = notchbridge_relay::start(RelayConfig {
        turn: Some(TurnSettings {
            listen: "127.0.0.1:0".parse().unwrap(),
            public_ip: "127.0.0.1".parse().unwrap(),
            public_host: "127.0.0.1".into(),
            relay_bind: "127.0.0.1".into(),
            relay_ports: None,
            secret: b"full-stack-secret-0123".to_vec(),
            credential_ttl: Duration::from_secs(3600),
        }),
        ..RelayConfig::default()
    })
    .await
    .unwrap();
    let url = format!("ws://{}", relay.signal_addr);

    // Mac: Swift 엔진 + 원격 Agent(helper 역할, 도착지 = Swift 엔진 포트)
    let mac_dir = temp("mac");
    let (mac_engine, mut mac_out) = spawn(cli, &["serve", mac_dir.to_str().unwrap()]);
    let ready = line_with(&mut mac_out, "READY").await;
    let parts: Vec<&str> = ready.split(' ').collect();
    let (mac_port, mac_fp): (u16, String) = (parts[1].parse().unwrap(), parts[2].to_string());
    let mut helper = Helper::spawn();
    helper.event("ready", |_| true).await;
    helper
        .send(serde_json::json!({
            "cmd": "start",
            "server": {"url": url.clone()},
            "identity": {"alias": "MacBook Pro", "model": "Mac", "platform": "macos", "fingerprint": mac_fp.clone()},
            "local_port": mac_port,
            "force_relay": force_relay
        }))
        .await;
    helper.event("signal", |v| v["state"] == "connected").await;

    // Windows: Agent 코어
    let win_dir = temp("win");
    let store = Arc::new(Store::open(win_dir.join("data")).unwrap());
    store
        .save_settings(&Settings {
            alias: "Windows PC".into(),
            receive_dir: Some(win_dir.join("Downloads/NotchBridge")),
            server_url: Some(url),
            force_relay,
            ..Settings::default()
        })
        .unwrap();
    let (win, mut win_rx) = Core::start(store, CoreOptions { bind: "127.0.0.1".parse().unwrap(), ports: vec![0], discovery: false }).await.unwrap();
    core_event(&mut win_rx, |e| matches!(e, CoreEvent::Signal { state: SignalState::Connected, .. }).then_some(())).await;

    // 코드 페어링: Mac이 코드를 보여 주고 Windows가 입력 → 양쪽 확인 코드 대조 → 양쪽 승인
    helper.send(serde_json::json!({"cmd": "pair_start"})).await;
    let code = helper.event("pair_code", |_| true).await["code"].as_str().unwrap().to_string();
    win.pair_join(&code);
    let sas_mac = helper.event("pair_verify", |_| true).await["sas"].as_str().unwrap().to_string();
    let sas_win = core_event(&mut win_rx, |e| if let CoreEvent::Pairing(PairingView::Verify { sas, peer_platform, .. }) = e {
        assert_eq!(peer_platform, "macos");
        Some(sas.clone())
    } else { None }).await;
    assert_eq!(sas_mac, sas_win);
    helper.send(serde_json::json!({"cmd": "pair_decide", "accept": true})).await;
    win.pair_decide(true);
    let paired = helper.event("paired", |_| true).await;
    core_event(&mut win_rx, |e| matches!(e, CoreEvent::Pairing(PairingView::Done { .. })).then_some(())).await;
    let win_fp = paired["peer"]["fingerprint"].as_str().unwrap().to_string();
    let key = paired["key"].as_str().unwrap().to_string();
    assert_eq!(paired["peer"]["platform"], "windows".replace("windows", if cfg!(windows) { "windows" } else { std::env::consts::OS }));
    assert_eq!(win_fp, win.service.local_fingerprint());
    assert!(win.service.trust_store().is_trusted(&mac_fp), "Windows trusts the Mac's TLS fingerprint after pairing");

    // Mac 앱이 할 일: 받은 지문 신뢰 + 원격 작업 등록(키는 helper가 준 값 그대로)
    let mut mac_engine = mac_engine;
    mac_engine.stdin.as_mut().unwrap().write_all(format!("TRUST {win_fp}\n").as_bytes()).await.unwrap();
    line_with(&mut mac_out, "TRUSTED").await;
    helper.send(serde_json::json!({"cmd": "peers", "peers": [{"fingerprint": win_fp, "alias": "Windows PC", "key": key}]})).await;
    Stack { _relay: relay, mac_engine, mac_out, mac_fp, helper, win, win_rx, win_dir, mac_dir }
}

fn payload(path: &Path, len: usize) {
    std::fs::write(path, (0..len).map(|i| (i * 131 % 253) as u8).collect::<Vec<u8>>()).unwrap();
}

async fn windows_to_mac(s: &mut Stack, len: usize) -> String {
    let file = s.win_dir.join(format!("win-to-mac-{len}.bin"));
    payload(&file, len);
    // 원격 경로가 준비될 때까지(상대 온라인)
    core_event(&mut s.win_rx, |e| if let CoreEvent::Peers(v) = e { v.iter().any(|p| p.fingerprint == s.mac_fp.to_ascii_uppercase() && p.state != notchbridge_windows::core::ConnectionState::TrustedOffline).then_some(()) } else { None }).await;
    let id = s.win.send(vec![file.clone()], &s.mac_fp).unwrap();
    let received = line_with(&mut s.mac_out, "RECEIVED").await;
    assert_eq!(sha(Path::new(received.trim_start_matches("RECEIVED "))), sha(&file), "Mac engine got identical bytes");
    let record = core_event(&mut s.win_rx, |e| if let CoreEvent::Snapshot(snap) = e {
        snap.transfers.iter().find(|r| r.id == id && matches!(r.state, State::Completed | State::Failed)).cloned()
    } else { None }).await;
    assert_eq!(record.state, State::Completed, "{:?}", record.error);
    assert!(file.exists(), "COPY: Windows original kept");
    record.route.unwrap_or_default()
}

async fn mac_to_windows(s: &mut Stack) {
    let peer = s.helper.event("peer", |v| v["online"] == true && v["tunnel_port"].as_u64().unwrap_or(0) > 0).await;
    let port = peer["tunnel_port"].as_u64().unwrap();
    let file = s.mac_dir.join("mac-to-win.jpg");
    payload(&file, 1 << 20);
    // 페어링된 같은 Mac 신원으로 보낸다 — Windows는 페어링으로 받은 지문만 신뢰한다(수동 신뢰 없음).
    let command = format!("SEND 127.0.0.1 {port} {} {}\n", s.win.service.local_fingerprint(), file.display());
    s.mac_engine.stdin.as_mut().unwrap().write_all(command.as_bytes()).await.unwrap();
    let incoming = core_event(&mut s.win_rx, |e| if let CoreEvent::Incoming(r) = e { Some(r.clone()) } else { None }).await;
    assert!(incoming.via_remote && incoming.trusted, "arrived over the remote tunnel from the paired Mac");
    assert!(incoming.sender_fingerprint.eq_ignore_ascii_case(&s.mac_fp));
    s.win.resolve_incoming(&incoming.id, Decision::Accept);
    assert_eq!(line_with(&mut s.mac_out, "RESULT").await, "RESULT COMPLETED");
    let path = core_event(&mut s.win_rx, |e| if let CoreEvent::Received { path, .. } = e { Some(path.clone()) } else { None }).await;
    assert_eq!(sha(&path), sha(&file));
    assert!(path.starts_with(s.win_dir.join("Downloads/NotchBridge")), "lands in the receive folder");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 6)]
async fn remote_direct_both_directions_then_revoke() {
    let _ = env_logger::builder().is_test(true).try_init();
    let Some(cli) = harness() else { return eprintln!("SKIP: build NotchBridge_Shared/interop first") };
    let mut s = stack(&cli, false).await;
    let route = windows_to_mac(&mut s, 3 << 20).await;
    assert_eq!(route, "remote-direct", "loopback peers use the P2P path, never the relay");
    mac_to_windows(&mut s).await;
    // Windows에서 신뢰 해제 → Mac에 봉인된 폐기 통지
    let mac_fp = s.mac_fp.clone();
    s.win.revoke(&mac_fp);
    let revoked = s.helper.event("revoked_by_peer", |_| true).await;
    assert_eq!(revoked["fingerprint"].as_str().unwrap(), s.win.service.local_fingerprint().to_ascii_uppercase());
    assert!(s.win.send(vec![s.win_dir.join("win-to-mac-3145728.bin")], &mac_fp).is_ok());
    let failed = core_event(&mut s.win_rx, |e| if let CoreEvent::Snapshot(snap) = e {
        snap.transfers.first().filter(|r| r.state == State::Failed).cloned()
    } else { None }).await;
    assert_eq!(failed.error.as_deref(), Some("TLS_VERIFICATION_FAILED"), "no sending to a revoked device");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 6)]
async fn remote_relay_fallback_windows_to_mac() {
    let _ = env_logger::builder().is_test(true).try_init();
    let Some(cli) = harness() else { return eprintln!("SKIP: build NotchBridge_Shared/interop first") };
    let mut s = stack(&cli, true).await;
    let route = windows_to_mac(&mut s, 2 << 20).await;
    assert_eq!(route, "remote-relay");
    let status = s.helper.event("peer", |v| v["link"] == "connected").await;
    assert_eq!(status["route"], "relay");
}
