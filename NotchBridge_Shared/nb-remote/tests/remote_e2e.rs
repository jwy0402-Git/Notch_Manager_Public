//! 격리 환경 종단 시험 — 이 프로세스 안에서 Relay(Signaling·STUN·TURN)와 Agent 두 개를 띄운다.
//!
//! 범위: 루프백(127.0.0.1)만. 서로 다른 NAT·실제 인터넷 경로는 이 시험이 증명하지 않는다(별도 실기 검증 대상).
//! 각 Agent의 "LocalSend 포트" 자리에는 시험용 서비스(받은 바이트의 SHA-256을 돌려줌)를 둔다.

use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use nb_remote::agent::{self, Agent, AgentConfig, AgentEvent, Command, SignalState};
use nb_remote::crypto::PairKey;
use nb_remote::pairing::PairIdentity;
use nb_remote::peer::{LinkState, PeerSpec, PeerStatus, Route};
use nb_remote::signal::ServerConfig;
use notchbridge_relay::{RelayConfig, RelayHandle, TurnSettings};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream, UdpSocket};
use tokio::sync::mpsc::UnboundedReceiver;

const WAIT: Duration = Duration::from_secs(60);

/// TURN 소켓이 받은 바이트를 모두 기록한다(서버가 "본" 데이터).
struct TapConn {
    inner: Arc<UdpSocket>,
    seen: Arc<Mutex<Vec<u8>>>,
}

#[async_trait::async_trait]
impl webrtc_util::Conn for TapConn {
    async fn connect(&self, addr: SocketAddr) -> webrtc_util::Result<()> {
        webrtc_util::Conn::connect(&*self.inner, addr).await
    }
    async fn recv(&self, buf: &mut [u8]) -> webrtc_util::Result<usize> {
        webrtc_util::Conn::recv(&*self.inner, buf).await
    }
    async fn recv_from(&self, buf: &mut [u8]) -> webrtc_util::Result<(usize, SocketAddr)> {
        let (n, from) = webrtc_util::Conn::recv_from(&*self.inner, buf).await?;
        let mut seen = self.seen.lock().unwrap();
        if seen.len() < 256 << 20 {
            seen.extend_from_slice(&buf[..n]);
        }
        Ok((n, from))
    }
    async fn send(&self, buf: &[u8]) -> webrtc_util::Result<usize> {
        webrtc_util::Conn::send(&*self.inner, buf).await
    }
    async fn send_to(&self, buf: &[u8], target: SocketAddr) -> webrtc_util::Result<usize> {
        webrtc_util::Conn::send_to(&*self.inner, buf, target).await
    }
    fn local_addr(&self) -> webrtc_util::Result<SocketAddr> {
        webrtc_util::Conn::local_addr(&*self.inner)
    }
    fn remote_addr(&self) -> Option<SocketAddr> {
        None
    }
    async fn close(&self) -> webrtc_util::Result<()> {
        Ok(())
    }
    fn as_any(&self) -> &(dyn std::any::Any + Send + Sync) {
        self
    }
}

async fn relay(seen: Option<Arc<Mutex<Vec<u8>>>>) -> RelayHandle {
    let config = RelayConfig {
        turn: Some(TurnSettings {
            listen: "127.0.0.1:0".parse().unwrap(),
            public_ip: "127.0.0.1".parse().unwrap(),
            public_host: "127.0.0.1".into(),
            relay_bind: "127.0.0.1".into(),
            relay_ports: None,
            secret: b"test-secret-0123456789".to_vec(),
            credential_ttl: Duration::from_secs(3600),
        }),
        ..RelayConfig::default()
    };
    let conn: Option<Arc<dyn webrtc_util::Conn + Send + Sync>> = match seen {
        Some(seen) => Some(Arc::new(TapConn { inner: Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap()), seen })),
        None => None,
    };
    notchbridge_relay::start_with(config, conn).await.unwrap()
}

/// 받은 바이트를 끝(FIN)까지 읽고 "<sha256>\n" + `extra`바이트(다운로드 방향 시험)를 돌려준다.
async fn hashing_service(extra: usize) -> SocketAddr {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        while let Ok((mut s, _)) = listener.accept().await {
            tokio::spawn(async move {
                let mut hasher = Sha256::new();
                let mut buf = vec![0u8; 64 * 1024];
                loop {
                    match s.read(&mut buf).await {
                        Ok(0) | Err(_) => break,
                        Ok(n) => hasher.update(&buf[..n]),
                    }
                }
                let mut reply = format!("{}\n", hex::encode(hasher.finalize())).into_bytes();
                reply.extend((0..extra).map(|i| (i % 251) as u8));
                let _ = s.write_all(&reply).await;
                let _ = s.shutdown().await;
            });
        }
    });
    addr
}

fn identity(alias: &str, platform: &str, c: char) -> PairIdentity {
    PairIdentity { alias: alias.into(), model: "test".into(), platform: platform.into(), fingerprint: c.to_string().repeat(64) }
}

fn start_agent(relay: &RelayHandle, id: PairIdentity, service: SocketAddr, force_relay: bool) -> (Agent, UnboundedReceiver<AgentEvent>) {
    agent::spawn(AgentConfig {
        server: Some(ServerConfig { url: format!("ws://{}", relay.signal_addr), access_key: None, cert_sha256: None }),
        identity: id,
        local_service: service,
        force_relay,
        idle_timeout: Duration::from_secs(300),
        client_name: "e2e".into(),
    })
}

async fn next_matching<T>(rx: &mut UnboundedReceiver<AgentEvent>, mut f: impl FnMut(&AgentEvent) -> Option<T>) -> T {
    tokio::time::timeout(WAIT, async {
        loop {
            let e = rx.recv().await.expect("agent alive");
            if let Some(t) = f(&e) {
                return t;
            }
        }
    })
    .await
    .expect("event in time")
}

async fn connected(rx: &mut UnboundedReceiver<AgentEvent>) {
    next_matching(rx, |e| matches!(e, AgentEvent::Signal { state: SignalState::Connected, .. }).then_some(())).await
}

/// 코드 페어링을 끝까지 진행하고 (A가 본 B, B가 본 A, 공유 키)를 돌려준다.
async fn pair(
    a: &Agent,
    a_rx: &mut UnboundedReceiver<AgentEvent>,
    b: &Agent,
    b_rx: &mut UnboundedReceiver<AgentEvent>,
) -> (PairIdentity, PairIdentity, PairKey) {
    a.send(Command::PairStart);
    let code = next_matching(a_rx, |e| if let AgentEvent::PairCode { code, .. } = e { Some(code.clone()) } else { None }).await;
    b.send(Command::PairJoin(code));
    let (b_seen, sas_a) = next_matching(a_rx, |e| if let AgentEvent::PairVerify { peer, sas } = e { Some((peer.clone(), sas.clone())) } else { None }).await;
    let (a_seen, sas_b) = next_matching(b_rx, |e| if let AgentEvent::PairVerify { peer, sas } = e { Some((peer.clone(), sas.clone())) } else { None }).await;
    assert_eq!(sas_a, sas_b, "same confirmation code on both screens");
    a.send(Command::PairDecide(true));
    b.send(Command::PairDecide(true));
    let ka = next_matching(a_rx, |e| if let AgentEvent::Paired { key, .. } = e { Some(key.clone()) } else { None }).await;
    let kb = next_matching(b_rx, |e| if let AgentEvent::Paired { key, .. } = e { Some(key.clone()) } else { None }).await;
    assert_eq!(ka, kb);
    (b_seen, a_seen, ka)
}

async fn peer_status(rx: &mut UnboundedReceiver<AgentEvent>, f: impl Fn(&PeerStatus) -> bool) -> PeerStatus {
    next_matching(rx, |e| if let AgentEvent::Peer(s) = e { f(s).then(|| s.clone()) } else { None }).await
}

/// 터널 포트로 `upload`바이트를 보내고 응답(해시 + 다운로드)을 받는다.
async fn round_trip(port: u16, upload: &[u8], _extra: usize) -> (String, usize) {
    let mut s = TcpStream::connect(("127.0.0.1", port)).await.unwrap();
    s.write_all(upload).await.unwrap();
    s.shutdown().await.unwrap();
    let mut reply = vec![];
    tokio::time::timeout(WAIT, s.read_to_end(&mut reply)).await.expect("reply in time").unwrap();
    let nl = reply.iter().position(|&b| b == b'\n').expect("hash line");
    (String::from_utf8(reply[..nl].to_vec()).unwrap(), reply.len() - nl - 1)
}

fn payload(len: usize) -> Vec<u8> {
    // 평문 탐지용 표식을 주기적으로 넣는다.
    let marker = b"NOTCHBRIDGE-PLAINTEXT-MARKER";
    (0..len).map(|i| if i % 4096 < marker.len() { marker[i % 4096] } else { (i * 7 % 256) as u8 }).collect()
}

async fn paired_pair(relay: &RelayHandle, force_relay: bool, extra: usize) -> (Agent, UnboundedReceiver<AgentEvent>, Agent, UnboundedReceiver<AgentEvent>, PeerStatus) {
    let (svc_a, svc_b) = (hashing_service(extra).await, hashing_service(extra).await);
    let (mac, win) = (identity("MacBook Pro", "macos", 'A'), identity("Windows PC", "windows", 'B'));
    let (a, mut a_rx) = start_agent(relay, mac.clone(), svc_a, force_relay);
    let (b, mut b_rx) = start_agent(relay, win.clone(), svc_b, force_relay);
    connected(&mut a_rx).await;
    connected(&mut b_rx).await;
    let (b_seen, a_seen, key) = pair(&a, &mut a_rx, &b, &mut b_rx).await;
    assert_eq!(b_seen, win);
    assert_eq!(a_seen, mac);
    a.send(Command::SetPeers(vec![PeerSpec { fingerprint: win.fingerprint.clone(), alias: win.alias.clone(), key: key.clone() }]));
    b.send(Command::SetPeers(vec![PeerSpec { fingerprint: mac.fingerprint.clone(), alias: mac.alias.clone(), key }]));
    let a_view = peer_status(&mut a_rx, |s| s.online).await;
    peer_status(&mut b_rx, |s| s.online).await;
    (a, a_rx, b, b_rx, a_view)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn pairing_then_direct_p2p_tunnel_both_directions() {
    let _ = env_logger::builder().is_test(true).try_init();
    let relay = relay(None).await;
    let (_a, mut a_rx, _b, mut b_rx, a_view) = paired_pair(&relay, false, 3 << 20).await;
    let data = payload(4 << 20);
    let (hash, downloaded) = round_trip(a_view.tunnel_port, &data, 3 << 20).await;
    assert_eq!(hash, hex::encode(Sha256::digest(&data)), "bytes reached the other device's service intact");
    assert_eq!(downloaded, 3 << 20, "response direction intact");
    let linked = peer_status(&mut a_rx, |s| s.link == LinkState::Connected).await;
    assert_eq!(linked.route, Some(Route::Direct), "loopback peers connect without the relay");
    // 반대 방향(B → A의 서비스)
    let b_view = peer_status(&mut b_rx, |s| s.tunnel_port != 0).await;
    let small = payload(100_000);
    let (hash, _) = round_trip(b_view.tunnel_port, &small, 0).await;
    assert_eq!(hash, hex::encode(Sha256::digest(&small)));
    assert!(relay.stats.messages_relayed.load(std::sync::atomic::Ordering::Relaxed) > 0);
    relay.shutdown().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn forced_turn_relay_carries_only_ciphertext() {
    let seen = Arc::new(Mutex::new(Vec::new()));
    let relay = relay(Some(seen.clone())).await;
    let (_a, mut a_rx, _b, _b_rx, a_view) = paired_pair(&relay, true, 0).await;
    let data = payload(2 << 20);
    let (hash, _) = round_trip(a_view.tunnel_port, &data, 0).await;
    assert_eq!(hash, hex::encode(Sha256::digest(&data)));
    let linked = peer_status(&mut a_rx, |s| s.link == LinkState::Connected).await;
    assert_eq!(linked.route, Some(Route::Relay));
    let observed = seen.lock().unwrap().clone();
    assert!(observed.len() > data.len(), "the file really went through the relay ({} bytes seen)", observed.len());
    let marker = b"NOTCHBRIDGE-PLAINTEXT-MARKER";
    assert!(!observed.windows(marker.len()).any(|w| w == marker), "relay must never see plaintext");
    relay.shutdown().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn revoke_reaches_peer_and_closes_tunnel() {
    let relay = relay(None).await;
    let (a, _a_rx, _b, mut b_rx, a_view) = paired_pair(&relay, false, 0).await;
    a.send(Command::Revoke("B".repeat(64)));
    let revoked = next_matching(&mut b_rx, |e| if let AgentEvent::RevokedByPeer(fp) = e { Some(fp.clone()) } else { None }).await;
    assert_eq!(revoked, "A".repeat(64));
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(TcpStream::connect(("127.0.0.1", a_view.tunnel_port)).await.is_err(), "tunnel port closed after revoke");
    relay.shutdown().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn wrong_code_fails_on_both_sides() {
    let relay = relay(None).await;
    let svc = hashing_service(0).await;
    let (a, mut a_rx) = start_agent(&relay, identity("Mac", "macos", 'A'), svc, false);
    let (b, mut b_rx) = start_agent(&relay, identity("Eve", "windows", 'E'), svc, false);
    connected(&mut a_rx).await;
    connected(&mut b_rx).await;
    a.send(Command::PairStart);
    let code = next_matching(&mut a_rx, |e| if let AgentEvent::PairCode { code, .. } = e { Some(code.clone()) } else { None }).await;
    let mut wrong: Vec<char> = code.chars().collect();
    let last = wrong.len() - 1;
    wrong[last] = if wrong[last] == '0' { '1' } else { '0' };
    b.send(Command::PairJoin(wrong.into_iter().collect()));
    next_matching(&mut a_rx, |e| matches!(e, AgentEvent::PairFailed(_)).then_some(())).await;
    next_matching(&mut b_rx, |e| matches!(e, AgentEvent::PairFailed(_)).then_some(())).await;
    // 같은 코드로 다시 시도할 수 없다(1회 claim)
    b.send(Command::PairJoin(code));
    next_matching(&mut b_rx, |e| matches!(e, AgentEvent::PairFailed(_)).then_some(())).await;
    let late = tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            if let Some(AgentEvent::Paired { .. }) = b_rx.recv().await { return; }
        }
    }).await;
    assert!(late.is_err(), "a used code never pairs");
    relay.shutdown().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn no_server_means_remote_disabled() {
    let (a, mut rx) = agent::spawn(AgentConfig {
        server: None,
        identity: identity("Mac", "macos", 'A'),
        local_service: "127.0.0.1:9".parse().unwrap(),
        force_relay: false,
        idle_timeout: Duration::from_secs(60),
        client_name: "e2e".into(),
    });
    next_matching(&mut rx, |e| matches!(e, AgentEvent::Signal { state: SignalState::Disabled, .. }).then_some(())).await;
    a.send(Command::PairStart);
    next_matching(&mut rx, |e| matches!(e, AgentEvent::PairFailed(_)).then_some(())).await;
}
