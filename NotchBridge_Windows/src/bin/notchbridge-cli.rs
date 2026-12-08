//! NotchBridge for Windows — 명령줄(`notchbridge-cli`). 트레이 Agent(`NotchBridge.exe`)와 같은 코어를 쓴다.
//! 트레이 Agent가 실행 중이면 send·revoke·pair는 로컬 IPC로 Agent에 넘긴다(등록 확인은 Agent 창에서).
//!
//! 평소에는 트레이 Agent(`NotchBridge.exe`)와 그 창을 쓴다. 이 도구는 문제 확인·자동화용이다.
//!
//!   notchbridge-cli run                 콘솔 Agent 실행(트레이 Agent가 꺼져 있을 때만). 실행 중 콘솔에서 명령을 받는다:
//!                                       pair <코드> · pair-code · send <기기> <경로…> · revoke <기기> · devices · history ·
//!                                       cancel <기록> · retry <기록> · help · quit   (받기·등록 확인은 y/n)
//!   notchbridge-cli pair <코드> | pair-code | send <기기> <경로…> | revoke <기기>
//!                                       트레이 Agent가 켜져 있으면 IPC로 넘기고, 꺼져 있으면 한 번 실행한다
//!   notchbridge-cli selftest            자가 진단(PASS/FAIL)
//!   notchbridge-cli status | devices    읽기 전용(Agent를 띄우지 않는다)
//!   notchbridge-cli config [--server URL] [--access-key -] [--auto-accept on|off] [--remote on|off] [--receive-dir DIR] [--alias 이름]
//!                                       트레이 Agent가 켜져 있으면 IPC로 저장(바로 반영)
//!
//! 같은 데이터 폴더의 Agent는 하나만 실행된다(잠금). 원격 서버가 없으면 LAN 전송만 한다.
//! 비밀(접근 키)은 `--access-key -`로 표준 입력에서만 받는다.

use std::io::{BufRead, Write};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use nb_localsend::identity::short_code;
use nb_localsend::service::Decision;
use nb_localsend::transfer::State;
use nb_localsend::trust::TrustStore;
use notchbridge_windows::core::{Core, CoreEvent, CoreOptions, PairingView};
use notchbridge_windows::platform;
use notchbridge_windows::store::Store;
use tokio::sync::mpsc;

fn usage() -> ! {
    eprintln!("usage: notchbridge-cli run | pair <code> | pair-code | send <device> <path>... | revoke <device> | devices | status | selftest");
    eprintln!("       notchbridge-cli config [--server URL] [--access-key -] [--auto-accept on|off] [--remote on|off] [--receive-dir DIR] [--alias NAME]");
    eprintln!("평소에는 트레이의 NotchBridge(NotchBridge.exe)와 그 창을 쓰세요.");
    std::process::exit(64)
}

/// 따옴표를 지원하는 단순 분리(경로에 공백이 있을 때).
fn split_words(line: &str) -> Vec<String> {
    let (mut out, mut cur, mut quoted) = (vec![], String::new(), false);
    for c in line.chars() {
        match c {
            '"' => quoted = !quoted,
            c if c.is_whitespace() && !quoted => {
                if !cur.is_empty() {
                    out.push(std::mem::take(&mut cur));
                }
            }
            c => cur.push(c),
        }
    }
    if !cur.is_empty() {
        out.push(cur);
    }
    out
}

fn find_device(core: &Core, query: &str) -> Result<String, String> {
    let q = query.to_ascii_uppercase().replace(' ', "");
    let matches: Vec<_> = core
        .service
        .trust_store()
        .all()
        .into_iter()
        .filter(|d| d.is_trusted() && (d.fingerprint.starts_with(&q) || d.alias.eq_ignore_ascii_case(query)))
        .collect();
    match matches.len() {
        1 => Ok(matches[0].fingerprint.clone()),
        0 => Err(format!("신뢰한 기기 중 '{query}'가 없습니다")),
        _ => Err(format!("'{query}'에 해당하는 기기가 여럿입니다 — 지문 앞자리로 지정하세요")),
    }
}

fn find_record(core: &Core, prefix: &str) -> Option<String> {
    let list = core.service.snapshot().transfers;
    let found: Vec<_> = list.iter().filter(|r| r.id.starts_with(prefix)).collect();
    (found.len() == 1).then(|| found[0].id.clone())
}

fn print_devices(core: &Core) {
    for p in core.peer_views() {
        println!("  {} [{}] 지문 {} · {:?} · {}", p.alias, p.platform.as_deref().unwrap_or("?"), short_code(&p.fingerprint), p.state, p.path);
    }
}

fn print_history(core: &Core) {
    for r in core.service.snapshot().transfers.iter().take(10) {
        let arrow = if r.direction == nb_localsend::transfer::Direction::Outgoing { "→" } else { "←" };
        println!("  {} {arrow} {} · 파일 {}개 · {:?}{} · {}", &r.id[..8], r.peer_alias, r.files.len(), r.state,
            r.error.as_ref().map(|e| format!("({e})")).unwrap_or_default(), r.route.as_deref().unwrap_or(""));
    }
}

/// 받기 요청·등록 확인처럼 y/n을 기다리는 일.
enum Pending {
    Incoming { id: String, trusted: bool },
    PairVerify,
}

fn read_only_status(store: &Store) {
    let s = store.settings();
    println!("이 PC: {} · 지문 {}", s.alias, store.existing_fingerprint().map(|f| short_code(&f)).unwrap_or_else(|| "(아직 없음 — 처음 실행 때 만듦)".into()));
    println!("받는 폴더: {}", s.receive_dir.clone().unwrap_or_else(platform::default_receive_dir).display());
    println!("원격 서버: {}", s.server_url.as_deref().unwrap_or("(미설정 — LAN만)"));
    println!("신뢰한 Mac 자동 받기: {}", if s.auto_accept_trusted { "켜짐" } else { "꺼짐(매번 묻기)" });
    println!("Agent: {}", if store.agent_running() { "실행 중" } else { "꺼짐" });
}

fn read_only_devices(store: &Store) {
    let trust = TrustStore::open(store.dir().join("trusted-devices.json"));
    for d in trust.all() {
        let state = if d.revoked_at.is_some() { "신뢰 해제됨" } else if d.remote_enrolled { "신뢰 · 원격 등록" } else { "신뢰 · LAN" };
        println!("  {} [{}] 지문 {} · {state}", d.alias, d.platform.as_deref().unwrap_or("?"), short_code(&d.fingerprint));
    }
    if store.agent_running() {
        println!("(연결 상태는 NotchBridge 창 › 기기, 또는 실행 중인 run 콘솔의 devices 명령으로 봅니다)");
    }
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("warn")).init();
    let args: Vec<String> = std::env::args().skip(1).collect();
    let Some(command) = args.first().cloned() else { usage() };
    let store = Arc::new(Store::open(platform::data_dir())?);

    match command.as_str() {
        // 확장 모니터 드라이버(선택 설치, v0.1.4 B1) — install·remove는 관리자 권한으로 실행해야 한다(창의 설정 화면이 권한을 올려 부른다).
        "usb" => {
            use notchbridge_windows::usb;
            let (code, lines) = match args.get(1).map(String::as_str) {
                Some("bind") => usb::bind(),
                Some("unbind") => usb::unbind(),
                _ => (usb::EXIT_OK, usb::attached().iter().map(|d| format!("{d:?}")).collect()),
            };
            let dir = platform::data_dir().join("logs");
            let _ = std::fs::create_dir_all(&dir);
            let text = format!("usb {} ({}) → exit {code}\n{}\ngalaxy usb devices:\n{}\n", args.get(1).map(String::as_str).unwrap_or("status"), notchbridge_windows::version_label(), lines.join("\n"), platform::galaxy_usb_summary().join("\n"));
            print!("{text}");
            if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(dir.join("usb.log")) {
                let _ = write!(f, "{text}");
            }
            std::process::exit(code);
        }
        "vdd" => {
            use notchbridge_windows::vdd;
            let log = |line: &str| {
                println!("{line}");
                let dir = platform::data_dir().join("logs");
                let _ = std::fs::create_dir_all(&dir);
                if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(dir.join("vdd.log")) {
                    let _ = writeln!(f, "{line}");
                }
            };
            let code = match args.get(1).map(String::as_str) {
                Some("status") | None => {
                    println!("driver: {:?}", vdd::state());
                    for m in notchbridge_windows::display::PlatformDisplay::monitors() {
                        println!("monitor {} {}x{} at {},{}{}", m.device, m.width, m.height, m.left, m.top, if m.is_virtual { " (virtual)" } else { "" });
                    }
                    vdd::EXIT_OK
                }
                Some("install") => match args.get(2).map(PathBuf::from).or_else(vdd::bundled_dir) {
                    None => {
                        log("vdd install: driver files not found next to the program");
                        vdd::EXIT_FAILED
                    }
                    Some(dir) => match vdd::install(&dir) {
                        Ok(vdd::Installed::Done) => {
                            log("vdd install: done");
                            vdd::EXIT_OK
                        }
                        Ok(vdd::Installed::RebootRequired) => {
                            log("vdd install: done, restart required");
                            vdd::EXIT_REBOOT
                        }
                        Err(e) => {
                            log(&format!("vdd install: failed — {e}"));
                            vdd::EXIT_FAILED
                        }
                    },
                },
                Some("reinstall") => {
                    // 장치를 지우고 들어 있는 드라이버로 다시 만든다(드라이버 판을 바꿀 때).
                    match vdd::remove() {
                        Ok(n) => log(&format!("vdd reinstall: {n} device(s) removed")),
                        Err(e) => log(&format!("vdd reinstall: remove failed — {e}")),
                    }
                    std::thread::sleep(std::time::Duration::from_secs(2));
                    match vdd::bundled_dir().map(|dir| vdd::install(&dir)) {
                        Some(Ok(vdd::Installed::Done)) => {
                            log("vdd reinstall: done");
                            vdd::EXIT_OK
                        }
                        Some(Ok(vdd::Installed::RebootRequired)) => {
                            log("vdd reinstall: done, restart required");
                            vdd::EXIT_REBOOT
                        }
                        Some(Err(e)) => {
                            log(&format!("vdd reinstall: failed — {e}"));
                            vdd::EXIT_FAILED
                        }
                        None => {
                            log("vdd reinstall: driver files not found next to the program");
                            vdd::EXIT_FAILED
                        }
                    }
                }
                Some("diagnose") => {
                    log(&format!("vdd diagnose ({})\n{}", notchbridge_windows::version_label(), vdd::diagnose()));
                    vdd::EXIT_OK
                }
                Some("remove") => match vdd::remove() {
                    Ok(n) => {
                        log(&format!("vdd remove: {n} device(s) removed"));
                        vdd::EXIT_OK
                    }
                    Err(e) => {
                        log(&format!("vdd remove: failed — {e}"));
                        vdd::EXIT_FAILED
                    }
                },
                _ => usage(),
            };
            std::process::exit(code)
        }
        "selftest" => {
            let report = notchbridge_windows::selftest::run(&store, store.agent_running(), vec![]).await;
            print!("{}", report.text());
            std::process::exit(if report.passed() { 0 } else { 1 });
        }
        "status" => {
            read_only_status(&store);
            return Ok(());
        }
        "devices" => {
            read_only_devices(&store);
            return Ok(());
        }
        "config" => return config(&store, &args).await,
        "run" | "pair" | "pair-code" | "send" | "revoke" => {}
        _ => usage(),
    }

    let mut options = CoreOptions::default();
    // 시험용: LAN 멀티캐스트 알림을 끈다(같은 망의 다른 기기 목록에 시험 기기가 보이지 않게).
    if std::env::var("NOTCHBRIDGE_DISCOVERY").as_deref() == Ok("off") {
        options.discovery = false;
    }
    if command != "run" && store.agent_running() {
        return forward_to_agent(&store, &args).await;
    }
    let (core, events) = match Core::start(store.clone(), options).await {
        Ok(started) => started,
        Err(e) if store.agent_running() => {
            eprintln!("{e} — 트레이의 NotchBridge 창, 또는 이미 실행 중인 notchbridge-cli run 콘솔을 쓰세요.");
            std::process::exit(75)
        }
        Err(e) => return Err(e),
    };
    let lines = stdin_lines();
    let result = if command == "run" { run(&core, events, lines).await } else { one_shot(&core, events, lines, &args).await };
    core.service.stop();
    result
}

/// 트레이 Agent가 실행 중일 때: IPC로 넘긴다.
async fn forward_to_agent(store: &Store, args: &[String]) -> anyhow::Result<()> {
    use notchbridge_windows::ipc::Command;
    let mut client = notchbridge_windows::ipc::Client::connect(store.dir()).await.ok_or_else(|| anyhow::anyhow!("실행 중인 Agent에 접속하지 못했습니다"))?;
    let trusted = TrustStore::open(store.dir().join("trusted-devices.json"));
    let find = |query: &str| -> anyhow::Result<String> {
        let q = query.to_ascii_uppercase().replace(' ', "");
        let found: Vec<_> = trusted.all().into_iter().filter(|d| d.is_trusted() && (d.fingerprint.starts_with(&q) || d.alias.eq_ignore_ascii_case(query))).collect();
        match found.len() {
            1 => Ok(found[0].fingerprint.clone()),
            0 => anyhow::bail!("신뢰한 기기 중 '{query}'가 없습니다"),
            _ => anyhow::bail!("'{query}'에 해당하는 기기가 여럿입니다"),
        }
    };
    let command = match args[0].as_str() {
        "send" => {
            let paths = args[2..].iter().map(|p| std::fs::canonicalize(p).map(|c| c.display().to_string()).unwrap_or_else(|_| p.clone())).collect();
            Command::Send { fingerprint: Some(find(args.get(1).unwrap_or_else(|| usage()))?), paths }
        }
        "revoke" => Command::Revoke { fingerprint: find(args.get(1).unwrap_or_else(|| usage()))? },
        "pair" => Command::PairJoin { code: args.get(1).unwrap_or_else(|| usage()).clone() },
        "pair-code" => Command::PairStart,
        _ => usage(),
    };
    let is_pair = matches!(command, Command::PairJoin { .. } | Command::PairStart);
    client.request(command).await.map_err(anyhow::Error::msg)?;
    if is_pair {
        let _ = client.request(Command::Show { page: Some("devices".into()), files: vec![] }).await;
        println!("Agent에 넘겼습니다 — NotchBridge 창의 '기기'에서 코드·확인 코드를 보고 승인하세요.");
    } else {
        println!("Agent에 넘겼습니다 — 진행은 NotchBridge 창의 '기록'에서 봅니다.");
    }
    Ok(())
}

/// 설정 바꾸기. Agent가 실행 중이면 IPC로 넘긴다(Agent가 바로 반영하고, 파일을 서로 덮어쓰지 않는다).
async fn config(store: &Store, args: &[String]) -> anyhow::Result<()> {
    use notchbridge_windows::ipc::{Client, Command, SettingsReply};
    let mut client = if store.agent_running() { Client::connect(store.dir()).await } else { None };
    let mut s = match client.as_mut() {
        Some(c) => serde_json::from_value::<SettingsReply>(c.request(Command::SettingsGet).await.map_err(anyhow::Error::msg)?)?.settings,
        None => store.settings(),
    };
    let mut access_key = None;
    let mut i = 1;
    while i < args.len() {
        let value = args.get(i + 1).cloned().unwrap_or_else(|| usage());
        match args[i].as_str() {
            "--server" => s.server_url = (!value.is_empty()).then_some(value),
            "--cert-sha256" => s.server_cert_sha256 = (!value.is_empty()).then_some(value),
            "--auto-accept" => s.auto_accept_trusted = value == "on",
            "--remote" => s.remote_enabled = value == "on",
            "--receive-dir" => s.receive_dir = Some(PathBuf::from(value)),
            "--alias" => s.alias = value,
            "--access-key" if value == "-" => {
                let mut key = String::new();
                std::io::stdin().lock().read_line(&mut key)?;
                access_key = Some(key.trim().to_string());
            }
            _ => usage(),
        }
        i += 2;
    }
    match client.as_mut() {
        Some(c) => {
            let reply = c.request(Command::SettingsSet { settings: Box::new(s), access_key, autostart: None }).await.map_err(anyhow::Error::msg)?;
            let restart = reply["restart_required"].as_bool().unwrap_or(false);
            println!("실행 중인 Agent에 저장했습니다{}.", if restart { " — 이름·원격 서버는 NotchBridge 창 › 설정 › '지금 다시 시작'으로 반영됩니다" } else { "" });
        }
        None if store.agent_running() => anyhow::bail!("Agent가 실행 중인데 접속하지 못했습니다 — NotchBridge 창 › 설정에서 바꾸세요"),
        None => {
            if let Some(key) = access_key {
                store.set_server_access_key(Some(key))?;
            }
            store.save_settings(&s)?;
            println!("저장했습니다.");
        }
    }
    Ok(())
}

/// 표준 입력 줄을 한 곳에서만 읽는다(명령·y/n이 섞여도 순서대로).
fn stdin_lines() -> mpsc::UnboundedReceiver<String> {
    let (tx, rx) = mpsc::unbounded_channel();
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines() {
            let Ok(line) = line else { break };
            if tx.send(line).is_err() {
                break;
            }
        }
    });
    rx
}

fn prompt(text: &str) {
    print!("{text}");
    let _ = std::io::stdout().flush();
}

fn is_yes(line: &str) -> bool {
    matches!(line.trim(), "y" | "Y" | "yes" | "예")
}

/// 한 번 실행(Agent가 꺼져 있을 때): 등록·보내기·해제.
async fn one_shot(core: &Core, mut events: mpsc::UnboundedReceiver<CoreEvent>, mut lines: mpsc::UnboundedReceiver<String>, args: &[String]) -> anyhow::Result<()> {
    match args[0].as_str() {
        "revoke" => {
            let fp = find_device(core, args.get(1).unwrap_or_else(|| usage())).map_err(anyhow::Error::msg)?;
            core.revoke(&fp);
            tokio::time::sleep(Duration::from_secs(1)).await; // 봉인된 폐기 통지 송신 여유
            println!("신뢰를 해제했습니다. 이 기기의 연결은 이제 거부됩니다.");
            Ok(())
        }
        "pair" | "pair-code" => {
            if args[0] == "pair" {
                core.pair_join(args.get(1).unwrap_or_else(|| usage()));
            } else {
                core.pair_start();
            }
            loop {
                tokio::select! {
                    e = events.recv() => {
                        let Some(CoreEvent::Pairing(view)) = e else { if e.is_none() { anyhow::bail!("Agent가 끝났습니다") } continue };
                        if show_pairing(core, &view) == PairStep::Ask {
                            prompt("승인할까요? [y/N] ");
                            let answer = lines.recv().await.unwrap_or_default();
                            core.pair_decide(is_yes(&answer));
                        }
                        match view {
                            PairingView::Done { .. } => return Ok(()),
                            PairingView::Failed { reason } => anyhow::bail!("등록 실패: {reason}"),
                            _ => {}
                        }
                    }
                    _ = tokio::time::sleep(Duration::from_secs(660)) => anyhow::bail!("시간 초과"),
                }
            }
        }
        "send" => {
            let fp = find_device(core, args.get(1).unwrap_or_else(|| usage())).map_err(anyhow::Error::msg)?;
            let paths: Vec<PathBuf> = args[2..].iter().map(PathBuf::from).collect();
            if paths.is_empty() {
                usage()
            }
            tokio::time::sleep(Duration::from_secs(3)).await; // 원격 서버 연결·상대 온라인 확인
            let id = core.send(paths, &fp)?;
            loop {
                let Some(e) = events.recv().await else { anyhow::bail!("Agent가 끝났습니다") };
                let CoreEvent::Snapshot(s) = e else { continue };
                let Some(r) = s.transfers.iter().find(|r| r.id == id) else { continue };
                let pct = if r.total_bytes() > 0 { r.bytes_transferred * 100 / r.total_bytes() } else { 0 };
                print!("\r{:?} {pct}% {}   ", r.state, r.route.as_deref().unwrap_or(""));
                let _ = std::io::stdout().flush();
                match r.state {
                    State::Completed => {
                        println!("\n완료(원본은 그대로).");
                        return Ok(());
                    }
                    State::Failed | State::Cancelled => anyhow::bail!("\n실패: {}", r.error.clone().unwrap_or_default()),
                    _ => {}
                }
            }
        }
        _ => usage(),
    }
}

#[derive(PartialEq, Eq)]
enum PairStep {
    Ask,
    Info,
}

fn show_pairing(_core: &Core, view: &PairingView) -> PairStep {
    match view {
        PairingView::ShowCode { code, expires_in } => {
            println!("Mac의 NotchManager › 기기 › 다른 네트워크 › 코드 입력에 넣으세요: {code} ({}분, 한 번만)", expires_in / 60);
            PairStep::Info
        }
        PairingView::Verify { peer_alias, peer_platform, peer_short_code, sas } => {
            println!("{peer_alias} ({peer_platform}, 지문 {peer_short_code})");
            println!("확인 코드: {sas}  — Mac 화면의 확인 코드와 같을 때만 승인하세요.");
            PairStep::Ask
        }
        PairingView::Done { peer_alias } => {
            println!("등록했습니다: {peer_alias}");
            PairStep::Info
        }
        PairingView::Failed { reason } => {
            println!("등록 실패: {reason}");
            PairStep::Info
        }
        PairingView::Waiting | PairingView::Idle => PairStep::Info,
    }
}

/// Agent 실행 — 수신 대기 + 콘솔 명령.
async fn run(core: &Core, mut events: mpsc::UnboundedReceiver<CoreEvent>, mut lines: mpsc::UnboundedReceiver<String>) -> anyhow::Result<()> {
    println!("NotchBridge 실행 중 — 지문 {} · 포트 {} · 'help'로 명령 보기, 'quit' 또는 Ctrl+C로 끝", short_code(&core.service.local_fingerprint()), core.service.port().unwrap_or(0));
    let mut pending: Option<Pending> = None;
    loop {
        tokio::select! {
            _ = tokio::signal::ctrl_c() => break,
            line = lines.recv() => {
                let Some(line) = line else { break };
                if let Some(p) = pending.take() {
                    let yes = is_yes(&line);
                    match p {
                        Pending::Incoming { id, trusted } => core.resolve_incoming(&id, match (yes, trusted) {
                            (false, _) => Decision::Reject,
                            (true, true) => Decision::Accept,
                            (true, false) => Decision::TrustAndAccept,
                        }),
                        Pending::PairVerify => core.pair_decide(yes),
                    }
                    continue;
                }
                let words = split_words(&line);
                let Some(cmd) = words.first() else { continue };
                match cmd.as_str() {
                    "quit" | "exit" => break,
                    "help" => println!("pair <코드> · pair-code · send <기기> <경로…> · revoke <기기> · devices · history · cancel <기록> · retry <기록> · quit"),
                    "devices" => print_devices(core),
                    "history" => print_history(core),
                    "pair" if words.len() == 2 => core.pair_join(&words[1]),
                    "pair-code" => core.pair_start(),
                    "revoke" if words.len() == 2 => match find_device(core, &words[1]) {
                        Ok(fp) => { core.revoke(&fp); println!("신뢰를 해제했습니다."); }
                        Err(e) => println!("{e}"),
                    },
                    "send" if words.len() >= 3 => match find_device(core, &words[1]) {
                        Ok(fp) => match core.send(words[2..].iter().map(PathBuf::from).collect(), &fp) {
                            Ok(id) => println!("보내기 시작: {}", &id[..8]),
                            Err(e) => println!("보낼 수 없습니다: {e}"),
                        },
                        Err(e) => println!("{e}"),
                    },
                    "cancel" | "retry" if words.len() == 2 => match find_record(core, &words[1]) {
                        Some(id) if cmd == "cancel" => core.service.cancel(&id),
                        Some(id) => core.service.retry(&id),
                        None => println!("기록을 하나로 특정할 수 없습니다(history의 앞 8자리)"),
                    },
                    _ => println!("알 수 없는 명령 — help"),
                }
            }
            e = events.recv() => match e {
                Some(CoreEvent::Incoming(r)) => {
                    let names: Vec<String> = r.files.iter().take(5).map(|f| f.file_name.clone()).collect();
                    println!("\n{}에서 {}개 파일({} bytes){}: {}{}", r.sender_alias, r.files.len(), r.total_bytes(),
                        if r.via_remote { " · 원격" } else { "" }, names.join(", "), if r.files.len() > 5 { " …" } else { "" });
                    if r.trusted {
                        prompt("받을까요? [y/N] ");
                    } else {
                        println!("처음 보는 기기입니다 — 지문 {}", short_code(&r.sender_fingerprint));
                        prompt("이 기기를 신뢰하고 받을까요? [y/N] ");
                    }
                    pending = Some(Pending::Incoming { id: r.id, trusted: r.trusted });
                }
                Some(CoreEvent::Pairing(view)) => {
                    if show_pairing(core, &view) == PairStep::Ask {
                        prompt("승인할까요? [y/N] ");
                        pending = Some(Pending::PairVerify);
                    }
                }
                Some(CoreEvent::Received { path, from }) => println!("받음: {} ({from})", path.display()),
                Some(CoreEvent::Signal { state, detail }) => println!("원격 서버: {state:?} {}", detail.unwrap_or_default()),
                Some(_) => {}
                None => break,
            }
        }
    }
    Ok(())
}
