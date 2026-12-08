//! Agent 코어 — LocalSend 엔진(LAN·전송)과 원격 연결(nb-remote)을 묶는다. UI·트레이와 분리돼 macOS에서도 시험된다.
//!
//! 연결 상태(지시서 §6.1): UNPAIRED · PAIRING · TRUSTED_OFFLINE · DISCOVERING · CONNECTING · CONNECTED · TRANSFERRING ·
//! RECONNECTING · ERROR · POLICY_BLOCKED 를 기기별로 계산해 UI에 준다(`PeerConnection::state`).

use std::collections::{BTreeMap, HashMap};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use nb_localsend::service::{Decision, Endpoint, Event, IncomingRequest, Service, ServiceConfig, Snapshot};
use nb_localsend::transfer::State;
use nb_localsend::trust::TrustedDevice;
use nb_remote::agent::{self, AgentConfig, AgentEvent, Command, SignalState};
use nb_remote::pairing::PairIdentity;
use nb_remote::peer::{LinkState, PeerSpec, PeerStatus, Route};
use nb_remote::signal::ServerConfig;
use serde::{Deserialize, Serialize};
use tokio::sync::{mpsc, Notify};

use crate::enroll::{self, EnrollView};
use crate::platform;
use crate::store::{ProvisionLoad, Settings, Store};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum ConnectionState {
    Unpaired,
    Pairing,
    TrustedOffline,
    Discovering,
    Connecting,
    Connected,
    Transferring,
    Reconnecting,
    Error,
    PolicyBlocked,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PeerView {
    pub fingerprint: String,
    pub alias: String,
    pub platform: Option<String>,
    pub state: ConnectionState,
    /// "Cable Direct" | "Local Direct" | "Remote Direct" | "Encrypted Relay" | "Offline" — 확인한 경로만 Direct라고 쓴다.
    pub path: String,
    pub remote_enrolled: bool,
    pub detail: Option<String>,
    /// 작업 공간 허용(v0.1.4 B1) — Control Deck·화면.
    #[serde(default)]
    pub workspace: bool,
    /// 그 기기가 허용을 요청했고 아직 답하지 않았다.
    #[serde(default)]
    pub workspace_requested: bool,
    /// 지금 이 PC의 화면을 그 기기로 보내는 중이다.
    #[serde(default)]
    pub display_active: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum PairingView {
    Idle,
    ShowCode { code: String, expires_in: u64 },
    Waiting,
    Verify { peer_alias: String, peer_platform: String, peer_short_code: String, sas: String },
    Done { peer_alias: String },
    Failed { reason: String },
}

#[derive(Debug, Clone)]
pub enum CoreEvent {
    Snapshot(Box<Snapshot>),
    Incoming(IncomingRequest),
    Received { path: PathBuf, from: String },
    Peers(Vec<PeerView>),
    Signal { state: SignalState, detail: Option<String> },
    Pairing(PairingView),
    /// 개인용 설치의 자동 등록 진행(사전 설정이 있을 때만).
    Enrollment(EnrollView),
    /// 텍스트 메시지 기록이 바뀌었다(본문 없는 요약 — v0.1.3 B11).
    Messages(Vec<nb_localsend::message::MessageSummary>),
    /// 텍스트 메시지를 받아 저장했다(알림용 요약).
    MessageReceived(nb_localsend::message::MessageSummary),
    /// 기기 연결·해제 알림(v0.1.3 B13 — Mac 노치 섬광과 같은 규칙).
    Presence(crate::presence::Notice),
}

pub struct Core {
    pub service: Service,
    _lock: crate::store::InstanceLock,
    pub store: Arc<Store>,
    remote: Option<agent::Agent>,
    peers: Arc<Mutex<HashMap<String, PeerStatus>>>,
    signal: Arc<Mutex<SignalState>>,
    settings: Settings,
    events: mpsc::UnboundedSender<CoreEvent>,
    enrollment: Arc<Mutex<EnrollView>>,
    retry: Arc<Notify>,
    /// 시작할 때 사전 설정 파일을 처리한 결과(진단·첫 실행 안내용).
    pub provision_load: ProvisionLoad,
}

pub struct CoreOptions {
    pub bind: std::net::IpAddr,
    pub ports: Vec<u16>,
    pub discovery: bool,
}

impl Default for CoreOptions {
    fn default() -> Self {
        let mut ports = vec![nb_localsend::dto::DEFAULT_PORT];
        ports.extend(nb_localsend::dto::FALLBACK_PORTS);
        Self { bind: "0.0.0.0".parse().unwrap(), ports, discovery: true }
    }
}

/// 169.254.0.0/16(링크 로컬) — 케이블(USB4·Thunderbolt) 링크의 주소.
fn is_link_local(address: &str) -> bool {
    address.parse::<std::net::Ipv4Addr>().is_ok_and(|ip| ip.is_link_local())
}

/// 가져가기 확인이 이 시간 안에 닿았으면 "연결됨" — 확인은 2초마다다(v0.1.3 B13 2차 수리).
const PULL_CONTACT_FRESHNESS: Duration = Duration::from_secs(10);

fn path_label(status: Option<&PeerStatus>) -> String {
    match status {
        Some(s) if s.link == LinkState::Connected => match s.route {
            Some(Route::Relay) => "Encrypted Relay".into(),
            Some(Route::Direct) => "Remote Direct".into(),
            None => "Remote".into(),
        },
        _ => "Offline".into(),
    }
}

impl Core {
    pub async fn start(store: Arc<Store>, options: CoreOptions) -> anyhow::Result<(Self, mpsc::UnboundedReceiver<CoreEvent>)> {
        let lock = store.lock_instance().map_err(|e| anyhow::anyhow!("{e}"))?;
        // 설치 프로그램이 둔 사전 설정을 먼저 적용한다(대상 Mac·원격 서버 주소가 설정에 들어간다).
        let provision_load = store.load_provisioning();
        let settings = store.settings();
        let identity = {
            let store = store.clone();
            let alias = settings.alias.clone();
            tokio::task::spawn_blocking(move || store.identity(&alias)).await??
        };
        let receive_root = settings.receive_dir.clone().unwrap_or_else(platform::default_receive_dir);
        let (svc_tx, mut svc_rx) = mpsc::unbounded_channel();
        let service = Service::start(
            ServiceConfig {
                alias: settings.alias.clone(),
                device_model: platform::device_model(),
                data_dir: store.dir().to_path_buf(),
                receive_root,
                ports: options.ports.clone(),
                bind: options.bind,
                discovery: options.discovery,
                approval_timeout: Duration::from_secs(nb_localsend::dto::APPROVAL_TIMEOUT_SECS),
            },
            identity.clone(),
            svc_tx,
        )
        .await?;
        service.set_auto_accept_trusted(settings.auto_accept_trusted);
        // 보낸 원본 정리(v0.1.3 B3): Windows Shell 휴지통만 — 휴지통에 넣을 수 없으면 원본을 그대로 둔다.
        service.set_trash_backend(Arc::new(crate::trash::ShellRecycleBin));
        // 연결 파일(이전 개인용 설치)로 정한 Mac = 기본 대상·가져가기 대상. 받기 허용 기준은 아니다(v0.1.3 B3 — 신뢰한 다른 기기도 받는다).
        service.set_single_peer(settings.target.as_ref().map(|t| t.fingerprint.clone()));
        // 처음 보는 기기는 신뢰해야 받는다(v0.1.3 B3 — 지정 Mac 외에 사용자가 신뢰한 Android 등도 받는다).
        service.set_require_pairing(true);
        service.set_gateway_provider(Some(Arc::new(platform::default_gateways)));
        // USB 테더링·USB4(Thunderbolt) 네트워킹으로 나가는 주소는 기록에 "usb"로 남긴다(v0.1.3 B11) — 전송·인증은 같은 네트워크와 같다.
        service.set_route_classifier(Some(Arc::new(|host: &str| platform::route_for(host).to_string())));
        // 탐색 알림을 켜진 인터페이스마다 보낸다(v0.1.3 B12) — 기본 경로가 아닌 Thunderbolt·USB4 케이블 링크로도 상대를 찾는다.
        service.set_interface_provider(Some(Arc::new(platform::ipv4_interfaces)));
        // 케이블 어댑터가 살아 있으면 닿지 않는 Mac을 2초마다 다시 찾는다(v0.1.3 B13 2차 수리) — 3초 감시 작업이 값을 갱신한다.
        let cable_up = Arc::new(std::sync::atomic::AtomicBool::new(!platform::usb_link_addresses().is_empty()));
        let hint_cable = cable_up.clone();
        service.set_cable_hint(Some(Arc::new(move || hint_cable.load(std::sync::atomic::Ordering::Relaxed))));
        // 가져가기 받기(v0.1.3 B2): 들어오는 연결이 막힌 PC(회사 보안 프로그램의 방화벽 등)도 Mac → PC를 받도록
        // 신뢰한 Mac의 보낼 목록을 밖으로 나가는 연결로 확인한다. 방화벽 설정은 건드리지 않는다.
        service.spawn_pull_poller(nb_localsend::pull::POLL_INTERVAL);
        // Connected Workspace(v0.1.4 B1): 태블릿의 Control Deck 요청을 같은 방향(나가는 연결)으로 받아 간다. 허용은 기기마다 사용자가 켠다.
        service.workspace().set_deck_host(Some(Arc::new(crate::deck::PlatformDeck::default())));
        // 화면 공유: 가상 모니터가 있으면 확장 화면, 없으면 주 모니터를 비춘다. 흐름은 이 PC가 태블릿으로 연다.
        service.displays().set_host(Some(Arc::new(crate::display::PlatformDisplay::default())));
        service.spawn_workspace_poller();
        // USB 직접 연결(v0.1.4 B1, A안): WinUSB를 붙인 Galaxy를 액세서리 모드로 바꾸고, 통로가 서면 그 문이 그 기기로 가는 첫 번째 주소가 된다.
        {
            let service = service.clone();
            std::thread::spawn(move || crate::usb::watch(service, Arc::new(std::sync::atomic::AtomicBool::new(false))));
        }
        let (events, rx) = mpsc::unbounded_channel();
        let peers: Arc<Mutex<HashMap<String, PeerStatus>>> = Arc::new(Mutex::new(HashMap::new()));
        let signal = Arc::new(Mutex::new(SignalState::Disabled));

        // 원격 경로 후보: 상대가 온라인이거나 링크가 살아 있으면 그 기기의 루프백 터널 포트.
        // 개인용 설치의 지정 Mac은 사전 설정의 LAN 힌트(`.local`·IP)도 후보로 둔다 — 탐색이 막혀도, 주소가 바뀌어도
        // 고정 지문 `GET /info`로 확인한 곳으로만 보낸다.
        let resolver_peers = peers.clone();
        let target_hints: Option<(String, Vec<Endpoint>)> = settings.target.as_ref().map(|t| {
            (t.fingerprint.clone(), t.lan_hosts.iter().map(|h| Endpoint { host: h.clone(), port: t.port, route: "local".into() }).collect())
        });
        service.set_route_resolver(Some(Arc::new(move |fp: &str| {
            let hints: Vec<Endpoint> = match &target_hints {
                Some((target, list)) if target.eq_ignore_ascii_case(fp) => list.clone(),
                _ => vec![],
            };
            let map = resolver_peers.lock().unwrap();
            let Some(s) = map.get(&fp.to_ascii_uppercase()) else { return hints };
            if !(s.online || s.link == LinkState::Connected) || s.tunnel_port == 0 {
                return hints;
            }
            let route = match s.route {
                Some(Route::Relay) => "remote-relay",
                Some(Route::Direct) => "remote-direct",
                None => "remote",
            };
            let mut out = vec![Endpoint { host: "127.0.0.1".into(), port: s.tunnel_port, route: route.into() }];
            out.extend(hints);
            out
        })));

        let me = PairIdentity {
            alias: settings.alias.clone(),
            model: platform::device_model(),
            platform: if cfg!(windows) { "windows".into() } else { std::env::consts::OS.into() },
            fingerprint: identity.fingerprint.clone(),
        };
        let (enroll_tx, enroll_rx) = mpsc::unbounded_channel();
        let remote = match (&settings.server_url, settings.remote_enabled) {
            (Some(url), true) => {
                let (agent, mut remote_rx) = agent::spawn(AgentConfig {
                    server: Some(ServerConfig { url: url.clone(), access_key: store.server_access_key(), cert_sha256: settings.server_cert_sha256.clone() }),
                    identity: me.clone(),
                    local_service: std::net::SocketAddr::from(([127, 0, 0, 1], service.port().unwrap_or(0))),
                    force_relay: settings.force_relay,
                    idle_timeout: Duration::from_secs(300),
                    client_name: format!("notchbridge-windows/{}", env!("CARGO_PKG_VERSION")),
                });
                let ctx = RemoteContext { store: store.clone(), service: service.clone(), peers: peers.clone(), signal: signal.clone(), events: events.clone() };
                let cmd = agent.clone();
                let enroll_tx = enroll_tx.clone();
                tokio::spawn(async move {
                    while let Some(e) = remote_rx.recv().await {
                        match e {
                            AgentEvent::EnrollClient(status) => {
                                let _ = enroll_tx.send(status);
                            }
                            other => ctx.on_remote(other, &cmd),
                        }
                    }
                });
                Some(agent)
            }
            _ => None,
        };

        // 엔진 이벤트 → UI
        let forward = events.clone();
        let view_ctx = RemoteContext { store: store.clone(), service: service.clone(), peers: peers.clone(), signal: signal.clone(), events: events.clone() };
        tokio::spawn(async move {
            // 메시지 요약은 기록이 바뀌었을 때만 다시 만든다(진행률 갱신마다 만들지 않는다). 처음 한 번은 기존 기록을 싣는다.
            let mut message_revision = 0;
            while let Some(e) = svc_rx.recv().await {
                let out = match e {
                    Event::Updated(s) => {
                        view_ctx.publish_peers();
                        if s.message_revision != message_revision {
                            message_revision = s.message_revision;
                            let _ = forward.send(CoreEvent::Messages(view_ctx.service.message_summaries()));
                        }
                        CoreEvent::Snapshot(s)
                    }
                    Event::Incoming(r) => CoreEvent::Incoming(r),
                    Event::FileReceived { path, from } => CoreEvent::Received { path, from },
                    Event::MessageReceived(record) => CoreEvent::MessageReceived(record.summary()),
                };
                let _ = forward.send(out);
            }
        });

        // 케이블 링크(Thunderbolt·USB4·USB 테더링)가 새로 생기면 바로 알린다(v0.1.3 B12) — 1분을 기다리지 않는다.
        // 2차 수리(v0.1.3 B13): 가져가기 확인도 기다리지 않고 바로 다시 찾게 하고, 케이블이 빠지면 케이블로 닿았던 기록을 바로 지운다.
        {
            let announcer = service.clone();
            let discovery = options.discovery;
            // 기기 표시(연결됨·케이블)는 가져가기 확인으로도 바뀐다 — 엔진 갱신을 기다리지 않고 1초마다 비교해 바뀌면 화면에 보낸다.
            let presence = RemoteContext { store: store.clone(), service: service.clone(), peers: peers.clone(), signal: signal.clone(), events: events.clone() };
            tokio::spawn(async move {
                let mut known: Vec<std::net::Ipv4Addr> = vec![];
                let mut shown: Vec<PeerView> = vec![];
                // 연결·해제 알림(v0.1.3 B13 실기 수리 6): 켠 직후 8초는 지금 상태를 기준으로만 잡는다.
                let mut notifier = crate::presence::Notifier::default();
                notifier.silence(std::time::Instant::now() + Duration::from_secs(8));
                loop {
                    tokio::time::sleep(Duration::from_secs(1)).await;
                    if announcer.port().is_none() {
                        break;
                    }
                    let now = tokio::task::spawn_blocking(platform::usb_link_addresses).await.unwrap_or_default();
                    cable_up.store(!now.is_empty(), std::sync::atomic::Ordering::Relaxed);
                    if now.iter().any(|ip| !known.contains(ip)) {
                        log::info!("[NotchBridge] cable link up: {now:?} — looking for the Mac now");
                        if discovery {
                            announcer.announce();
                        }
                        announcer.nudge_pull();
                    }
                    if now.is_empty() && !known.is_empty() {
                        log::info!("[NotchBridge] cable link down");
                        announcer.forget_cable_contacts();
                    }
                    known = now;
                    let views = presence.views();
                    let now = std::time::Instant::now();
                    let mut notices = notifier.update(&views, now);
                    notices.extend(notifier.due(&views, now));
                    for notice in notices {
                        log::info!("[NotchBridge] notify: {}", notice.title);
                        let _ = presence.events.send(CoreEvent::Presence(notice));
                    }
                    if views != shown {
                        for v in views.iter().filter(|v| !shown.iter().any(|o| o.fingerprint == v.fingerprint && o.state == v.state && o.path == v.path)) {
                            // 반응 시간을 실기에서 잴 수 있게 상태가 바뀔 때마다 한 줄(지문 앞 8자리만).
                            log::info!("[NotchBridge] presence {} {:?} {}", &v.fingerprint[..v.fingerprint.len().min(8)], v.state, v.path);
                        }
                        let _ = presence.events.send(CoreEvent::Peers(views.clone()));
                        shown = views;
                    }
                }
            });
        }
        // LAN 탐색 알림을 1분마다 다시 보낸다 — Mac 기기 행이 5분 뒤 오프라인으로 바뀌지 않게.
        if options.discovery {
            let announcer = service.clone();
            tokio::spawn(async move {
                loop {
                    tokio::time::sleep(Duration::from_secs(60)).await;
                    if announcer.port().is_none() {
                        break;
                    }
                    announcer.announce();
                }
            });
        }
        let enrollment = Arc::new(Mutex::new(if settings.target.is_some() { EnrollView::Searching { attempt: 0 } } else { EnrollView::NotProvisioned }));
        let retry = Arc::new(Notify::new());
        if store.pending_enrollment().is_some() {
            let view_state = enrollment.clone();
            let view_events = events.clone();
            let done_ctx = RemoteContext { store: store.clone(), service: service.clone(), peers: peers.clone(), signal: signal.clone(), events: events.clone() };
            let done_remote = remote.clone();
            let runner = enroll::Runner {
                store: store.clone(),
                service: service.clone(),
                remote: remote.clone(),
                me,
                remote_statuses: enroll_rx,
                retry: retry.clone(),
                on_view: Arc::new(move |v| {
                    *view_state.lock().unwrap() = v.clone();
                    let _ = view_events.send(CoreEvent::Enrollment(v));
                }),
                on_done: Arc::new(move |peer, key, address| done_ctx.trust_enrolled(peer, key, done_remote.as_ref(), address)),
            };
            tokio::spawn(runner.run());
        } else if let Some(t) = &settings.target {
            *enrollment.lock().unwrap() = EnrollView::Enrolled { alias: t.alias.clone() };
        }
        let core = Self { service, _lock: lock, store, remote, peers, signal, settings, events, enrollment, retry, provision_load };
        core.sync_remote_peers();
        Ok((core, rx))
    }

    pub fn settings(&self) -> &Settings {
        &self.settings
    }

    pub fn enrollment(&self) -> EnrollView {
        self.enrollment.lock().unwrap().clone()
    }

    /// "다시 연결" — 기다리던 등록 재시도를 바로 시작한다.
    pub fn retry_connection(&self) {
        // notify_one: 재시도 중이라 기다리는 쪽이 없어도 허가가 남아 다음 대기에서 바로 깨어난다.
        self.retry.notify_one();
        self.service.announce();
    }

    /// 신뢰 목록 ∩ 페어링 키 → 원격 작업 목록.
    pub fn sync_remote_peers(&self) {
        if let Some(remote) = &self.remote {
            remote.send(Command::SetPeers(remote_specs(&self.store, &self.service)));
        }
    }

    pub fn pair_start(&self) {
        self.pair(Command::PairStart);
    }

    pub fn pair_join(&self, code: &str) {
        self.pair(Command::PairJoin(code.to_string()));
    }

    pub fn pair_decide(&self, accept: bool) {
        if let Some(r) = &self.remote {
            r.send(Command::PairDecide(accept));
        }
    }

    pub fn pair_cancel(&self) {
        if let Some(r) = &self.remote {
            r.send(Command::PairCancel);
        }
        let _ = self.events.send(CoreEvent::Pairing(PairingView::Idle));
    }

    fn pair(&self, command: Command) {
        match &self.remote {
            Some(r) => {
                let _ = self.events.send(CoreEvent::Pairing(PairingView::Waiting));
                r.send(command);
            }
            None => {
                let reason = if self.settings.server_url.is_none() { "원격 서버가 설정되지 않았습니다" } else { "원격 연결이 꺼져 있습니다" };
                let _ = self.events.send(CoreEvent::Pairing(PairingView::Failed { reason: reason.into() }));
            }
        }
    }

    /// 신뢰 해제 — LAN·원격 모두. 상대에게 봉인된 폐기 통지를 보내고 키를 지운다.
    /// 작업 공간 허용을 켜고 끈다(기기 화면의 토글).
    /// 그 기기로 보내던 화면을 끝낸다(사용자가 이 PC에서).
    pub fn stop_display(&self, fingerprint: &str) {
        self.service.stop_display(Some(&fingerprint.to_ascii_uppercase()));
        log::info!("[NotchBridge] display sharing stopped for {}", nb_localsend::identity::short_code(fingerprint));
    }

    pub fn set_workspace_access(&self, fingerprint: &str, allowed: bool) {
        self.service.set_workspace_access(fingerprint, allowed);
        log::info!("[NotchBridge] workspace access {} for {}", if allowed { "granted" } else { "removed" }, nb_localsend::identity::short_code(fingerprint));
    }

    pub fn revoke(&self, fingerprint: &str) {
        self.service.revoke(fingerprint);
        let _ = self.store.set_pair_key(fingerprint, None);
        if let Some(r) = &self.remote {
            r.send(Command::Revoke(fingerprint.to_ascii_uppercase()));
        }
        self.peers.lock().unwrap().remove(&fingerprint.to_ascii_uppercase());
        self.sync_remote_peers();
    }

    pub fn send(&self, paths: Vec<PathBuf>, fingerprint: &str) -> anyhow::Result<String> {
        Ok(self.service.send(paths, fingerprint)?)
    }

    pub fn resolve_incoming(&self, id: &str, decision: Decision) {
        self.service.resolve_incoming(id, decision);
    }

    pub fn signal_state(&self) -> SignalState {
        *self.signal.lock().unwrap()
    }

    pub fn peer_views(&self) -> Vec<PeerView> {
        RemoteContext { store: self.store.clone(), service: self.service.clone(), peers: self.peers.clone(), signal: self.signal.clone(), events: self.events.clone() }.views()
    }
}

fn remote_specs(store: &Store, service: &Service) -> Vec<PeerSpec> {
    let keys = store.pair_keys();
    service
        .trust_store()
        .all()
        .into_iter()
        .filter(|d| d.is_trusted())
        .filter_map(|d| Some(PeerSpec { key: keys.get(&d.fingerprint.to_ascii_uppercase())?.clone(), fingerprint: d.fingerprint, alias: d.alias }))
        .collect()
}

struct RemoteContext {
    store: Arc<Store>,
    service: Service,
    peers: Arc<Mutex<HashMap<String, PeerStatus>>>,
    signal: Arc<Mutex<SignalState>>,
    events: mpsc::UnboundedSender<CoreEvent>,
}

impl RemoteContext {
    fn on_remote(&self, event: AgentEvent, remote: &agent::Agent) {
        match event {
            AgentEvent::Signal { state, detail, .. } => {
                *self.signal.lock().unwrap() = state;
                let _ = self.events.send(CoreEvent::Signal { state, detail });
                self.publish_peers();
            }
            AgentEvent::Peer(status) => {
                self.peers.lock().unwrap().insert(status.fingerprint.to_ascii_uppercase(), status);
                self.publish_peers();
            }
            AgentEvent::PairCode { code, expires_in } => {
                let _ = self.events.send(CoreEvent::Pairing(PairingView::ShowCode { code, expires_in }));
            }
            AgentEvent::PairVerify { peer, sas } => {
                let _ = self.events.send(CoreEvent::Pairing(PairingView::Verify {
                    peer_alias: peer.alias,
                    peer_platform: peer.platform,
                    peer_short_code: nb_localsend::identity::short_code(&peer.fingerprint),
                    sas,
                }));
            }
            AgentEvent::Paired { peer, key } => {
                // 양쪽 승인 완료 — TLS 지문을 신뢰하고 키를 보호 저장소에 둔다.
                let alias = peer.alias.clone();
                self.trust_enrolled(peer, key, Some(remote), None);
                let _ = self.events.send(CoreEvent::Pairing(PairingView::Done { peer_alias: alias }));
            }
            AgentEvent::Enroll(_) | AgentEvent::EnrollClient(_) => {}
            AgentEvent::PairFailed(reason) => {
                let _ = self.events.send(CoreEvent::Pairing(PairingView::Failed { reason }));
            }
            AgentEvent::RevokedByPeer(fp) => {
                // 상대가 신뢰를 해제했다 — 우리도 해제(자동 재연결 차단).
                self.service.revoke(&fp);
                let _ = self.store.set_pair_key(&fp, None);
                self.peers.lock().unwrap().remove(&fp.to_ascii_uppercase());
                remote.send(Command::SetPeers(remote_specs(&self.store, &self.service)));
                self.publish_peers();
            }
        }
    }

    /// 등록 완료(코드 등록·사전 설정 등록 공통) — 상대 TLS 지문을 신뢰하고 페어링 키를 보호 저장소에 둔다.
    /// `address`는 LAN 등록에 실제로 응답한 Mac 주소 — 탐색이 막힌 PC에서도 첫 전송 후보가 되도록 기억한다.
    fn trust_enrolled(&self, peer: PairIdentity, key: nb_remote::crypto::PairKey, remote: Option<&agent::Agent>, address: Option<(String, u16)>) {
        let (last_address, last_port) = match address {
            Some((host, port)) => (Some(host), Some(port)),
            None => (None, None),
        };
                self.service.trust_store().trust(TrustedDevice {
                    fingerprint: peer.fingerprint.clone(),
                    alias: peer.alias.clone(),
                    device_model: Some(peer.model.clone()),
                    platform: Some(peer.platform.clone()),
                    last_address,
                    last_port,
                    trusted_at: nb_localsend::transfer::now_secs(),
                    last_seen: None,
                    remote_enrolled: true,
                    revoked_at: None,
                    workspace: false,
                });
                let _ = self.store.set_pair_key(&peer.fingerprint, Some(&key));
                if let Some(remote) = remote {
                    remote.send(Command::SetPeers(remote_specs(&self.store, &self.service)));
                }
                self.publish_peers();
    }

    fn views(&self) -> Vec<PeerView> {
        let snapshot = self.service.snapshot();
        let peers = self.peers.lock().unwrap();
        let signal = *self.signal.lock().unwrap();
        let transferring: BTreeMap<String, bool> =
            snapshot.transfers.iter().filter(|t| t.state.is_active() && t.state != State::Queued).map(|t| (t.peer_fingerprint.to_ascii_uppercase(), true)).collect();
        let workspace_pending = self.service.workspace().pending();
        let display_to = self.service.displays().active_fingerprint();
        self.service
            .trust_store()
            .all()
            .into_iter()
            .map(|d| {
                let fp = d.fingerprint.to_ascii_uppercase();
                let status = peers.get(&fp);
                // 케이블(169.254 링크 로컬)로 받은 알림은 같은 네트워크의 근거가 아니다(v0.1.3 B13 실기 수리 6) —
                // 예전에는 케이블을 뽑아도 그 알림 때문에 5분 동안 "연결됨"이었다.
                let lan = snapshot
                    .devices
                    .iter()
                    .find(|x| x.fingerprint == fp)
                    .filter(|x| !is_link_local(&x.address))
                    .and_then(|x| x.last_seen_secs_ago)
                    .is_some_and(|s| s < 300);
                // 가져가기 확인이 10초 안에 닿았다(v0.1.3 B13 2차 수리) — 탐색 알림이 막힌 망·케이블에서도 실제로 닿은 것으로 "연결됨".
                let pulled = self.service.pull_contact(&fp).filter(|(age, _)| *age < PULL_CONTACT_FRESHNESS).map(|(_, route)| route);
                let cable = pulled.as_deref() == Some("usb");
                // 케이블은 살아 있는데 전에 케이블로 이어졌던 Mac이 아직 응답하지 않는다 — "케이블 감지 · 확인 중"(연결로 세지 않는다).
                let checking = pulled.is_none() && self.service.cable_up() && self.service.cable_known(&fp);
                let state = if d.revoked_at.is_some() {
                    ConnectionState::Unpaired
                } else if transferring.contains_key(&fp) {
                    ConnectionState::Transferring
                } else if lan || pulled.is_some() || status.is_some_and(|s| s.link == LinkState::Connected) {
                    ConnectionState::Connected
                } else if checking || status.is_some_and(|s| s.link == LinkState::Connecting) {
                    ConnectionState::Connecting
                } else if status.is_some_and(|s| s.link == LinkState::Failed && s.online) {
                    ConnectionState::Reconnecting
                } else if status.is_some_and(|s| s.online) {
                    ConnectionState::Connected
                } else if d.remote_enrolled && signal == SignalState::Connecting {
                    ConnectionState::Discovering
                } else {
                    ConnectionState::TrustedOffline
                };
                let path = if cable {
                    "Cable Direct".into()
                } else if lan || pulled.as_deref().is_some_and(nb_localsend::service::is_lan_route) {
                    "Local Direct".into()
                } else if checking {
                    "Cable Checking".into()
                } else {
                    path_label(status)
                };
                PeerView {
                    alias: d.alias,
                    platform: d.platform,
                    state,
                    path,
                    remote_enrolled: d.remote_enrolled,
                    detail: status.and_then(|s| s.detail.clone()),
                    workspace: d.revoked_at.is_none() && d.workspace,
                    workspace_requested: workspace_pending.contains(&fp),
                    display_active: display_to.as_deref() == Some(fp.as_str()),
                    fingerprint: fp,
                }
            })
            .collect()
    }

    fn publish_peers(&self) {
        let _ = self.events.send(CoreEvent::Peers(self.views()));
    }
}

#[cfg(test)]
mod tests {
    /// v0.1.3 B13 실기 수리 6: 케이블(링크 로컬)로 받은 알림은 같은 네트워크 근거가 아니다.
    #[test]
    fn cable_link_local_addresses_are_not_lan_presence() {
        assert!(super::is_link_local("169.254.146.16"));
        assert!(!super::is_link_local("10.127.118.219"));
        assert!(!super::is_link_local("192.168.0.12"));
        assert!(!super::is_link_local("macbook.local"));
    }
}
