//! NotchBridge 서비스(Windows Agent의 엔진) — 탐색·신뢰·송신 큐·수신 세션. Mac `BridgeService`와 같은 역할·같은 규칙.
//!
//! 경로 선택(Connection Router): 보낼 때마다 후보 주소를 차례로 고정 지문 `GET /info`로 확인하고 처음 응답한 곳을 쓴다.
//!   ① 같은 LAN에서 최근(5분) 탐색된 주소 → ② 원격 터널(nb-remote가 준 루프백 포트) → ③ 신뢰 목록의 마지막 주소.
//! 실제로 쓴 경로를 전송 기록에 남긴다(local / remote-direct / remote-relay). 확인하지 못한 경로를 Direct라고 쓰지 않는다.

use std::collections::{BTreeMap, HashMap, VecDeque};
use std::net::IpAddr;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use tokio::sync::{mpsc, oneshot};

use crate::client::Client;
use crate::discovery::Discovery;
use crate::dto::{self, Announcement, DeviceType, FileDto, Info, Register};
use crate::identity::{matches, Identity};
use crate::receive::{Handler, Session};
use crate::server::{self, ServerHandle};
use crate::transfer::{History, Record};
use crate::trust::{TrustStore, TrustedDevice};
use crate::Error;

#[derive(Debug, Clone)]
pub struct ServiceConfig {
    pub alias: String,
    pub device_model: String,
    pub data_dir: PathBuf,
    pub receive_root: PathBuf,
    pub ports: Vec<u16>,
    pub bind: IpAddr,
    pub discovery: bool,
    pub approval_timeout: Duration,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Device {
    pub fingerprint: String,
    pub alias: String,
    pub device_model: Option<String>,
    pub device_type: Option<DeviceType>,
    pub address: String,
    pub port: u16,
    pub last_seen_secs_ago: Option<u64>,
    pub trusted: bool,
    pub revoked: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IncomingRequest {
    pub id: String,
    pub sender_alias: String,
    pub sender_model: Option<String>,
    pub sender_fingerprint: String,
    pub sender_address: String,
    pub trusted: bool,
    pub via_remote: bool,
    pub files: Vec<FileDto>,
    /// 폴더로 받는 묶음 요약(v0.1.3 B4) — 승인 창에 "폴더 X · 파일 N개 · 크기"로 보인다.
    pub folders: Vec<crate::folder::FolderSummary>,
}

impl IncomingRequest {
    pub fn total_bytes(&self) -> u64 {
        self.files.iter().map(|f| f.size.max(0) as u64).sum()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Decision {
    Reject,
    Accept,
    TrustAndAccept,
}

/// 원격 경로 후보(루프백 터널 포트 등).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Endpoint {
    pub host: String,
    pub port: u16,
    /// "local" | "remote-direct" | "remote-relay" | "remote"
    pub route: String,
}

pub type RouteResolver = Arc<dyn Fn(&str) -> Vec<Endpoint> + Send + Sync>;
pub type GatewayProvider = Arc<dyn Fn() -> Vec<IpAddr> + Send + Sync>;
/// 켜져 있는 IPv4 인터페이스 주소(플랫폼) — 탐색 알림을 인터페이스마다 보낼 때 쓴다(v0.1.3 B12).
pub type InterfaceProvider = Arc<dyn Fn() -> Vec<std::net::Ipv4Addr> + Send + Sync>;
/// 같은 네트워크 주소가 어느 길로 나가는지("local" · "usb") — 플랫폼이 넣는다(v0.1.3 B11). 없으면 모두 "local".
pub type RouteClassifier = Arc<dyn Fn(&str) -> String + Send + Sync>;
/// 지금 케이블(USB 계열) 어댑터에 주소가 있는가 — 있으면 닿지 않는 Mac을 더 자주 다시 찾는다(v0.1.3 B13 2차 수리).
pub type CableHint = Arc<dyn Fn() -> bool + Send + Sync>;

/// 같은 네트워크 계열의 경로인가(Wi-Fi·유선 LAN "local", USB 테더링·USB4 "usb") — 시간 제한을 짧게 쓰고 "가져가기" 표기를 붙이는 기준.
/// 원격 터널("remote-*")은 아니다.
pub fn is_lan_route(route: &str) -> bool {
    route == "local" || route == "usb"
}

#[derive(Debug, Clone, Default)]
pub struct Snapshot {
    pub running_port: Option<u16>,
    pub discovery: bool,
    pub local_alias: String,
    pub local_fingerprint: String,
    pub devices: Vec<Device>,
    pub transfers: Vec<Record>,
    pub pending: Option<IncomingRequest>,
    /// 텍스트 메시지 기록의 개정 번호 — 바뀌었을 때만 `Service::message_summaries()`를 다시 읽는다(본문은 싣지 않는다).
    pub message_revision: u64,
}

#[derive(Debug, Clone)]
pub enum Event {
    Updated(Box<Snapshot>),
    Incoming(IncomingRequest),
    FileReceived { path: PathBuf, from: String },
    /// 텍스트 메시지를 받아 저장했다(v0.1.3 B11).
    MessageReceived(Box<crate::message::MessageRecord>),
}

pub(crate) struct Pending {
    pub request: IncomingRequest,
    pub decide: oneshot::Sender<Decision>,
}

pub(crate) struct ActiveSend {
    pub id: String,
    pub task: tokio::task::JoinHandle<()>,
    pub session: Option<String>,
    pub endpoint: Option<Endpoint>,
}

pub(crate) struct State {
    pub port: Option<u16>,
    pub discovery_on: bool,
    pub discovered: HashMap<String, (Device, Instant)>,
    pub pending: Option<Pending>,
    pub session: Option<Arc<Session>>,
    pub prepare_log: HashMap<IpAddr, Vec<Instant>>,
    pub send_queue: VecDeque<String>,
    pub active: Option<ActiveSend>,
    pub auto_accept_trusted: bool,
    /// 개인용 설치의 지정 Mac(기본 대상·가져가기 대상). v0.1.3 B3부터 받기 허용 기준은 아니다 — 사용자가 신뢰한 다른 기기도 받는다.
    pub only_peer: Option<String>,
    /// 처음 보는 기기는 신뢰(페어링)해야 받는다 — "이번만 받기"를 거절로 본다(v0.1.3 B3, Windows Agent가 켠다).
    pub require_pairing: bool,
    /// 폴더 받기 중 이만큼 요청이 없으면 임시 트리를 지우고 실패로 둔다(v0.1.3 B4, 기본 120초 — Mac과 같음).
    pub folder_idle_timeout: Duration,
    pub resolver: Option<RouteResolver>,
    /// 기본 게이트웨이 주소(플랫폼) — Galaxy 핫스팟에 붙은 PC는 게이트웨이가 곧 Galaxy다. 신뢰한 Android 기기에만 후보로 쓴다(v0.1.3 B3).
    pub gateways: Option<GatewayProvider>,
    /// 같은 네트워크 주소의 실제 경로("local" · "usb")를 가른다 — 기록에 남기는 값만 바뀐다(인증·전송 방식은 같다).
    pub route_classifier: Option<RouteClassifier>,
    pub interfaces: Option<InterfaceProvider>,
    /// 케이블(USB 계열 — Thunderbolt·USB4·테더링)로 닿는 주소(v0.1.3 B12). 같은 기기가 사내망으로도 보이면 주소가 번갈아 바뀌므로
    /// 케이블 주소를 따로 기억해 먼저 쓴다.
    pub usb_seen: HashMap<String, (String, u16, Instant)>,
    /// USB 직접 연결의 문(루프백 포트) — 케이블이 이어진 동안 그 기기로 가는 첫 번째 주소(v0.1.4 B1).
    pub usb_doors: HashMap<String, u16>,
    pub last_progress_publish: Instant,
    /// 가져가기 확인이 마지막으로 성공한 시각과 길(v0.1.3 B13 2차 수리) — 화면의 "연결됨"은 실제로 닿은 것으로 정한다.
    pub pull_seen: HashMap<String, (Instant, String)>,
    /// 다시 찾기 요청 횟수 — 케이블이 새로 생기면 늘어나고, 가져가기 확인이 기다리지 않고 바로 다시 찾는다.
    pub pull_nudges: u64,
    pub cable_hint: Option<CableHint>,
    /// 케이블로 목록을 확인한 적이 있는 기기 — 케이블이 다시 살아나면 응답 전까지 "확인 중"으로 보인다(Mac과 같다).
    pub cable_known: std::collections::HashSet<String>,
}

pub(crate) struct Inner {
    pub config: Mutex<ServiceConfig>,
    pub identity: Arc<Identity>,
    pub trust: TrustStore,
    pub history: History,
    /// 텍스트 메시지 기록(파일 전송 기록과 따로, v0.1.3 B11).
    pub messages: crate::message::MessageStore,
    pub message_outbox: std::sync::atomic::AtomicBool,
    pub client: Client,
    pub state: Mutex<State>,
    pub events: mpsc::UnboundedSender<Event>,
    pub server: Mutex<Option<ServerHandle>>,
    pub discovery: Mutex<Option<Arc<Discovery>>>,
    /// 진행 중 바이트(메모리만) — 기록 파일은 상태가 바뀔 때만 쓴다(1GB 전송에서 수만 번 다시 쓰지 않게).
    pub progress: Mutex<HashMap<String, u64>>,
    /// 송신 원본 정리용 휴지통 백엔드(기본 `NoTrash` — 플랫폼이 넣는다, v0.1.3 B3).
    pub trash: Mutex<Arc<dyn crate::cleanup::TrashBackend>>,
    /// Connected Workspace(v0.1.4 B1) — 허용 요청 대기와 Control Deck 실행자.
    pub workspace: crate::workspace::Workspace,
}

#[derive(Clone)]
pub struct Service {
    pub(crate) inner: Arc<Inner>,
}

impl Service {
    pub async fn start(config: ServiceConfig, identity: Identity, events: mpsc::UnboundedSender<Event>) -> Result<Self, Error> {
        let identity = Arc::new(identity);
        std::fs::create_dir_all(&config.data_dir)?;
        std::fs::create_dir_all(&config.receive_root)?;
        crate::staging::cleanup_leftovers(&config.receive_root);
        crate::folder::cleanup_leftovers(&config.receive_root);
        let inner = Arc::new(Inner {
            workspace: crate::workspace::Workspace::default(),
            trust: TrustStore::open(config.data_dir.join("trusted-devices.json")),
            history: History::open(config.data_dir.join("transfer-history.json")),
            messages: crate::message::MessageStore::open(config.data_dir.join("messages.json")),
            message_outbox: std::sync::atomic::AtomicBool::new(false),
            client: Client::new(identity.clone()),
            identity,
            state: Mutex::new(State {
                port: None,
                discovery_on: false,
                discovered: HashMap::new(),
                pending: None,
                session: None,
                prepare_log: HashMap::new(),
                send_queue: VecDeque::new(),
                active: None,
                auto_accept_trusted: false,
                only_peer: None,
                require_pairing: false,
                folder_idle_timeout: Duration::from_secs(120),
                resolver: None,
                gateways: None,
                route_classifier: None,
                interfaces: None,
                usb_seen: HashMap::new(),
                usb_doors: HashMap::new(),
                pull_seen: HashMap::new(),
                pull_nudges: 0,
                cable_hint: None,
                cable_known: std::collections::HashSet::new(),
                last_progress_publish: Instant::now(),
            }),
            events,
            server: Mutex::new(None),
            discovery: Mutex::new(None),
            progress: Mutex::new(HashMap::new()),
            trash: Mutex::new(Arc::new(crate::cleanup::NoTrash)),
            config: Mutex::new(config.clone()),
        });
        let handle = server::start(&inner.identity, config.bind, &config.ports, Arc::new(Handler(inner.clone()))).await?;
        inner.state.lock().unwrap().port = Some(handle.port);
        *inner.server.lock().unwrap() = Some(handle);
        if config.discovery {
            match Discovery::bind(dto::DEFAULT_PORT) {
                Ok(d) => {
                    let d = Arc::new(d);
                    let weak = Arc::downgrade(&inner);
                    d.listen(move |a, host| {
                        if let Some(inner) = weak.upgrade() {
                            on_announcement(&inner, a, host);
                        }
                    });
                    *inner.discovery.lock().unwrap() = Some(d);
                    inner.state.lock().unwrap().discovery_on = true;
                }
                Err(e) => log::warn!("[NotchBridge] discovery unavailable: {e}"),
            }
        }
        let service = Self { inner };
        service.announce();
        service.inner.publish();
        Ok(service)
    }

    pub fn stop(&self) {
        if let Some(s) = self.inner.server.lock().unwrap().take() {
            s.stop();
        }
        let mut st = self.inner.state.lock().unwrap();
        if let Some(a) = st.active.take() {
            a.task.abort();
        }
        st.pending = None;
        if let Some(s) = st.session.take() {
            s.abort_all();
        }
    }

    pub fn snapshot(&self) -> Snapshot {
        self.inner.snapshot()
    }

    pub fn local_fingerprint(&self) -> String {
        self.inner.identity.fingerprint.clone()
    }

    pub fn port(&self) -> Option<u16> {
        self.inner.state.lock().unwrap().port
    }

    /// 이 기기의 표시 이름(USB 직접 연결의 자기소개 등).
    pub fn local_alias(&self) -> String {
        self.inner.config.lock().unwrap().alias.clone()
    }

    /// 이 기기 신원으로 상대에 접속하는 클라이언트(지문 고정 요청용 — NotchBridge 등록 등).
    pub fn client(&self) -> Client {
        self.inner.client.clone()
    }

    pub fn trust_store(&self) -> &TrustStore {
        &self.inner.trust
    }

    pub fn set_auto_accept_trusted(&self, on: bool) {
        self.inner.state.lock().unwrap().auto_accept_trusted = on;
    }

    /// 단일 대상 모드 — `Some(지문)`이면 그 기기에서만 받는다(다른 기기는 승인 창 없이 403).
    pub fn set_single_peer(&self, fingerprint: Option<String>) {
        self.inner.state.lock().unwrap().only_peer = fingerprint.map(|f| f.to_ascii_uppercase());
    }

    pub fn set_route_classifier(&self, classifier: Option<RouteClassifier>) {
        self.inner.state.lock().unwrap().route_classifier = classifier;
    }

    /// 탐색 알림을 인터페이스마다 보낼 때 쓸 주소 목록(플랫폼). 없으면 커널이 고른 한 인터페이스로만 보낸다.
    pub fn set_interface_provider(&self, provider: Option<InterfaceProvider>) {
        self.inner.state.lock().unwrap().interfaces = provider;
    }

    /// 케이블 어댑터가 살아 있는지 알려 주는 함수(플랫폼). 있으면 닿지 않는 Mac을 2초마다 다시 찾는다.
    /// USB 직접 연결이 섰다/끊겼다 — `door`가 있으면 그 기기로 가는 첫 번째 주소가 `127.0.0.1:door`(경로 "usb")가 된다.
    /// 그 위에서도 평소와 같은 mTLS(지문 고정)로 말한다.
    pub fn set_usb_door(&self, fingerprint: &str, door: Option<u16>) {
        {
            let mut st = self.inner.state.lock().unwrap();
            match door {
                Some(port) => st.usb_doors.insert(fingerprint.to_ascii_uppercase(), port),
                None => st.usb_doors.remove(&fingerprint.to_ascii_uppercase()),
            };
        }
        self.inner.publish();
    }

    pub fn usb_door(&self, fingerprint: &str) -> Option<u16> {
        self.inner.state.lock().unwrap().usb_doors.get(&fingerprint.to_ascii_uppercase()).copied()
    }

    pub fn set_cable_hint(&self, hint: Option<CableHint>) {
        self.inner.state.lock().unwrap().cable_hint = hint;
    }

    /// 가져가기 확인이 기다리지 말고 바로 다시 찾게 한다(케이블이 새로 생겼다 · 휴대폰은 제외).
    pub fn nudge_pull(&self) {
        self.inner.state.lock().unwrap().pull_nudges += 1;
    }

    /// 이 기기의 목록을 마지막으로 확인한 지 얼마나 됐는지와 그 길("local" · "usb" · "remote-*").
    pub fn pull_contact(&self, fingerprint: &str) -> Option<(Duration, String)> {
        let st = self.inner.state.lock().unwrap();
        st.pull_seen.get(&fingerprint.to_ascii_uppercase()).map(|(at, route)| (at.elapsed(), route.clone()))
    }

    /// 케이블로 이어졌던 적이 있는 기기인가(케이블이 다시 살아나면 응답 전까지 "확인 중").
    pub fn cable_known(&self, fingerprint: &str) -> bool {
        self.inner.state.lock().unwrap().cable_known.contains(&fingerprint.to_ascii_uppercase())
    }

    /// 지금 케이블 어댑터에 주소가 있는가(플랫폼 힌트 — 없으면 false).
    pub fn cable_up(&self) -> bool {
        let hint = self.inner.state.lock().unwrap().cable_hint.clone();
        hint.is_some_and(|h| h())
    }

    /// 케이블이 빠졌다 — 케이블로 닿았던 기록은 더 이상 연결의 근거가 아니다.
    pub fn forget_cable_contacts(&self) {
        let mut st = self.inner.state.lock().unwrap();
        st.pull_seen.retain(|_, (_, route)| route != "usb");
        st.usb_seen.clear();
    }

    pub fn set_gateway_provider(&self, provider: Option<GatewayProvider>) {
        self.inner.state.lock().unwrap().gateways = provider;
    }

    pub fn set_require_pairing(&self, on: bool) {
        self.inner.state.lock().unwrap().require_pairing = on;
    }

    /// 폴더 받기 무요청 한도(시험용으로 줄일 수 있다).
    pub fn set_folder_idle_timeout(&self, limit: Duration) {
        self.inner.state.lock().unwrap().folder_idle_timeout = limit;
    }

    pub fn set_route_resolver(&self, resolver: Option<RouteResolver>) {
        self.inner.state.lock().unwrap().resolver = resolver;
    }

    pub fn set_receive_root(&self, root: PathBuf) {
        self.inner.config.lock().unwrap().receive_root = root;
    }

    pub fn announce(&self) {
        let Some(register) = self.inner.local_register() else { return };
        let Some(d) = self.inner.discovery.lock().unwrap().clone() else { return };
        let a = Announcement {
            alias: register.alias,
            version: register.version,
            device_model: register.device_model,
            device_type: register.device_type,
            fingerprint: register.fingerprint,
            port: register.port,
            protocol: "https".into(),
            download: Some(false),
            announce: true,
        };
        let interfaces = self.inner.state.lock().unwrap().interfaces.clone().map(|p| p()).unwrap_or_default();
        tokio::spawn(async move {
            d.send_on(&a, &interfaces).await;
        });
    }

    /// 주소 직접 입력(멀티캐스트가 막힌 LAN). 지문을 돌려준다 — 신뢰는 사용자가 짧은 코드를 확인한 뒤.
    pub async fn add_device(&self, host: &str, port: u16) -> Result<Device, Error> {
        let register = self.inner.local_register().ok_or(Error::Local("DEVICE_NOT_FOUND"))?;
        let (info, fp) = self.inner.client.register(host, port, None, &register).await?;
        let device = self.inner.device_from(&fp, &info, host, port);
        self.inner.state.lock().unwrap().discovered.insert(fp.to_ascii_uppercase(), (device.clone(), Instant::now()));
        self.inner.note_address(&fp, host, port);
        self.inner.publish();
        Ok(device)
    }

    pub fn trust(&self, device: &Device, platform: Option<&str>) {
        self.inner.trust.trust(TrustedDevice {
            fingerprint: device.fingerprint.clone(),
            alias: device.alias.clone(),
            device_model: device.device_model.clone(),
            platform: platform.map(str::to_string),
            last_address: (!device.address.is_empty()).then(|| device.address.clone()),
            last_port: (device.port > 0).then_some(device.port),
            trusted_at: crate::transfer::now_secs(),
            last_seen: None,
            remote_enrolled: false,
            revoked_at: None,
            workspace: false,
        });
        self.inner.publish();
    }

    /// 신뢰 해제 — 이후 이 지문의 연결은 승인 창 없이 거부된다.
    pub fn revoke(&self, fingerprint: &str) {
        self.inner.trust.revoke(fingerprint);
        self.inner.publish();
    }

    pub fn send(&self, paths: Vec<PathBuf>, fingerprint: &str) -> Result<String, Error> {
        crate::send::enqueue(&self.inner, paths, fingerprint)
    }

    pub fn cancel(&self, id: &str) {
        crate::send::cancel(&self.inner, id);
    }

    pub fn retry(&self, id: &str) {
        crate::send::retry(&self.inner, id);
    }

    /// 이 기기에 닿을 후보 주소(LAN 탐색 → 경로 해석기 → 마지막 주소, 중복 제거). 가져가기 받기가 Mac을 찾을 때도 쓴다.
    pub fn endpoints_for(&self, fingerprint: &str) -> Vec<Endpoint> {
        crate::send::candidates(&self.inner, fingerprint)
    }

    pub fn resolve_incoming(&self, id: &str, decision: Decision) {
        let pending = {
            let mut st = self.inner.state.lock().unwrap();
            match &st.pending {
                Some(p) if p.request.id == id => st.pending.take(),
                _ => None,
            }
        };
        if let Some(p) = pending {
            let _ = p.decide.send(decision);
        }
    }
}

pub(crate) fn on_announcement(inner: &Arc<Inner>, a: Announcement, host: String) {
    if matches(&inner.identity.fingerprint, &a.fingerprint) || !dto::is_compatible(&a.version) || a.protocol != "https" {
        return;
    }
    let info = Info { alias: a.alias.clone(), version: a.version.clone(), device_model: a.device_model.clone(), device_type: a.device_type, fingerprint: a.fingerprint.clone(), download: a.download };
    let device = inner.device_from(&a.fingerprint, &info, &host, a.port);
    inner.state.lock().unwrap().discovered.insert(a.fingerprint.to_ascii_uppercase(), (device, Instant::now()));
    inner.trust.seen(&a.fingerprint, &host, a.port);
    inner.note_address(&a.fingerprint, &host, a.port);
    inner.publish();
    if a.announce {
        // 알린 지문으로 고정해 register로 응답한다(실패해도 무시 — 다음 알림에서 다시).
        if let Some(register) = inner.local_register() {
            let client = inner.client.clone();
            let fp = a.fingerprint.clone();
            tokio::spawn(async move {
                let _ = client.register(&host, a.port, Some(&fp), &register).await;
            });
        }
    }
}

impl Inner {
    /// 상대가 이 주소로 보였다 — 케이블(USB 계열) 길이면 따로 기억한다(v0.1.3 B12).
    pub(crate) fn note_address(&self, fingerprint: &str, host: &str, port: u16) {
        if port == 0 || self.lan_route(host) != "usb" {
            return;
        }
        self.state.lock().unwrap().usb_seen.insert(fingerprint.to_ascii_uppercase(), (host.to_string(), port, Instant::now()));
    }

    /// 같은 네트워크 주소의 경로 이름("local" · "usb"). 가르는 것이 없으면 "local".
    pub(crate) fn lan_route(&self, host: &str) -> String {
        let classifier = self.state.lock().unwrap().route_classifier.clone();
        classifier.map(|c| c(host)).filter(|r| is_lan_route(r)).unwrap_or_else(|| "local".into())
    }

    pub(crate) fn local_register(&self) -> Option<Register> {
        let port = self.state.lock().unwrap().port?;
        let config = self.config.lock().unwrap();
        Some(Register {
            alias: config.alias.clone(),
            version: dto::VERSION.into(),
            device_model: Some(config.device_model.clone()),
            device_type: Some(DeviceType::Desktop),
            fingerprint: self.identity.fingerprint.clone(),
            port,
            protocol: "https".into(),
            download: Some(false),
        })
    }

    pub(crate) fn local_info(&self) -> Info {
        let config = self.config.lock().unwrap();
        Info {
            alias: config.alias.clone(),
            version: dto::VERSION.into(),
            device_model: Some(config.device_model.clone()),
            device_type: Some(DeviceType::Desktop),
            fingerprint: self.identity.fingerprint.clone(),
            download: Some(false),
        }
    }

    pub(crate) fn device_from(&self, fp: &str, info: &Info, host: &str, port: u16) -> Device {
        Device {
            fingerprint: fp.to_ascii_uppercase(),
            alias: info.alias.clone(),
            device_model: info.device_model.clone(),
            device_type: info.device_type,
            address: host.to_string(),
            port,
            last_seen_secs_ago: Some(0),
            trusted: self.trust.is_trusted(fp),
            revoked: self.trust.is_revoked(fp),
        }
    }

    pub(crate) fn snapshot(&self) -> Snapshot {
        let st = self.state.lock().unwrap();
        let config = self.config.lock().unwrap();
        let mut devices: BTreeMap<String, Device> = st
            .discovered
            .iter()
            .map(|(k, (d, at))| {
                let mut d = d.clone();
                d.last_seen_secs_ago = Some(at.elapsed().as_secs());
                (k.clone(), d)
            })
            .collect();
        for t in self.trust.all() {
            devices.entry(t.fingerprint.clone()).or_insert_with(|| Device {
                fingerprint: t.fingerprint.clone(),
                alias: t.alias.clone(),
                device_model: t.device_model.clone(),
                device_type: Some(DeviceType::Desktop),
                address: t.last_address.clone().unwrap_or_default(),
                port: t.last_port.unwrap_or(0),
                last_seen_secs_ago: None,
                trusted: false,
                revoked: false,
            });
        }
        for d in devices.values_mut() {
            d.trusted = self.trust.is_trusted(&d.fingerprint);
            d.revoked = self.trust.is_revoked(&d.fingerprint);
        }
        let mut list: Vec<Device> = devices.into_values().collect();
        list.sort_by_key(|d| (!d.trusted, d.alias.clone()));
        Snapshot {
            running_port: st.port,
            discovery: st.discovery_on,
            local_alias: config.alias.clone(),
            local_fingerprint: self.identity.fingerprint.clone(),
            devices: list,
            transfers: {
                let progress = self.progress.lock().unwrap();
                let mut list = self.history.all();
                for r in list.iter_mut() {
                    if let Some(b) = progress.get(&r.id) {
                        r.bytes_transferred = r.bytes_transferred.max(*b);
                    }
                }
                list
            },
            pending: st.pending.as_ref().map(|p| p.request.clone()),
            message_revision: self.messages.revision(),
        }
    }

    pub(crate) fn publish(&self) {
        let _ = self.events.send(Event::Updated(Box::new(self.snapshot())));
    }

    /// 진행률 이벤트는 0.15초에 한 번만.
    pub(crate) fn publish_progress(&self) {
        let due = {
            let mut st = self.state.lock().unwrap();
            let due = st.last_progress_publish.elapsed() > Duration::from_millis(150);
            if due {
                st.last_progress_publish = Instant::now();
            }
            due
        };
        if due {
            self.publish();
        }
    }

    pub(crate) fn update(&self, id: &str, change: impl FnOnce(&mut Record)) {
        self.history.update(id, change);
    }

    /// 진행률만 메모리에 둔다.
    pub(crate) fn set_progress(&self, id: &str, bytes: u64) {
        self.progress.lock().unwrap().insert(id.to_string(), bytes);
        self.publish_progress();
    }

    /// 끝난 전송의 진행률을 기록에 한 번 옮기고 메모리에서 지운다.
    pub(crate) fn settle_progress(&self, id: &str) {
        if let Some(b) = self.progress.lock().unwrap().remove(id) {
            self.history.update(id, |r| r.bytes_transferred = r.bytes_transferred.max(b));
        }
    }
}
