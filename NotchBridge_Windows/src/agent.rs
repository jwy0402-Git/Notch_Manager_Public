//! Agent — 코어 + IPC 서버 + UI 상태. 트레이·창·알림은 바깥(바이너리)이 훅으로 붙인다(여기는 GUI 없이 시험된다).

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use nb_localsend::service::{Decision, IncomingRequest};
use tokio::sync::{broadcast, watch, Notify};

use crate::core::{Core, CoreEvent, CoreOptions};
use crate::ipc::{self, Command, Handler, SettingsReply};
use crate::platform;
use crate::store::{Settings, Store};
use crate::view::UiState;

type IncomingHook = Box<dyn Fn(IncomingRequest) + Send + Sync>;
type ReceivedHook = Box<dyn Fn(PathBuf, String) + Send + Sync>;
type SentHook = Box<dyn Fn(String, bool, Option<String>) + Send + Sync>;
type OpenWindowHook = Box<dyn Fn(&str, &[String]) + Send + Sync>;
type StateHook = Box<dyn Fn(&UiState) + Send + Sync>;
/// 받은 전송이 끝났다: (기록 id, 보낸 기기, 이름, 성공 여부, 오류).
type ReceivedDoneHook = Box<dyn Fn(String, String, String, bool, Option<String>) + Send + Sync>;
type MessageHook = Box<dyn Fn(nb_localsend::message::MessageSummary) + Send + Sync>;
type RespawnHook = Box<dyn Fn() -> Result<(), String> + Send + Sync>;
/// 기기 연결·해제 알림(제목, 본문).
type PresenceHook = Box<dyn Fn(String, String) + Send + Sync>;

/// 바깥(트레이·창)이 붙이는 동작. 모두 선택.
#[derive(Default)]
pub struct Hooks {
    /// 받기 요청 — 확인 창(Windows MessageBox 등)을 띄우고 `Agent::resolve`로 답한다.
    pub incoming: Option<IncomingHook>,
    /// 파일을 받았다 — 알림.
    pub received: Option<ReceivedHook>,
    /// 받은 전송(기록 하나)이 끝났다 — 받기 완료·실패 알림(v0.1.3 B11, 감사 3.3).
    pub received_done: Option<ReceivedDoneHook>,
    /// 텍스트 메시지를 받았다 — 알림(본문 전체는 싣지 않는다, v0.1.3 B11).
    pub message: Option<MessageHook>,
    /// 전송이 끝났다(보낸 쪽) — 알림. (상대, 성공 여부, 오류)
    pub sent: Option<SentHook>,
    /// 창 프로세스를 띄운다(이미 열린 창이 없을 때). 페이지 이름, 미리 넣을 파일.
    pub open_window: Option<OpenWindowHook>,
    /// UI 상태가 바뀌었다 — 트레이 아이콘·툴팁 갱신.
    pub state: Option<StateHook>,
    /// 다시 시작할 때 새 Agent를 띄운다. 없으면 같은 실행 파일을 `--background --wait-lock`으로(시험은 바꿔 끼운다).
    pub respawn: Option<RespawnHook>,
    /// 기기 연결·해제 — 알림(v0.1.3 B13).
    pub presence: Option<PresenceHook>,
}

pub struct Agent {
    pub core: Core,
    pub store: Arc<Store>,
    state_tx: watch::Sender<UiState>,
    focus_tx: broadcast::Sender<(String, Vec<String>)>,
    quit: Arc<Notify>,
    hooks: Arc<Hooks>,
    window_clients: Mutex<u32>,
}

pub struct Running {
    pub agent: Arc<Agent>,
    pub ipc: ipc::Server,
    pub quit: Arc<Notify>,
}

impl Agent {
    /// 코어·IPC를 시작한다. 같은 데이터 폴더의 Agent가 이미 있으면 실패(잠금).
    pub async fn start(store: Arc<Store>, options: CoreOptions, hooks: Hooks) -> anyhow::Result<Running> {
        let (core, mut events) = Core::start(store.clone(), options).await?;
        let settings = core.settings().clone();
        let mut initial = UiState { remote_configured: settings.server_url.is_some() && settings.remote_enabled, peers: core.peer_views(), ..Default::default() };
        initial.local.receive_dir = settings.receive_dir.clone().unwrap_or_else(platform::default_receive_dir).display().to_string();
        initial.target = settings.target.as_ref().map(|t| crate::view::TargetView {
            alias: t.alias.clone(),
            fingerprint: t.fingerprint.clone(),
            short_code: nb_localsend::identity::short_code(&t.fingerprint),
        });
        initial.enrollment = core.enrollment();
        initial.provisioning_conflict = settings.provisioning_conflict.clone();
        let (state_tx, state_rx) = watch::channel(initial);
        let (focus_tx, _) = broadcast::channel(8);
        let quit = Arc::new(Notify::new());
        let hooks = Arc::new(hooks);
        let agent = Arc::new(Agent { core, store: store.clone(), state_tx, focus_tx: focus_tx.clone(), quit: quit.clone(), hooks: hooks.clone(), window_clients: Mutex::new(0) });
        let pump = agent.clone();
        tokio::spawn(async move {
            while let Some(event) = events.recv().await {
                pump.on_event(event);
            }
        });
        let ipc = ipc::serve(store.dir(), agent.clone(), state_rx, focus_tx).await?;
        log::info!("agent started (ipc port {})", ipc.port);
        Ok(Running { agent, ipc, quit })
    }

    fn on_event(&self, event: CoreEvent) {
        match &event {
            CoreEvent::Incoming(request) => {
                log::info!("incoming request: {} files from {}", request.files.len(), nb_localsend::identity::short_code(&request.sender_fingerprint));
                if let Some(hook) = &self.hooks.incoming {
                    hook(request.clone());
                }
            }
            CoreEvent::Received { path, from } => {
                log::info!("received file from {from}");
                if let Some(hook) = &self.hooks.received {
                    hook(path.clone(), from.clone());
                }
            }
            CoreEvent::Presence(notice) => {
                if let Some(hook) = &self.hooks.presence {
                    hook(notice.title.clone(), notice.body.clone());
                }
            }
            CoreEvent::MessageReceived(summary) => {
                log::info!("text message received: {} bytes from {}", summary.bytes, summary.peer_alias);
                if let Some(hook) = &self.hooks.message {
                    hook(summary.clone());
                }
            }
            CoreEvent::Snapshot(s) => {
                // 보낸 전송이 막 끝났으면 알린다(이전 상태와 비교).
                let previous = self.state_tx.borrow().transfers.clone();
                for r in s.transfers.iter() {
                    let outgoing = r.direction == nb_localsend::transfer::Direction::Outgoing;
                    let was = previous.iter().find(|p| p.id == r.id).map(|p| p.state.clone());
                    let now = serde_json::to_value(r.state).ok().and_then(|v| v.as_str().map(str::to_string)).unwrap_or_default();
                    let finished = matches!(now.as_str(), "COMPLETED" | "FAILED");
                    // 받은 기록은 처음 본 상태가 이미 끝난 상태일 수 있다(작은 파일) — 이전에 없던 기록도 알린다. 앱을 켤 때의 옛 기록은 알리지 않는다.
                    let changed = match was.as_deref() {
                        Some(w) => w != now,
                        None => !outgoing && !previous.is_empty(),
                    };
                    if !(finished && changed) {
                        continue;
                    }
                    if outgoing {
                        log::info!("send {} to {}: {now} {:?}", &r.id[..8], r.peer_alias, r.error);
                        if let Some(hook) = &self.hooks.sent {
                            hook(r.peer_alias.clone(), now == "COMPLETED", r.error.clone());
                        }
                    } else if let Some(hook) = &self.hooks.received_done {
                        let view = self.state_tx.borrow().transfers.iter().find(|t| t.id == r.id).cloned();
                        let title = match r.files.as_slice() {
                            [] => String::new(),
                            [one] => one.file_name.clone(),
                            [first, rest @ ..] => format!("{} 외 {}개", first.file_name, rest.len()),
                        };
                        let title = view.and_then(|v| v.folders.first().map(|f| format!("폴더 {}", f.name))).unwrap_or(title);
                        hook(r.id.clone(), r.peer_alias.clone(), title, now == "COMPLETED", r.error.clone());
                    }
                }
            }
            _ => {}
        }
        let mut changed = false;
        self.state_tx.send_modify(|s| changed = s.apply(&event));
        if changed && let Some(hook) = &self.hooks.state {
            hook(&self.state_tx.borrow());
        }
    }

    /// Agent를 새로 띄우고 이 Agent는 끝낸다(설정 변경·연결 파일).
    fn restart(&self) -> Result<(), String> {
        match &self.hooks.respawn {
            Some(respawn) => respawn()?,
            None => {
                let exe = std::env::current_exe().map_err(|e| e.to_string())?;
                std::process::Command::new(exe).args(["--background", "--wait-lock"]).spawn().map_err(|e| e.to_string())?;
            }
        }
        log::info!("agent restart requested");
        self.stop();
        Ok(())
    }

    pub fn state(&self) -> UiState {
        self.state_tx.borrow().clone()
    }

    pub fn quit_signal(&self) -> Arc<Notify> {
        self.quit.clone()
    }

    pub fn resolve(&self, id: &str, decision: Decision) {
        self.core.resolve_incoming(id, decision);
    }

    /// 창을 앞으로 — 열린 창(구독자)이 없으면 새로 띄운다.
    pub fn show(&self, page: &str, files: &[String]) {
        let windows = *self.window_clients.lock().unwrap();
        platform::allow_foreground(None);
        if windows > 0 {
            let _ = self.focus_tx.send((page.to_string(), files.to_vec()));
        } else if let Some(open) = &self.hooks.open_window {
            open(page, files);
        }
    }

    /// 창 프로세스가 접속·종료할 때 센다(포커스를 보낼지 새로 띄울지).
    pub fn window_attached(&self, attached: bool) {
        let mut n = self.window_clients.lock().unwrap();
        *n = if attached { *n + 1 } else { n.saturating_sub(1) };
    }

    /// 기기를 고르지 않은 보내기(탐색기 "보내기 › NotchBridge"): 개인용 설치의 지정 Mac, 아니면 신뢰한 Mac이 하나일 때 그 Mac,
    /// 아니면 신뢰한 기기가 하나일 때 그 기기. Android를 신뢰해도 지정 Mac으로 바로 가는 동작은 그대로다(v0.1.3 B3).
    pub fn default_target(&self) -> Option<String> {
        let trusted: Vec<_> = self.core.service.trust_store().all().into_iter().filter(|d| d.is_trusted()).collect();
        if let Some(t) = &self.store.settings().target
            && let Some(d) = trusted.iter().find(|d| d.fingerprint.eq_ignore_ascii_case(&t.fingerprint))
        {
            return Some(d.fingerprint.clone());
        }
        let macs: Vec<_> = trusted.iter().filter(|d| d.platform.as_deref() == Some("macos")).collect();
        if macs.len() == 1 {
            return Some(macs[0].fingerprint.clone());
        }
        (trusted.len() == 1).then(|| trusted[0].fingerprint.clone())
    }

    pub fn send_paths(&self, fingerprint: Option<String>, paths: Vec<String>) -> Result<String, String> {
        let fp = fingerprint.or_else(|| self.default_target()).ok_or_else(|| "choose_device".to_string())?;
        let paths: Vec<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
        self.core.send(paths, &fp).map_err(|e| e.to_string())
    }

    fn settings_reply(&self) -> SettingsReply {
        SettingsReply { settings: self.store.settings(), access_key_set: self.store.server_access_key().is_some(), autostart: platform::autostart_enabled() }
    }

    fn apply_settings(&self, mut next: Settings, access_key: Option<String>, autostart: Option<bool>) -> Result<bool, String> {
        let before = self.store.settings();
        // 사전 설정된 대상 Mac은 신뢰의 기준 — 창·명령줄(IPC)로는 바꾸지 않는다(설치 프로그램의 사전 설정으로만).
        next.target = before.target.clone();
        next.provisioning_conflict = before.provisioning_conflict.clone();
        self.store.save_settings(&next).map_err(|e| e.to_string())?;
        if let Some(key) = access_key {
            self.store.set_server_access_key(Some(key)).map_err(|e| e.to_string())?;
        }
        if let Some(on) = autostart {
            let exe = std::env::current_exe().map_err(|e| e.to_string())?;
            platform::set_autostart(on, &exe).map_err(|e| format!("자동 시작 설정 실패: {e}"))?;
        }
        // 바로 반영되는 설정
        self.core.service.set_auto_accept_trusted(next.auto_accept_trusted);
        let receive_dir = next.receive_dir.clone().unwrap_or_else(platform::default_receive_dir);
        self.core.service.set_receive_root(receive_dir.clone());
        self.state_tx.send_modify(|s| s.local.receive_dir = receive_dir.display().to_string());
        let restart = before.server_url != next.server_url
            || before.remote_enabled != next.remote_enabled
            || before.server_cert_sha256 != next.server_cert_sha256
            || before.alias != next.alias
            || before.force_relay != next.force_relay;
        Ok(restart)
    }

    /// 트레이 "다시 연결" — 등록 재시도·LAN 알림.
    pub fn reconnect(&self) {
        self.core.retry_connection();
    }

    pub fn receive_dir(&self) -> PathBuf {
        self.store.settings().receive_dir.unwrap_or_else(platform::default_receive_dir)
    }

    /// 끝내기 — 열린 창도 닫는다(창은 "quit" 포커스를 받으면 스스로 닫는다).
    pub fn request_quit(&self) {
        log::info!("agent quit requested");
        let _ = self.focus_tx.send(("quit".into(), vec![]));
        self.stop();
    }

    /// 다시 시작용 멈춤 — 창은 닫지 않는다(창은 새 Agent에 다시 접속한다).
    fn stop(&self) {
        self.quit.notify_waiters();
        self.quit.notify_one();
    }
}

#[async_trait::async_trait]
impl Handler for Agent {
    async fn handle(&self, command: Command) -> Result<serde_json::Value, String> {
        use serde_json::{json, Value};
        let ok = Value::Bool(true);
        match command {
            Command::Subscribe => Ok(ok),
            Command::State => serde_json::to_value(self.state()).map_err(|e| e.to_string()),
            Command::Show { page, files } => {
                self.show(page.as_deref().unwrap_or("devices"), &files);
                Ok(ok)
            }
            Command::Send { fingerprint, paths } => self.send_paths(fingerprint, paths).map(|id| json!({ "id": id })),
            Command::SendText { fingerprint, text, title } => {
                // 본문은 로그에 쓰지 않는다(바이트 수만).
                log::info!("send text: {} bytes to {}", text.len(), nb_localsend::identity::short_code(&fingerprint));
                self.core.service.send_message(text, title, &fingerprint).map(|id| json!({ "id": id })).map_err(|e| match e {
                    nb_localsend::Error::Local(code) => code.to_string(),
                    other => other.to_string(),
                })
            }
            Command::MessageBody { id } => self.core.service.message(&id).map(|m| json!({ "id": m.id, "body": m.body })).ok_or_else(|| "MESSAGE_NOT_FOUND".to_string()),
            Command::MessageRetry { id } => Ok(Value::Bool(self.core.service.retry_message(&id))),
            Command::MessageCancel { id } => Ok(Value::Bool(self.core.service.cancel_message(&id))),
            Command::RemoveMessages { ids } => Ok(json!({ "removed": self.core.service.remove_messages(&ids) })),
            Command::PairStart => {
                self.core.pair_start();
                Ok(ok)
            }
            Command::PairJoin { code } => {
                self.core.pair_join(&code);
                Ok(ok)
            }
            Command::PairDecide { accept } => {
                self.core.pair_decide(accept);
                Ok(ok)
            }
            Command::PairCancel => {
                self.core.pair_cancel();
                Ok(ok)
            }
            Command::Reconnect => {
                self.core.retry_connection();
                Ok(ok)
            }
            Command::Revoke { fingerprint } => {
                self.core.revoke(&fingerprint);
                Ok(ok)
            }
            Command::SetWorkspace { fingerprint, allowed } => {
                self.core.set_workspace_access(&fingerprint, allowed);
                Ok(ok)
            }
            Command::StopDisplay { fingerprint } => {
                self.core.stop_display(&fingerprint);
                Ok(ok)
            }
            Command::TrustLan { fingerprint } => {
                let snapshot = self.core.service.snapshot();
                let device = snapshot.devices.into_iter().find(|d| d.fingerprint.eq_ignore_ascii_case(&fingerprint)).ok_or("device not found")?;
                let platform = nb_localsend::dto::platform_hint(device.device_type, device.device_model.as_deref());
                self.core.service.trust(&device, platform);
                self.core.sync_remote_peers();
                Ok(ok)
            }
            Command::AddDevice { host, port } => {
                let host = host.trim().to_string();
                if host.is_empty() || port == 0 {
                    return Err("invalid_address".into());
                }
                let device = self.core.service.add_device(&host, port).await.map_err(|e| e.to_string())?;
                if device.fingerprint.eq_ignore_ascii_case(&self.core.service.local_fingerprint()) {
                    return Err("self_address".into());
                }
                Ok(json!({
                    "fingerprint": device.fingerprint,
                    "short_code": nb_localsend::identity::short_code(&device.fingerprint),
                    "alias": device.alias,
                    "model": device.device_model,
                    "address": device.address,
                    "port": device.port,
                    "trusted": device.trusted,
                }))
            }
            Command::CleanupPreview { targets } => serde_json::to_value(self.core.service.cleanup_preview(&targets)).map_err(|e| e.to_string()),
            Command::CleanupPreviewSelection { record_ids, targets } => {
                let service = &self.core.service;
                serde_json::to_value(service.cleanup_preview(&service.cleanup_targets(&record_ids, &targets))).map_err(|e| e.to_string())
            }
            Command::CleanupExecute { targets } => serde_json::to_value(self.core.service.cleanup_execute(targets).await).map_err(|e| e.to_string()),
            Command::RemoveHistory { ids } => Ok(json!({ "removed": self.core.service.remove_history(&ids) })),
            Command::Reveal { record_id, file_index } => {
                let path = self
                    .core
                    .service
                    .snapshot()
                    .transfers
                    .into_iter()
                    .find(|r| r.id == record_id)
                    .and_then(|r| r.files.get(file_index).and_then(|f| f.path.clone()))
                    .ok_or("no_path")?;
                let path = PathBuf::from(path);
                if !path.exists() {
                    return Err("SOURCE_MISSING".into());
                }
                platform::reveal(&path);
                Ok(ok)
            }
            Command::Cancel { id } => {
                self.core.service.cancel(&id);
                Ok(ok)
            }
            Command::Retry { id } => {
                self.core.service.retry(&id);
                Ok(ok)
            }
            Command::Resolve { id, decision } => {
                let decision = match decision.as_str() {
                    "accept" => Decision::Accept,
                    "trust" => Decision::TrustAndAccept,
                    _ => Decision::Reject,
                };
                self.resolve(&id, decision);
                Ok(ok)
            }
            Command::SettingsGet => serde_json::to_value(self.settings_reply()).map_err(|e| e.to_string()),
            Command::SettingsSet { settings, access_key, autostart } => {
                self.apply_settings(*settings, access_key, autostart).map(|restart| json!({ "restart_required": restart }))
            }
            Command::OpenReceiveFolder => {
                let dir = self.receive_dir();
                let _ = std::fs::create_dir_all(&dir);
                platform::open_folder(&dir);
                Ok(ok)
            }
            Command::ImportConnectionFile { path } => {
                // 연결 파일은 작다(수 KB) — 크면 다른 파일이다.
                let size = std::fs::metadata(&path).map_err(|e| format!("파일을 읽지 못했습니다: {e}"))?.len();
                if size > 64 * 1024 {
                    return Err("NotchBridge 연결 파일이 아닙니다 — 파일이 너무 큽니다.".into());
                }
                let text = std::fs::read_to_string(&path).map_err(|e| format!("파일을 읽지 못했습니다: {e}"))?;
                let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
                let alias = self.store.stage_connection_file(&text, now)?;
                log::info!("connection file staged — restarting to enroll");
                self.restart()?;
                Ok(json!({ "alias": alias }))
            }
            Command::Restart => {
                self.restart()?;
                Ok(ok)
            }
            Command::Quit => {
                self.request_quit();
                Ok(ok)
            }
        }
    }

    fn subscribed(&self, attached: bool) {
        self.window_attached(attached);
    }
}

/// 실행 중인 Agent에 접속(없으면 띄움) — Send To·창·명령줄 공용.
pub async fn connect(store_dir: &Path, spawn: bool) -> Option<ipc::Client> {
    if spawn {
        let exe = std::env::current_exe().ok()?;
        let agent_exe = exe.with_file_name(if cfg!(windows) { "NotchBridge.exe" } else { "NotchBridge" });
        ipc::connect_or_spawn(store_dir, &agent_exe).await
    } else {
        ipc::Client::connect(store_dir).await
    }
}

/// 받기 요청을 사람이 읽는 한 문단으로(확인 창용).
pub fn describe_incoming(r: &IncomingRequest) -> String {
    // 폴더는 한 줄로 묶어 보이고(v0.1.3 B4), 나머지 낱개 파일은 이름으로.
    let mut names: Vec<String> = r.folders.iter().map(|f| format!("· {}", crate::view::describe_folder(f))).collect();
    let more = if r.folders.is_empty() {
        names.extend(r.files.iter().take(5).map(|f| format!("· {}", f.file_name)));
        if r.files.len() > 5 { format!("\n· 외 {}개", r.files.len() - 5) } else { String::new() }
    } else {
        let loose = r.files.len().saturating_sub(r.folders.iter().map(|f| f.files).sum());
        if loose > 0 { format!("\n· 낱개 파일 {loose}개") } else { String::new() }
    };
    let who = if r.trusted {
        format!("{}{}", r.sender_alias, if r.via_remote { " (원격)" } else { "" })
    } else {
        format!("처음 보는 기기 {} — 지문 {}", r.sender_alias, nb_localsend::identity::short_code(&r.sender_fingerprint))
    };
    format!(
        "{who}에서 파일 {}개({})를 보내려고 합니다.\n\n{}{more}\n\n{}\n60초 안에 답하지 않으면 거절됩니다.",
        r.files.len(),
        crate::view::human_bytes(r.total_bytes()),
        names.join("\n"),
        if r.trusted { "받을까요?" } else { "지문이 Mac 화면과 같을 때만 신뢰하고 받으세요." }
    )
}

#[cfg(test)]
mod tests {
    use nb_localsend::dto::FileDto;
    use nb_localsend::folder::FolderSummary;
    use nb_localsend::service::IncomingRequest;

    fn file(name: &str) -> FileDto {
        FileDto { id: name.into(), file_name: name.into(), size: 1024, file_type: "text/plain".into(), sha256: None, preview: None, metadata: None }
    }

    #[test]
    fn approval_text_groups_folders() {
        let mut r = IncomingRequest {
            id: "x".into(),
            sender_alias: "MacBook".into(),
            sender_model: None,
            sender_fingerprint: "AB".repeat(32),
            sender_address: "10.0.0.2".into(),
            trusted: true,
            via_remote: false,
            files: vec![file("a.txt"), file("b.txt"), file("loose.txt")],
            folders: vec![FolderSummary { name: "Project_Package".into(), files: 2, bytes: 2048 }],
        };
        let text = super::describe_incoming(&r);
        assert!(text.contains("· 폴더 Project_Package · 파일 2개 · 2.0 KB"), "{text}");
        assert!(text.contains("· 낱개 파일 1개"), "{text}");
        assert!(!text.contains("a.txt"), "folder members are not listed one by one: {text}");
        r.folders.clear();
        let text = super::describe_incoming(&r);
        assert!(text.contains("· a.txt") && text.contains("· loose.txt"), "{text}");
    }
}
