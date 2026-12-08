//! 신뢰 기기 하나와의 원격 링크(WebRTC PeerConnection)와 그 위의 터널.
//!
//! - 기기마다 고정 루프백 포트(127.0.0.1:N)를 연다. LocalSend 클라이언트가 이 포트로 접속하면 필요할 때 링크를 맺고
//!   DataChannel로 상대의 LocalSend 포트까지 잇는다. 링크가 끊겨도 포트는 그대로라 상위는 주소를 다시 찾을 필요가 없다.
//! - offer는 항상 member 태그가 작은 쪽이 만든다(동시 offer 충돌 없음). 다른 쪽은 `Want`로 요청한다.
//! - Signaling 메시지는 K로 봉인하고, 받는 쪽 지문·순번·시각을 확인한다(위조·되돌려 보내기·재전송 거부).
//! - 링크 경로는 실제 선택된 ICE 후보 쌍으로 판정한다: 한쪽이라도 relay면 Relay, 아니면 Direct.

use std::net::SocketAddr;
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::{Duration, Instant};

use nb_signal_proto::ClientMessage;
use serde::{Deserialize, Serialize};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc;
use tokio::sync::oneshot;
use webrtc::data_channel::{DataChannel, RTCDataChannelInit};
use webrtc::peer_connection::*;

use crate::crypto::{signal_aad, PairKey, Sealer};
use crate::signal::SignalSender;
use crate::tunnel::{self, Mux, TunnelStats};

#[derive(Debug, Clone)]
pub struct PeerSpec {
    pub fingerprint: String,
    pub alias: String,
    pub key: PairKey,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum LinkState {
    Idle,
    Connecting,
    Connected,
    Failed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Route {
    /// P2P(호스트·서버 반사 후보) — 중계 없음.
    Direct,
    /// TURN 중계(암호문만 지남).
    Relay,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PeerStatus {
    pub fingerprint: String,
    pub online: bool,
    pub link: LinkState,
    pub route: Option<Route>,
    pub tunnel_port: u16,
    pub detail: Option<String>,
}

#[derive(Serialize, Deserialize)]
#[serde(tag = "k", rename_all = "snake_case")]
enum PeerSignal {
    Want,
    Offer { session: String, sdp: RTCSessionDescription },
    Answer { session: String, sdp: RTCSessionDescription },
    Bye { session: String },
    Revoke,
}

#[derive(Serialize, Deserialize)]
struct Envelope {
    seq: u64,
    ts: u64,
    to: String,
    body: PeerSignal,
}

pub(crate) enum WorkerInput {
    Presence(bool),
    Signal(String),
    TurnCreds(RTCIceServer),
    ServerUp { stun: Vec<String>, turn: bool },
    ServerDown,
    Revoke,
    Shutdown,
}

pub(crate) enum WorkerOutput {
    Status(PeerStatus),
    RevokedByPeer(String),
}

pub(crate) struct WorkerContext {
    pub my_fingerprint: String,
    pub local_service: SocketAddr,
    pub force_relay: bool,
    pub idle_timeout: Duration,
    pub signal: Option<SignalSender>,
    pub out: mpsc::UnboundedSender<WorkerOutput>,
}

enum PcEvent {
    State(RTCPeerConnectionState),
    Gathered,
    Channel(Arc<dyn DataChannel>),
    /// 다중화 채널이 열렸다 = SCTP association 성립. 이때부터 TCP를 실어 나른다.
    ControlOpen,
}

struct Handler(mpsc::UnboundedSender<PcEvent>);

#[async_trait::async_trait]
impl PeerConnectionEventHandler for Handler {
    async fn on_ice_gathering_state_change(&self, state: RTCIceGatheringState) {
        if state == RTCIceGatheringState::Complete {
            let _ = self.0.send(PcEvent::Gathered);
        }
    }
    async fn on_connection_state_change(&self, state: RTCPeerConnectionState) {
        let _ = self.0.send(PcEvent::State(state));
    }
    async fn on_data_channel(&self, dc: Arc<dyn DataChannel>) {
        let _ = self.0.send(PcEvent::Channel(dc));
    }
}

const SEND_BUFFER_LIMIT: usize = 2 * 1024 * 1024;
const MAX_QUEUED_TCP: usize = 16;
const CLOCK_SKEW: u64 = 600_000;

pub(crate) struct Worker {
    spec: PeerSpec,
    ctx: WorkerContext,
    room: String,
    my_member: String,
    initiator: bool,
    sealer: Sealer,
    listener: TcpListener,
    stats: Arc<TunnelStats>,
    online: bool,
    server_up: bool,
    stun: Vec<String>,
    turn_offered: bool,
    turn: Option<RTCIceServer>,
    pc: Option<Arc<dyn PeerConnection>>,
    pc_events: Option<mpsc::UnboundedReceiver<PcEvent>>,
    pc_tx: Option<mpsc::UnboundedSender<PcEvent>>,
    mux: Option<Mux>,
    session: Option<String>,
    link: LinkState,
    route: Option<Route>,
    deadline: Option<Instant>,
    queued: Vec<TcpStream>,
    seq_out: u64,
    seq_in: u64,
    last_activity: Instant,
    detail: Option<String>,
    pending_offer: Option<Instant>,
    pending_answer: Option<(String, RTCSessionDescription, Instant)>,
}

impl Worker {
    pub(crate) async fn bind(spec: PeerSpec, ctx: WorkerContext) -> std::io::Result<Self> {
        let listener = TcpListener::bind("127.0.0.1:0").await?;
        let my_member = spec.key.member_tag(&ctx.my_fingerprint);
        let their_member = spec.key.member_tag(&spec.fingerprint);
        Ok(Self {
            room: spec.key.room_id(),
            initiator: my_member < their_member,
            sealer: spec.key.sealer(),
            my_member,
            spec,
            ctx,
            listener,
            stats: Arc::new(TunnelStats::default()),
            online: false,
            server_up: false,
            stun: vec![],
            turn_offered: false,
            turn: None,
            pc: None,
            pc_events: None,
            pc_tx: None,
            mux: None,
            session: None,
            link: LinkState::Idle,
            route: None,
            deadline: None,
            queued: vec![],
            seq_out: 0,
            seq_in: 0,
            last_activity: Instant::now(),
            detail: None,
            pending_offer: None,
            pending_answer: None,
        })
    }

    pub(crate) fn port(&self) -> u16 {
        self.listener.local_addr().map(|a| a.port()).unwrap_or(0)
    }

    pub(crate) async fn run(mut self, mut inputs: mpsc::UnboundedReceiver<WorkerInput>) {
        self.publish();
        let mut tick = tokio::time::interval(Duration::from_secs(1));
        loop {
            tokio::select! {
                input = inputs.recv() => match input {
                    None | Some(WorkerInput::Shutdown) => break,
                    Some(WorkerInput::Revoke) => {
                        // 폐기 통지를 먼저 보내고 room을 떠난다(같은 송신 큐라 순서가 지켜진다).
                        self.send_signal(PeerSignal::Revoke);
                        if let Some(signal) = &self.ctx.signal {
                            signal.send(ClientMessage::Leave { rooms: vec![self.room.clone()] });
                        }
                        break;
                    }
                    Some(i) => if self.on_input(i).await { break },
                },
                accepted = self.listener.accept() => if let Ok((tcp, _)) = accepted { self.on_tcp(tcp).await },
                event = recv_pc(&mut self.pc_events) => self.on_pc_event(event).await,
                _ = tick.tick() => self.on_tick().await,
            }
        }
        self.teardown(None, LinkState::Idle).await;
    }

    /// true를 돌려주면 작업을 끝낸다(상대가 폐기).
    async fn on_input(&mut self, input: WorkerInput) -> bool {
        match input {
            WorkerInput::Presence(online) => {
                self.online = online;
                if online && self.need_turn() {
                    self.request_turn();
                }
                if online && !self.queued.is_empty() {
                    self.ensure_link().await;
                }
                self.publish();
            }
            WorkerInput::ServerUp { stun, turn } => {
                self.server_up = true;
                self.stun = stun;
                self.turn_offered = turn;
            }
            WorkerInput::ServerDown => {
                // P2P 링크는 Signaling 없이도 유지된다 — 표시만 바꾼다.
                self.server_up = false;
                self.online = false;
                self.publish();
            }
            WorkerInput::TurnCreds(server) => {
                self.turn = Some(server);
                if self.pending_offer.take().is_some() {
                    self.offer().await;
                }
                if let Some((session, sdp, _)) = self.pending_answer.take() {
                    self.answer(session, sdp).await;
                }
            }
            WorkerInput::Signal(data) => return self.on_signal(&data).await,
            WorkerInput::Revoke | WorkerInput::Shutdown => {}
        }
        false
    }

    async fn on_signal(&mut self, data: &str) -> bool {
        let their_member = self.spec.key.member_tag(&self.spec.fingerprint);
        let Ok(plain) = self.sealer.open(&signal_aad(&self.room, &their_member), data) else { return false };
        let Ok(env) = serde_json::from_slice::<Envelope>(&plain) else { return false };
        let now = now_ms();
        if !env.to.eq_ignore_ascii_case(&self.ctx.my_fingerprint) || env.seq <= self.seq_in || env.ts.abs_diff(now) > CLOCK_SKEW {
            return false; // 다른 기기용·재전송·시계 범위 밖
        }
        self.seq_in = env.seq;
        log::debug!("[remote] signal in {:?}", std::mem::discriminant(&env.body));
        match env.body {
            PeerSignal::Revoke => {
                let _ = self.ctx.out.send(WorkerOutput::RevokedByPeer(self.spec.fingerprint.clone()));
                return true;
            }
            PeerSignal::Want if self.initiator => self.ensure_link().await,
            PeerSignal::Offer { session, sdp } if !self.initiator => {
                if self.need_turn() {
                    self.request_turn();
                    self.pending_answer = Some((session, sdp, Instant::now()));
                } else {
                    self.answer(session, sdp).await;
                }
            }
            PeerSignal::Answer { session, sdp } if self.session.as_deref() == Some(session.as_str()) => {
                if let Some(pc) = &self.pc
                    && let Err(e) = pc.set_remote_description(sdp).await {
                        self.teardown(Some(format!("answer: {e}")), LinkState::Failed).await;
                    }
            }
            PeerSignal::Bye { session } if self.session.as_deref() == Some(session.as_str()) => {
                self.teardown(None, LinkState::Idle).await;
            }
            _ => {}
        }
        false
    }

    async fn on_tcp(&mut self, tcp: TcpStream) {
        self.last_activity = Instant::now();
        if self.link == LinkState::Connected
            && let Some(mux) = &self.mux
        {
            mux.open(tcp);
            return;
        }
        if self.queued.len() >= MAX_QUEUED_TCP {
            return; // 넘치면 끊는다 — 클라이언트가 재시도한다
        }
        self.queued.push(tcp);
        self.ensure_link().await;
    }

    async fn ensure_link(&mut self) {
        if matches!(self.link, LinkState::Connecting | LinkState::Connected) {
            return;
        }
        if !self.server_up || !self.online {
            self.detail = Some(if self.server_up { "peer offline".into() } else { "signaling offline".into() });
            self.queued.clear(); // 연결할 수 없음을 바로 알린다(대기 연결을 닫는다)
            self.link = LinkState::Failed;
            self.publish();
            return;
        }
        self.link = LinkState::Connecting;
        self.detail = None;
        self.deadline = Some(Instant::now() + Duration::from_secs(40));
        self.publish();
        if self.initiator && self.need_turn() {
            self.request_turn();
            self.pending_offer = Some(Instant::now());
        } else if self.initiator {
            self.offer().await;
        } else {
            self.send_signal(PeerSignal::Want);
        }
    }

    /// TURN을 제공하는 서버인데 쓸 수 있는 자격이 없으면(없음·10분 안에 만료) 새로 받는다.
    fn need_turn(&self) -> bool {
        if !self.turn_offered {
            return false;
        }
        let expiry = self.turn.as_ref().and_then(|t| t.username.split(':').next()?.parse::<u64>().ok());
        expiry.is_none_or(|e| e < now_ms() / 1000 + 600)
    }

    fn request_turn(&self) {
        if let Some(signal) = &self.ctx.signal {
            signal.send(ClientMessage::Turn { room: self.room.clone() });
        }
    }

    fn ice_servers(&self) -> Vec<RTCIceServer> {
        let mut servers = vec![];
        if !self.stun.is_empty() {
            servers.push(RTCIceServer { urls: self.stun.clone(), ..Default::default() });
        }
        if let Some(turn) = &self.turn {
            servers.push(turn.clone());
        }
        servers
    }

    async fn new_pc(&mut self) -> Result<Arc<dyn PeerConnection>, String> {
        let servers = self.ice_servers();
        let policy = if self.ctx.force_relay { RTCIceTransportPolicy::Relay } else { RTCIceTransportPolicy::All };
        let (tx, rx) = mpsc::unbounded_channel();
        let config = RTCConfigurationBuilder::new().with_ice_servers(servers).with_ice_transport_policy(policy).build();
        self.pc_tx = Some(tx.clone());
        let pc = PeerConnectionBuilder::new()
            .with_configuration(config)
            .with_handler(Arc::new(Handler(tx)))
            .with_udp_addrs(vec!["0.0.0.0:0".to_string()])
            .with_data_channel_send_buffer_limit(SEND_BUFFER_LIMIT)
            .build()
            .await
            .map_err(|e| e.to_string())?;
        let pc: Arc<dyn PeerConnection> = Arc::new(pc);
        self.pc = Some(pc.clone());
        self.pc_events = Some(rx);
        Ok(pc)
    }

    async fn offer(&mut self) {
        let session = format!("{:016x}", rand::random::<u64>());
        let result: Result<(), String> = async {
            let pc = self.new_pc().await?;
            // 다중화 채널 하나를 offer 전에 만든다(링크가 끝날 때까지 닫지 않는다). 이 채널 덕분에 offer에 SCTP 구간이 들어가고,
            // 받는 쪽은 association이 성립한 뒤에야 채널을 알린다(webrtc 0.21) — 첫 데이터가 채널보다 먼저 도착하지 않는다.
            let init = RTCDataChannelInit { ordered: true, ..Default::default() };
            let dc = pc.create_data_channel(tunnel::MUX_LABEL, Some(init)).await.map_err(|e| e.to_string())?;
            let (opened_tx, opened_rx) = oneshot::channel();
            self.mux = Some(Mux::start(dc, true, self.ctx.local_service, self.stats.clone(), opened_tx));
            if let Some(tx) = self.pc_tx.clone() {
                tokio::spawn(async move {
                    if opened_rx.await.is_ok() {
                        let _ = tx.send(PcEvent::ControlOpen);
                    }
                });
            }
            let offer = pc.create_offer(None).await.map_err(|e| e.to_string())?;
            pc.set_local_description(offer).await.map_err(|e| e.to_string())?;
            self.wait_gathered().await;
            let local = pc.local_description().await.ok_or("no local description")?;
            self.session = Some(session.clone());
            self.send_signal(PeerSignal::Offer { session, sdp: local });
            Ok(())
        }
        .await;
        if let Err(e) = result {
            self.teardown(Some(format!("offer: {e}")), LinkState::Failed).await;
        }
    }

    async fn answer(&mut self, session: String, sdp: RTCSessionDescription) {
        self.close_pc().await;
        self.link = LinkState::Connecting;
        self.deadline = Some(Instant::now() + Duration::from_secs(40));
        self.publish();
        let result: Result<(), String> = async {
            let pc = self.new_pc().await?;
            pc.set_remote_description(sdp).await.map_err(|e| e.to_string())?;
            let answer = pc.create_answer(None).await.map_err(|e| e.to_string())?;
            pc.set_local_description(answer).await.map_err(|e| e.to_string())?;
            self.wait_gathered().await;
            let local = pc.local_description().await.ok_or("no local description")?;
            self.session = Some(session.clone());
            self.send_signal(PeerSignal::Answer { session, sdp: local });
            Ok(())
        }
        .await;
        if let Err(e) = result {
            self.teardown(Some(format!("answer: {e}")), LinkState::Failed).await;
        }
    }

    /// 후보 수집 완료까지(최대 8초). 그동안 온 다른 이벤트는 수집 전에 생길 수 없는 것들뿐이다.
    async fn wait_gathered(&mut self) {
        let Some(rx) = self.pc_events.as_mut() else { return };
        let _ = tokio::time::timeout(Duration::from_secs(8), async {
            while let Some(e) = rx.recv().await {
                if matches!(e, PcEvent::Gathered) {
                    break;
                }
            }
        })
        .await;
    }

    async fn on_pc_event(&mut self, event: Option<PcEvent>) {
        if let Some(PcEvent::State(state)) = &event {
            log::debug!("[remote] pc state {state}");
        }
        match event {
            Some(PcEvent::ControlOpen) => {
                self.route = self.selected_route().await;
                self.link = LinkState::Connected;
                self.deadline = None;
                self.detail = None;
                self.last_activity = Instant::now();
                if let Some(mux) = &self.mux {
                    for tcp in self.queued.drain(..) {
                        mux.open(tcp);
                    }
                }
                self.publish();
            }
            Some(PcEvent::State(RTCPeerConnectionState::Failed)) => {
                self.teardown(Some("ICE failed (no direct path and no relay)".into()), LinkState::Failed).await
            }
            Some(PcEvent::State(RTCPeerConnectionState::Closed)) => self.teardown(None, LinkState::Idle).await,
            Some(PcEvent::Channel(dc)) => {
                let label = dc.label().await.unwrap_or_default();
                if label == tunnel::MUX_LABEL && !self.initiator && self.mux.is_none() {
                    // 받는 쪽: 상대가 연 다중화 채널은 이미 열린 상태로 알려진다.
                    let (opened_tx, _) = oneshot::channel();
                    self.mux = Some(Mux::start(dc, false, self.ctx.local_service, self.stats.clone(), opened_tx));
                    if let Some(tx) = &self.pc_tx {
                        let _ = tx.send(PcEvent::ControlOpen);
                    }
                } else {
                    log::debug!("[remote] unexpected inbound channel {label} {:?} closed", dc.id());
                    let _ = dc.close().await; // 알 수 없는 채널은 받지 않는다
                }
            }
            Some(_) => {}
            None => self.pc_events = None,
        }
    }

    async fn on_tick(&mut self) {
        // TURN 자격이 3초 안에 오지 않으면 STUN(직접 경로)만으로 진행한다.
        if self.pending_offer.is_some_and(|t| t.elapsed() > Duration::from_secs(3)) {
            self.pending_offer = None;
            self.offer().await;
        }
        if self.pending_answer.as_ref().is_some_and(|(_, _, t)| t.elapsed() > Duration::from_secs(3))
            && let Some((session, sdp, _)) = self.pending_answer.take() {
                self.answer(session, sdp).await;
            }
        if self.deadline.is_some_and(|d| Instant::now() > d) {
            self.teardown(Some("link timeout".into()), LinkState::Failed).await;
            return;
        }
        if self.link == LinkState::Connected {
            let idle = self.stats.active.load(Ordering::Relaxed) == 0;
            if !idle {
                self.last_activity = Instant::now();
            } else if self.last_activity.elapsed() > self.ctx.idle_timeout {
                if let Some(session) = self.session.clone() {
                    self.send_signal(PeerSignal::Bye { session });
                }
                self.teardown(None, LinkState::Idle).await;
            }
        }
    }

    async fn selected_route(&self) -> Option<Route> {
        let pc = self.pc.as_ref()?;
        let pair = pc.sctp().await?.transport().ice_transport().get_selected_candidate_pair().await.ok()??;
        let relay = |t: RTCIceCandidateType| t == RTCIceCandidateType::Relay;
        Some(if relay(pair.local().typ) || relay(pair.remote().typ) { Route::Relay } else { Route::Direct })
    }

    async fn close_pc(&mut self) {
        if let Some(pc) = self.pc.take() {
            let _ = pc.close().await;
        }
        self.pc_events = None;
        self.pc_tx = None;
        self.mux = None; // 모든 터널 연결이 닫힌다
        self.session = None;
        self.route = None;
    }

    async fn teardown(&mut self, detail: Option<String>, state: LinkState) {
        self.close_pc().await;
        self.queued.clear();
        self.deadline = None;
        self.pending_offer = None;
        self.pending_answer = None;
        self.link = state;
        self.detail = detail;
        self.publish();
    }

    fn send_signal(&mut self, body: PeerSignal) {
        let Some(signal) = &self.ctx.signal else { return };
        self.seq_out = (self.seq_out + 1).max(now_ms());
        let env = Envelope { seq: self.seq_out, ts: now_ms(), to: self.spec.fingerprint.to_ascii_uppercase(), body };
        let data = self.sealer.seal(&signal_aad(&self.room, &self.my_member), &serde_json::to_vec(&env).unwrap());
        signal.send(ClientMessage::Send { room: self.room.clone(), data });
    }

    fn publish(&self) {
        log::debug!(
            "[remote] peer {} online={} link={:?} route={:?} detail={:?}",
            &self.spec.fingerprint[..8.min(self.spec.fingerprint.len())],
            self.online,
            self.link,
            self.route,
            self.detail
        );
        let _ = self.ctx.out.send(WorkerOutput::Status(PeerStatus {
            fingerprint: self.spec.fingerprint.clone(),
            online: self.online,
            link: self.link,
            route: self.route,
            tunnel_port: self.port(),
            detail: self.detail.clone(),
        }));
    }
}

async fn recv_pc(rx: &mut Option<mpsc::UnboundedReceiver<PcEvent>>) -> Option<PcEvent> {
    match rx {
        Some(rx) => rx.recv().await,
        None => futures::future::pending().await,
    }
}

fn now_ms() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}
