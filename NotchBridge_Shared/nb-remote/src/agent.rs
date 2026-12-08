//! 원격 연결 조정자 — Signaling 연결 하나, 신뢰 기기마다 링크 작업 하나, 원격 등록(페어링) 한 건.
//!
//! 상위(Windows Agent UI · Mac helper의 JSON 줄 프로토콜)는 명령을 보내고 이벤트를 받는다.
//! 서버가 설정되지 않았으면 원격은 꺼진 상태(`Disabled`)로, LAN 전송에는 영향이 없다.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use nb_signal_proto::{ClientMessage, ErrorCode, RoomJoin, ServerMessage};
use tokio::sync::mpsc;
use webrtc::peer_connection::RTCIceServer;

use crate::crypto::{signal_aad, PairKey};
use crate::enroll::{ClientStatus, EnrollClient, EnrollHost, HostEvent, HostProvision, Transport};
use crate::pairing::{PairCode, PairEvent, PairIdentity, PairingSession, Role};
use crate::provision::Provisioning;
use crate::peer::{PeerSpec, PeerStatus, Worker, WorkerContext, WorkerInput, WorkerOutput};
use crate::signal::{self, ServerConfig, SignalEvent, SignalSender};

#[derive(Debug, Clone)]
pub struct AgentConfig {
    pub server: Option<ServerConfig>,
    pub identity: PairIdentity,
    /// 이 기기의 LocalSend 수신 포트(터널 도착지). 항상 루프백.
    pub local_service: SocketAddr,
    /// 시험·진단용: TURN 중계만 쓴다.
    pub force_relay: bool,
    pub idle_timeout: Duration,
    pub client_name: String,
}

#[derive(Debug)]
pub enum Command {
    SetPeers(Vec<PeerSpec>),
    PairStart,
    PairJoin(String),
    PairDecide(bool),
    PairCancel,
    /// 신뢰 해제 — 상대에게 봉인된 폐기 통지를 보내고 room을 떠난다.
    Revoke(String),
    /// (Mac) 대기 중인 사전 설정 목록 — 원격 등록 room에 들어가 기다린다.
    SetProvisions(Vec<HostProvision>),
    /// (Mac) LAN 등록 프레임 — Swift가 HTTPS로 받은 것을 TLS 클라이언트 지문과 함께 넘긴다.
    EnrollFrames { session: String, id: String, tls_fp: String, frames: Vec<String> },
    /// (Mac) 사용자 결정.
    EnrollDecide { id: String, accept: bool },
    /// (Windows) 다른 네트워크에서 사전 설정 등록 — 등록 room에서 Mac을 기다린다.
    EnrollJoin(Box<Provisioning>),
    EnrollStop,
    Shutdown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum SignalState {
    Disabled,
    Connecting,
    Connected,
    Offline,
}

#[derive(Debug, Clone, PartialEq)]
pub enum AgentEvent {
    Signal { state: SignalState, detail: Option<String>, turn: bool },
    Peer(PeerStatus),
    PairCode { code: String, expires_in: u64 },
    PairVerify { peer: PairIdentity, sas: String },
    Paired { peer: PairIdentity, key: PairKey },
    PairFailed(String),
    RevokedByPeer(String),
    /// (Mac) 등록 이벤트. `Frames`는 LAN 세션 것만 나온다(원격 세션은 agent가 room으로 보낸다).
    Enroll(HostEvent),
    /// (Windows) 원격 등록 진행 상태.
    EnrollClient(ClientStatus),
}

#[derive(Clone)]
pub struct Agent {
    commands: mpsc::UnboundedSender<Command>,
}

impl Agent {
    pub fn send(&self, command: Command) {
        let _ = self.commands.send(command);
    }
}

pub fn spawn(config: AgentConfig) -> (Agent, mpsc::UnboundedReceiver<AgentEvent>) {
    let (cmd_tx, cmd_rx) = mpsc::unbounded_channel();
    let (event_tx, event_rx) = mpsc::unbounded_channel();
    tokio::spawn(run(config, cmd_rx, event_tx));
    (Agent { commands: cmd_tx }, event_rx)
}

struct WorkerHandle {
    fingerprint: String,
    inputs: mpsc::UnboundedSender<WorkerInput>,
}

struct Pairing {
    role: Role,
    nameplate: Option<String>,
    session: Option<PairingSession>,
}

/// (Windows) 등록 room 하나에서 도는 클라이언트.
struct RemoteEnroll {
    room: String,
    key: PairKey,
    client: EnrollClient,
    started: bool,
}

const ENROLL_W2M: &str = "w2m";
const ENROLL_M2W: &str = "m2w";

#[derive(serde::Serialize, serde::Deserialize)]
struct EnrollEnvelope {
    session: String,
    #[serde(default)]
    frames: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

fn enroll_aad(room: &str, direction: &str) -> Vec<u8> {
    let mut aad = signal_aad(room, "enroll");
    aad.extend_from_slice(direction.as_bytes());
    aad
}

fn now_secs() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

struct State {
    config: AgentConfig,
    events: mpsc::UnboundedSender<AgentEvent>,
    signal: Option<SignalSender>,
    rooms: Arc<Mutex<Vec<RoomJoin>>>,
    workers: HashMap<String, WorkerHandle>,
    worker_out: mpsc::UnboundedSender<WorkerOutput>,
    server_up: Option<(Vec<String>, bool)>,
    pairing: Option<Pairing>,
    enroll: EnrollHost,
    /// (Mac) 등록 room → (등록 ID, room 키).
    enroll_rooms: HashMap<String, (String, PairKey)>,
    remote_enroll: Option<RemoteEnroll>,
    /// 서버 연결 전에 추가한 room. Signaling 작업의 재가입 목록(`on_connect`)은 연결 순간의 목록이라, 그 뒤 agent가
    /// "연결됨"을 처리하기 전에 추가된 room이 빠질 수 있다 — "연결됨"을 처리할 때 이 room들을 다시 Join한다(중복 Join은 무해).
    joined_while_down: Vec<RoomJoin>,
}

async fn run(config: AgentConfig, mut commands: mpsc::UnboundedReceiver<Command>, events: mpsc::UnboundedSender<AgentEvent>) {
    let (signal_tx, mut signal_rx) = mpsc::unbounded_channel();
    let (worker_out, mut worker_rx) = mpsc::unbounded_channel();
    let rooms: Arc<Mutex<Vec<RoomJoin>>> = Arc::new(Mutex::new(vec![]));
    let mut state = State {
        signal: None,
        rooms: rooms.clone(),
        workers: HashMap::new(),
        worker_out,
        server_up: None,
        pairing: None,
        enroll: EnrollHost::new(config.identity.clone()),
        enroll_rooms: HashMap::new(),
        remote_enroll: None,
        joined_while_down: vec![],
        events: events.clone(),
        config,
    };
    match state.config.server.clone() {
        Some(server) => {
            let joins = rooms.clone();
            let on_connect: Arc<dyn Fn() -> Vec<ClientMessage> + Send + Sync> = Arc::new(move || {
                let rooms = joins.lock().unwrap().clone();
                if rooms.is_empty() { vec![] } else { vec![ClientMessage::Join { rooms }] }
            });
            let (sender, _task) = signal::spawn(server, state.config.client_name.clone(), on_connect, signal_tx);
            state.signal = Some(sender);
            state.emit(AgentEvent::Signal { state: SignalState::Connecting, detail: None, turn: false });
        }
        None => state.emit(AgentEvent::Signal { state: SignalState::Disabled, detail: Some("server not configured".into()), turn: false }),
    }
    loop {
        tokio::select! {
            command = commands.recv() => match command {
                None | Some(Command::Shutdown) => break,
                Some(c) => state.on_command(c).await,
            },
            Some(event) = signal_rx.recv() => state.on_signal(event),
            Some(out) = worker_rx.recv() => state.on_worker(out),
        }
    }
    for (_, w) in state.workers.drain() {
        let _ = w.inputs.send(WorkerInput::Shutdown);
    }
}

impl State {
    fn emit(&self, event: AgentEvent) {
        let _ = self.events.send(event);
    }

    fn send(&self, msg: ClientMessage) {
        if let Some(s) = &self.signal {
            s.send(msg);
        }
    }

    async fn on_command(&mut self, command: Command) {
        match command {
            Command::SetPeers(peers) => self.set_peers(peers).await,
            Command::PairStart => {
                if self.server_up.is_none() {
                    return self.emit(AgentEvent::PairFailed("remote server not connected".into()));
                }
                self.cancel_pairing();
                self.pairing = Some(Pairing { role: Role::Owner, nameplate: None, session: None });
                self.send(ClientMessage::PakeOpen);
            }
            Command::PairJoin(text) => {
                let Some(code) = PairCode::parse(&text) else { return self.emit(AgentEvent::PairFailed("invalid code".into())) };
                if self.server_up.is_none() {
                    return self.emit(AgentEvent::PairFailed("remote server not connected".into()));
                }
                self.cancel_pairing();
                let session = PairingSession::new(Role::Joiner, &code, self.config.identity.clone());
                self.pairing = Some(Pairing { role: Role::Joiner, nameplate: Some(code.nameplate.clone()), session: Some(session) });
                self.send(ClientMessage::PakeClaim { nameplate: code.nameplate });
            }
            Command::PairDecide(accept) => {
                let events = self.pairing.as_mut().and_then(|p| p.session.as_mut()).map(|s| s.decide(accept)).unwrap_or_default();
                self.on_pair_events(events);
            }
            Command::PairCancel => self.cancel_pairing(),
            Command::Revoke(fingerprint) => {
                let room = self.workers.iter().find(|(_, w)| w.fingerprint.eq_ignore_ascii_case(&fingerprint)).map(|(r, _)| r.clone());
                if let Some(room) = room {
                    if let Some(w) = self.workers.remove(&room) {
                        let _ = w.inputs.send(WorkerInput::Revoke); // 작업이 통지 후 room을 떠난다
                    }
                    self.rooms.lock().unwrap().retain(|j| j.room != room);
                }
            }
            Command::SetProvisions(list) => self.set_provisions(list),
            Command::EnrollFrames { session, id, tls_fp, frames } => {
                let events = self.enroll.on_frames(&session, &id, Transport::Lan, Some(&tls_fp), frames, now_secs());
                self.on_host_events(events);
            }
            Command::EnrollDecide { id, accept } => {
                let events = self.enroll.decide(&id, accept);
                self.on_host_events(events);
            }
            Command::EnrollJoin(prov) => self.enroll_join(*prov),
            Command::EnrollStop => self.enroll_stop(),
            Command::Shutdown => {}
        }
    }

    fn set_provisions(&mut self, list: Vec<HostProvision>) {
        let events = self.enroll.set_provisions(list);
        self.on_host_events(events);
        let wanted: HashMap<String, (String, PairKey)> =
            self.enroll.room_provisions(now_secs()).into_iter().map(|(id, key)| (key.room_id(), (id, key))).collect();
        let removed: Vec<String> = self.enroll_rooms.keys().filter(|r| !wanted.contains_key(*r)).cloned().collect();
        let added: Vec<RoomJoin> = wanted
            .iter()
            .filter(|(r, _)| !self.enroll_rooms.contains_key(*r))
            .map(|(room, (_, key))| RoomJoin { room: room.clone(), member: key.member_tag(&self.config.identity.fingerprint) })
            .collect();
        self.enroll_rooms = wanted;
        self.update_rooms(removed, added);
    }

    fn update_rooms(&mut self, removed: Vec<String>, added: Vec<RoomJoin>) {
        {
            let mut rooms = self.rooms.lock().unwrap();
            rooms.retain(|j| !removed.contains(&j.room));
            rooms.extend(added.iter().cloned());
        }
        if !removed.is_empty() {
            self.send(ClientMessage::Leave { rooms: removed });
        }
        if !added.is_empty() {
            if self.server_up.is_some() {
                self.send(ClientMessage::Join { rooms: added });
            } else {
                self.joined_while_down.extend(added);
            }
        }
    }

    fn on_host_events(&mut self, events: Vec<HostEvent>) {
        for event in events {
            // 원격 세션 이름은 `r:<등록 ID>:<Windows 세션>` — Windows에는 자기 세션 값만 돌려준다.
            let remote_session = match &event {
                HostEvent::Frames { session, .. } | HostEvent::Failed { session, .. } => {
                    session.strip_prefix("r:").and_then(|rest| rest.split_once(':')).map(|(_, win)| win.to_string())
                }
                _ => None,
            };
            match (remote_session, event) {
                (Some(win_session), HostEvent::Frames { session, frames }) => {
                    self.send_enroll_host(&session, EnrollEnvelope { session: win_session, frames, error: None });
                }
                (Some(win_session), HostEvent::Failed { id, session, reason }) => {
                    self.send_enroll_host(&session, EnrollEnvelope { session: win_session, frames: vec![], error: Some(reason.clone()) });
                    self.emit(AgentEvent::Enroll(HostEvent::Failed { id, session, reason }));
                }
                (_, event) => self.emit(AgentEvent::Enroll(event)),
            }
        }
    }

    /// (Mac) 원격 세션 `r:<id>:<Windows 세션>`의 응답을 그 등록 room으로 보낸다.
    fn send_enroll_host(&self, host_session: &str, envelope: EnrollEnvelope) {
        let Some(id) = host_session.strip_prefix("r:").and_then(|s| s.split(':').next()) else { return };
        let Some((room, (_, key))) = self.enroll_rooms.iter().find(|(_, (i, _))| i == id) else { return };
        let data = key.sealer().seal(&enroll_aad(room, ENROLL_M2W), &serde_json::to_vec(&envelope).unwrap());
        self.send(ClientMessage::Send { room: room.clone(), data });
    }

    fn enroll_join(&mut self, prov: Provisioning) {
        self.enroll_stop();
        let key = prov.secret.room_key();
        let room = key.room_id();
        let join = RoomJoin { room: room.clone(), member: key.member_tag(&self.config.identity.fingerprint) };
        let client = EnrollClient::new(prov, self.config.identity.clone());
        self.remote_enroll = Some(RemoteEnroll { room, key, client, started: false });
        log::debug!("[remote] enroll join (server up: {})", self.server_up.is_some());
        self.update_rooms(vec![], vec![join]);
        // 서버가 설정되지 않았을 때만 바로 실패. 연결 중이면 연결 뒤 room에 들어가 Mac을 기다린다.
        if self.signal.is_none() {
            self.emit(AgentEvent::EnrollClient(ClientStatus::Failed("remote server not configured".into())));
        }
    }

    fn enroll_stop(&mut self) {
        if let Some(r) = self.remote_enroll.take() {
            self.update_rooms(vec![r.room], vec![]);
        }
    }

    fn send_enroll_client(&self, frames: Vec<String>) {
        let Some(r) = &self.remote_enroll else { return };
        if frames.is_empty() {
            return;
        }
        let envelope = EnrollEnvelope { session: r.client.session.clone(), frames, error: None };
        let data = r.key.sealer().seal(&enroll_aad(&r.room, ENROLL_W2M), &serde_json::to_vec(&envelope).unwrap());
        self.send(ClientMessage::Send { room: r.room.clone(), data });
    }

    /// 등록 room 메시지면 처리하고 true.
    fn on_enroll_room(&mut self, room: &str, data: &str) -> bool {
        if let Some((id, key)) = self.enroll_rooms.get(room).cloned() {
            let Ok(plain) = key.sealer().open(&enroll_aad(room, ENROLL_W2M), data) else { return true };
            let Ok(env) = serde_json::from_slice::<EnrollEnvelope>(&plain) else { return true };
            let session = format!("r:{id}:{}", env.session);
            let events = self.enroll.on_frames(&session, &id, Transport::Remote, None, env.frames, now_secs());
            self.on_host_events(events);
            return true;
        }
        let Some(r) = self.remote_enroll.as_mut().filter(|r| r.room == room) else { return false };
        let Ok(plain) = r.key.sealer().open(&enroll_aad(room, ENROLL_M2W), data) else { return true };
        let Ok(env) = serde_json::from_slice::<EnrollEnvelope>(&plain) else { return true };
        if env.session != r.client.session {
            return true;
        }
        let before = r.client.status().clone();
        let out = r.client.on_frames(&env.frames);
        if let Some(reason) = env.error {
            r.client.fail(&reason);
        }
        let status = r.client.status().clone();
        self.send_enroll_client(out);
        if status != before {
            if matches!(status, ClientStatus::Done { .. } | ClientStatus::Failed(_)) {
                self.enroll_stop();
            }
            self.emit(AgentEvent::EnrollClient(status));
        }
        true
    }

    /// 등록 room에 상대가 들어오면 Windows가 첫 프레임을 보낸다.
    fn on_enroll_presence(&mut self, room: &str, peers: u32) -> bool {
        if self.enroll_rooms.contains_key(room) {
            return true;
        }
        let Some(r) = self.remote_enroll.as_mut().filter(|r| r.room == room) else { return false };
        log::debug!("[remote] enroll room presence peers={peers} started={}", r.started);
        if peers > 0 && !r.started {
            r.started = true;
            let frames = r.client.start();
            self.send_enroll_client(frames);
            self.emit(AgentEvent::EnrollClient(ClientStatus::Exchanging));
        }
        true
    }

    async fn set_peers(&mut self, peers: Vec<PeerSpec>) {
        let wanted: HashMap<String, PeerSpec> = peers.into_iter().map(|p| (p.key.room_id(), p)).collect();
        let removed: Vec<String> = self.workers.keys().filter(|r| !wanted.contains_key(*r)).cloned().collect();
        for room in &removed {
            if let Some(w) = self.workers.remove(room) {
                let _ = w.inputs.send(WorkerInput::Shutdown);
            }
        }
        let mut joins = vec![];
        for (room, spec) in wanted {
            if self.workers.contains_key(&room) {
                continue;
            }
            let ctx = WorkerContext {
                my_fingerprint: self.config.identity.fingerprint.clone(),
                local_service: self.config.local_service,
                force_relay: self.config.force_relay,
                idle_timeout: self.config.idle_timeout,
                signal: self.signal.clone(),
                out: self.worker_out.clone(),
            };
            let member = spec.key.member_tag(&self.config.identity.fingerprint);
            let fingerprint = spec.fingerprint.clone();
            let Ok(worker) = Worker::bind(spec, ctx).await else { continue };
            let (tx, rx) = mpsc::unbounded_channel();
            if let Some((stun, turn)) = &self.server_up {
                let _ = tx.send(WorkerInput::ServerUp { stun: stun.clone(), turn: *turn });
            }
            tokio::spawn(worker.run(rx));
            self.workers.insert(room.clone(), WorkerHandle { fingerprint, inputs: tx });
            joins.push(RoomJoin { room, member });
        }
        {
            let mut rooms = self.rooms.lock().unwrap();
            rooms.retain(|j| !removed.contains(&j.room));
            rooms.extend(joins.iter().cloned());
        }
        if !removed.is_empty() {
            self.send(ClientMessage::Leave { rooms: removed });
        }
        if !joins.is_empty() {
            if self.server_up.is_some() {
                self.send(ClientMessage::Join { rooms: joins });
            } else {
                self.joined_while_down.extend(joins);
            }
        }
    }

    fn on_signal(&mut self, event: SignalEvent) {
        match event {
            SignalEvent::Connected { stun, turn } => {
                self.server_up = Some((stun.clone(), turn));
                let missed: Vec<RoomJoin> = {
                    let current = self.rooms.lock().unwrap();
                    std::mem::take(&mut self.joined_while_down).into_iter().filter(|j| current.iter().any(|c| c.room == j.room)).collect()
                };
                if !missed.is_empty() {
                    self.send(ClientMessage::Join { rooms: missed });
                }
                for w in self.workers.values() {
                    let _ = w.inputs.send(WorkerInput::ServerUp { stun: stun.clone(), turn });
                }
                self.emit(AgentEvent::Signal { state: SignalState::Connected, detail: None, turn });
            }
            SignalEvent::Disconnected { reason, retry_in } => {
                self.server_up = None;
                for w in self.workers.values() {
                    let _ = w.inputs.send(WorkerInput::ServerDown);
                }
                if self.pairing.take().is_some() {
                    self.emit(AgentEvent::PairFailed("signaling disconnected".into()));
                }
                let detail = format!("{reason} (retry in {}s)", retry_in.as_secs());
                self.emit(AgentEvent::Signal { state: SignalState::Offline, detail: Some(detail), turn: false });
            }
            SignalEvent::Message(message) => self.on_server_message(message),
        }
    }

    fn on_server_message(&mut self, message: ServerMessage) {
        match message {
            ServerMessage::Presence { room, peers } => {
                if !self.on_enroll_presence(&room, peers) {
                    self.to_worker(&room, WorkerInput::Presence(peers > 0))
                }
            }
            ServerMessage::Msg { room, data } => {
                if !self.on_enroll_room(&room, &data) {
                    self.to_worker(&room, WorkerInput::Signal(data))
                }
            }
            ServerMessage::TurnCreds { room, urls, username, credential, .. } => {
                self.to_worker(&room, WorkerInput::TurnCreds(RTCIceServer { urls, username, credential }))
            }
            ServerMessage::PakeOpened { nameplate, expires_in } => {
                let identity = self.config.identity.clone();
                if let Some(p) = self.pairing.as_mut().filter(|p| p.role == Role::Owner && p.nameplate.is_none()) {
                    let code = PairCode::generate(&nameplate);
                    p.session = Some(PairingSession::new(Role::Owner, &code, identity));
                    p.nameplate = Some(nameplate);
                    self.emit(AgentEvent::PairCode { code: code.display(), expires_in });
                } else {
                    self.send(ClientMessage::PakeClose { nameplate });
                }
            }
            ServerMessage::PakePeer { nameplate } => {
                let events = self.pairing_for(&nameplate).map(|s| s.start()).unwrap_or_default();
                self.on_pair_events(events);
            }
            ServerMessage::PakeMsg { nameplate, data } => {
                let events = self.pairing_for(&nameplate).map(|s| s.on_data(&data)).unwrap_or_default();
                self.on_pair_events(events);
            }
            ServerMessage::PakeClosed { nameplate, reason } => {
                let unfinished = self.pairing_for(&nameplate).is_some_and(|s| !s.is_finished());
                let owner_waiting = self.pairing.as_ref().is_some_and(|p| p.nameplate.as_deref() == Some(nameplate.as_str()));
                if unfinished || owner_waiting {
                    self.pairing = None;
                    self.emit(AgentEvent::PairFailed(format!("pairing closed: {reason}")));
                }
            }
            ServerMessage::Error { code, message } => {
                if matches!(code, ErrorCode::NameplateUnknown | ErrorCode::NameplateTaken) && self.pairing.take().is_some() {
                    let text = if code == ErrorCode::NameplateTaken { "code already used" } else { "code unknown or expired" };
                    self.emit(AgentEvent::PairFailed(text.into()));
                } else {
                    log::debug!("[remote] server error {code:?}: {message}");
                }
            }
            _ => {}
        }
    }

    fn pairing_for(&mut self, nameplate: &str) -> Option<&mut PairingSession> {
        self.pairing.as_mut().filter(|p| p.nameplate.as_deref() == Some(nameplate)).and_then(|p| p.session.as_mut())
    }

    fn on_pair_events(&mut self, events: Vec<PairEvent>) {
        let nameplate = self.pairing.as_ref().and_then(|p| p.nameplate.clone());
        for event in events {
            match event {
                PairEvent::Send(data) => {
                    if let Some(np) = &nameplate {
                        self.send(ClientMessage::PakeMsg { nameplate: np.clone(), data });
                    }
                }
                PairEvent::Verify { peer, sas } => self.emit(AgentEvent::PairVerify { peer, sas }),
                PairEvent::Done { peer, key } => {
                    self.emit(AgentEvent::Paired { peer, key });
                    self.finish_pairing(&nameplate);
                }
                PairEvent::Failed(reason) => {
                    self.emit(AgentEvent::PairFailed(reason));
                    self.finish_pairing(&nameplate);
                }
            }
        }
    }

    fn finish_pairing(&mut self, nameplate: &Option<String>) {
        self.pairing = None;
        if let Some(np) = nameplate {
            self.send(ClientMessage::PakeClose { nameplate: np.clone() });
        }
    }

    fn cancel_pairing(&mut self) {
        if let Some(p) = self.pairing.take()
            && let Some(np) = p.nameplate {
                self.send(ClientMessage::PakeClose { nameplate: np });
            }
    }

    fn to_worker(&self, room: &str, input: WorkerInput) {
        if let Some(w) = self.workers.get(room) {
            let _ = w.inputs.send(input);
        }
    }

    fn on_worker(&mut self, out: WorkerOutput) {
        match out {
            WorkerOutput::Status(status) => self.emit(AgentEvent::Peer(status)),
            WorkerOutput::RevokedByPeer(fingerprint) => {
                let room = self.workers.iter().find(|(_, w)| w.fingerprint == fingerprint).map(|(r, _)| r.clone());
                if let Some(room) = room {
                    self.workers.remove(&room);
                    self.rooms.lock().unwrap().retain(|j| j.room != room);
                    self.send(ClientMessage::Leave { rooms: vec![room] });
                }
                self.emit(AgentEvent::RevokedByPeer(fingerprint));
            }
        }
    }
}
