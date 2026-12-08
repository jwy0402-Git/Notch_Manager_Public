#![cfg(unix)]
//! 대용량 측정(수동 실행 전용 — 기본 시험에서는 건너뜀): NB_PERF=1 cargo test -p notchbridge-windows --release --test perf_measure -- --nocapture
//! 루프백에서 Windows 엔진 → Mac Swift 엔진: ① LAN 직접(TCP) ② 원격 터널(P2P) ③ 원격 터널(강제 TURN). 시간·처리량·CPU(프로세스)·SHA.
//! 실제 네트워크·Windows가 아니다 — 엔진·터널 자체의 상한을 보는 값이다.

use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::Arc;
use std::time::{Duration, Instant};

use nb_localsend::service::{Device, Event, Service, ServiceConfig};
use nb_localsend::transfer::State;
use sha2::{Digest, Sha256};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::process::Command;

fn cpu_seconds() -> f64 {
    let mut usage: libc_rusage = unsafe { std::mem::zeroed() };
    unsafe { getrusage(0, &mut usage) };
    usage.ru_utime.tv_sec as f64 + usage.ru_utime.tv_usec as f64 / 1e6 + usage.ru_stime.tv_sec as f64 + usage.ru_stime.tv_usec as f64 / 1e6
}

#[repr(C)]
struct timeval { tv_sec: i64, tv_usec: i32 }
#[repr(C)]
struct libc_rusage { ru_utime: timeval, ru_stime: timeval, rest: [i64; 14] }
unsafe extern "C" { fn getrusage(who: i32, usage: *mut libc_rusage) -> i32; }

fn file_of(dir: &Path, mb: usize) -> PathBuf {
    let p = dir.join(format!("perf-{mb}MB.bin"));
    let mut f = std::fs::File::create(&p).unwrap();
    let block: Vec<u8> = (0..1 << 20).map(|i| ((i * 2654435761usize) >> 7) as u8).collect();
    use std::io::Write;
    for i in 0..mb { let mut b = block.clone(); b[0] = i as u8; f.write_all(&b).unwrap(); }
    p
}

fn sha(p: &Path) -> String { hex::encode(Sha256::digest(std::fs::read(p).unwrap())) }

#[tokio::test(flavor = "multi_thread", worker_threads = 6)]
async fn measure_lan_and_tunnel() {
    if std::env::var("NB_PERF").is_err() { return eprintln!("SKIP: set NB_PERF=1"); }
    let cli = Path::new(env!("CARGO_MANIFEST_DIR")).join("../target/interop/bridge-interop");
    let dir = std::env::temp_dir().join(format!("nb-perf-{:x}", rand::random::<u32>()));
    std::fs::create_dir_all(&dir).unwrap();
    let sizes: Vec<usize> = std::env::var("NB_PERF_MB").ok().map(|s| s.split(',').filter_map(|x| x.parse().ok()).collect()).unwrap_or(vec![200, 1024]);
    let mut mac = Command::new(&cli).args(["serve", dir.join("mac").to_str().unwrap()]).stdin(Stdio::piped()).stdout(Stdio::piped()).kill_on_drop(true).spawn().unwrap();
    let mut out = BufReader::new(mac.stdout.take().unwrap()).lines();
    let ready = loop { let l = out.next_line().await.unwrap().unwrap(); if l.starts_with("READY") { break l; } };
    let parts: Vec<&str> = ready.split(' ').collect();
    let (port, mac_fp): (u16, String) = (parts[1].parse().unwrap(), parts[2].into());
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
    let identity = nb_localsend::identity::Identity::generate("perf").unwrap();
    let win = Service::start(ServiceConfig { alias: "Windows perf".into(), device_model: "Windows".into(), data_dir: dir.join("wdata"), receive_root: dir.join("wrecv"),
        ports: vec![0], bind: "127.0.0.1".parse().unwrap(), discovery: false, approval_timeout: Duration::from_secs(30) }, identity, tx).await.unwrap();
    mac.stdin.as_mut().unwrap().write_all(format!("TRUST {}\n", win.local_fingerprint()).as_bytes()).await.unwrap();
    win.trust(&Device { fingerprint: mac_fp.clone(), alias: "Mac".into(), device_model: None, device_type: None, address: "127.0.0.1".into(), port, last_seen_secs_ago: None, trusted: true, revoked: false }, Some("macos"));
    let _ = Arc::new(());
    for mb in sizes {
        let file = file_of(&dir, mb);
        let cpu0 = cpu_seconds();
        let t0 = Instant::now();
        let id = win.send(vec![file.clone()], &mac_fp).unwrap();
        let received = loop { let l = out.next_line().await.unwrap().unwrap(); if let Some(p) = l.strip_prefix("RECEIVED ") { break PathBuf::from(p); } };
        loop {
            if let Some(Event::Updated(s)) = rx.recv().await
                && let Some(r) = s.transfers.iter().find(|r| r.id == id) && matches!(r.state, State::Completed | State::Failed) { assert_eq!(r.state, State::Completed); break; }
        }
        let secs = t0.elapsed().as_secs_f64();
        let cpu = cpu_seconds() - cpu0;
        let ok = sha(&received) == sha(&file);
        println!("PERF lan-direct {mb}MB: {secs:.1}s {:.1}MB/s sender-process-cpu {cpu:.1}s sha_match={ok}", mb as f64 / secs);
        let _ = std::fs::remove_file(&received);
        let _ = std::fs::remove_file(&file);
    }
    let _ = std::fs::remove_dir_all(&dir);
}

/// 원격 터널(Windows 코어 ↔ Mac helper 역할 Agent ↔ Swift 엔진) — NB_PERF_TUNNEL_MB(기본 200), NB_PERF_RELAY=1이면 강제 TURN.
#[tokio::test(flavor = "multi_thread", worker_threads = 6)]
async fn measure_tunnel() {
    use nb_remote::agent::{self, AgentConfig, AgentEvent, Command as RC, SignalState};
    use notchbridge_windows::core::{Core, CoreEvent, CoreOptions, PairingView};
    use notchbridge_windows::store::{Settings, Store};
    if std::env::var("NB_PERF").is_err() { return eprintln!("SKIP: set NB_PERF=1"); }
    let relay_forced = std::env::var("NB_PERF_RELAY").is_ok();
    let mb: usize = std::env::var("NB_PERF_TUNNEL_MB").ok().and_then(|s| s.parse().ok()).unwrap_or(200);
    let cli = Path::new(env!("CARGO_MANIFEST_DIR")).join("../target/interop/bridge-interop");
    let dir = std::env::temp_dir().join(format!("nb-perf-t-{:x}", rand::random::<u32>()));
    std::fs::create_dir_all(&dir).unwrap();
    let relay = notchbridge_relay::start(notchbridge_relay::RelayConfig {
        turn: Some(notchbridge_relay::TurnSettings { listen: "127.0.0.1:0".parse().unwrap(), public_ip: "127.0.0.1".parse().unwrap(), public_host: "127.0.0.1".into(),
            relay_bind: "127.0.0.1".into(), relay_ports: None, secret: b"perf-secret-0123456789".to_vec(), credential_ttl: Duration::from_secs(3600) }),
        ..Default::default() }).await.unwrap();
    let url = format!("ws://{}", relay.signal_addr);
    let mut mac = Command::new(&cli).args(["serve", dir.join("mac").to_str().unwrap()]).stdin(Stdio::piped()).stdout(Stdio::piped()).kill_on_drop(true).spawn().unwrap();
    let mut out = BufReader::new(mac.stdout.take().unwrap()).lines();
    let ready = loop { let l = out.next_line().await.unwrap().unwrap(); if l.starts_with("READY") { break l; } };
    let parts: Vec<&str> = ready.split(' ').collect();
    let (mac_port, mac_fp): (u16, String) = (parts[1].parse().unwrap(), parts[2].into());
    let (mac_agent, mut mac_rx) = agent::spawn(AgentConfig { server: Some(nb_remote::signal::ServerConfig { url: url.clone(), access_key: None, cert_sha256: None }),
        identity: nb_remote::pairing::PairIdentity { alias: "Mac".into(), model: "Mac".into(), platform: "macos".into(), fingerprint: mac_fp.clone() },
        local_service: std::net::SocketAddr::from(([127, 0, 0, 1], mac_port)), force_relay: relay_forced, idle_timeout: Duration::from_secs(300), client_name: "perf".into() });
    loop { if let Some(AgentEvent::Signal { state: SignalState::Connected, .. }) = mac_rx.recv().await { break; } }
    let store = Arc::new(Store::open(dir.join("wdata")).unwrap());
    store.save_settings(&Settings { alias: "Windows PC".into(), receive_dir: Some(dir.join("wrecv")), server_url: Some(url), force_relay: relay_forced, ..Settings::default() }).unwrap();
    let (win, mut wrx) = Core::start(store, CoreOptions { bind: "127.0.0.1".parse().unwrap(), ports: vec![0], discovery: false }).await.unwrap();
    loop { if let Some(CoreEvent::Signal { state: SignalState::Connected, .. }) = wrx.recv().await { break; } }
    mac_agent.send(RC::PairStart);
    let code = loop { if let Some(AgentEvent::PairCode { code, .. }) = mac_rx.recv().await { break code; } };
    win.pair_join(&code);
    loop { if let Some(AgentEvent::PairVerify { .. }) = mac_rx.recv().await { break; } }
    loop { if let Some(CoreEvent::Pairing(PairingView::Verify { .. })) = wrx.recv().await { break; } }
    mac_agent.send(RC::PairDecide(true));
    win.pair_decide(true);
    let (peer, key) = loop { if let Some(AgentEvent::Paired { peer, key }) = mac_rx.recv().await { break (peer, key); } };
    mac.stdin.as_mut().unwrap().write_all(format!("TRUST {}\n", peer.fingerprint).as_bytes()).await.unwrap();
    mac_agent.send(RC::SetPeers(vec![nb_remote::peer::PeerSpec { fingerprint: peer.fingerprint.clone(), alias: peer.alias.clone(), key }]));
    loop { if let Some(CoreEvent::Peers(v)) = wrx.recv().await && v.iter().any(|p| p.fingerprint == mac_fp.to_ascii_uppercase() && p.state != notchbridge_windows::core::ConnectionState::TrustedOffline) { break; } }
    let file = file_of(&dir, mb);
    let cpu0 = cpu_seconds();
    let t0 = Instant::now();
    let id = win.send(vec![file.clone()], &mac_fp).unwrap();
    let received = loop { let l = out.next_line().await.unwrap().unwrap(); if let Some(p) = l.strip_prefix("RECEIVED ") { break PathBuf::from(p); } };
    let route = loop {
        if let Some(CoreEvent::Snapshot(s)) = wrx.recv().await
            && let Some(r) = s.transfers.iter().find(|r| r.id == id) && matches!(r.state, State::Completed | State::Failed) { assert_eq!(r.state, State::Completed, "{:?}", r.error); break r.route.clone().unwrap_or_default(); }
    };
    let secs = t0.elapsed().as_secs_f64();
    let cpu = cpu_seconds() - cpu0;
    println!("PERF tunnel {route} {mb}MB: {secs:.1}s {:.2}MB/s windows+mac-agent-process-cpu {cpu:.1}s sha_match={}", mb as f64 / secs, sha(&received) == sha(&file));
    relay.shutdown().await;
    let _ = std::fs::remove_dir_all(&dir);
}

/// 100개 파일 + 폴더 계층 + 한글·긴 이름 + 같은 이름(다른 폴더) — Windows 엔진 → Mac Swift 엔진(LAN 경로).
/// Mac은 파일 이름만 쓰므로 폴더 구조는 평탄화되고 같은 이름은 "(1)"로 갈린다 — 내용(해시) 집합이 같은지 본다.
#[tokio::test(flavor = "multi_thread", worker_threads = 6)]
async fn measure_many_files_tree() {
    if std::env::var("NB_PERF").is_err() { return eprintln!("SKIP: set NB_PERF=1"); }
    let cli = Path::new(env!("CARGO_MANIFEST_DIR")).join("../target/interop/bridge-interop");
    let dir = std::env::temp_dir().join(format!("nb-perf-m-{:x}", rand::random::<u32>()));
    let tree = dir.join("보낼 폴더");
    let mut expected = vec![];
    for i in 0..100usize {
        let sub = tree.join(format!("하위{}", i % 4)).join(if i % 2 == 0 { "깊은 폴더" } else { "" });
        std::fs::create_dir_all(&sub).unwrap();
        let name = match i {
            0 => format!("{}.txt", "아주긴이름".repeat(40)),
            1 | 2 => "같은이름.jpg".to_string(),
            _ => format!("사진_{i:03}.heic"),
        };
        let data: Vec<u8> = (0..(10_000 + i * 997)).map(|j| ((j * 31 + i) % 251) as u8).collect();
        expected.push(hex::encode(Sha256::digest(&data)));
        std::fs::write(sub.join(name), data).unwrap();
    }
    #[cfg(unix)]
    std::os::unix::fs::symlink(&tree, tree.join("하위0").join("loop-link")).unwrap(); // 순환 링크 — 따라가지 않아야 한다
    let mut mac = Command::new(&cli).args(["serve", dir.join("mac").to_str().unwrap()]).stdin(Stdio::piped()).stdout(Stdio::piped()).kill_on_drop(true).spawn().unwrap();
    let mut out = BufReader::new(mac.stdout.take().unwrap()).lines();
    let ready = loop { let l = out.next_line().await.unwrap().unwrap(); if l.starts_with("READY") { break l; } };
    let parts: Vec<&str> = ready.split(' ').collect();
    let (port, mac_fp): (u16, String) = (parts[1].parse().unwrap(), parts[2].into());
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
    let identity = nb_localsend::identity::Identity::generate("perf").unwrap();
    let win = Service::start(ServiceConfig { alias: "Windows perf".into(), device_model: "Windows".into(), data_dir: dir.join("wdata"), receive_root: dir.join("wrecv"),
        ports: vec![0], bind: "127.0.0.1".parse().unwrap(), discovery: false, approval_timeout: Duration::from_secs(30) }, identity, tx).await.unwrap();
    mac.stdin.as_mut().unwrap().write_all(format!("TRUST {}\n", win.local_fingerprint()).as_bytes()).await.unwrap();
    win.trust(&Device { fingerprint: mac_fp.clone(), alias: "Mac".into(), device_model: None, device_type: None, address: "127.0.0.1".into(), port, last_seen_secs_ago: None, trusted: true, revoked: false }, Some("macos"));
    let t0 = Instant::now();
    let id = win.send(vec![tree.clone()], &mac_fp).unwrap();
    let mut received = vec![];
    while received.len() < 100 {
        let l = tokio::time::timeout(Duration::from_secs(120), out.next_line()).await.unwrap().unwrap().unwrap();
        if let Some(p) = l.strip_prefix("RECEIVED ") { received.push(PathBuf::from(p)); }
    }
    let record = loop {
        if let Some(Event::Updated(s)) = rx.recv().await
            && let Some(r) = s.transfers.iter().find(|r| r.id == id) && matches!(r.state, State::Completed | State::Failed) { break r.clone(); }
    };
    let mut got: Vec<String> = received.iter().map(|p| sha(p)).collect();
    got.sort(); expected.sort();
    let names: Vec<String> = received.iter().map(|p| p.file_name().unwrap().to_string_lossy().into_owned()).collect();
    println!("PERF many-files 100 files (tree, Korean, 200+byte name, duplicate names, symlink loop): {:.1}s state={:?} files_in_record={} hashes_match={} dup_renamed={} longest_name_bytes={}",
        t0.elapsed().as_secs_f64(), record.state, record.files.len(), got == expected,
        names.iter().any(|n| n.contains("(1)")), names.iter().map(|n| n.len()).max().unwrap_or(0));
    assert_eq!(record.state, State::Completed);
    assert_eq!(record.files.len(), 100, "symlink loop not followed");
    assert_eq!(got, expected);
    let _ = std::fs::remove_dir_all(&dir);
}
