//! `NotchBridge.exe` — 트레이 Agent와 창. 콘솔 창 없이 뜬다(Windows GUI subsystem). 콘솔 도구는 `notchbridge-cli.exe`.
//!
//! 실행 모드:
//! - (인수 없음)            Agent가 있으면 창을 앞으로, 없으면 Agent를 시작하고 창을 연다(시작 메뉴 바로 가기).
//! - `--background`         창 없이 트레이 Agent만(로그인 자동 시작). 이미 실행 중이면 그냥 끝난다.
//!   `--wait-lock`          (다시 시작용) 이전 Agent가 끝날 때까지 기다렸다 시작한다.
//! - `--window [페이지] [--files …] [--glow] [--probe]`  창 프로세스(Agent가 띄우고 지켜본다). `--probe`: 첫 화면을 그리고 끝난다(자가 진단).
//! - `--send <파일…>`       탐색기 "보내기(Send To)" — 창의 보내기 화면에 파일을 넣고 받는 기기를 묻는다(필요하면 Agent를 띄움).
//! - `--quit`               실행 중인 Agent를 끝낸다(설치·제거 프로그램용).
//! - `--set-autostart on|off`  로그인 자동 시작(HKCU Run) 켜기·끄기(설치 프로그램용).
//! - `--selftest`           자가 진단 결과를 창으로 보이고 데이터 폴더의 selftest.txt에 남긴다.

#![cfg_attr(windows, windows_subsystem = "windows")]

mod gui;

use std::sync::Arc;
use std::time::Duration;

use notchbridge_windows::ipc::{self, Command};
use notchbridge_windows::store::Store;
use notchbridge_windows::{agent, logfile, platform, selftest};

use gui::prompt;

fn runtime() -> anyhow::Result<tokio::runtime::Runtime> {
    Ok(tokio::runtime::Builder::new_current_thread().enable_all().build()?)
}

fn install_panic_log() {
    let default = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        log::error!("panic: {info}");
        default(info);
    }));
}

/// 시험용 결함 주입(`NOTCHBRIDGE_FAULT`) — 그래픽 드라이버 크래시처럼 접근 위반 코드로 바로 끝난다.
/// Agent의 감시·OpenGL 재시도·안내를 실제 드라이버 결함 없이 확인하려는 것(CI·실기 시험).
fn inject_fault(glow: bool) {
    use notchbridge_windows::window_guard::{self as guard, Renderer};
    let fault = std::env::var(guard::FAULT_ENV).ok();
    if guard::fault_crashes(fault.as_deref(), if glow { Renderer::Glow } else { Renderer::Wgpu }) {
        log::warn!("fault injection: window process exits as if the graphics driver crashed");
        log::logger().flush();
        std::process::exit(guard::ACCESS_VIOLATION);
    }
}

/// `--files` 뒤의 값들(다음 `--` 옵션 전까지).
fn values_after(args: &[String], flag: &str) -> Vec<String> {
    args.iter().skip_while(|a| *a != flag).skip(1).take_while(|a| !a.starts_with("--")).cloned().collect()
}

fn absolute(paths: Vec<String>) -> Vec<String> {
    paths.into_iter().map(|p| std::fs::canonicalize(&p).map(|c| strip_verbatim(&c.display().to_string())).unwrap_or(p)).collect()
}

/// Windows canonicalize는 `\\?\C:\…`를 돌려준다 — 화면·기록에는 보통 경로로.
fn strip_verbatim(path: &str) -> String {
    path.strip_prefix(r"\\?\").filter(|rest| !rest.starts_with("UNC\\")).unwrap_or(path).to_string()
}

/// 실행 중인 Agent에 창을 보이라고 한다. 먼저 Agent가 앞으로 나올 수 있게 허락한다
/// (사용자가 방금 클릭해 띄운 이 프로세스는 포그라운드 권한이 있다).
async fn show(client: &mut ipc::Client, store: &Store, page: &str, files: Vec<String>) {
    platform::allow_foreground(ipc::read_endpoint(store.dir()).map(|e| e.pid));
    let _ = client.request(Command::Show { page: Some(page.into()), files }).await;
}

fn run_agent(store: Arc<Store>, open_window: bool, wait_lock: bool) -> anyhow::Result<()> {
    if wait_lock {
        for _ in 0..60 {
            if !store.agent_running() {
                break;
            }
            std::thread::sleep(Duration::from_millis(500));
        }
    }
    if store.agent_running() {
        // 이미 실행 중 — 창을 열어 달라고만 한다.
        if open_window {
            let rt = runtime()?;
            rt.block_on(async {
                if let Some(mut client) = ipc::Client::connect(store.dir()).await {
                    show(&mut client, &store, "devices", vec![]).await;
                }
            });
        }
        return Ok(());
    }
    // 알림과 알림 클릭 처리를 이 사용자 계정에 등록한다(실패해도 전송과 무관 — 알림만 뜨지 않는다).
    if let Ok(exe) = std::env::current_exe()
        && let Err(e) = platform::register_notifications(gui::notify::APP_ID, &exe)
    {
        log::warn!("notification registration failed: {e}");
    }
    gui::tray::run(store, open_window)
}

fn run_send(store: &Store, files: Vec<String>) -> anyhow::Result<()> {
    let files = absolute(files);
    if files.is_empty() {
        return Ok(());
    }
    // 받는 기기는 항상 그 자리에서 묻는다 — 창의 보내기 화면을 열고 파일을 넣어 둔다(기기를 누르면 보낸다).
    // 예전에는 지정 Mac(또는 하나뿐인 Mac)으로 묻지 않고 보냈다: 다른 기기로 보내려면 창을 따로 열어야 했다(v0.1.3 B10에서 바꿈).
    let rt = runtime()?;
    rt.block_on(async {
        let Some(mut client) = agent::connect(store.dir(), true).await else {
            prompt::info("NotchBridge", "NotchBridge를 시작하지 못했습니다. 시작 메뉴에서 NotchBridge를 실행해 보세요.");
            return;
        };
        show(&mut client, store, "send", files).await;
    });
    Ok(())
}

fn run_open(store: &Store, page: &str) -> anyhow::Result<()> {
    let rt = runtime()?;
    rt.block_on(async {
        if let Some(mut client) = agent::connect(store.dir(), true).await {
            show(&mut client, store, page, vec![]).await;
        }
    });
    Ok(())
}

fn run_quit(store: &Store) -> anyhow::Result<()> {
    let rt = runtime()?;
    rt.block_on(async {
        if let Some(mut client) = ipc::Client::connect(store.dir()).await {
            let _ = client.request(Command::Quit).await;
        }
        // 잠금이 풀릴 때까지(최대 10초) — 설치 프로그램이 파일을 바꾸기 전에.
        for _ in 0..40 {
            if !store.agent_running() {
                return;
            }
            tokio::time::sleep(Duration::from_millis(250)).await;
        }
        log::warn!("agent did not stop within 10s");
    });
    Ok(())
}

fn run_selftest(store: &Store) -> anyhow::Result<bool> {
    let rt = runtime()?;
    let window = gui::launcher::probe_check(store.dir());
    let report = rt.block_on(selftest::run(store, store.agent_running(), vec![window]));
    let file = store.dir().join("selftest.txt");
    let _ = std::fs::write(&file, report.text());
    prompt::info("NotchBridge 자가 진단", &format!("{}\n결과 파일: {}", report.text(), file.display()));
    Ok(report.passed())
}

fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let store = Arc::new(Store::open(platform::data_dir())?);
    let mode = args.first().map(String::as_str).unwrap_or("");
    let log_name = match mode {
        "" | "--background" => "agent",
        "--window" => "window",
        _ => "tools",
    };
    logfile::init(store.dir(), log_name);
    install_panic_log();
    log::info!("NotchBridge {} [{}] start: {mode}", notchbridge_windows::version_label(), notchbridge_windows::BUILD_STAMP);

    match mode {
        "" => run_agent(store, true, false),
        "--background" => run_agent(store, false, args.iter().any(|a| a == "--wait-lock")),
        "--window" => {
            let page = args.get(1).filter(|a| !a.starts_with("--")).cloned().unwrap_or_else(|| "devices".into());
            let (glow, probe) = (args.iter().any(|a| a == "--glow"), args.iter().any(|a| a == "--probe"));
            log::info!("window process: page {page}, renderer {}{}", if glow { "glow" } else { "wgpu" }, if probe { ", probe" } else { "" });
            inject_fault(glow);
            gui::window::run(&page, values_after(&args, "--files"), glow, probe)
        }
        "--send" => run_send(&store, args[1..].to_vec()),
        // 알림을 눌렀다(v0.1.3 B11): `notchbridge://activity/<종류>/<id>` → 창의 그 활동을 연다(Agent가 없으면 띄운다).
        uri if uri.starts_with("notchbridge:") => run_open(&store, &gui::notify::page_for_uri(uri)),
        "--quit" => run_quit(&store),
        "--set-autostart" => {
            let on = args.get(1).map(String::as_str) == Some("on");
            platform::set_autostart(on, &std::env::current_exe()?)?;
            let mut settings = store.settings();
            settings.auto_start = on;
            store.save_settings(&settings)?;
            Ok(())
        }
        "--prompt-check" => {
            // 받기 확인·알림 창이 화면에 올라오는지(최소화돼도 되돌아오는지) 확인한다 — CI·실기 시험용.
            let result = prompt::selfcheck();
            log::info!("prompt check: {result:?}");
            let _ = std::fs::write(store.dir().join("prompt-check.txt"), match &result {
                Ok(detail) => format!("PASS {detail}"),
                Err(detail) => format!("FAIL {detail}"),
            });
            std::process::exit(if result.is_ok() { 0 } else { 1 })
        }
        "--selftest" => {
            let passed = run_selftest(&store)?;
            std::process::exit(if passed { 0 } else { 1 })
        }
        other => {
            prompt::info("NotchBridge", &format!("알 수 없는 옵션: {other}"));
            std::process::exit(2)
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn files_after_flag() {
        let args: Vec<String> = ["--window", "send", "--files", "a", "b c", "--glow"].iter().map(|s| s.to_string()).collect();
        assert_eq!(super::values_after(&args, "--files"), vec!["a", "b c"]);
        assert!(super::values_after(&args, "--nope").is_empty());
        assert_eq!(super::strip_verbatim(r"\\?\C:\Users\a.txt"), r"C:\Users\a.txt");
        assert_eq!(super::strip_verbatim(r"\\?\UNC\srv\share"), r"\\?\UNC\srv\share");
    }
}
