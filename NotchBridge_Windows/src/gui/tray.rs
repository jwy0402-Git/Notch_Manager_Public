//! 트레이 Agent — 메인 스레드는 winit 이벤트 루프(트레이 아이콘의 Win32 메시지 처리), 코어·IPC는 tokio 작업 스레드.
//! 창은 따로 띄우는 프로세스(`--window`)다 — GPU·렌더러 문제로 창이 실패해도 Agent(수신·전송)는 계속 돈다.

use std::path::PathBuf;
use std::sync::{Arc, OnceLock, Weak};

use nb_localsend::service::Decision;
use notchbridge_windows::agent::{describe_incoming, Agent, Hooks};
use notchbridge_windows::core::{ConnectionState, CoreOptions};
use notchbridge_windows::enroll::EnrollView;
use notchbridge_windows::store::Store;
use notchbridge_windows::view::UiState;
use tray_icon::menu::{Menu, MenuEvent, MenuId, MenuItem, PredefinedMenuItem};
use tray_icon::{Icon, TrayIcon, TrayIconBuilder, TrayIconEvent};
use winit::application::ApplicationHandler;
use winit::event::{StartCause, WindowEvent};
use winit::event_loop::{ActiveEventLoop, ControlFlow, EventLoop, EventLoopProxy};
use winit::window::WindowId;

use super::icon::{self, Tone};
use super::{labels, launcher, notify, prompt};

enum UserEvent {
    Menu(MenuId),
    TrayDoubleClick,
    State(Box<UiState>),
    Quit,
}

struct Items {
    status: MenuItem,
    open: MenuItem,
    send: MenuItem,
    text: MenuItem,
    folder: MenuItem,
    history: MenuItem,
    reconnect: MenuItem,
    pair: MenuItem,
    settings: MenuItem,
    selftest: MenuItem,
    /// 실행 중인 Agent의 버전·빌드(v0.1.3 B5) — 누르면 릴리스 노트(B6).
    version: MenuItem,
    quit: MenuItem,
}

struct TrayApp {
    agent: Arc<Agent>,
    runtime: tokio::runtime::Handle,
    tray: Option<TrayIcon>,
    items: Option<Items>,
    tone: Tone,
}

fn summary(state: &UiState) -> (Tone, String) {
    let transferring = state.peers.iter().any(|p| p.state == ConnectionState::Transferring);
    let connected: Vec<_> = state.peers.iter().filter(|p| matches!(p.state, ConnectionState::Connected | ConnectionState::Transferring)).collect();
    let tone = if state.pending.is_some() {
        Tone::Attention
    } else if transferring {
        Tone::Transferring
    } else if !connected.is_empty() {
        Tone::Connected
    } else {
        Tone::Idle
    };
    // 개인용 설치(Addendum §6.1): "MacBook Pro — 연결됨 / 연결할 수 없음". 확인한 연결만 "연결됨".
    if let Some(t) = &state.target {
        let peer = state.peers.iter().find(|p| p.fingerprint.eq_ignore_ascii_case(&t.fingerprint));
        let is_connected = peer.is_some_and(|p| matches!(p.state, ConnectionState::Connected | ConnectionState::Transferring));
        let status = match &state.enrollment {
            EnrollView::Enrolled { .. } if is_connected => "연결됨".to_string(),
            EnrollView::Enrolled { .. } => "연결할 수 없음".to_string(),
            EnrollView::AwaitingMac { .. } => "Mac 승인 대기".to_string(),
            EnrollView::Searching { .. } | EnrollView::NotProvisioned => "찾는 중…".to_string(),
            EnrollView::Failed { .. } => "연결할 수 없음".to_string(),
        };
        let tone = if tone == Tone::Idle && matches!(state.enrollment, EnrollView::AwaitingMac { .. }) { Tone::Attention } else { tone };
        return (tone, format!("{} — {status}", t.alias));
    }
    let line = match connected.first() {
        Some(p) => format!("{} · {} · {}", p.alias, labels::connection(p.state), labels::path(&p.path)),
        None if state.peers.is_empty() => "등록한 Mac 없음".to_string(),
        None => format!("{} · 오프라인", state.peers[0].alias),
    };
    (tone, line)
}

impl TrayApp {
    fn build_tray(&mut self) {
        let items = Items {
            status: MenuItem::new("NotchBridge 시작 중…", false, None),
            open: MenuItem::new("NotchBridge 열기", true, None),
            send: MenuItem::new("파일 보내기…", true, None),
            text: MenuItem::new("텍스트 보내기…", true, None),
            folder: MenuItem::new("받은 파일", true, None),
            history: MenuItem::new("활동(전송 기록·받은 텍스트)", true, None),
            reconnect: MenuItem::new("다시 연결", true, None),
            pair: MenuItem::new("기기 등록·신뢰…", true, None),
            settings: MenuItem::new("설정…", true, None),
            selftest: MenuItem::new("자가 진단", true, None),
            version: MenuItem::new(format!("NotchBridge {} · 릴리스 노트", notchbridge_windows::version_label()), true, None),
            quit: MenuItem::new("종료", true, None),
        };
        let menu = Menu::new();
        let separator = PredefinedMenuItem::separator();
        let _ = menu.append_items(&[
            &items.status,
            &separator,
            &items.open,
            &items.send,
            &items.text,
            &items.folder,
            &items.history,
            &PredefinedMenuItem::separator(),
            &items.reconnect,
            &items.pair,
            &items.settings,
            &items.selftest,
            &PredefinedMenuItem::separator(),
            &items.version,
            &items.quit,
        ]);
        let icon = Icon::from_rgba(icon::rgba(32, Tone::Idle), 32, 32).expect("icon");
        match TrayIconBuilder::new().with_menu(Box::new(menu)).with_tooltip(format!("NotchBridge {}", notchbridge_windows::version_label())).with_icon(icon).build() {
            Ok(tray) => self.tray = Some(tray),
            Err(e) => log::error!("tray icon failed: {e}"),
        }
        self.items = Some(items);
        let state = self.agent.state();
        self.apply_state(&state);
    }

    fn apply_state(&mut self, state: &UiState) {
        let (tone, line) = summary(state);
        if let Some(items) = &self.items {
            items.status.set_text(&line);
            // 개인용 설치에는 등록 메뉴 대신 연결 상태 화면을 연다(기기 검색·코드 입력 없음).
            items.pair.set_text(if state.target.is_some() { "연결 상태…" } else { "Mac 등록…" });
        }
        if let Some(tray) = &self.tray {
            let _ = tray.set_tooltip(Some(format!("NotchBridge {} — {line}", notchbridge_windows::version_label())));
            if tone != self.tone {
                if let Ok(icon) = Icon::from_rgba(icon::rgba(32, tone), 32, 32) {
                    let _ = tray.set_icon(Some(icon));
                }
                self.tone = tone;
            }
        }
    }

    fn on_menu(&mut self, id: MenuId, event_loop: &ActiveEventLoop) {
        let Some(items) = &self.items else { return };
        if id == *items.open.id() {
            self.agent.show("devices", &[]);
        } else if id == *items.send.id() {
            let agent = self.agent.clone();
            std::thread::spawn(move || pick_and_send(agent));
        } else if id == *items.folder.id() {
            let dir = self.agent.receive_dir();
            let _ = std::fs::create_dir_all(&dir);
            notchbridge_windows::platform::open_folder(&dir);
        } else if id == *items.text.id() {
            self.agent.show("text", &[]);
        } else if id == *items.history.id() {
            self.agent.show("activity", &[]);
        } else if id == *items.reconnect.id() {
            self.agent.reconnect();
        } else if id == *items.pair.id() {
            self.agent.show("trusted-devices", &[]);
        } else if id == *items.settings.id() {
            self.agent.show("settings", &[]);
        } else if id == *items.version.id() {
            self.agent.show("release-notes", &[]);
        } else if id == *items.selftest.id() {
            let (store, handle) = (self.agent.store.clone(), self.runtime.clone());
            std::thread::spawn(move || {
                let window = launcher::probe_check(store.dir());
                let report = handle.block_on(notchbridge_windows::selftest::run(&store, true, vec![window]));
                let _ = std::fs::write(store.dir().join("selftest.txt"), report.text());
                prompt::info("NotchBridge 자가 진단", &report.text());
            });
        } else if id == *items.quit.id() {
            self.agent.request_quit();
            event_loop.exit();
        }
    }
}

/// 알림을 띄운다 — 설정에서 껐으면 띄우지 않는다(띄운 것으로 본다: 다른 창으로 대신하지 않는다).
fn toast(store: &Store, title: &str, body: &str, target: notify::Target) -> bool {
    if !store.settings().notifications {
        return true;
    }
    notify::show(title, body, target)
}

/// 트레이 "파일 보내기…": 파일을 고르면 창의 보내기 화면에서 받는 기기를 묻는다(탐색기 "보내기"와 같은 흐름).
fn pick_and_send(agent: Arc<Agent>) {
    let Some(files) = rfd::FileDialog::new().set_title("보낼 파일").pick_files() else { return };
    let paths: Vec<String> = files.iter().map(|p| p.display().to_string()).collect();
    agent.show("send", &paths);
}

impl ApplicationHandler<UserEvent> for TrayApp {
    fn new_events(&mut self, _event_loop: &ActiveEventLoop, cause: StartCause) {
        // macOS·Windows 모두 이벤트 루프가 돈 뒤에 트레이를 만든다.
        if cause == StartCause::Init {
            self.build_tray();
        }
    }

    fn resumed(&mut self, _event_loop: &ActiveEventLoop) {}

    fn window_event(&mut self, _event_loop: &ActiveEventLoop, _id: WindowId, _event: WindowEvent) {}

    fn user_event(&mut self, event_loop: &ActiveEventLoop, event: UserEvent) {
        match event {
            UserEvent::Menu(id) => self.on_menu(id, event_loop),
            UserEvent::TrayDoubleClick => self.agent.show("devices", &[]),
            UserEvent::State(state) => self.apply_state(&state),
            UserEvent::Quit => event_loop.exit(),
        }
    }
}

/// Agent 실행 — 이 함수는 트레이를 끝낼 때까지 돌아오지 않는다. `open_window`: 시작하며 창을 열지.
pub fn run(store: Arc<Store>, open_window: bool) -> anyhow::Result<()> {
    let runtime = tokio::runtime::Builder::new_multi_thread().enable_all().build()?;
    let event_loop = EventLoop::<UserEvent>::with_user_event().build()?;
    event_loop.set_control_flow(ControlFlow::Wait);
    let proxy: EventLoopProxy<UserEvent> = event_loop.create_proxy();
    let weak: Arc<OnceLock<Weak<Agent>>> = Arc::new(OnceLock::new());

    let hooks = {
        let (w1, p1) = (weak.clone(), proxy.clone());
        let (s1, s2, s3, s4, s5) = (store.clone(), store.clone(), store.clone(), store.clone(), store.clone());
        Hooks {
            incoming: Some(Box::new(move |request| {
                let w = w1.clone();
                // 승인 요청 알림(감사 3.3) — 확인 창과 함께 띄운다(자리를 비웠다 돌아와도 알림 센터에 남는다).
                toast(
                    &s1,
                    "받기 요청",
                    &format!("{}에서 파일 {}개 — 60초 안에 받기·거절을 골라 주세요", request.sender_alias, request.files.len()),
                    notify::Target::Home,
                );
                std::thread::spawn(move || {
                    let title = if request.trusted { "NotchBridge — 파일 받기" } else { "NotchBridge — 처음 보는 기기" };
                    let yes = prompt::ask(title, &describe_incoming(&request));
                    if let Some(agent) = w.get().and_then(Weak::upgrade) {
                        let decision = match (yes, request.trusted) {
                            (false, _) => Decision::Reject,
                            (true, true) => Decision::Accept,
                            (true, false) => Decision::TrustAndAccept,
                        };
                        agent.resolve(&request.id, decision); // 60초가 지나 이미 거절됐으면 아무 일도 없다
                    }
                });
            })),
            received: Some(Box::new(|path: PathBuf, from: String| {
                log::info!("received {} from {from}", path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default());
            })),
            // 받기 완료·실패 알림(감사 3.3) — 창을 닫아 둔 동안에도 알린다. 누르면 활동의 그 기록이 열린다.
            received_done: Some(Box::new(move |id: String, peer: String, title: String, ok: bool, error: Option<String>| {
                let target = notify::Target::Activity { kind: 't', id };
                if ok {
                    toast(&s2, "받기 완료", &format!("{peer}에서 받음 — {title}"), target);
                } else {
                    let reason = error.as_deref().map(labels::error).unwrap_or("알 수 없는 오류");
                    toast(&s2, "받지 못했습니다", &format!("{peer} — {title}: {reason}"), target);
                }
            })),
            // 텍스트 도착 알림 — 내용은 싣지 않는다(보낸 기기와 크기만).
            message: Some(Box::new(move |m: nb_localsend::message::MessageSummary| {
                toast(&s3, "텍스트를 받았습니다", &format!("{}에서 받음 · {} · 눌러서 내용 보기", m.peer_alias, notchbridge_windows::view::human_bytes(m.bytes)), notify::Target::Activity { kind: 'm', id: m.id });
            })),
            sent: Some(Box::new(move |peer: String, ok: bool, error: Option<String>| {
                if !ok {
                    let reason = error.as_deref().map(labels::error).unwrap_or("알 수 없는 오류");
                    // 알림으로 알린다(일을 막는 창을 띄우지 않는다). 알림을 쓸 수 없으면 예전처럼 창으로.
                    if !toast(&s4, "보내지 못했습니다", &format!("{peer}: {reason}"), notify::Target::Activity { kind: 't', id: String::new() }) {
                        std::thread::spawn(move || prompt::info("NotchBridge — 보내기 실패", &format!("{peer}에 보내지 못했습니다: {reason}")));
                    }
                }
            })),
            open_window: Some(Box::new({
                let dir = store.dir().to_path_buf();
                move |page: &str, files: &[String]| launcher::open(&dir, page, files)
            })),
            state: Some(Box::new(move |state: &UiState| {
                let _ = p1.send_event(UserEvent::State(Box::new(state.clone())));
            })),
            respawn: None,
            // 기기 연결·해제(v0.1.3 B13) — Mac 노치 섬광과 같은 규칙. 알림 설정을 끄면 띄우지 않는다.
            presence: Some(Box::new(move |title: String, body: String| {
                toast(&s5, &title, &body, notify::Target::Home);
            })),
        }
    };

    let running = runtime.block_on(Agent::start(store, CoreOptions::default(), hooks))?;
    let _ = weak.set(Arc::downgrade(&running.agent));
    let menu_proxy = proxy.clone();
    MenuEvent::set_event_handler(Some(move |e: MenuEvent| {
        let _ = menu_proxy.send_event(UserEvent::Menu(e.id));
    }));
    let tray_proxy = proxy.clone();
    TrayIconEvent::set_event_handler(Some(move |e: TrayIconEvent| {
        if let TrayIconEvent::DoubleClick { .. } = e {
            let _ = tray_proxy.send_event(UserEvent::TrayDoubleClick);
        }
    }));
    let quit = running.quit.clone();
    let quit_proxy = proxy.clone();
    runtime.spawn(async move {
        quit.notified().await;
        let _ = quit_proxy.send_event(UserEvent::Quit);
    });
    if open_window {
        running.agent.show("devices", &[]);
    }
    let mut app = TrayApp { agent: running.agent.clone(), runtime: runtime.handle().clone(), tray: None, items: None, tone: Tone::Idle };
    event_loop.run_app(&mut app)?;
    // 끝: 트레이를 없애고 코어를 멈춘다(ipc.json은 Server drop에서 지운다).
    app.tray = None;
    running.agent.core.service.stop();
    drop(running);
    runtime.shutdown_timeout(std::time::Duration::from_secs(2));
    log::info!("agent stopped");
    Ok(())
}
