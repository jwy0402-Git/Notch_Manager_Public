//! 창 프로세스(`NotchBridge.exe --window`) — Agent의 IPC 클라이언트. 수신·전송은 Agent가 하고, 창은 보여 주고 명령만 보낸다.
//! 렌더러: wgpu(Windows에서는 DX12만)를 먼저 쓰고, 그래픽 초기화가 실패하면 `--glow`(OpenGL)로 다시 띄운다(같은 프로세스에서
//! 이벤트 루프를 다시 만들 수 없어서). 드라이버 안에서 프로세스가 죽는 경우는 Agent(`launcher`)가 보고 다시 띄운다.

use std::path::PathBuf;
use std::sync::{mpsc, Arc};
use std::time::{Duration, Instant};

use eframe::egui;
use notchbridge_windows::dashboard::NavItem;
use notchbridge_windows::ipc::{Command, SettingsReply};
use notchbridge_windows::platform;
use notchbridge_windows::store::Settings;
use notchbridge_windows::view::UiState;
use notchbridge_windows::window_guard as guard;

use super::bridge::{self, Outbox, Tag, ToUi};
use super::icon::{self, Tone};
use super::theme::{self, Tokens};
use super::{fonts, hc, labels, prompt};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Page {
    /// 사이드바 화면(v0.1.3 B11: 홈 · 활동 · 기기 · 설정).
    Nav(NavItem),
    /// 보내기(파일·폴더·텍스트) — 사이드바 항목이 아니다. 홈의 버튼·탐색기 "보내기"·끌어다 놓기로 연다.
    Send,
    /// 버전 표기를 누르면 여는 이 빌드의 릴리스 노트(v0.1.3 B6).
    ReleaseNotes,
}

impl Page {
    pub const HOME: Page = Page::Nav(NavItem::Home);
    pub const ACTIVITY: Page = Page::Nav(NavItem::Activity);
    pub const DEVICES: Page = Page::Nav(NavItem::Devices);
    pub const SETTINGS: Page = Page::Nav(NavItem::Settings);

    /// 사이드바 항목이 여는 화면 — "보내기"는 보내기 화면이다(v0.1.3 B13 수리).
    pub fn of(item: NavItem) -> Self {
        if item == NavItem::Send { Page::Send } else { Page::Nav(item) }
    }
    pub const SEND: Page = Page::Send;

    /// Agent·트레이·알림이 보내는 화면 이름. 이전 빌드의 이름("history" · "received" · "transfers" · "devices")도 받는다 —
    /// `NavItem::from_name`. "send"·"text"는 보내기 화면이다.
    pub fn from_name(name: &str) -> Self {
        match name {
            "release-notes" => Page::ReleaseNotes,
            "send" | "text" => Page::Send,
            other => Page::Nav(NavItem::from_name(other)),
        }
    }
}

pub struct SettingsForm {
    pub settings: Settings,
    pub server_url: String,
    pub cert_pin: String,
    pub access_key: String,
    pub access_key_set: bool,
    pub autostart: bool,
}

pub enum Confirm {
    Revoke { fingerprint: String, alias: String },
    TrustLan { fingerprint: String, alias: String, short_code: String },
    /// 보낸 원본 정리 확인(사전 판정 결과).
    Cleanup { candidates: Vec<nb_localsend::cleanup::Candidate> },
    /// 기록만 지우기 확인(파일은 그대로). `outgoing`: 보낸 파일 기록이 들어 있으면 원본 정리 근거도 함께 사라진다고 알린다.
    /// `messages`: 함께 지울 텍스트 메시지 기록(v0.1.3 B11).
    RemoveHistory { ids: Vec<String>, messages: Vec<String>, label: String, outgoing: bool },
}

/// 보내기 화면의 종류(v0.1.3 B11).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum SendMode {
    #[default]
    Files,
    Text,
}

impl SendMode {
    /// 창을 처음 띄울 때의 종류 — 트레이 "텍스트 보내기…"(`--window text`)는 텍스트로 연다(v0.1.3 B13 수리).
    pub fn for_page(page: &str) -> Self {
        if page == "text" { SendMode::Text } else { SendMode::Files }
    }
}

pub struct Notice {
    pub text: String,
    pub error: bool,
    pub at: Instant,
}

pub struct WindowApp {
    pub(super) outbox: Outbox,
    inbox: mpsc::Receiver<ToUi>,
    pub(super) dir: PathBuf,
    pub(super) connected: bool,
    pub(super) gone: bool,
    /// Agent가 보낸 상태 — 화면은 참조만 한다(기록 최대 200건을 프레임마다 복사하지 않는다).
    pub(super) state: Arc<UiState>,
    /// 지금 쓰는 디자인 토큰(밝기·고대비·불투명 여부 반영).
    pub(super) tokens: Tokens,
    applied: Option<Tokens>,
    /// 반투명 면을 쓰지 않는다(OpenGL 대체 렌더러).
    opaque: bool,
    /// 시스템 접근성 설정(고대비, 애니메이션 끔)과 마지막 확인 시각.
    access: (bool, bool),
    access_checked: Option<Instant>,
    /// 시험용: 시스템 설정 대신 쓸 고대비 값.
    pub(super) forced_high_contrast: Option<bool>,
    /// 이 프레임에 연결 상태 문장을 만든 횟수(한 번이어야 한다 — 시험이 확인).
    pub(super) summaries: std::cell::Cell<u32>,
    pub(super) page: Page,
    pub(super) files: Vec<String>,
    pub(super) target: Option<String>,
    pub(super) join_code: String,
    pub(super) form: Option<SettingsForm>,
    pub(super) restart_needed: bool,
    pub(super) notice: Option<Notice>,
    pub(super) confirm: Option<Confirm>,
    pub(super) selftest: Option<String>,
    selftest_rx: Option<mpsc::Receiver<String>>,
    /// IP로 추가 입력.
    pub(super) add_host: String,
    pub(super) add_port: String,
    /// 원본 정리로 고른 (기록 id, 파일 순번).
    pub(super) cleanup_selected: std::collections::BTreeSet<(String, usize)>,
    pub(super) cleanup_results: Option<Vec<nb_localsend::cleanup::Outcome>>,
    /// "자세히"를 펼친 기록.
    pub(super) expanded: std::collections::BTreeSet<String>,
    /// 기록 단위 선택(v0.1.3 B5 — 여러 건·모두 선택). 파일 전송 기록 id.
    pub(super) history_selected: std::collections::BTreeSet<String>,
    /// 고른 텍스트 메시지 기록 id(v0.1.3 B11).
    pub(super) message_selected: std::collections::BTreeSet<String>,
    /// 활동 화면의 필터·검색(v0.1.3 B11).
    pub(super) activity_scope: notchbridge_windows::activity::Scope,
    pub(super) activity_kind: notchbridge_windows::activity::KindFilter,
    pub(super) activity_query: String,
    /// 보내기 화면: 파일·폴더 또는 텍스트. 텍스트 초안은 보낼 때까지 그대로 둔다(다듬지 않는다).
    pub(super) send_mode: SendMode,
    pub(super) draft: String,
    /// 읽어 온 메시지 본문(펼쳐 보기). 기록 목록에는 요약만 온다.
    pub(super) bodies: std::collections::HashMap<String, String>,
    pub(super) open_messages: std::collections::BTreeSet<String>,
    /// 전송 속도 측정(실제로 잰 값만 보인다)과 기준 시각.
    pub(super) speed: notchbridge_windows::activity::SpeedMeter,
    pub(super) started: Instant,
    /// 받은 파일이 기록한 위치에 있는지(몇 초마다 다시 본다 — 프레임마다 디스크를 보지 않는다).
    pub(super) presence: std::collections::HashMap<String, (notchbridge_windows::activity::Presence, Instant)>,
    /// 이 PC의 시간대 차이(초) — 활동 목록의 실제 시각.
    pub(super) tz_offset: i64,
    /// 설정 화면: 읽어 온 값(바뀐 것이 있는지 견준다 — 감사 5.6).
    pub(super) form_saved: Option<String>,
    /// 작업 표시줄 진행 표시에 마지막으로 알린 값(바뀔 때만 다시 알린다).
    pub(super) taskbar: Option<(u8, u64)>,
    /// 알림에서 연 기록 — 그 줄로 스크롤한다(한 번).
    pub(super) highlight: Option<String>,
    /// 확인 창이 떠 있는 동안 함께 지울 메시지 기록.
    pub(super) pending_message_removal: Vec<String>,
    /// 다음 프레임에 클립보드로 보낼 글("전체 복사" 응답·받은 글의 오른쪽 클릭 복사).
    pub(super) copy_text: Option<String>,
    /// 클립보드에 쓰는 함수 — 실제로는 운영체제 클립보드, 시험에서는 가짜(사용자 클립보드를 건드리지 않는다).
    pub(super) clipboard: fn(&str) -> Result<(), String>,
    /// 창 좌표 진단(v0.1.3 B13 — Ctrl+Shift+D, 창 모양 변화는 늘 기록).
    pub(super) diag: super::diag::Diag,
    /// 확장 모니터 드라이버(v0.1.4 B1): 설치·제거가 도는 중인가와 그 결과, 가끔 다시 읽는 상태.
    pub(super) vdd: super::settings::VddPanel,
    pub(super) usb: super::settings::UsbPanel,
    /// 텍스트 기록의 지난 상태(창 가장자리 빛 판정 — 처음 받은 목록은 기준만).
    pub(super) message_states: Option<std::collections::HashMap<String, String>>,
    /// 지금 빛나는 창 가장자리(텍스트 받음·보냄·실패, v0.1.3 B13).
    pub(super) edge_glow: Option<(super::glow::GlowKind, Instant)>,
    /// 원본 정리 판정·이동 응답을 기다리는 중(모두 선택이면 원본 SHA-256 재확인 때문에 오래 걸릴 수 있다).
    pub(super) cleanup_busy: bool,
    /// 지금 쓰는 렌더러·그래픽 장치(자가 진단·로그용).
    pub(super) graphics: String,
    /// 창 검사(`--probe`): 남은 화면 수 — 0이 되면 기록을 남기고 닫는다.
    probe_frames: Option<u8>,
}

impl WindowApp {
    fn new(ctx: egui::Context, dir: PathBuf, page: Page, files: Vec<String>, glow: bool) -> Self {
        let (tx, inbox) = mpsc::channel();
        let outbox = bridge::start(dir.clone(), ctx.clone(), tx);
        let mut app = Self::with_channels(outbox, inbox, dir, page, files, glow);
        app.sync_theme(&ctx);
        app
    }

    /// Agent 다리 없이 만든다 — `new`가 다리를 붙이고, 시험은 채널만 쥔다(Agent를 띄우지 않는다).
    pub(super) fn with_channels(outbox: Outbox, inbox: mpsc::Receiver<ToUi>, dir: PathBuf, page: Page, files: Vec<String>, opaque: bool) -> Self {
        Self {
            outbox,
            inbox,
            dir,
            connected: false,
            gone: false,
            state: Arc::new(UiState::default()),
            tokens: Tokens::light(),
            applied: None,
            opaque,
            access: (false, false),
            access_checked: None,
            forced_high_contrast: None,
            summaries: std::cell::Cell::new(0),
            page,
            files,
            target: None,
            join_code: String::new(),
            form: None,
            restart_needed: false,
            notice: None,
            confirm: None,
            selftest: None,
            selftest_rx: None,
            add_host: String::new(),
            add_port: nb_localsend::dto::DEFAULT_PORT.to_string(),
            cleanup_selected: Default::default(),
            cleanup_results: None,
            expanded: Default::default(),
            history_selected: Default::default(),
            message_selected: Default::default(),
            activity_scope: Default::default(),
            activity_kind: Default::default(),
            activity_query: String::new(),
            send_mode: SendMode::default(),
            draft: String::new(),
            bodies: Default::default(),
            open_messages: Default::default(),
            speed: Default::default(),
            started: Instant::now(),
            presence: Default::default(),
            tz_offset: notchbridge_windows::activity::local_offset_secs(),
            form_saved: None,
            taskbar: None,
            copy_text: None,
            clipboard: super::clipboard::copy,
            diag: Default::default(),
            vdd: Default::default(),
            usb: Default::default(),
            message_states: None,
            edge_glow: None,
            highlight: None,
            pending_message_removal: vec![],
            cleanup_busy: false,
            graphics: String::new(),
            probe_frames: None,
        }
    }

    pub(super) fn request(&self, tag: Tag, command: Command) {
        let _ = self.outbox.send((tag, command));
    }

    pub(super) fn notify(&mut self, text: impl Into<String>, error: bool) {
        self.notice = Some(Notice { text: text.into(), error, at: Instant::now() });
    }

    /// 디자인 토큰을 시스템 설정(밝기·고대비·애니메이션)에 맞춘다. 프레임을 그리기 전에 부른다.
    pub(super) fn sync_theme(&mut self, ctx: &egui::Context) {
        if self.access_checked.is_none_or(|at| at.elapsed() > Duration::from_secs(2)) {
            self.access = (hc::high_contrast(), hc::reduce_motion());
            self.access_checked = Some(Instant::now());
        }
        let high_contrast = self.forced_high_contrast.unwrap_or(self.access.0);
        let tokens = Tokens::pick(ctx.theme() == egui::Theme::Dark, high_contrast, self.opaque, self.access.1);
        if self.applied != Some(tokens) {
            theme::apply(ctx, &tokens);
            self.applied = Some(tokens);
        }
        self.tokens = tokens;
    }

    pub(super) fn go(&mut self, page: Page) {
        self.page = page;
        if page == Page::SETTINGS && self.form.is_none() {
            self.request(Tag::SettingsGet, Command::SettingsGet);
        }
    }

    pub(super) fn add_files(&mut self, files: impl IntoIterator<Item = String>) {
        for f in files {
            if !self.files.contains(&f) {
                self.files.push(f);
            }
        }
    }

    pub(super) fn run_selftest(&mut self) {
        let (tx, rx) = mpsc::channel();
        let dir = self.dir.clone();
        let window = super::launcher::open_check(&self.graphics);
        self.selftest = Some("진단 중…".into());
        self.selftest_rx = Some(rx);
        std::thread::spawn(move || {
            let text = match (notchbridge_windows::store::Store::open(dir), tokio::runtime::Builder::new_current_thread().enable_all().build()) {
                (Ok(store), Ok(rt)) => {
                    let report = rt.block_on(notchbridge_windows::selftest::run(&store, true, vec![window]));
                    let _ = std::fs::write(store.dir().join("selftest.txt"), report.text());
                    report.text()
                }
                (Err(e), _) => format!("데이터 폴더를 열 수 없습니다: {e}"),
                (_, Err(e)) => format!("진단 실행 실패: {e}"),
            };
            let _ = tx.send(text);
        });
    }

    fn on_reply(&mut self, tag: Tag, result: Result<serde_json::Value, String>) {
        if matches!(tag, Tag::CleanupPreview | Tag::CleanupExecute) {
            self.cleanup_busy = false;
        }
        match (tag, result) {
            (Tag::Send, Ok(_)) => {
                self.files.clear();
                self.notify("보내기를 시작했습니다 — 진행은 '활동'에서 봅니다.", false);
                self.page = Page::ACTIVITY;
            }
            (Tag::SendText, Ok(_)) => {
                self.draft.clear();
                self.notify("텍스트를 보냈습니다 — 상대가 저장하면 '상대가 받음'으로 바뀝니다.", false);
                self.page = Page::ACTIVITY;
            }
            (Tag::SendText, Err(e)) => self.notify(labels::message_error(&e), true),
            (Tag::MessageCopy, Ok(v)) => {
                // 사용자가 "전체 복사"를 눌렀을 때만 클립보드에 쓴다(자동으로 쓰지 않는다).
                self.copy_text = v["body"].as_str().map(str::to_string);
            }
            (Tag::MessageView, Ok(v)) => {
                if let (Some(id), Some(body)) = (v["id"].as_str(), v["body"].as_str()) {
                    self.bodies.insert(id.to_string(), body.to_string());
                }
            }
            (Tag::RemoveMessages, Ok(v)) => {
                if let Some(ids) = v["removed"].as_array() {
                    for id in ids.iter().filter_map(|x| x.as_str()) {
                        self.message_selected.remove(id);
                        self.bodies.remove(id);
                        self.open_messages.remove(id);
                    }
                }
            }
            (Tag::Send, Err(e)) if e == "choose_device" => self.notify("받을 기기를 고르세요.", true),
            (Tag::ImportConnection, Ok(v)) => {
                let alias = v["alias"].as_str().unwrap_or("Mac");
                self.notify(format!("{alias}의 연결 파일을 불러왔습니다 — NotchBridge가 다시 시작되고 등록을 요청합니다. Mac에서 확인 코드를 보고 승인하세요."), false);
            }
            (Tag::ImportConnection, Err(e)) => self.notify(e, true),
            (Tag::AddDevice, Ok(v)) => {
                let (fingerprint, alias, short_code) = (v["fingerprint"].as_str().unwrap_or_default(), v["alias"].as_str().unwrap_or_default(), v["short_code"].as_str().unwrap_or_default());
                if v["trusted"].as_bool().unwrap_or(false) {
                    self.notify(format!("{alias}은(는) 이미 신뢰한 기기입니다 — 주소를 갱신했습니다."), false);
                    self.request(Tag::Plain, Command::TrustLan { fingerprint: fingerprint.to_string() });
                } else {
                    self.confirm = Some(Confirm::TrustLan { fingerprint: fingerprint.to_string(), alias: alias.to_string(), short_code: short_code.to_string() });
                }
            }
            (Tag::AddDevice, Err(e)) => self.notify(labels::add_device_error(&e), true),
            (Tag::CleanupPreview, Ok(v)) => match serde_json::from_value::<Vec<nb_localsend::cleanup::Candidate>>(v) {
                Ok(candidates) => self.confirm = Some(Confirm::Cleanup { candidates }),
                Err(e) => self.notify(format!("원본 정리 확인 실패: {e}"), true),
            },
            (Tag::CleanupExecute, Ok(v)) => match serde_json::from_value::<Vec<nb_localsend::cleanup::Outcome>>(v) {
                Ok(results) => {
                    let moved = results.iter().filter(|o| o.state == nb_localsend::transfer::CleanupState::Trashed).count();
                    self.notify(format!("원본 {moved}개를 휴지통으로 옮겼습니다{}.", if moved < results.len() { format!(" · {}개는 그대로", results.len() - moved) } else { String::new() }), moved < results.len());
                    self.cleanup_selected.clear();
                    self.history_selected.clear();
                    self.cleanup_results = Some(results);
                }
                Err(e) => self.notify(format!("원본 정리 결과를 읽지 못했습니다: {e}"), true),
            },
            (Tag::RemoveHistory, Ok(v)) => {
                let n = v["removed"].as_array().map(|a| a.len()).unwrap_or(0);
                if let Some(ids) = v["removed"].as_array() {
                    for id in ids.iter().filter_map(|x| x.as_str()) {
                        self.history_selected.remove(id);
                        self.cleanup_selected.retain(|(r, _)| r != id);
                    }
                }
                if n > 0 {
                    self.notify(format!("기록 {n}건을 지웠습니다(파일은 그대로)."), false);
                }
            }
            (Tag::SettingsGet, Ok(v)) => match serde_json::from_value::<SettingsReply>(v) {
                Ok(r) => {
                    let form = SettingsForm {
                        server_url: r.settings.server_url.clone().unwrap_or_default(),
                        cert_pin: r.settings.server_cert_sha256.clone().unwrap_or_default(),
                        settings: r.settings,
                        access_key: String::new(),
                        access_key_set: r.access_key_set,
                        autostart: r.autostart,
                    };
                    self.form_saved = Some(Self::form_key(&form));
                    self.form = Some(form);
                }
                Err(e) => self.notify(format!("설정을 읽지 못했습니다: {e}"), true),
            },
            (Tag::SettingsSet, Ok(v)) => {
                self.restart_needed |= v["restart_required"].as_bool().unwrap_or(false);
                self.notify("설정을 저장했습니다.", false);
                self.form = None;
                self.request(Tag::SettingsGet, Command::SettingsGet);
            }
            (_, Ok(_)) => {}
            (_, Err(e)) => self.notify(format!("실패: {}", labels::error_text(&e)), true),
        }
    }

    fn on_focus(&mut self, ctx: &egui::Context, page: String, files: Vec<String>) {
        if page == "quit" {
            ctx.send_viewport_cmd(egui::ViewportCommand::Close);
            return;
        }
        if !files.is_empty() {
            self.add_files(files);
            self.send_mode = SendMode::Files;
        }
        // 알림에서 왔다: "activity:<t|m>:<id>" — 필터를 풀고 그 기록을 펼친다.
        if let Some(rest) = page.strip_prefix("activity:") {
            let (kind, id) = rest.split_once(':').unwrap_or(("", rest));
            self.activity_scope = Default::default();
            self.activity_kind = Default::default();
            self.activity_query.clear();
            if kind == "m" {
                self.open_messages.insert(id.to_string());
                if !self.bodies.contains_key(id) {
                    self.request(Tag::MessageView, Command::MessageBody { id: id.to_string() });
                }
            }
            self.highlight = Some(id.to_string());
            self.go(Page::ACTIVITY);
        } else {
            if page == "text" {
                self.send_mode = SendMode::Text;
            }
            self.go(Page::from_name(&page));
        }
        ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(false));
        ctx.send_viewport_cmd(egui::ViewportCommand::Focus);
    }

    pub(super) fn pump(&mut self, ctx: &egui::Context) {
        while let Ok(message) = self.inbox.try_recv() {
            match message {
                ToUi::Connected => {
                    self.connected = true;
                    // 고치던 내용이 있으면 버리지 않는다(Agent가 다시 시작해도 — 감사 5.6).
                    if self.page == Page::SETTINGS && !self.settings_dirty() {
                        self.form = None;
                        self.request(Tag::SettingsGet, Command::SettingsGet);
                    }
                }
                ToUi::Disconnected => self.connected = false,
                ToUi::State(state) => {
                    // 텍스트를 받았거나 상대가 저장했으면 창 가장자리를 잠깐 빛낸다(Mac 노치 Glow와 같은 뜻).
                    if let Some(kind) = super::glow::message_event(self.message_states.as_ref(), &state.messages) {
                        self.edge_glow = Some((kind, Instant::now()));
                        ctx.request_repaint();
                    }
                    self.message_states = Some(super::glow::states(&state.messages));
                    self.state = Arc::from(state);
                }
                ToUi::Focus { page, files } => self.on_focus(ctx, page, files),
                ToUi::Reply(tag, result) => self.on_reply(tag, result),
                ToUi::Gone => {
                    self.connected = false;
                    self.gone = true;
                }
            }
        }
        if let Some(rx) = &self.selftest_rx
            && let Ok(text) = rx.try_recv()
        {
            self.selftest = Some(text);
            self.selftest_rx = None;
        }
        if self.notice.as_ref().is_some_and(|n| n.at.elapsed() > Duration::from_secs(8)) {
            self.notice = None;
        }
    }
}

impl WindowApp {
    /// 사용자가 누른 복사를 클립보드에 쓴다. 실제로 들어갔을 때만 "복사했습니다"라고 말한다(v0.1.3 B13 실기 수리).
    pub(super) fn flush_copy(&mut self) {
        let Some(text) = self.copy_text.take() else { return };
        match (self.clipboard)(&text) {
            Ok(()) => self.notify("클립보드에 복사했습니다 — 다른 앱에 붙여넣을 수 있습니다.", false),
            Err(e) => {
                log::warn!("clipboard copy failed: {e}");
                self.notify(format!("클립보드에 복사하지 못했습니다 — 다시 눌러 보세요. ({e})"), true);
            }
        }
    }
}

impl eframe::App for WindowApp {
    fn logic(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.pump(ctx);
        self.sync_theme(ctx);
        self.diag.begin(ctx);
        let mut dropped: Vec<String> = ctx.input(|i| i.raw.dropped_files.iter().map(|f| f.path().display().to_string()).collect());
        // Mac 연결 파일을 끌어 놓으면 보내지 않고 연다(v0.1.3 B13).
        if let Some(index) = dropped.iter().position(|p| is_connection_file(p)) {
            let path = dropped.remove(index);
            self.import_connection_file(path);
            dropped.retain(|p| !is_connection_file(p));
        }
        if !dropped.is_empty() {
            self.add_files(dropped);
            self.send_mode = SendMode::Files;
            self.go(Page::SEND);
        }
        // 창 크기가 안전한 한계를 넘었으면 줄인다(렌더러가 죽기 전에).
        let (inner, scale) = ctx.input(|i| (i.viewport().inner_rect.map(|r| r.size()), i.pixels_per_point()));
        if let Some(size) = inner.and_then(|s| clamped_size(s, scale)) {
            log::warn!("window larger than the safe surface size — shrinking to {}x{}", size.x, size.y);
            ctx.send_viewport_cmd(egui::ViewportCommand::InnerSize(size));
        }
        self.flush_copy();
        // 속도 측정: 진행 중인 전송의 바이트를 잰다. 진행 중이면 1초마다 다시 그린다(남은 시간 갱신).
        let now = self.started.elapsed().as_secs_f64();
        let state = self.state.clone();
        let mut running = false;
        for t in state.transfers.iter().filter(|t| !notchbridge_windows::history_select::settled(t)) {
            running = true;
            self.speed.observe(&t.id, t.done_bytes, now);
        }
        self.speed.retain(|id| state.transfers.iter().any(|t| t.id == id && !notchbridge_windows::history_select::settled(t)));
        if running && !minimized(ctx) {
            ctx.request_repaint_after(Duration::from_secs(1));
        }
        // 알림이 사라지도록 가끔 다시 그린다(이벤트가 없을 때도). 최소화한 동안은 깨우지 않는다.
        if (self.notice.is_some() || self.selftest_rx.is_some()) && !minimized(ctx) {
            ctx.request_repaint_after(Duration::from_millis(500));
        }
    }

    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        // 최소화한 창은 그리지 않는다(상태는 `logic`이 계속 받는다) — 보이지 않는 화면을 전송 진행마다 다시 만들지 않게.
        if minimized(ui.ctx()) {
            return;
        }
        self.draw(ui);
        if let Some((kind, started)) = self.edge_glow
            && !super::glow::paint(ui.ctx(), kind, started, self.access.1)
        {
            self.edge_glow = None;
        }
        self.diag.end(ui.ctx());
        self.probe_step(ui.ctx());
    }

    fn clear_color(&self, _visuals: &egui::Visuals) -> [f32; 4] {
        // 본문은 불투명하다(스왑체인 투명 없음) — 지우는 색도 창 배경 토큰.
        self.tokens.surface.background.to_normalized_gamma_f32()
    }
}

impl WindowApp {
    /// 창 검사: 화면을 몇 번 그린 뒤(첫 화면이 실제로 표시된 뒤) 기록을 남기고 닫는다.
    fn probe_step(&mut self, ctx: &egui::Context) {
        let Some(left) = self.probe_frames else { return };
        if left == 0 {
            guard::write_probe(&self.dir, &self.graphics);
            self.probe_frames = None;
            ctx.send_viewport_cmd(egui::ViewportCommand::Close);
        } else {
            self.probe_frames = Some(left - 1);
            ctx.request_repaint();
        }
    }
}

/// wgpu 백엔드 — Windows에서는 DX12만 쓴다. eframe 기본값은 Vulkan·DX12·GL을 모두 초기화하는데, 오래된 Intel
/// Vulkan 드라이버(igvk64.dll)는 그 초기화 중에 프로세스를 죽인다(B9 실기: Iris Xe 2021 드라이버, 0xC0000005).
/// DX12가 안 되는 PC는 OpenGL 대체 렌더러(`--glow`)로 간다. 진단용으로 `WGPU_BACKEND` 환경 변수는 그대로 따른다.
fn backends(from_env: Option<eframe::wgpu::Backends>, windows: bool) -> Option<eframe::wgpu::Backends> {
    from_env.or(windows.then_some(eframe::wgpu::Backends::DX12))
}

fn wgpu_options() -> eframe::egui_wgpu::WgpuConfiguration {
    let mut setup = eframe::egui_wgpu::WgpuSetupCreateNew::without_display_handle();
    if let Some(b) = backends(eframe::wgpu::Backends::from_env(), cfg!(windows)) {
        setup.instance_descriptor.backends = b;
    }
    eframe::egui_wgpu::WgpuConfiguration { wgpu_setup: eframe::egui_wgpu::WgpuSetup::CreateNew(setup), ..Default::default() }
}

/// 로그·자가 진단에 남길 렌더러와 그래픽 장치.
fn graphics_detail(cc: &eframe::CreationContext<'_>, glow: bool) -> String {
    if glow {
        return "OpenGL(대체 렌더러)".into();
    }
    match cc.wgpu_render_state.as_ref().map(|state| state.adapter.get_info()) {
        Some(info) => {
            let driver = format!("{} {}", info.driver, info.driver_info);
            let driver = driver.trim();
            if driver.is_empty() { format!("{:?} · {}", info.backend, info.name) } else { format!("{:?} · {} · 드라이버 {driver}", info.backend, info.name) }
        }
        None => "wgpu".into(),
    }
}

fn minimized(ctx: &egui::Context) -> bool {
    ctx.input(|i| i.viewport().minimized == Some(true))
}

/// Windows 11 창 배경 효과(Mica) — 제목 표시줄 등 시스템이 그리는 창 틀에 적용된다. 본문은 불투명하게 그리므로
/// 지원하지 않는 Windows(10 등)에서는 아무 일도 없다. 고대비·OpenGL 대체 렌더러에서는 요청하지 않는다.
#[cfg(windows)]
fn apply_backdrop(cc: &eframe::CreationContext<'_>, glow: bool) {
    use winit::platform::windows::{BackdropType, WindowExtWindows};
    if glow || hc::high_contrast() {
        return;
    }
    if let Some(window) = cc.winit_window() {
        window.set_system_backdrop(BackdropType::MainWindow);
    }
}

#[cfg(not(windows))]
fn apply_backdrop(_cc: &eframe::CreationContext<'_>, _glow: bool) {}

/// 창 크기 한계(논리 픽셀).
pub const MIN_WINDOW: [f32; 2] = [560.0, 440.0];
pub const MAX_WINDOW: f32 = 3840.0;
/// 화면 표면의 안전한 최대 한 변(물리 픽셀) — 흔한 최대 텍스처 크기 8192보다 작게.
pub const MAX_SURFACE_PIXELS: f32 = 8000.0;

/// 지금 배율에서 허용할 창 한 변의 최대 길이(논리 픽셀). 배율이 높을수록 줄어든다.
pub fn max_window_side(pixels_per_point: f32) -> f32 {
    (MAX_SURFACE_PIXELS / pixels_per_point.max(0.5)).min(MAX_WINDOW)
}

/// 창이 한계를 넘었으면 줄일 크기(없으면 None). 다른 프로그램이 창 크기를 직접 바꾼 경우(감사 5.1의 32,711px)를 막는다.
pub fn clamped_size(inner: egui::Vec2, pixels_per_point: f32) -> Option<egui::Vec2> {
    let max = max_window_side(pixels_per_point);
    (inner.x > max + 0.5 || inner.y > max + 0.5).then(|| egui::vec2(inner.x.min(max), inner.y.min(max)))
}

fn options(glow: bool) -> eframe::NativeOptions {
    let icon = egui::IconData { rgba: icon::rgba(64, Tone::Connected), width: 64, height: 64 };
    eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_title("NotchBridge")
            .with_inner_size([940.0, 680.0])
            // 최소 크기(감사 5.4)와 최대 크기(감사 5.1): 화면 표면이 그래픽 장치의 최대 텍스처(보통 8192px)를 넘으면
            // 렌더러가 죽는다. 논리 3840은 200% 배율에서도 7680px다. 실제 표면 크기는 `clamp_surface`가 다시 확인한다.
            .with_min_inner_size([MIN_WINDOW[0], MIN_WINDOW[1]])
            .with_max_inner_size([MAX_WINDOW, MAX_WINDOW])
            .with_drag_and_drop(true)
            .with_icon(icon),
        renderer: if glow { eframe::Renderer::Glow } else { eframe::Renderer::Wgpu },
        wgpu_options: wgpu_options(),
        centered: true,
        ..Default::default()
    }
}

/// Mac 연결 파일인가(확장자 .nbconnect).
pub(super) fn is_connection_file(path: &str) -> bool {
    std::path::Path::new(path).extension().is_some_and(|e| e.eq_ignore_ascii_case("nbconnect"))
}

/// 창 실행. 그래픽 초기화 실패 시 OpenGL로 한 번 다시 띄운다. `probe`: 첫 화면을 그리고 끝난다(안내 창·다시 띄우기 없음).
pub fn run(page: &str, files: Vec<String>, glow: bool, probe: bool) -> anyhow::Result<()> {
    let dir = platform::data_dir();
    let (start_page, start_files, start_mode) = (Page::from_name(page), files.clone(), SendMode::for_page(page));
    let result = eframe::run_native(
        "NotchBridge",
        options(glow),
        Box::new(move |cc| {
            let font = fonts::install(&cc.egui_ctx);
            let graphics = graphics_detail(cc, glow);
            log::info!("window started ({graphics}, font {font:?})");
            apply_backdrop(cc, glow);
            let mut app = if probe {
                // 검사 창은 Agent에 붙지 않는다(Agent를 띄우지도, "열린 창"으로 세이지도 않는다).
                let (outbox, _) = tokio::sync::mpsc::unbounded_channel();
                let (_, inbox) = mpsc::channel();
                let mut app = WindowApp::with_channels(outbox, inbox, dir, start_page, start_files, glow);
                app.sync_theme(&cc.egui_ctx);
                app.probe_frames = Some(3);
                app
            } else {
                WindowApp::new(cc.egui_ctx.clone(), dir, start_page, start_files, glow)
            };
            app.graphics = graphics;
            app.send_mode = start_mode;
            Ok(Box::new(app))
        }),
    );
    match result {
        Ok(()) => Ok(()),
        Err(e) if probe => {
            log::warn!("window probe failed ({}): {e}", if glow { "glow" } else { "wgpu" });
            Err(anyhow::anyhow!("window probe failed: {e}"))
        }
        Err(e) if !glow => {
            log::warn!("wgpu renderer failed ({e}) — retrying with OpenGL");
            let exe = std::env::current_exe()?;
            let mut command = std::process::Command::new(exe);
            command.args(["--window", page, "--glow"]);
            if !files.is_empty() {
                command.arg("--files").args(&files);
            }
            command.spawn()?;
            Ok(())
        }
        Err(e) => {
            log::error!("window failed: {e}");
            prompt::info("NotchBridge", &format!("창을 열 수 없습니다(그래픽 초기화 실패): {e}\n트레이 아이콘의 메뉴는 계속 쓸 수 있습니다."));
            // 이미 알렸다 — Agent가 같은 안내를 또 띄우지 않게.
            std::process::exit(guard::EXIT_REPORTED);
        }
    }
}

#[cfg(test)]
mod tests {
    use eframe::wgpu::Backends;

    /// B9: Windows에서는 Vulkan·GL을 초기화하지 않는다(구형 Intel Vulkan 드라이버 크래시). 환경 변수는 그대로 따른다.
    #[test]
    fn windows_uses_dx12_only_unless_overridden() {
        assert_eq!(super::backends(None, true), Some(Backends::DX12));
        assert_eq!(super::backends(Some(Backends::VULKAN), true), Some(Backends::VULKAN));
        assert_eq!(super::backends(None, false), None);
    }
}
