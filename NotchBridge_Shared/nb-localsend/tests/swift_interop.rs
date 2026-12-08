//! 호스트 루프백 상호운용 — Rust 엔진(Windows Agent용) ↔ 실제 Mac Swift 엔진(Core NotchBridge 소스로 만든 하네스).
//!
//! 하네스: `NotchBridge_Shared/interop/build.sh`가 만든 `target/interop/bridge-interop`(없으면 이 시험은 SKIP을 출력한다).
//! 범위: 같은 Mac의 127.0.0.1. Windows 실행·Windows 방화벽·실제 LAN은 증명하지 않는다.

use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::Duration;

use nb_localsend::identity::Identity;
use nb_localsend::service::{Decision, Device, Event, Service, ServiceConfig};
use nb_localsend::transfer::State;
use sha2::{Digest, Sha256};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, Lines};
use tokio::process::{Child, ChildStdout, Command};
use tokio::sync::mpsc::UnboundedReceiver;

fn harness() -> Option<PathBuf> {
    let p = std::env::var("NB_SWIFT_BRIDGE_CLI").map(PathBuf::from).unwrap_or_else(|_| {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../target/interop/bridge-interop")
    });
    p.exists().then_some(p)
}

fn temp(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("nb-interop-{name}-{:x}", rand::random::<u64>()));
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

fn sha(path: &Path) -> String {
    hex::encode(Sha256::digest(std::fs::read(path).unwrap()))
}

async fn rust_service(dir: &Path) -> (Service, UnboundedReceiver<Event>) {
    let (tx, rx) = tokio::sync::mpsc::unbounded_channel();
    let config = ServiceConfig {
        alias: "Windows Interop".into(),
        device_model: "Windows".into(),
        data_dir: dir.join("data"),
        receive_root: dir.join("recv"),
        ports: vec![0],
        bind: "127.0.0.1".parse().unwrap(),
        discovery: false,
        approval_timeout: Duration::from_secs(30),
    };
    let identity = tokio::task::spawn_blocking(|| Identity::generate("NotchBridge Windows Interop")).await.unwrap().unwrap();
    (Service::start(config, identity, tx).await.unwrap(), rx)
}

async fn line_with(lines: &mut Lines<BufReader<ChildStdout>>, prefix: &str) -> String {
    tokio::time::timeout(Duration::from_secs(120), async {
        loop {
            let line = lines.next_line().await.unwrap().expect("harness exited early");
            if line.starts_with(prefix) {
                return line;
            }
        }
    })
    .await
    .unwrap_or_else(|_| panic!("timed out waiting for {prefix}"))
}

fn spawn(cli: &Path, args: &[&str]) -> (Child, Lines<BufReader<ChildStdout>>) {
    let mut child = Command::new(cli).args(args).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).kill_on_drop(true).spawn().unwrap();
    let lines = BufReader::new(child.stdout.take().unwrap()).lines();
    (child, lines)
}

fn payload(path: &Path, len: usize) {
    let data: Vec<u8> = (0..len).map(|i| (i.wrapping_mul(2654435761) >> 13) as u8).collect();
    std::fs::write(path, data).unwrap();
}

async fn wait_record(rx: &mut UnboundedReceiver<Event>, id: &str) -> nb_localsend::transfer::Record {
    tokio::time::timeout(Duration::from_secs(120), async {
        loop {
            if let Some(Event::Updated(s)) = rx.recv().await
                && let Some(r) = s.transfers.iter().find(|r| r.id == id)
                    && matches!(r.state, State::Completed | State::Failed | State::Cancelled) {
                        return r.clone();
                    }
        }
    })
    .await
    .expect("transfer finished in time")
}

#[test]
fn rust_certificate_passes_mac_profile_check() {
    let Some(cli) = harness() else { return eprintln!("SKIP: bridge-interop harness not built") };
    let id = Identity::generate("NotchBridge Windows").unwrap();
    let dir = temp("cert");
    let der = dir.join("cert.der");
    std::fs::write(&der, &id.certificate_der).unwrap();
    let out = std::process::Command::new(cli).args(["check-cert", der.to_str().unwrap()]).output().unwrap();
    let text = String::from_utf8_lossy(&out.stdout);
    assert!(text.contains("PROFILE OK"), "{text}");
    assert!(text.contains(&format!("FINGERPRINT {}", id.fingerprint)), "same fingerprint rule: {text}");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn rust_sends_to_mac_engine() {
    let Some(cli) = harness() else { return eprintln!("SKIP: bridge-interop harness not built") };
    let (mac_dir, win_dir) = (temp("mac"), temp("win"));
    let (mut mac, mut out) = spawn(&cli, &["serve", mac_dir.to_str().unwrap()]);
    let ready = line_with(&mut out, "READY").await;
    let parts: Vec<&str> = ready.split(' ').collect();
    let (port, mac_fp): (u16, String) = (parts[1].parse().unwrap(), parts[2].to_string());
    let (win, mut events) = rust_service(&win_dir).await;
    mac.stdin.as_mut().unwrap().write_all(format!("TRUST {}\n", win.local_fingerprint()).as_bytes()).await.unwrap();
    line_with(&mut out, "TRUSTED").await;
    win.trust(&Device { fingerprint: mac_fp.clone(), alias: "Mac".into(), device_model: None, device_type: None, address: "127.0.0.1".into(), port, last_seen_secs_ago: None, trusted: true, revoked: false }, Some("macos"));
    let file = win_dir.join("한글 보고서 2026.bin");
    payload(&file, 3 << 20);
    let id = win.send(vec![file.clone()], &mac_fp).unwrap();
    let received = line_with(&mut out, "RECEIVED").await;
    let path = PathBuf::from(received.trim_start_matches("RECEIVED "));
    assert_eq!(sha(&path), sha(&file), "Mac engine stored identical bytes");
    // macOS는 파일 이름을 NFD로 돌려줄 수 있다 — 정규화해서 비교한다.
    use unicode_normalization::UnicodeNormalization;
    let stored: String = path.file_name().unwrap().to_string_lossy().nfc().collect();
    assert_eq!(stored, "한글 보고서 2026.bin".nfc().collect::<String>());
    let record = wait_record(&mut events, &id).await;
    assert_eq!(record.state, State::Completed, "{:?}", record.error);
    assert_eq!(record.route.as_deref(), Some("local"));
    assert!(file.exists(), "COPY: sender original untouched");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn mac_engine_sends_to_rust_and_revocation_blocks_it() {
    let Some(cli) = harness() else { return eprintln!("SKIP: bridge-interop harness not built") };
    let (mac_dir, win_dir) = (temp("mac2"), temp("win2"));
    let (win, mut events) = rust_service(&win_dir).await;
    let port = win.port().unwrap().to_string();
    let file = mac_dir.join("photo.jpg");
    std::fs::create_dir_all(&mac_dir).unwrap();
    payload(&file, 2 << 20);

    let (mut mac, mut out) = spawn(&cli, &["send", mac_dir.join("w").to_str().unwrap(), "127.0.0.1", &port, &win.local_fingerprint(), file.to_str().unwrap()]);
    let mac_fp = line_with(&mut out, "LOCAL").await.trim_start_matches("LOCAL ").to_string();
    // 원격(루프백) 경로로는 신뢰한 기기만 받는다 — 먼저 신뢰한다.
    win.trust(&Device { fingerprint: mac_fp.clone(), alias: "Mac".into(), device_model: None, device_type: None, address: String::new(), port: 0, last_seen_secs_ago: None, trusted: true, revoked: false }, Some("macos"));
    mac.stdin.as_mut().unwrap().write_all(b"GO\n").await.unwrap();
    // 승인 창 → 사용자가 받기
    let incoming = tokio::time::timeout(Duration::from_secs(60), async {
        loop {
            if let Some(Event::Incoming(r)) = events.recv().await {
                return r;
            }
        }
    })
    .await
    .unwrap();
    assert!(incoming.trusted && incoming.sender_fingerprint.eq_ignore_ascii_case(&mac_fp));
    win.resolve_incoming(&incoming.id, Decision::Accept);
    assert_eq!(line_with(&mut out, "RESULT").await, "RESULT COMPLETED");
    let received = tokio::time::timeout(Duration::from_secs(30), async {
        loop {
            if let Some(Event::FileReceived { path, .. }) = events.recv().await {
                return path;
            }
        }
    })
    .await
    .unwrap();
    assert_eq!(sha(&received), sha(&file));
    assert!(!win_dir.join("recv/.notchbridge-staging").read_dir().unwrap().any(|e| e.unwrap().path().extension().is_some_and(|x| x == "part")));

    // 신뢰 해제 → 같은 Mac의 다음 전송은 승인 창 없이 거부
    win.revoke(&mac_fp);
    let (mut mac2, mut out2) = spawn(&cli, &["send", mac_dir.join("w2").to_str().unwrap(), "127.0.0.1", &port, &win.local_fingerprint(), file.to_str().unwrap()]);
    let second_fp = line_with(&mut out2, "LOCAL").await;
    assert_ne!(second_fp, format!("LOCAL {mac_fp}"), "fresh harness identity");
    // 새 하네스는 새 지문이라 미신뢰 + 루프백 → 거부(원격 경로 규칙)
    mac2.stdin.as_mut().unwrap().write_all(b"GO\n").await.unwrap();
    assert_eq!(line_with(&mut out2, "RESULT").await, "RESULT FAILED CONNECTION_REJECTED");
}

/// v0.1.3 B13 2차 수리(실기 2026-11-26): 신뢰 목록에 응답이 멈춘 휴대폰이 있어도 Mac 확인은 멈추지 않는다.
/// 예전에는 기기를 차례로 기다려서, 휴대폰 후보를 확인하는 동안(후보마다 4초) Mac 확인이 22초씩 끊겼다 — Mac은 이 PC를 끊긴 것으로 보였다.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn an_unresponsive_phone_does_not_stall_polling_the_mac() {
    let Some(cli) = harness() else { return eprintln!("SKIP: bridge-interop harness not built") };
    let (mac_dir, win_dir) = (temp("mac-stall"), temp("win-stall"));
    let (mut mac, mut out) = spawn(&cli, &["serve", mac_dir.to_str().unwrap()]);
    let ready = line_with(&mut out, "READY").await;
    let parts: Vec<&str> = ready.split(' ').collect();
    let (port, mac_fp): (u16, String) = (parts[1].parse().unwrap(), parts[2].to_string());
    let (win, _events) = rust_service(&win_dir).await;
    let stdin = mac.stdin.as_mut().unwrap();
    stdin.write_all(format!("TRUST {}\n", win.local_fingerprint()).as_bytes()).await.unwrap();
    line_with(&mut out, "TRUSTED").await;
    win.trust(&Device { fingerprint: mac_fp.clone(), alias: "Mac".into(), device_model: None, device_type: None, address: "127.0.0.1".into(), port, last_seen_secs_ago: None, trusted: true, revoked: false }, Some("macos"));
    // 응답하지 않는 휴대폰: 연결은 받지만 아무 말도 하지 않는다(회사망이 연결을 멈춰 두는 경우와 같다).
    let stall = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let stall_port = stall.local_addr().unwrap().port();
    std::thread::spawn(move || {
        let mut held = vec![];
        for conn in stall.incoming().flatten() {
            held.push(conn);
            if held.len() > 64 {
                break;
            }
        }
    });
    win.trust(&Device { fingerprint: "AB".repeat(32), alias: "Phone".into(), device_model: None, device_type: None, address: "127.0.0.1".into(), port: stall_port, last_seen_secs_ago: None, trusted: true, revoked: false }, Some("android"));
    assert_eq!(win.pull_targets().len(), 2);
    let poller = win.spawn_pull_poller(Duration::from_millis(300));
    // 휴대폰 확인(4초 동안 멈춤)이 도는 동안에도 Mac 확인은 0.3초 간격으로 계속 닿는다.
    tokio::time::sleep(Duration::from_millis(1500)).await;
    let mut worst = Duration::ZERO;
    for _ in 0..25 {
        tokio::time::sleep(Duration::from_millis(200)).await;
        let age = win.pull_contact(&mac_fp).map(|(age, _)| age).unwrap_or(Duration::MAX);
        worst = worst.max(age);
    }
    assert!(worst < Duration::from_secs(2), "Mac polling stalled for {worst:?} while the phone did not answer");
    poller.abort();
    let _ = mac.kill().await;
}

/// 가져가기(v0.1.3 B2): Windows에 들어오는 연결이 막혀 있어도(여기서는 Mac이 아는 Windows 주소가 닫힌 포트) Mac → Windows가
/// Windows의 나가는 연결(목록 확인 → 승인 → 내려받기 → 결과 알림)만으로 끝난다. 거절하면 Mac에 CONNECTION_REJECTED로 남는다.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn mac_engine_sends_to_rust_by_pull_when_inbound_is_closed() {
    let Some(cli) = harness() else { return eprintln!("SKIP: bridge-interop harness not built") };
    let (mac_dir, win_dir) = (temp("mac-pull"), temp("win-pull"));
    let (mut mac, mut out) = spawn(&cli, &["serve", mac_dir.to_str().unwrap()]);
    let ready = line_with(&mut out, "READY").await;
    let parts: Vec<&str> = ready.split(' ').collect();
    let (port, mac_fp): (u16, String) = (parts[1].parse().unwrap(), parts[2].to_string());
    let (win, mut events) = rust_service(&win_dir).await;
    let stdin = mac.stdin.as_mut().unwrap();
    stdin.write_all(format!("TRUST {}\n", win.local_fingerprint()).as_bytes()).await.unwrap();
    line_with(&mut out, "TRUSTED").await;
    win.trust(&Device { fingerprint: mac_fp.clone(), alias: "Mac".into(), device_model: None, device_type: None, address: "127.0.0.1".into(), port, last_seen_secs_ago: None, trusted: true, revoked: false }, Some("macos"));
    assert_eq!(win.pull_targets(), vec![mac_fp.to_ascii_uppercase()]);
    let poller = win.spawn_pull_poller(Duration::from_millis(300));
    tokio::time::sleep(Duration::from_secs(2)).await;

    // 하네스 명령 줄은 공백으로 나뉜다 — 공백 없는 한글 이름.
    let file = mac_dir.join("회의자료_B2.bin");
    payload(&file, 3 << 20);
    // Mac이 아는 Windows 주소는 닫힌 포트(127.0.0.1:9) — 밀어 넣기였다면 DEVICE_OFFLINE로 실패한다.
    stdin.write_all(format!("SEND 127.0.0.1 9 {} {}\n", win.local_fingerprint(), file.display()).as_bytes()).await.unwrap();
    let incoming = tokio::time::timeout(Duration::from_secs(60), async {
        loop {
            if let Some(Event::Incoming(r)) = events.recv().await {
                return r;
            }
        }
    })
    .await
    .expect("approval prompt on Windows");
    assert!(incoming.trusted && incoming.sender_fingerprint.eq_ignore_ascii_case(&mac_fp));
    assert_eq!(incoming.files.len(), 1);
    win.resolve_incoming(&incoming.id, Decision::Accept);
    assert_eq!(line_with(&mut out, "RESULT").await, "RESULT COMPLETED");
    let received = tokio::time::timeout(Duration::from_secs(30), async {
        loop {
            if let Some(Event::FileReceived { path, .. }) = events.recv().await {
                return path;
            }
        }
    })
    .await
    .unwrap();
    assert_eq!(sha(&received), sha(&file), "Windows stored identical bytes");
    let record = wait_record(&mut events, &incoming.id).await;
    assert_eq!(record.state, State::Completed, "{:?}", record.error);
    assert_eq!(record.route.as_deref(), Some("local-pull"));
    assert!(file.exists(), "COPY: Mac original untouched");
    assert!(!win_dir.join("recv/.notchbridge-staging").read_dir().unwrap().any(|e| e.unwrap().path().extension().is_some_and(|x| x == "part")));

    // 거절 → Mac 기록은 CONNECTION_REJECTED, Windows에는 파일이 생기지 않는다.
    let before = std::fs::read_dir(win_dir.join("recv")).unwrap().count();
    stdin.write_all(format!("SEND 127.0.0.1 9 {} {}\n", win.local_fingerprint(), file.display()).as_bytes()).await.unwrap();
    let second = tokio::time::timeout(Duration::from_secs(60), async {
        loop {
            if let Some(Event::Incoming(r)) = events.recv().await {
                return r;
            }
        }
    })
    .await
    .expect("second approval prompt");
    assert_ne!(second.id, incoming.id);
    win.resolve_incoming(&second.id, Decision::Reject);
    assert_eq!(line_with(&mut out, "RESULT").await, "RESULT FAILED CONNECTION_REJECTED");
    assert_eq!(std::fs::read_dir(win_dir.join("recv")).unwrap().count(), before);
    poller.abort();
}

/// 가져가기 확인은 지정 Mac 지문을 고정한다 — 다른 신원이 그 주소에 있으면 목록을 받지 않는다.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn pull_inbox_refuses_wrong_mac_identity() {
    let Some(cli) = harness() else { return eprintln!("SKIP: bridge-interop harness not built") };
    let (mac_dir, win_dir) = (temp("mac-pin"), temp("win-pin"));
    let (mut mac, mut out) = spawn(&cli, &["serve", mac_dir.to_str().unwrap()]);
    let ready = line_with(&mut out, "READY").await;
    let port: u16 = ready.split(' ').nth(1).unwrap().parse().unwrap();
    let (win, _events) = rust_service(&win_dir).await;
    mac.stdin.as_mut().unwrap().write_all(format!("TRUST {}\n", win.local_fingerprint()).as_bytes()).await.unwrap();
    line_with(&mut out, "TRUSTED").await;
    let wrong = nb_localsend::pull::PullSource { host: "127.0.0.1".into(), port, fingerprint: "AB".repeat(32), route: "local".into() };
    assert!(win.pull_inbox(&wrong, Duration::from_secs(5)).await.is_err(), "pinned fingerprint mismatch must fail");
    // 신뢰하지 않은 Windows(새 신원)는 맞는 지문으로 접속해도 403.
    let (other, _e2) = rust_service(&temp("win-untrusted")).await;
    let mac_fp = ready.split(' ').nth(2).unwrap().to_string();
    let right = nb_localsend::pull::PullSource { host: "127.0.0.1".into(), port, fingerprint: mac_fp, route: "local".into() };
    match other.pull_inbox(&right, Duration::from_secs(5)).await {
        Err(nb_localsend::Error::Rejected { status, .. }) => assert_eq!(status, 403),
        r => panic!("untrusted client must get 403, got {r:?}"),
    }
    assert!(win.pull_inbox(&right, Duration::from_secs(5)).await.unwrap().is_empty());
}

// ---------- 폴더 트리(v0.1.3 B4) — Rust ↔ 실제 Mac 엔진 ----------

/// 하네스 명령 줄이 공백으로 나뉘므로 공백 없는 이름. 한글·중첩·빈 폴더 포함.
fn folder_tree(base: &Path) -> PathBuf {
    let root = base.join("Pkg_B4");
    std::fs::create_dir_all(root.join("sub/깊은")).unwrap();
    std::fs::create_dir_all(root.join("empty")).unwrap();
    std::fs::write(root.join("README.md"), b"readme").unwrap();
    payload(&root.join("sub/깊은/데이터.bin"), 2 << 20);
    root
}

fn assert_same_tree(sent: &Path, got: &Path, empty_dirs: bool) {
    use unicode_normalization::UnicodeNormalization;
    let nfc = |p: &Path| p.to_string_lossy().nfc().collect::<String>();
    assert_eq!(nfc(Path::new(got.file_name().unwrap())), nfc(Path::new(sent.file_name().unwrap())), "root name");
    assert_eq!(sha(&got.join("README.md")), sha(&sent.join("README.md")));
    assert_eq!(sha(&got.join("sub/깊은/데이터.bin")), sha(&sent.join("sub/깊은/데이터.bin")), "nested Korean path kept");
    assert_eq!(got.join("empty").is_dir(), empty_dirs, "empty directory");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn rust_sends_folder_to_mac_engine() {
    let Some(cli) = harness() else { return eprintln!("SKIP: bridge-interop harness not built") };
    let (mac_dir, win_dir) = (temp("mac-f"), temp("win-f"));
    let (mut mac, mut out) = spawn(&cli, &["serve", mac_dir.to_str().unwrap()]);
    let ready = line_with(&mut out, "READY").await;
    let parts: Vec<&str> = ready.split(' ').collect();
    let (port, mac_fp): (u16, String) = (parts[1].parse().unwrap(), parts[2].to_string());
    let (win, mut events) = rust_service(&win_dir).await;
    mac.stdin.as_mut().unwrap().write_all(format!("TRUST {}\n", win.local_fingerprint()).as_bytes()).await.unwrap();
    line_with(&mut out, "TRUSTED").await;
    win.trust(&Device { fingerprint: mac_fp.clone(), alias: "Mac".into(), device_model: None, device_type: None, address: "127.0.0.1".into(), port, last_seen_secs_ago: None, trusted: true, revoked: false }, Some("macos"));
    let tree = folder_tree(&win_dir);
    let id = win.send(vec![tree.clone()], &mac_fp).unwrap();
    let received = line_with(&mut out, "RECEIVED").await;
    let root = PathBuf::from(received.trim_start_matches("RECEIVED "));
    assert!(root.is_dir(), "Mac reports the committed folder root once: {root:?}");
    assert_same_tree(&tree, &root, true);
    let record = wait_record(&mut events, &id).await;
    assert_eq!(record.state, State::Completed, "{:?}", record.error);
    assert!(!record.folder_flattened, "Mac advertises folderManifest");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn mac_engine_sends_folder_to_rust() {
    let Some(cli) = harness() else { return eprintln!("SKIP: bridge-interop harness not built") };
    let (mac_dir, win_dir) = (temp("mac-f2"), temp("win-f2"));
    let (win, mut events) = rust_service(&win_dir).await;
    let port = win.port().unwrap().to_string();
    std::fs::create_dir_all(&mac_dir).unwrap();
    let tree = folder_tree(&mac_dir);
    let (mut mac, mut out) = spawn(&cli, &["send", mac_dir.join("w").to_str().unwrap(), "127.0.0.1", &port, &win.local_fingerprint(), tree.to_str().unwrap()]);
    let mac_fp = line_with(&mut out, "LOCAL").await.trim_start_matches("LOCAL ").to_string();
    win.trust(&Device { fingerprint: mac_fp.clone(), alias: "Mac".into(), device_model: None, device_type: None, address: String::new(), port: 0, last_seen_secs_ago: None, trusted: true, revoked: false }, Some("macos"));
    mac.stdin.as_mut().unwrap().write_all(b"GO\n").await.unwrap();
    let incoming = tokio::time::timeout(Duration::from_secs(60), async {
        loop {
            if let Some(Event::Incoming(r)) = events.recv().await {
                return r;
            }
        }
    })
    .await
    .expect("approval prompt on Windows");
    assert_eq!(incoming.folders.len(), 1, "Mac sent a folder manifest");
    assert_eq!(incoming.folders[0].files, 2);
    win.resolve_incoming(&incoming.id, Decision::Accept);
    let record = wait_record(&mut events, &incoming.id).await;
    assert_eq!(record.state, State::Completed, "{:?}", record.error);
    assert_same_tree(&tree, &win_dir.join("recv/Pkg_B4"), true);
    let _ = mac.kill().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn mac_engine_sends_folder_to_rust_by_pull() {
    let Some(cli) = harness() else { return eprintln!("SKIP: bridge-interop harness not built") };
    let (mac_dir, win_dir) = (temp("mac-fp"), temp("win-fp"));
    let (mut mac, mut out) = spawn(&cli, &["serve", mac_dir.to_str().unwrap()]);
    let ready = line_with(&mut out, "READY").await;
    let parts: Vec<&str> = ready.split(' ').collect();
    let (port, mac_fp): (u16, String) = (parts[1].parse().unwrap(), parts[2].to_string());
    let (win, mut events) = rust_service(&win_dir).await;
    let stdin = mac.stdin.as_mut().unwrap();
    stdin.write_all(format!("TRUST {}\n", win.local_fingerprint()).as_bytes()).await.unwrap();
    line_with(&mut out, "TRUSTED").await;
    win.trust(&Device { fingerprint: mac_fp.clone(), alias: "Mac".into(), device_model: None, device_type: None, address: "127.0.0.1".into(), port, last_seen_secs_ago: None, trusted: true, revoked: false }, Some("macos"));
    let poller = win.spawn_pull_poller(Duration::from_millis(300));
    tokio::time::sleep(Duration::from_secs(2)).await;
    let tree = folder_tree(&mac_dir);
    stdin.write_all(format!("SEND 127.0.0.1 9 {} {}\n", win.local_fingerprint(), tree.display()).as_bytes()).await.unwrap();
    let incoming = tokio::time::timeout(Duration::from_secs(60), async {
        loop {
            if let Some(Event::Incoming(r)) = events.recv().await {
                return r;
            }
        }
    })
    .await
    .expect("approval prompt on Windows");
    assert_eq!(incoming.folders.len(), 1, "pull offer carries the folder because Windows sent caps=folder1");
    win.resolve_incoming(&incoming.id, Decision::Accept);
    assert_eq!(line_with(&mut out, "RESULT").await, "RESULT COMPLETED");
    let record = wait_record(&mut events, &incoming.id).await;
    assert_eq!(record.state, State::Completed, "{:?}", record.error);
    assert_eq!(record.route.as_deref(), Some("local-pull"));
    assert_same_tree(&tree, &win_dir.join("recv/Pkg_B4"), true);
    assert!(!std::fs::read_dir(win_dir.join("recv")).unwrap().any(|e| e.unwrap().file_name().to_string_lossy().starts_with(".notchbridge-incoming-")));
    poller.abort();
}

// MARK: 텍스트 메시지(v0.1.3 B11) — Rust 엔진 ↔ 실제 Mac Swift 엔진

fn b64(data: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::new();
    for chunk in data.chunks(3) {
        let b = [chunk[0], *chunk.get(1).unwrap_or(&0), *chunk.get(2).unwrap_or(&0)];
        let n = (u32::from(b[0]) << 16) | (u32::from(b[1]) << 8) | u32::from(b[2]);
        out.push(T[(n >> 18) as usize & 63] as char);
        out.push(T[(n >> 12) as usize & 63] as char);
        out.push(if chunk.len() > 1 { T[(n >> 6) as usize & 63] as char } else { '=' });
        out.push(if chunk.len() > 2 { T[n as usize & 63] as char } else { '=' });
    }
    out
}

#[derive(serde::Deserialize)]
struct MessageVector {
    name: String,
    body: String,
    bytes: u64,
    sha256: String,
}
#[derive(serde::Deserialize)]
struct MessageVectors {
    vectors: Vec<MessageVector>,
}

fn message_vectors() -> Vec<MessageVector> {
    serde_json::from_str::<MessageVectors>(include_str!("../../contracts/message_vectors.json")).unwrap().vectors
}

async fn message_settled(service: &Service, id: &str) -> nb_localsend::message::MessageRecord {
    use nb_localsend::message::MessageState;
    for _ in 0..600 {
        if let Some(r) = service.message(id).filter(|r| !matches!(r.state, MessageState::Connecting | MessageState::Sending)) {
            return r;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("message did not settle");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn text_messages_keep_every_byte_between_rust_and_the_mac_engine_in_both_directions() {
    use nb_localsend::message::MessageState;
    let Some(cli) = harness() else { return eprintln!("SKIP: bridge-interop harness not built") };
    let (mac_dir, win_dir) = (temp("msg-mac"), temp("msg-win"));
    let (mut mac, mut out) = spawn(&cli, &["serve", mac_dir.to_str().unwrap()]);
    let ready = line_with(&mut out, "READY").await;
    let parts: Vec<&str> = ready.split(' ').collect();
    let (port, mac_fp): (u16, String) = (parts[1].parse().unwrap(), parts[2].to_string());
    let (win, _events) = rust_service(&win_dir).await;
    mac.stdin.as_mut().unwrap().write_all(format!("TRUST {}\n", win.local_fingerprint()).as_bytes()).await.unwrap();
    line_with(&mut out, "TRUSTED").await;
    win.trust(&Device { fingerprint: mac_fp.clone(), alias: "Mac".into(), device_model: None, device_type: None, address: "127.0.0.1".into(), port, last_seen_secs_ago: None, trusted: true, revoked: false }, Some("macos"));

    // Windows(Rust) → Mac(Swift): Mac이 저장한 본문에서 다시 계산한 해시·바이트 수가 벡터와 같다.
    for v in message_vectors() {
        let id = win.send_message(v.body.clone(), None, &mac_fp).unwrap();
        let line = line_with(&mut out, &format!("MESSAGE {id}")).await;
        let got: Vec<&str> = line.split(' ').collect();
        // 루프백으로 들어온 연결은 Mac 엔진이 원격 터널로 본다("remote").
        assert_eq!((got[2], got[3], got[4]), (v.sha256.as_str(), v.bytes.to_string().as_str(), "remote"), "{}", v.name);
        let sent = message_settled(&win, &id).await;
        assert_eq!(sent.state, MessageState::ReceivedAndPersisted, "{}: {:?}", v.name, sent.error);
    }

    // Mac(Swift) → Windows(Rust): 밀어 넣기. Rust가 저장한 본문이 바이트 단위로 같다.
    for v in message_vectors() {
        let command = format!("SENDTEXT 127.0.0.1 {} {} - {}\n", win.port().unwrap(), win.local_fingerprint(), b64(v.body.as_bytes()));
        mac.stdin.as_mut().unwrap().write_all(command.as_bytes()).await.unwrap();
        let result = line_with(&mut out, "MSGRESULT").await;
        let got: Vec<&str> = result.split(' ').collect();
        assert_eq!((got[2], got[3]), ("RECEIVED_AND_PERSISTED", "local"), "{}: {result}", v.name);
        let stored = win.message(got[1]).expect("stored by the Rust engine");
        assert_eq!(stored.body.as_bytes(), v.body.as_bytes(), "{}", v.name);
        assert_eq!(stored.sha256, v.sha256, "{}", v.name);
    }
    assert_eq!(win.messages().len(), message_vectors().len() * 2);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_blocked_pc_pulls_text_messages_from_the_mac_engine_outbox() {
    let Some(cli) = harness() else { return eprintln!("SKIP: bridge-interop harness not built") };
    let (mac_dir, win_dir) = (temp("msgpull-mac"), temp("msgpull-win"));
    let (mut mac, mut out) = spawn(&cli, &["serve", mac_dir.to_str().unwrap()]);
    let ready = line_with(&mut out, "READY").await;
    let parts: Vec<&str> = ready.split(' ').collect();
    let (port, mac_fp): (u16, String) = (parts[1].parse().unwrap(), parts[2].to_string());
    let (win, _events) = rust_service(&win_dir).await;
    win.trust(&Device { fingerprint: mac_fp.clone(), alias: "Mac".into(), device_model: None, device_type: None, address: "127.0.0.1".into(), port, last_seen_secs_ago: None, trusted: true, revoked: false }, Some("macos"));
    // Mac이 아는 PC 주소는 닫힌 포트(들어오는 연결이 막힌 PC). 기기 종류는 Windows.
    let body = "회사 PC가 가져가는 글\r\n\t탭과 CRLF  \n";
    let command = format!("SENDTEXT 127.0.0.1 1 {} Windows_PC {}\n", win.local_fingerprint(), b64(body.as_bytes()));
    mac.stdin.as_mut().unwrap().write_all(command.as_bytes()).await.unwrap();
    let queued = line_with(&mut out, "MSGRESULT").await;
    assert!(queued.contains(" QUEUED "), "{queued}");
    let id = queued.split(' ').nth(1).unwrap().to_string();
    let pulled = win.pull_messages("127.0.0.1", port, &mac_fp, "local", Duration::from_secs(15)).await.unwrap();
    assert_eq!(pulled, 1);
    assert_eq!(win.message(&id).unwrap().body.as_bytes(), body.as_bytes());
    let done = line_with(&mut out, "MSGFINAL").await;
    assert!(done.contains("RECEIVED_AND_PERSISTED local-pull"), "{done}");
    assert_eq!(win.pull_messages("127.0.0.1", port, &mac_fp, "local", Duration::from_secs(15)).await.unwrap(), 0);
}
