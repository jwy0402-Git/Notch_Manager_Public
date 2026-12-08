//! 트레이 없는 Agent + 로컬 IPC — 창·Send To·명령줄이 기대는 계약.

use std::sync::Arc;
use std::time::Duration;

use notchbridge_windows::agent::{Agent, Hooks};
use notchbridge_windows::core::{CoreOptions, PairingView};
use notchbridge_windows::ipc::{self, Command, Message, SettingsReply};
use notchbridge_windows::store::Store;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

fn options() -> CoreOptions {
    CoreOptions { bind: "127.0.0.1".parse().unwrap(), ports: vec![0], discovery: false }
}

async fn agent(dir: &std::path::Path) -> notchbridge_windows::agent::Running {
    let store = Arc::new(Store::open(dir.to_path_buf()).unwrap());
    let mut s = store.settings();
    s.receive_dir = Some(dir.join("recv"));
    store.save_settings(&s).unwrap();
    Agent::start(store, options(), Hooks::default()).await.unwrap()
}

async fn next_state(client: &mut ipc::Client, pred: impl Fn(&notchbridge_windows::view::UiState) -> bool) -> notchbridge_windows::view::UiState {
    tokio::time::timeout(Duration::from_secs(20), async {
        loop {
            if let Some(Message::State { state }) = client.next_message().await
                && pred(&state)
            {
                return *state;
            }
        }
    })
    .await
    .expect("state in time")
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn ipc_contract_with_headless_agent() {
    let dir = std::env::temp_dir().join(format!("nbw-ipc-{:x}", rand::random::<u64>()));
    let running = agent(&dir).await;
    let endpoint = ipc::read_endpoint(&dir).expect("ipc.json written");
    assert_eq!(endpoint.port, running.ipc.port);

    // 틀린 토큰은 아무 응답 없이 끊긴다
    let mut raw = tokio::net::TcpStream::connect(("127.0.0.1", endpoint.port)).await.unwrap();
    raw.write_all(b"{\"auth\":\"wrong\"}\n{\"req\":1,\"cmd\":\"settings_get\"}\n").await.unwrap();
    let mut line = String::new();
    let n = tokio::time::timeout(Duration::from_secs(5), BufReader::new(raw).read_line(&mut line)).await.unwrap().unwrap();
    assert_eq!(n, 0, "rejected without a reply: {line:?}");
    let mut client = ipc::Client::connect(&dir).await.expect("connect with token");
    client.request(Command::Subscribe).await.unwrap();
    let first = next_state(&mut client, |_| true).await;
    assert!(!first.local.fingerprint.is_empty() || first.local.receive_dir.ends_with("recv"));

    // 창(구독자)이 열려 있으면 Show는 새 창 대신 그 창으로 — 파일도 함께(Send To에서 기기를 골라야 할 때)
    client.request(Command::Show { page: Some("send".into()), files: vec!["C:\\a.jpg".into()] }).await.unwrap();
    let focus = tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if let Some(Message::Focus { focus, files }) = client.next_message().await {
                return (focus, files);
            }
        }
    })
    .await
    .expect("focus in time");
    assert_eq!(focus, ("send".to_string(), vec!["C:\\a.jpg".to_string()]));

    // 신뢰한 기기가 없으면 기기를 골라야 한다
    let err = client.request(Command::Send { fingerprint: None, paths: vec![dir.join("x").display().to_string()] }).await.unwrap_err();
    assert_eq!(err, "choose_device");

    // 설정: 신뢰한 Mac 자동 받기 켜기 → 저장·반영, 원격 서버 바꾸면 다시 시작 필요
    let reply: SettingsReply = serde_json::from_value(client.request(Command::SettingsGet).await.unwrap()).unwrap();
    assert!(!reply.settings.auto_accept_trusted && !reply.access_key_set);
    let mut next = reply.settings.clone();
    next.auto_accept_trusted = true;
    let r = client.request(Command::SettingsSet { settings: Box::new(next.clone()), access_key: None, autostart: None }).await.unwrap();
    assert_eq!(r["restart_required"], false);
    next.server_url = Some("wss://relay.example.org/v1/signal".into());
    let r = client.request(Command::SettingsSet { settings: Box::new(next), access_key: Some("k".into()), autostart: None }).await.unwrap();
    assert_eq!(r["restart_required"], true);
    let reply: SettingsReply = serde_json::from_value(client.request(Command::SettingsGet).await.unwrap()).unwrap();
    assert!(reply.settings.auto_accept_trusted && reply.access_key_set);

    // 서버 없이 등록 시작 → 실패 상태가 구독자에게 온다
    client.request(Command::PairStart).await.unwrap();
    let failed = next_state(&mut client, |s| matches!(s.pairing, PairingView::Failed { .. })).await;
    assert!(matches!(failed.pairing, PairingView::Failed { .. }));

    // 종료 요청 → 종료 신호
    let quit = running.quit.clone();
    let waiter = tokio::spawn(async move { quit.notified().await });
    client.request(Command::Quit).await.unwrap();
    tokio::time::timeout(Duration::from_secs(5), waiter).await.expect("quit signalled").unwrap();
    // 열린 창에도 닫으라고 알린다
    let closing = tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            match client.next_message().await {
                Some(Message::Focus { focus, .. }) if focus == "quit" => return true,
                None => return false,
                _ => {}
            }
        }
    })
    .await
    .expect("quit focus in time");
    assert!(closing, "window told to close");

    // Agent가 끝나면 ipc.json이 사라지고, 낡은 파일이 있어도 접속은 None
    let port = running.ipc.port;
    running.agent.core.service.stop();
    drop(running);
    assert!(ipc::read_endpoint(&dir).is_none(), "endpoint file removed");
    std::fs::write(ipc::endpoint_path(&dir), format!("{{\"port\":{port},\"token\":\"stale\",\"pid\":1}}")).unwrap();
    tokio::time::sleep(Duration::from_millis(200)).await;
    let stale = ipc::Client::connect(&dir).await;
    if let Some(mut c) = stale {
        // 포트가 아직 열려 있더라도(같은 프로세스의 수락 작업) 토큰이 틀려 요청은 실패한다
        assert!(c.request(Command::SettingsGet).await.is_err());
    }
    let _ = std::fs::remove_dir_all(&dir);
}

/// 다시 시작: 새 Agent를 띄우고 멈추지만 열린 창은 닫지 않는다(창은 새 Agent에 다시 접속한다).
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn restart_keeps_windows_open() {
    let dir = std::env::temp_dir().join(format!("nbw-restart-{:x}", rand::random::<u64>()));
    let store = Arc::new(Store::open(dir.clone()).unwrap());
    let respawned = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let flag = respawned.clone();
    let hooks = Hooks {
        respawn: Some(Box::new(move || {
            flag.store(true, std::sync::atomic::Ordering::SeqCst);
            Ok(())
        })),
        ..Default::default()
    };
    let running = Agent::start(store, options(), hooks).await.unwrap();
    let mut client = ipc::Client::connect(&dir).await.expect("connect");
    client.request(Command::Subscribe).await.unwrap();
    let quit = running.quit.clone();
    let waiter = tokio::spawn(async move { quit.notified().await });
    client.request(Command::Restart).await.unwrap();
    tokio::time::timeout(Duration::from_secs(5), waiter).await.expect("stop signalled").unwrap();
    assert!(respawned.load(std::sync::atomic::Ordering::SeqCst), "new agent launched");
    // "quit" 포커스는 오지 않는다
    let got_quit = tokio::time::timeout(Duration::from_millis(800), async {
        loop {
            match client.next_message().await {
                Some(Message::Focus { focus, .. }) if focus == "quit" => return true,
                None => return false,
                _ => {}
            }
        }
    })
    .await
    .unwrap_or(false);
    assert!(!got_quit, "restart must not close windows");
    running.agent.core.service.stop();
    drop(running);
    let _ = std::fs::remove_dir_all(&dir);
}

/// Send To(창 없음): 상태 조회는 창으로 세지 않는다 → Show가 새 창을 띄운다(파일 포함).
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn state_query_is_not_a_window() {
    let dir = std::env::temp_dir().join(format!("nbw-state-{:x}", rand::random::<u64>()));
    let store = Arc::new(Store::open(dir.clone()).unwrap());
    type Opened = Vec<(String, Vec<String>)>;
    let opened: Arc<std::sync::Mutex<Opened>> = Arc::default();
    let record = opened.clone();
    let hooks = Hooks {
        open_window: Some(Box::new(move |page: &str, files: &[String]| record.lock().unwrap().push((page.to_string(), files.to_vec())))),
        ..Default::default()
    };
    let running = Agent::start(store, options(), hooks).await.unwrap();
    let mut client = ipc::Client::connect(&dir).await.expect("connect");
    let state: notchbridge_windows::view::UiState = serde_json::from_value(client.request(Command::State).await.unwrap()).unwrap();
    assert!(state.peers.is_empty());
    client.request(Command::Show { page: Some("send".into()), files: vec!["C:\\a.jpg".into()] }).await.unwrap();
    assert_eq!(*opened.lock().unwrap(), vec![("send".to_string(), vec!["C:\\a.jpg".to_string()])], "new window opened with the files");
    // 창(구독자)이 붙으면 그다음 Show는 새 창이 아니라 그 창으로 간다
    let mut window = ipc::Client::connect(&dir).await.expect("window connect");
    window.request(Command::Subscribe).await.unwrap();
    client.request(Command::Show { page: Some("history".into()), files: vec![] }).await.unwrap();
    assert_eq!(opened.lock().unwrap().len(), 1, "no second window while one is open");
    running.agent.core.service.stop();
    drop(running);
    let _ = std::fs::remove_dir_all(&dir);
}

/// v0.1.3 B3: Galaxy를 신뢰해도 탐색기 "보내기 › NotchBridge"(기기를 고르지 않은 보내기)는 지정 Mac으로 바로 간다.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn default_target_stays_the_designated_mac_after_trusting_galaxy() {
    let dir = std::env::temp_dir().join(format!("nbw-default-{:x}", rand::random::<u64>()));
    std::fs::create_dir_all(&dir).unwrap();
    let mac = "AA".repeat(32);
    let galaxy = "BB".repeat(32);
    let store = Arc::new(Store::open(dir.clone()).unwrap());
    let mut s = store.settings();
    s.receive_dir = Some(dir.join("recv"));
    s.target = Some(nb_remote::provision::Target { device_id: mac.clone(), alias: "MacBook Pro".into(), fingerprint: mac.clone(), port: 53317, lan_hosts: vec![], protocol: 1 });
    store.save_settings(&s).unwrap();
    let running = Agent::start(store, options(), Hooks::default()).await.unwrap();
    let svc = &running.agent.core.service;
    let dev = |fp: &str, alias: &str| nb_localsend::service::Device {
        fingerprint: fp.into(),
        alias: alias.into(),
        device_model: None,
        device_type: None,
        address: "10.0.0.5".into(),
        port: 53317,
        last_seen_secs_ago: None,
        trusted: true,
        revoked: false,
    };
    svc.trust(&dev(&mac, "MacBook Pro"), Some("macos"));
    assert_eq!(running.agent.default_target().as_deref(), Some(mac.as_str()));
    svc.trust(&dev(&galaxy, "Galaxy S25"), Some("android"));
    assert_eq!(running.agent.default_target().as_deref(), Some(mac.as_str()), "trusting a Galaxy must not make Send To ask for a device");
    // 지정 Mac이 없는(일반 설치) 경우: 신뢰한 Mac이 하나면 그 Mac
    let store2 = Arc::new(Store::open(dir.join("plain")).unwrap());
    let running2 = Agent::start(store2, options(), Hooks::default()).await.unwrap();
    running2.agent.core.service.trust(&dev(&mac, "MacBook Pro"), Some("macos"));
    running2.agent.core.service.trust(&dev(&galaxy, "Galaxy S25"), Some("android"));
    assert_eq!(running2.agent.default_target().as_deref(), Some(mac.as_str()));
}
