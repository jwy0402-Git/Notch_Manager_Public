//! NotchBridge Relay — Native Remote Connectivity 서버.
//!
//! 세 가지를 한 프로세스에서 제공한다(각각 끌 수 있다).
//! 1. Signaling(WebSocket, 운영 시 TLS): 같은 room의 두 기기 사이에 봉인된 연결 정보를 넘긴다.
//! 2. STUN: 기기가 자기 공인 주소를 알아 P2P 구멍 뚫기(hole punching)를 하도록 돕는다(TURN 포트가 Binding에도 응답).
//! 3. TURN: 직접 연결이 안 될 때만 쓰는 중계. 기기 사이 DTLS 암호문만 지나가며 서버에는 아무것도 저장하지 않는다.
//!
//! 이 서버는 파일 내용·기기 신원·페어링 비밀을 받지 않는다. 로그에도 room·데이터를 남기지 않는다(개수만).

pub mod hub;
pub mod turn_auth;

use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result};
use futures::{SinkExt, StreamExt};
use nb_signal_proto::{ClientMessage, ErrorCode, ServerMessage, MAX_MESSAGE_BYTES};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::net::{TcpListener, UdpSocket};
use tokio::sync::{mpsc, watch};
use tokio_tungstenite::tungstenite::protocol::WebSocketConfig;
use tokio_tungstenite::tungstenite::Message;

use crate::hub::{Action, ConnId, Hub, Policy};
use crate::turn_auth::TurnIssuer;

pub struct TurnSettings {
    /// TURN/STUN UDP 수신 주소(예: 0.0.0.0:3478).
    pub listen: SocketAddr,
    /// 기기에게 알려 줄 공인 IP(중계 주소).
    pub public_ip: IpAddr,
    /// URL에 쓸 호스트 이름(도메인 또는 IP).
    pub public_host: String,
    /// 중계 소켓을 묶을 주소(보통 0.0.0.0).
    pub relay_bind: String,
    /// 방화벽 설정용 중계 포트 범위(None이면 OS 임의 포트).
    pub relay_ports: Option<(u16, u16)>,
    /// TURN REST 자격 비밀(32바이트 이상 권장). 저장소·로그에 남기지 않는다.
    pub secret: Vec<u8>,
    pub credential_ttl: Duration,
}

pub struct RelayConfig {
    pub signal_listen: SocketAddr,
    /// (인증서 PEM, 개인키 PEM). None이면 평문 ws — 루프백 시험이나 TLS 역방향 프록시 뒤에서만 쓴다.
    pub tls: Option<(PathBuf, PathBuf)>,
    pub access_key: Option<String>,
    pub turn: Option<TurnSettings>,
    pub max_conns_per_ip: usize,
    pub idle_timeout: Duration,
    pub nameplate_ttl: Duration,
}

impl Default for RelayConfig {
    fn default() -> Self {
        Self {
            signal_listen: "127.0.0.1:0".parse().unwrap(),
            tls: None,
            access_key: None,
            turn: None,
            max_conns_per_ip: 16,
            idle_timeout: Duration::from_secs(90),
            nameplate_ttl: Duration::from_secs(600),
        }
    }
}

/// 운영 지표(개수만 — 내용 없음).
#[derive(Default)]
pub struct Stats {
    pub connections_total: AtomicU64,
    pub messages_relayed: AtomicU64,
    pub turn_credentials_issued: AtomicU64,
}

pub struct RelayHandle {
    pub signal_addr: SocketAddr,
    pub turn_addr: Option<SocketAddr>,
    pub stats: Arc<Stats>,
    shutdown: watch::Sender<bool>,
    turn: Option<turn::server::Server>,
}

impl RelayHandle {
    pub async fn shutdown(self) {
        let _ = self.shutdown.send(true);
        if let Some(turn) = self.turn {
            let _ = turn.close().await;
        }
    }
}

struct Shared {
    hub: Mutex<Hub>,
    policy: Policy,
    senders: Mutex<HashMap<ConnId, mpsc::Sender<Outbound>>>,
    per_ip: Mutex<HashMap<IpAddr, usize>>,
    next_id: AtomicU64,
    stats: Arc<Stats>,
    max_conns_per_ip: usize,
    idle_timeout: Duration,
}

enum Outbound {
    Msg(ServerMessage),
    Close,
}

pub fn unix_now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

/// 서버를 시작하고 실제로 묶인 주소를 돌려준다.
pub async fn start(config: RelayConfig) -> Result<RelayHandle> {
    start_with(config, None).await
}

/// `turn_conn`: TURN UDP 소켓을 직접 넘긴다(관측용 래퍼 등). None이면 `TurnSettings.listen`에 묶는다.
pub async fn start_with(config: RelayConfig, turn_conn: Option<Arc<dyn webrtc_util::Conn + Send + Sync>>) -> Result<RelayHandle> {
    let stats = Arc::new(Stats::default());
    let (turn_server, turn_addr, issuer, stun_urls) = match &config.turn {
        Some(settings) => {
            let socket: Arc<dyn webrtc_util::Conn + Send + Sync> = match turn_conn {
                Some(conn) => conn,
                None => Arc::new(UdpSocket::bind(settings.listen).await.context("TURN UDP bind")?),
            };
            let bound = socket.local_addr()?;
            let host = &settings.public_host;
            let port = bound.port();
            let issuer = TurnIssuer::new(
                settings.secret.clone(),
                vec![format!("turn:{host}:{port}?transport=udp")],
                "notchbridge",
                settings.credential_ttl.as_secs(),
            );
            let server = start_turn(socket, settings, issuer.clone()).await?;
            (Some(server), Some(bound), Some(issuer), vec![format!("stun:{host}:{port}")])
        }
        None => (None, None, None, Vec::new()),
    };

    let listener = TcpListener::bind(config.signal_listen).await.context("signaling bind")?;
    let signal_addr = listener.local_addr()?;
    let acceptor = match &config.tls {
        Some((cert, key)) => Some(load_tls(cert, key)?),
        None => None,
    };
    let shared = Arc::new(Shared {
        hub: Mutex::new(Hub::default()),
        policy: Policy { access_key: config.access_key.clone(), stun_urls, turn: issuer, nameplate_ttl: config.nameplate_ttl },
        senders: Mutex::new(HashMap::new()),
        per_ip: Mutex::new(HashMap::new()),
        next_id: AtomicU64::new(1),
        stats: stats.clone(),
        max_conns_per_ip: config.max_conns_per_ip,
        idle_timeout: config.idle_timeout,
    });
    let (shutdown, shutdown_rx) = watch::channel(false);
    tokio::spawn(accept_loop(listener, acceptor, shared.clone(), shutdown_rx.clone()));
    tokio::spawn(sweep_loop(shared, shutdown_rx));
    Ok(RelayHandle { signal_addr, turn_addr, stats, shutdown, turn: turn_server })
}

/// TURN 서버. 인증은 TURN REST 임시 자격만 받는다.
pub async fn start_turn(
    conn: Arc<dyn webrtc_util::Conn + Send + Sync>,
    settings: &TurnSettings,
    issuer: TurnIssuer,
) -> Result<turn::server::Server> {
    use turn::relay::relay_range::RelayAddressGeneratorRanges;
    use turn::relay::relay_static::RelayAddressGeneratorStatic;
    use turn::relay::RelayAddressGenerator;
    let net = Arc::new(webrtc_util::vnet::net::Net::new(None));
    let generator: Box<dyn RelayAddressGenerator + Send + Sync> = match settings.relay_ports {
        Some((min_port, max_port)) => Box::new(RelayAddressGeneratorRanges {
            relay_address: settings.public_ip,
            min_port,
            max_port,
            max_retries: 20,
            address: settings.relay_bind.clone(),
            net,
        }),
        None => Box::new(RelayAddressGeneratorStatic {
            relay_address: settings.public_ip,
            address: settings.relay_bind.clone(),
            net,
        }),
    };
    let realm = issuer.realm.clone();
    let server = turn::server::Server::new(turn::server::config::ServerConfig {
        conn_configs: vec![turn::server::config::ConnConfig { conn, relay_addr_generator: generator }],
        realm,
        auth_handler: Arc::new(RestAuth(issuer)),
        channel_bind_timeout: Duration::from_secs(0),
        alloc_close_notify: None,
    })
    .await?;
    Ok(server)
}

struct RestAuth(TurnIssuer);

impl turn::auth::AuthHandler for RestAuth {
    fn auth_handle(&self, username: &str, realm: &str, _src: SocketAddr) -> std::result::Result<Vec<u8>, turn::Error> {
        match self.0.verify(username, unix_now()) {
            Some(password) => Ok(turn::auth::generate_auth_key(username, realm, &password)),
            None => Err(turn::Error::ErrFakeErr),
        }
    }
}

fn load_tls(cert: &PathBuf, key: &PathBuf) -> Result<tokio_rustls::TlsAcceptor> {
    use tokio_rustls::rustls;
    let certs = rustls_pemfile::certs(&mut std::io::BufReader::new(std::fs::File::open(cert)?))
        .collect::<std::result::Result<Vec<_>, _>>()?;
    let key = rustls_pemfile::private_key(&mut std::io::BufReader::new(std::fs::File::open(key)?))?
        .context("no private key in PEM")?;
    let config = rustls::ServerConfig::builder().with_no_client_auth().with_single_cert(certs, key)?;
    Ok(tokio_rustls::TlsAcceptor::from(Arc::new(config)))
}

async fn accept_loop(
    listener: TcpListener,
    acceptor: Option<tokio_rustls::TlsAcceptor>,
    shared: Arc<Shared>,
    mut shutdown: watch::Receiver<bool>,
) {
    loop {
        let accepted = tokio::select! {
            r = listener.accept() => r,
            _ = shutdown.changed() => return,
        };
        let Ok((stream, peer)) = accepted else { continue };
        if !reserve_ip(&shared, peer.ip()) {
            continue; // 같은 IP의 연결이 너무 많다 — 조용히 끊는다
        }
        let shared = shared.clone();
        let acceptor = acceptor.clone();
        let shutdown = shutdown.clone();
        tokio::spawn(async move {
            match acceptor {
                Some(tls) => {
                    if let Ok(Ok(s)) = tokio::time::timeout(Duration::from_secs(10), tls.accept(stream)).await {
                        serve(s, shared.clone(), shutdown).await;
                    }
                }
                None => serve(stream, shared.clone(), shutdown).await,
            }
            release_ip(&shared, peer.ip());
        });
    }
}

fn reserve_ip(shared: &Shared, ip: IpAddr) -> bool {
    let mut map = shared.per_ip.lock().unwrap();
    let count = map.entry(ip).or_insert(0);
    if *count >= shared.max_conns_per_ip {
        return false;
    }
    *count += 1;
    true
}

fn release_ip(shared: &Shared, ip: IpAddr) {
    let mut map = shared.per_ip.lock().unwrap();
    if let Some(count) = map.get_mut(&ip) {
        *count -= 1;
        if *count == 0 {
            map.remove(&ip);
        }
    }
}

async fn serve<S: AsyncRead + AsyncWrite + Unpin + Send + 'static>(stream: S, shared: Arc<Shared>, mut shutdown: watch::Receiver<bool>) {
    let mut ws_config = WebSocketConfig::default();
    ws_config.max_message_size = Some(MAX_MESSAGE_BYTES);
    ws_config.max_frame_size = Some(MAX_MESSAGE_BYTES);
    let Ok(Ok(ws)) =
        tokio::time::timeout(Duration::from_secs(10), tokio_tungstenite::accept_async_with_config(stream, Some(ws_config))).await
    else {
        return;
    };
    let id = shared.next_id.fetch_add(1, Ordering::Relaxed);
    shared.stats.connections_total.fetch_add(1, Ordering::Relaxed);
    let (mut sink, mut source) = ws.split();
    let (tx, mut rx) = mpsc::channel::<Outbound>(64);
    shared.senders.lock().unwrap().insert(id, tx);
    shared.hub.lock().unwrap().connect(id);

    let writer = tokio::spawn(async move {
        while let Some(out) = rx.recv().await {
            match out {
                Outbound::Msg(m) => {
                    if sink.send(Message::Text(m.to_json().into())).await.is_err() {
                        break;
                    }
                }
                Outbound::Close => {
                    let _ = sink.close().await;
                    break;
                }
            }
        }
    });

    let mut bucket = TokenBucket::new(60.0, 20.0);
    loop {
        let next = tokio::select! {
            m = tokio::time::timeout(shared.idle_timeout, source.next()) => m,
            _ = shutdown.changed() => break,
        };
        let frame = match next {
            Ok(Some(Ok(frame))) => frame,
            _ => break, // 시간 초과·끊김·프로토콜 오류
        };
        match frame {
            Message::Text(text) => {
                if !bucket.take(Instant::now()) {
                    dispatch(&shared, vec![Action::Send(id, error(ErrorCode::RateLimited, "slow down"))]);
                    continue;
                }
                let actions = match serde_json::from_str::<ClientMessage>(&text) {
                    Ok(msg) => {
                        let relayed = matches!(msg, ClientMessage::Send { .. } | ClientMessage::PakeMsg { .. });
                        let turn = matches!(msg, ClientMessage::Turn { .. });
                        let actions = shared.hub.lock().unwrap().handle(id, msg, Instant::now(), unix_now(), &shared.policy);
                        if relayed {
                            shared.stats.messages_relayed.fetch_add(1, Ordering::Relaxed);
                        }
                        if turn && actions.iter().any(|a| matches!(a, Action::Send(_, ServerMessage::TurnCreds { .. }))) {
                            shared.stats.turn_credentials_issued.fetch_add(1, Ordering::Relaxed);
                        }
                        actions
                    }
                    Err(_) => vec![Action::Send(id, error(ErrorCode::BadRequest, "invalid message"))],
                };
                dispatch(&shared, actions);
            }
            Message::Binary(_) => dispatch(&shared, vec![Action::Send(id, error(ErrorCode::BadRequest, "text only"))]),
            Message::Close(_) => break,
            _ => {} // ping/pong은 라이브러리가 처리
        }
    }
    let actions = shared.hub.lock().unwrap().disconnect(id);
    dispatch(&shared, actions);
    if let Some(tx) = shared.senders.lock().unwrap().remove(&id) {
        let _ = tx.try_send(Outbound::Close);
    }
    let _ = writer.await;
}

fn dispatch(shared: &Shared, actions: Vec<Action>) {
    let senders = shared.senders.lock().unwrap();
    for action in actions {
        let (id, out) = match action {
            Action::Send(id, m) => (id, Outbound::Msg(m)),
            Action::Close(id) => (id, Outbound::Close),
        };
        if let Some(tx) = senders.get(&id) {
            // 받는 쪽이 밀리면 버린다 — Signaling은 재시도로 회복한다.
            let _ = tx.try_send(out);
        }
    }
}

async fn sweep_loop(shared: Arc<Shared>, mut shutdown: watch::Receiver<bool>) {
    loop {
        tokio::select! {
            _ = tokio::time::sleep(Duration::from_secs(5)) => {}
            _ = shutdown.changed() => return,
        }
        let actions = shared.hub.lock().unwrap().sweep(Instant::now());
        dispatch(&shared, actions);
    }
}

fn error(code: ErrorCode, message: &str) -> ServerMessage {
    ServerMessage::Error { code, message: message.to_string() }
}

struct TokenBucket {
    tokens: f64,
    capacity: f64,
    refill_per_sec: f64,
    last: Instant,
}

impl TokenBucket {
    fn new(capacity: f64, refill_per_sec: f64) -> Self {
        Self { tokens: capacity, capacity, refill_per_sec, last: Instant::now() }
    }

    fn take(&mut self, now: Instant) -> bool {
        let elapsed = now.duration_since(self.last).as_secs_f64();
        self.last = now;
        self.tokens = (self.tokens + elapsed * self.refill_per_sec).min(self.capacity);
        if self.tokens >= 1.0 {
            self.tokens -= 1.0;
            true
        } else {
            false
        }
    }
}
