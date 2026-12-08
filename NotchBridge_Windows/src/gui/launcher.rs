//! 창 프로세스 띄우기·감시·검사(v0.1.3 B9). 판단은 `window_guard`(라이브러리), 여기는 프로세스를 다룬다.
//!
//! B8까지: 띄우기만 하고 지켜보지 않았다 — 창 프로세스가 그래픽 드라이버 안에서 죽으면(네이티브 크래시)
//! 로그도 안내도 없이 "아무 일도 일어나지 않았다".

use std::path::{Path, PathBuf};
use std::process::{Child, Command};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use notchbridge_windows::selftest::Check;
use notchbridge_windows::window_guard::{self as guard, Action, Renderer};

use super::prompt;

/// 창을 띄우는 중인 시각 — 그동안 "열기"를 또 눌러도 창을 하나 더 띄우지 않는다.
static STARTING: Mutex<Option<Instant>> = Mutex::new(None);
const DEBOUNCE: Duration = Duration::from_secs(8);
const POLL: Duration = Duration::from_millis(250);
const PROBE_LIMIT: Duration = Duration::from_secs(30);
pub const CHECK_NAME: &str = "창 표시(그래픽)";

fn command(page: &str, files: &[String], renderer: Renderer, probe: bool) -> std::io::Result<Command> {
    let mut command = Command::new(std::env::current_exe()?);
    command.args(["--window", page]);
    if renderer == Renderer::Glow {
        command.arg("--glow");
    }
    if probe {
        command.arg("--probe");
    }
    if !files.is_empty() {
        command.arg("--files").args(files);
    }
    Ok(command)
}

/// 창을 띄우고 끝날 때까지 지켜본다(별도 스레드). 시작 중에 비정상 종료하면 OpenGL로 한 번 다시 띄우고,
/// 그래도 안 되면 종료 코드와 로그 위치를 알린다.
pub fn open(dir: &Path, page: &str, files: &[String]) {
    {
        let mut starting = STARTING.lock().unwrap();
        if starting.is_some_and(|t| t.elapsed() < DEBOUNCE) {
            log::info!("window is still starting — open request ignored");
            return;
        }
        *starting = Some(Instant::now());
    }
    let (dir, page, files) = (dir.to_path_buf(), page.to_string(), files.to_vec());
    std::thread::spawn(move || {
        supervise(&dir, &page, &files);
        *STARTING.lock().unwrap() = None;
    });
}

/// 끝날 때까지 기다린다. `settled`: 시작 구간을 넘겨 살아 있을 때 한 번 부른다.
fn wait(child: &mut Child, started: Instant, mut settled: impl FnMut()) -> Option<i32> {
    let mut told = false;
    loop {
        match child.try_wait() {
            Ok(Some(status)) => return status.code(),
            Ok(None) => {}
            Err(e) => {
                log::warn!("window process wait failed: {e}");
                return None;
            }
        }
        if !told && started.elapsed() > guard::STARTUP {
            told = true;
            settled();
        }
        std::thread::sleep(POLL);
    }
}

fn supervise(dir: &Path, page: &str, files: &[String]) {
    let mut renderer = guard::preferred(dir);
    let mut retried = false;
    // 쓰던 중에 죽어 스스로 다시 연 시각들(v0.1.3 B11) — 최근 것만 센다.
    let mut reopens: Vec<Instant> = vec![];
    let (mut page, mut files) = (page.to_string(), files.to_vec());
    loop {
        let started = Instant::now();
        let mut child = match command(&page, &files, renderer, false).and_then(|mut c| c.spawn()) {
            Ok(child) => child,
            Err(e) => {
                log::error!("window spawn failed: {e}");
                report(dir, &format!("창 프로세스를 시작하지 못했습니다: {e}"));
                return;
            }
        };
        log::info!("window process started (pid {}, renderer {renderer:?})", child.id());
        let code = wait(&mut child, started, || {
            *STARTING.lock().unwrap() = None;
            if retried {
                guard::remember_glow(dir); // 기본 렌더러는 죽고 OpenGL은 버텼다 — 다음부터 OpenGL로 바로 연다
            }
        });
        let elapsed = started.elapsed();
        reopens.retain(|at| at.elapsed() < guard::REOPEN_WINDOW);
        match guard::decide(renderer, code, elapsed, reopens.len() as u32) {
            Action::Nothing => {
                log::info!("window process ended ({}, {:.0}s)", guard::exit_label(code), elapsed.as_secs_f32());
                return;
            }
            Action::RetryGlow => {
                log::warn!("window process ended abnormally ({}, {:.1}s after start) — retrying with OpenGL", guard::exit_label(code), elapsed.as_secs_f32());
                renderer = Renderer::Glow;
                retried = true;
            }
            Action::Reopen => {
                reopens.push(Instant::now());
                log::warn!("window process ended abnormally while in use ({}, {:.0}s after start, renderer {renderer:?}) — reopening ({}/{})", guard::exit_label(code), elapsed.as_secs_f32(), reopens.len(), guard::MAX_REOPENS);
                // 받기·보내기는 Agent가 하므로 끊기지 않는다. 창은 활동 화면으로 다시 연다(보낼 목록은 다시 넣지 않는다).
                page = "activity".to_string();
                files.clear();
            }
            Action::Report => {
                log::error!("window process ended abnormally ({}, {:.1}s after start, renderer {renderer:?})", guard::exit_label(code), elapsed.as_secs_f32());
                if elapsed <= guard::STARTUP {
                    guard::forget(dir); // OpenGL도 시작하지 못했다 — 기억을 지워 다음에는 기본 렌더러부터
                }
                let what = if reopens.is_empty() { "창이 예기치 않게 종료되었습니다" } else { "창이 여러 번 예기치 않게 종료되어 다시 열지 않았습니다" };
                report(dir, &format!("{what}(종료 코드 {}).", guard::exit_label(code)));
                return;
            }
        }
    }
}

fn logs(dir: &Path) -> PathBuf {
    dir.join("logs")
}

fn report(dir: &Path, what: &str) {
    prompt::info(
        "NotchBridge — 창을 열 수 없음",
        &format!(
            "{what}\n\n그래픽 드라이버 문제일 수 있습니다. 그래픽 드라이버를 업데이트한 뒤 다시 열어 보세요.\n파일 받기·보내기(트레이 메뉴)는 계속 쓸 수 있습니다.\n\n로그: {}",
            logs(dir).display()
        ),
    );
}

fn probe_once(dir: &Path, renderer: Renderer) -> Result<String, String> {
    guard::clear_probe(dir);
    let mut child = command("devices", &[], renderer, true).and_then(|mut c| c.spawn()).map_err(|e| format!("시작 실패 — {e}"))?;
    let started = Instant::now();
    let code = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status.code(),
            Ok(None) if started.elapsed() > PROBE_LIMIT => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(format!("{}초 안에 화면을 그리지 못함", PROBE_LIMIT.as_secs()));
            }
            Ok(None) => std::thread::sleep(POLL),
            Err(e) => return Err(format!("확인 실패 — {e}")),
        }
    };
    match (code, guard::read_probe(dir)) {
        (Some(0), Some(detail)) => Ok(detail),
        (Some(0), None) => Err("화면을 그렸다는 기록이 없음".into()),
        (code, _) => Err(format!("종료 코드 {}", guard::exit_label(code))),
    }
}

/// 자가 진단: 창 프로세스를 실제로 띄워 첫 화면을 그리게 해 본다(잠깐 창이 나타났다 사라진다).
/// 기본 렌더러가 안 되면 OpenGL도 해 본다 — 둘 중 하나로 열리면 통과(어느 쪽으로 열리는지 적는다).
pub fn probe_check(dir: &Path) -> Check {
    let first = guard::preferred(dir);
    let primary = probe_once(dir, first);
    let (ok, detail) = match (&primary, first) {
        (Ok(detail), _) => (true, detail.clone()),
        (Err(why), Renderer::Wgpu) => match probe_once(dir, Renderer::Glow) {
            Ok(detail) => (true, format!("{detail} — 기본 렌더러는 실패({why}), OpenGL로 열림")),
            Err(glow) => (false, format!("창을 열 수 없음 — 기본 렌더러: {why} / OpenGL: {glow} · 로그 {}", logs(dir).display())),
        },
        (Err(why), Renderer::Glow) => (false, format!("창을 열 수 없음 — OpenGL: {why} · 로그 {}", logs(dir).display())),
    };
    guard::clear_probe(dir);
    log::info!("window probe: {} — {detail}", if ok { "ok" } else { "failed" });
    Check { name: CHECK_NAME, ok, detail }
}

/// 창 안에서 돌린 자가 진단: 창은 이미 그려지고 있다.
pub fn open_check(graphics: &str) -> Check {
    Check { name: CHECK_NAME, ok: true, detail: format!("{graphics} — 지금 열려 있음") }
}
