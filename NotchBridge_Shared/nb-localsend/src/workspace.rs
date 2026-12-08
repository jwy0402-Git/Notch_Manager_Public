//! Connected Workspace(v0.1.4 B1) — 태블릿이 이 PC를 다루는 길: Control Deck(앱 열기 · 단축키 · 미디어 · 시스템 · 상태).
//!
//! 회사 PC는 들어오는 연결이 막혀 있으므로(보안 프로그램의 방화벽) 가져가기(pull)와 같은 방향을 쓴다:
//! **이 PC가 신뢰한 태블릿에 먼저 접속해**(서버 지문 고정 mTLS, 나가는 연결만) 태블릿이 쌓아 둔 요청을 받아 가고(`host/next`, 길게 기다림),
//! 여기서 처리한 답을 돌려준다(`host/reply`). 요청의 모양은 Mac이 직접 받는 것과 같은 경로·본문이다 — 태블릿은 호스트가 Mac인지 PC인지에 따라
//! 길만 바꾼다. 계약: `NotchBridge_Shared/contracts/deck.json`, Mac은 `BridgeWorkspace.swift`·`BridgeDeck.swift`.
//!
//! 권한: 신뢰와 별개로 기기마다 "작업 공간 허용"을 둔다(기본 꺼짐). 허용이 없으면 상태 조회와 허용 요청만 된다.
//! 실행하는 것은 다섯 종류뿐이다 — 셸 명령·스크립트·파일 경로는 종류에 없다.

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};

use crate::service::Service;
use crate::Error;

pub const PATH: &str = "/api/notchbridge/v1/workspace";
pub const ACCESS_PATH: &str = "/api/notchbridge/v1/workspace/access";
pub const DECK_PATH: &str = "/api/notchbridge/v1/workspace/deck";
pub const DECK_STATS_PATH: &str = "/api/notchbridge/v1/workspace/deck/stats";
pub const DECK_RUN_PATH: &str = "/api/notchbridge/v1/workspace/deck/run";
pub const DECK_ICON_PREFIX: &str = "/api/notchbridge/v1/workspace/deck/icon/";
/// 태블릿의 서버에 있는 경로 — 이 PC가 요청을 받아 가고 답을 돌려준다.
pub const HOST_NEXT_PATH: &str = "/api/notchbridge/v1/workspace/host/next";
pub const HOST_REPLY_PATH: &str = "/api/notchbridge/v1/workspace/host/reply";
/// 태블릿이 요청을 쥐고 기다리는 시간(초) — 그동안 요청이 생기면 바로 답한다.
pub const HOST_WAIT_SECS: u64 = 25;
pub const MAX_URL_LENGTH: usize = 2048;

// ── 동작 ────────────────────────────────────────────────────────────────────

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeckAction {
    pub kind: String,
    pub target: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MediaKey {
    PlayPause,
    Next,
    Previous,
    VolumeUp,
    VolumeDown,
    Mute,
}

impl MediaKey {
    pub const ALL: [(&'static str, MediaKey); 6] = [
        ("playPause", MediaKey::PlayPause),
        ("next", MediaKey::Next),
        ("previous", MediaKey::Previous),
        ("volumeUp", MediaKey::VolumeUp),
        ("volumeDown", MediaKey::VolumeDown),
        ("mute", MediaKey::Mute),
    ];
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SystemAction {
    LockScreen,
    SleepDisplay,
}

impl SystemAction {
    pub const ALL: [(&'static str, SystemAction); 2] = [("lockScreen", SystemAction::LockScreen), ("sleepDisplay", SystemAction::SleepDisplay)];
}

/// 단축키 하나: 보조 키들 + 키 하나. 표기는 소문자, "+"로 잇고, 보조 키는 ctrl · alt · shift · meta 순서(meta = Windows의 ⊞, Mac의 ⌘).
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Chord {
    pub control: bool,
    pub alt: bool,
    pub shift: bool,
    pub meta: bool,
    pub key: String,
}

const NAMED_KEYS: [&str; 25] = [
    "enter", "tab", "space", "escape", "backspace", "delete", "up", "down", "left", "right", "home", "end", "pageup", "pagedown", "minus", "equal", "comma", "period",
    "slash", "semicolon", "quote", "bracketleft", "bracketright", "backslash", "grave",
];

impl Chord {
    pub fn is_key(name: &str) -> bool {
        if NAMED_KEYS.contains(&name) {
            return true;
        }
        let bytes = name.as_bytes();
        if bytes.len() == 1 {
            return bytes[0].is_ascii_lowercase() || bytes[0].is_ascii_digit();
        }
        match name.strip_prefix('f').and_then(|n| n.parse::<u32>().ok().map(|v| (n, v))) {
            Some((digits, n)) => n.to_string() == digits && (1..=24).contains(&n),
            None => false,
        }
    }

    /// 사람이 적은 표기("Ctrl + Alt + Delete")를 읽는다. 키가 없거나 둘이거나, 보조 키가 겹치거나, 모르는 이름이면 None.
    pub fn parse(text: &str) -> Option<Chord> {
        let mut chord = Chord::default();
        for raw in text.split('+') {
            let token = raw.trim().to_lowercase();
            let slot = match token.as_str() {
                "ctrl" | "control" => &mut chord.control,
                "alt" | "option" | "opt" => &mut chord.alt,
                "shift" => &mut chord.shift,
                "meta" | "cmd" | "command" | "win" | "super" => &mut chord.meta,
                _ => {
                    if !chord.key.is_empty() || !Chord::is_key(&token) {
                        return None;
                    }
                    chord.key = token;
                    continue;
                }
            };
            if *slot {
                return None;
            }
            *slot = true;
        }
        (!chord.key.is_empty()).then_some(chord)
    }

    pub fn canonical(&self) -> String {
        let mut parts: Vec<&str> = Vec::new();
        if self.control {
            parts.push("ctrl");
        }
        if self.alt {
            parts.push("alt");
        }
        if self.shift {
            parts.push("shift");
        }
        if self.meta {
            parts.push("meta");
        }
        parts.push(&self.key);
        parts.join("+")
    }
}

/// 읽어 낸 동작 — 호스트는 이 다섯 가지만 실행한다.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DeckCommand {
    App(String),
    Url(String),
    Keys(Chord),
    Media(MediaKey),
    System(SystemAction),
}

impl DeckCommand {
    pub fn parse(action: &DeckAction) -> Option<DeckCommand> {
        let target = action.target.as_str();
        match action.kind.as_str() {
            // 앱의 식별자(호스트가 목록에서 준 것) — 경로가 아니다. 목록에 있는지는 실행 전에 확인한다.
            "app" => (!target.is_empty() && target.chars().count() <= 255 && !target.contains('/') && !target.contains('\\') && !target.contains("..")).then(|| DeckCommand::App(target.to_string())),
            "url" => valid_url(target).then(|| DeckCommand::Url(target.to_string())),
            "keys" => Chord::parse(target).map(DeckCommand::Keys),
            "media" => MediaKey::ALL.iter().find(|(n, _)| *n == target).map(|(_, k)| DeckCommand::Media(*k)),
            "system" => SystemAction::ALL.iter().find(|(n, _)| *n == target).map(|(_, a)| DeckCommand::System(*a)),
            _ => None,
        }
    }
}

/// http·https 주소만(호스트가 있어야 한다). 공백·제어 문자·따옴표가 있으면 받지 않는다 — 그대로 운영체제에 넘기기 때문이다.
fn valid_url(target: &str) -> bool {
    if target.len() > MAX_URL_LENGTH || target.chars().any(|c| c.is_whitespace() || c.is_control() || c == '"' || c == '\'' || c == '`') {
        return false;
    }
    let lower = target.to_ascii_lowercase();
    let rest = match lower.strip_prefix("https://").or_else(|| lower.strip_prefix("http://")) {
        Some(r) => r,
        None => return false,
    };
    let host = rest.split(['/', '?', '#']).next().unwrap_or("");
    !host.is_empty()
}

// ── 목록 · 상태 ─────────────────────────────────────────────────────────────

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeckApp {
    pub id: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub running: Option<bool>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeckCatalog {
    pub version: u32,
    pub platform: String,
    pub host_alias: String,
    pub apps: Vec<DeckApp>,
    pub media: Vec<String>,
    pub system: Vec<String>,
    pub keys: bool,
}

/// 상태 위젯의 값. 알 수 없는 값은 뺀다.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeckStats {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cpu: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub memory_used: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub memory_total: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub disk_free: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub disk_total: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub battery: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub charging: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub uptime_seconds: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub front_app: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeckRunResult {
    pub ok: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

impl DeckRunResult {
    pub fn ok() -> Self {
        Self { ok: true, message: None }
    }
    pub fn failed(message: impl Into<String>) -> Self {
        Self { ok: false, message: Some(message.into()) }
    }
}

/// 실행하는 쪽(플랫폼) — 엔진은 읽고 확인만 한다.
pub trait DeckHost: Send + Sync {
    fn apps(&self) -> Vec<DeckApp>;
    fn keys_available(&self) -> bool;
    fn stats(&self) -> DeckStats;
    /// 앱 아이콘(PNG). 없으면 None.
    fn icon(&self, app_id: &str) -> Option<Vec<u8>>;
    fn run(&self, command: &DeckCommand, from: &str) -> DeckRunResult;
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceStatus {
    pub version: u32,
    pub platform: String,
    pub host_alias: String,
    pub granted: bool,
    pub pending: bool,
    pub usb: bool,
    pub display: bool,
    pub display_active: bool,
    pub deck: bool,
}

// ── 요청 · 답(가져가는 길) ──────────────────────────────────────────────────

/// 태블릿이 이 PC에 시키는 요청 하나 — Mac이 직접 받는 HTTP 요청과 같은 모양.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HostRequest {
    pub id: String,
    pub method: String,
    pub path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub body: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct HostRequests {
    #[serde(default)]
    pub requests: Vec<HostRequest>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HostReply {
    pub id: String,
    pub status: u16,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub content_type: Option<String>,
    /// 글자인 본문(JSON).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub body: Option<String>,
    /// 글자가 아닌 본문(아이콘 PNG) — 16진수.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub body_hex: Option<String>,
}

impl HostReply {
    fn status(id: &str, status: u16) -> Self {
        Self { id: id.to_string(), status, content_type: None, body: None, body_hex: None }
    }
    fn json(id: &str, value: &impl Serialize) -> Self {
        Self { id: id.to_string(), status: 200, content_type: Some("application/json; charset=utf-8".into()), body: Some(serde_json::to_string(value).unwrap_or_else(|_| "{}".into())), body_hex: None }
    }
}

/// 작업 공간의 상태(메모리) — 허용 요청 대기와 실행자.
#[derive(Default)]
pub struct Workspace {
    deck: Mutex<Option<Arc<dyn DeckHost>>>,
    pending: Mutex<HashSet<String>>,
    pub(crate) displays: crate::display::Displays,
}

impl Workspace {
    pub fn set_deck_host(&self, host: Option<Arc<dyn DeckHost>>) {
        *self.deck.lock().unwrap() = host;
    }
    fn deck(&self) -> Option<Arc<dyn DeckHost>> {
        self.deck.lock().unwrap().clone()
    }
    /// 허용을 기다리는 기기들(화면의 "요청함" 표시).
    pub fn pending(&self) -> Vec<String> {
        let mut list: Vec<String> = self.pending.lock().unwrap().iter().cloned().collect();
        list.sort();
        list
    }
}

impl Service {
    pub fn workspace(&self) -> &Workspace {
        &self.inner.workspace
    }

    /// 작업 공간 허용을 켜고 끈다(사용자가 이 PC의 기기 목록에서). 기다리던 요청도 함께 끝난다.
    pub fn set_workspace_access(&self, fingerprint: &str, allowed: bool) {
        self.inner.trust.set_workspace(fingerprint, allowed);
        if !allowed {
            // 허용을 끄면 보내던 화면도 끝난다.
            self.inner.workspace.displays.stop(Some(&fingerprint.to_ascii_uppercase()));
        }
        self.inner.workspace.pending.lock().unwrap().remove(&fingerprint.to_ascii_uppercase());
        self.inner.publish();
    }

    /// 요청 하나를 처리한다. `fingerprint`는 그 요청을 쌓아 둔 태블릿(이 PC가 지문을 고정해 접속한 서버)이다.
    pub fn workspace_handle(&self, fingerprint: &str, request: &HostRequest) -> HostReply {
        let fp = fingerprint.to_ascii_uppercase();
        let id = request.id.as_str();
        if !self.inner.trust.is_trusted(&fp) {
            return HostReply::status(id, 403);
        }
        let ws = &self.inner.workspace;
        let granted = self.inner.trust.allows_workspace(&fp);
        let alias = self.inner.config.lock().unwrap().alias.clone();
        let status = |pending: bool| WorkspaceStatus {
            version: 1,
            platform: "windows".into(),
            host_alias: alias.clone(),
            granted,
            pending,
            usb: false,
            display: ws.displays.available(),
            display_active: ws.displays.active_fingerprint().is_some(),
            deck: ws.deck().is_some(),
        };
        let path = request.path.split('?').next().unwrap_or("");
        match (request.method.as_str(), path) {
            ("GET", PATH) => HostReply::json(id, &status(!granted && ws.pending.lock().unwrap().contains(&fp))),
            ("POST", ACCESS_PATH) => {
                if !granted && ws.pending.lock().unwrap().insert(fp.clone()) {
                    // 화면에 "요청함"으로 보인다 — 켜는 것은 사용자다.
                    self.inner.publish();
                }
                HostReply::json(id, &status(!granted))
            }
            ("POST", crate::display::DISPLAY_PATH) => {
                if !granted {
                    return HostReply::status(id, 403);
                }
                let Some(wanted) = request.body.as_deref().and_then(|b| serde_json::from_str::<crate::display::DisplayRequest>(b).ok()) else { return HostReply::status(id, 400) };
                match ws.displays.start(&fp, &wanted) {
                    crate::display::StartOutcome::Offer(offer) => HostReply::json(id, &offer),
                    crate::display::StartOutcome::Busy => HostReply::status(id, 409),
                    crate::display::StartOutcome::Unavailable => HostReply::status(id, 503),
                    crate::display::StartOutcome::Failed(reason) => {
                        log::warn!("[NotchBridge] display not started: {reason}");
                        HostReply::status(id, 503)
                    }
                }
            }
            ("DELETE", crate::display::DISPLAY_PATH) => {
                ws.displays.stop(Some(&fp));
                self.inner.publish();
                HostReply::json(id, &serde_json::json!({}))
            }
            _ if path == DECK_PATH || path.starts_with("/api/notchbridge/v1/workspace/deck/") => {
                if !granted {
                    return HostReply::status(id, 403);
                }
                let Some(host) = ws.deck() else { return HostReply::status(id, 503) };
                self.deck_handle(&*host, &fp, &alias, request, path)
            }
            _ => HostReply::status(id, 404),
        }
    }

    fn deck_handle(&self, host: &dyn DeckHost, fp: &str, alias: &str, request: &HostRequest, path: &str) -> HostReply {
        let id = request.id.as_str();
        match (request.method.as_str(), path) {
            ("GET", DECK_PATH) => HostReply::json(
                id,
                &DeckCatalog {
                    version: 1,
                    platform: "windows".into(),
                    host_alias: alias.to_string(),
                    apps: host.apps(),
                    media: MediaKey::ALL.iter().map(|(n, _)| n.to_string()).collect(),
                    system: SystemAction::ALL.iter().map(|(n, _)| n.to_string()).collect(),
                    keys: host.keys_available(),
                },
            ),
            ("GET", DECK_STATS_PATH) => HostReply::json(id, &host.stats()),
            ("POST", DECK_RUN_PATH) => {
                let Some(command) = request.body.as_deref().and_then(|b| serde_json::from_str::<DeckAction>(b).ok()).and_then(|a| DeckCommand::parse(&a)) else {
                    return HostReply::status(id, 400);
                };
                // 앱은 이 PC가 내준 목록 안의 것만 연다.
                if let DeckCommand::App(app) = &command
                    && !host.apps().iter().any(|a| &a.id == app)
                {
                    return HostReply::status(id, 404);
                }
                if matches!(command, DeckCommand::Keys(_)) && !host.keys_available() {
                    return HostReply::json(id, &DeckRunResult::failed("이 PC에서 단축키를 보낼 수 없습니다."));
                }
                HostReply::json(id, &host.run(&command, fp))
            }
            ("GET", p) if p.starts_with(DECK_ICON_PREFIX) => {
                let app = percent_decode(&p[DECK_ICON_PREFIX.len()..]);
                let valid = matches!(DeckCommand::parse(&DeckAction { kind: "app".into(), target: app.clone() }), Some(DeckCommand::App(_)));
                match valid.then(|| host.icon(&app)).flatten() {
                    Some(png) => HostReply { id: id.to_string(), status: 200, content_type: Some("image/png".into()), body: None, body_hex: Some(hex::encode(png)) },
                    None => HostReply::status(id, 404),
                }
            }
            _ => HostReply::status(id, 404),
        }
    }

    /// 태블릿 하나에 한 번 묻는다: 쌓인 요청을 받아 처리하고 답을 돌려준다. 받은 요청 수를 돌려준다.
    pub async fn workspace_poll_once(&self, host: &str, port: u16, fingerprint: &str) -> Result<usize, Error> {
        let client = self.client();
        let path = format!("{HOST_NEXT_PATH}?wait={HOST_WAIT_SECS}");
        let r = client.get_path(host, port, fingerprint, &path, Duration::from_secs(HOST_WAIT_SECS + 10)).await?;
        if r.status != 200 {
            return Err(Error::Rejected { code: crate::client::error_for_status(r.status).unwrap_or("CONNECTION_REJECTED"), status: r.status });
        }
        let batch: HostRequests = serde_json::from_slice(&r.body).map_err(|_| Error::Protocol("workspace requests".into()))?;
        let count = batch.requests.len();
        for request in batch.requests {
            // 실행(앱 열기·목록 훑기)은 잠깐 막을 수 있다 — 런타임을 붙잡지 않는다.
            let (service, fp, req) = (self.clone(), fingerprint.to_string(), request.clone());
            let reply = tokio::task::spawn_blocking(move || service.workspace_handle(&fp, &req)).await.unwrap_or_else(|_| HostReply::status(&request.id, 500));
            if let Err(e) = client.post_json_path(host, port, fingerprint, HOST_REPLY_PATH, &reply, Duration::from_secs(8)).await {
                log::debug!("[NotchBridge] workspace reply not delivered: {e}");
                self.displays().stop(Some(&fingerprint.to_ascii_uppercase()));
            }
            // 화면 요청에 답했으면 이제 이 PC가 흐름을 연다(같은 주소로).
            self.spawn_display_stream(host, port, fingerprint);
        }
        Ok(count)
    }

    /// 신뢰한 Android 기기마다 요청을 받아 가는 일을 켠다. 닿지 않거나 작업 공간을 모르는 기기(이전 앱)는 드물게 다시 찾는다.
    /// 서비스가 멈추면(`port()`가 None) 함께 끝난다.
    pub fn spawn_workspace_poller(&self) -> tokio::task::JoinHandle<()> {
        let service = self.clone();
        tokio::spawn(async move {
            let in_flight: Arc<Mutex<HashSet<String>>> = Arc::default();
            let next_at: Arc<Mutex<HashMap<String, Instant>>> = Arc::default();
            loop {
                if service.port().is_none() {
                    break;
                }
                let targets: Vec<String> = service
                    .trust_store()
                    .all()
                    .into_iter()
                    .filter(|d| d.is_trusted() && d.platform.as_deref() == Some("android"))
                    .map(|d| d.fingerprint.to_ascii_uppercase())
                    .collect();
                for fp in targets {
                    // 파일 가져가기가 최근에 닿은 기기만(그 길로 간다) — 꺼진 휴대폰을 따로 찾아다니지 않는다.
                    if service.pull_contact(&fp).is_none_or(|(age, _)| age > Duration::from_secs(90)) {
                        continue;
                    }
                    if next_at.lock().unwrap().get(&fp).is_some_and(|t| Instant::now() < *t) || !in_flight.lock().unwrap().insert(fp.clone()) {
                        continue;
                    }
                    let (service, in_flight, next_at) = (service.clone(), in_flight.clone(), next_at.clone());
                    tokio::spawn(async move {
                        // 닿는 동안은 쉬지 않고 이어서 묻는다(태블릿이 요청을 쥐고 기다리므로 바쁘게 돌지 않는다).
                        loop {
                            let mut backoff = None;
                            let mut reached = false;
                            for ep in service.endpoints_for(&fp).into_iter().filter(|e| crate::service::is_lan_route(&e.route)) {
                                match service.workspace_poll_once(&ep.host, ep.port, &fp).await {
                                    Ok(_) => {
                                        reached = true;
                                        break;
                                    }
                                    // 작업 공간을 모르는 앱(v0.1.3 이하)·신뢰하지 않음 — 한동안 묻지 않는다.
                                    Err(Error::Rejected { status: 404, .. }) => backoff = Some(Duration::from_secs(300)),
                                    Err(Error::Rejected { status: 403, .. }) => backoff = Some(Duration::from_secs(60)),
                                    Err(_) => {}
                                }
                            }
                            if !reached || service.port().is_none() {
                                next_at.lock().unwrap().insert(fp.clone(), Instant::now() + backoff.unwrap_or(Duration::from_secs(5)));
                                break;
                            }
                        }
                        in_flight.lock().unwrap().remove(&fp);
                    });
                }
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
        })
    }
}

fn percent_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() && text.is_char_boundary(i + 1) && text.is_char_boundary(i + 3) {
            if let Ok(v) = u8::from_str_radix(&text[i + 1..i + 3], 16) {
                out.push(v);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}
