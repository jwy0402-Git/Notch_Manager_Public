//! Signaling 서버 연결(WebSocket). 끊기면 지수 백오프 + 지터로 다시 잇고, 가입한 room을 다시 알린다.
//!
//! - `wss://`만 허용한다. 평문 `ws://`는 루프백(127.0.0.1·::1·localhost)에서만 — 격리 시험용.
//! - 서버 인증서는 OS 신뢰 저장소(없으면 내장 루트)로 확인한다. 도메인 없이 자체 서명으로 운영하는 사설 서버는
//!   인증서 SHA-256 고정(`cert_sha256`)으로 확인한다.
//! - 프록시·방화벽이 막으면 우회하지 않고 실패를 알린다(회사 정책 준수).

use std::sync::Arc;
use std::time::Duration;

use futures::{SinkExt, StreamExt};
use nb_signal_proto::{ClientMessage, ServerMessage, MAX_MESSAGE_BYTES, PROTOCOL_VERSION};
use tokio::net::TcpStream;
use tokio::sync::mpsc;
use tokio_rustls::rustls;
use tokio_tungstenite::tungstenite::http::Uri;
use tokio_tungstenite::tungstenite::protocol::WebSocketConfig;
use tokio_tungstenite::tungstenite::Message;

use crate::backoff::Backoff;
use crate::Error;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerConfig {
    pub url: String,
    pub access_key: Option<String>,
    /// 자체 서명 서버 인증서의 SHA-256(hex). 있으면 이 인증서만 받는다.
    pub cert_sha256: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SignalEvent {
    Connected { stun: Vec<String>, turn: bool },
    Disconnected { reason: String, retry_in: Duration },
    Message(ServerMessage),
}

/// 서버로 보낼 메시지 큐. 연결이 끊긴 동안 보낸 메시지는 버린다(상위가 다시 보낸다).
#[derive(Clone)]
pub struct SignalSender(mpsc::UnboundedSender<ClientMessage>);

impl SignalSender {
    pub fn send(&self, msg: ClientMessage) {
        let _ = self.0.send(msg);
    }
}

/// 연결 작업을 띄운다. `on_connect`는 (재)연결 직후 보낼 메시지(room 가입)를 만든다.
pub fn spawn(
    config: ServerConfig,
    client_name: String,
    on_connect: Arc<dyn Fn() -> Vec<ClientMessage> + Send + Sync>,
    events: mpsc::UnboundedSender<SignalEvent>,
) -> (SignalSender, tokio::task::JoinHandle<()>) {
    let (tx, rx) = mpsc::unbounded_channel();
    let task = tokio::spawn(run(config, client_name, on_connect, rx, events));
    (SignalSender(tx), task)
}

async fn run(
    config: ServerConfig,
    client_name: String,
    on_connect: Arc<dyn Fn() -> Vec<ClientMessage> + Send + Sync>,
    mut outgoing: mpsc::UnboundedReceiver<ClientMessage>,
    events: mpsc::UnboundedSender<SignalEvent>,
) {
    let mut backoff = Backoff::new(Duration::from_secs(1), Duration::from_secs(60));
    loop {
        let reason = match session(&config, &client_name, &on_connect, &mut outgoing, &events, &mut backoff).await {
            Ok(()) => return, // 상위가 송신 큐를 닫았다 — 종료
            Err(e) => e.to_string(),
        };
        let wait = backoff.next_delay();
        if events.send(SignalEvent::Disconnected { reason, retry_in: wait }).is_err() {
            return;
        }
        // 기다리는 동안 쌓인 메시지는 버린다(낡은 SDP를 나중에 보내지 않도록).
        let sleep = tokio::time::sleep(wait);
        tokio::pin!(sleep);
        loop {
            tokio::select! {
                _ = &mut sleep => break,
                m = outgoing.recv() => if m.is_none() { return },
            }
        }
    }
}

async fn session(
    config: &ServerConfig,
    client_name: &str,
    on_connect: &Arc<dyn Fn() -> Vec<ClientMessage> + Send + Sync>,
    outgoing: &mut mpsc::UnboundedReceiver<ClientMessage>,
    events: &mpsc::UnboundedSender<SignalEvent>,
    backoff: &mut Backoff,
) -> Result<(), Error> {
    let mut ws_config = WebSocketConfig::default();
    ws_config.max_message_size = Some(MAX_MESSAGE_BYTES);
    ws_config.max_frame_size = Some(MAX_MESSAGE_BYTES);
    let ws = connect(config, ws_config).await?;
    let (mut sink, mut source) = ws.split();
    let hello = ClientMessage::Hello { v: PROTOCOL_VERSION, client: client_name.to_string(), access_key: config.access_key.clone() };
    send(&mut sink, &hello).await?;
    // Welcome을 받아야 연결된 것으로 본다.
    let welcome = tokio::time::timeout(Duration::from_secs(10), source.next())
        .await
        .map_err(|_| Error::Signal("no welcome".into()))?;
    match parse(welcome)? {
        Some(ServerMessage::Welcome { stun, turn, .. }) => {
            backoff.reset();
            let _ = events.send(SignalEvent::Connected { stun, turn });
        }
        Some(ServerMessage::Error { code, message }) => return Err(Error::Signal(format!("{code:?}: {message}"))),
        _ => return Err(Error::Signal("unexpected first message".into())),
    }
    for m in on_connect() {
        send(&mut sink, &m).await?;
    }
    let mut ping = tokio::time::interval(Duration::from_secs(25));
    ping.tick().await;
    loop {
        tokio::select! {
            m = outgoing.recv() => match m {
                Some(m) => send(&mut sink, &m).await?,
                None => { let _ = sink.close().await; return Ok(()) }
            },
            frame = tokio::time::timeout(Duration::from_secs(70), source.next()) => {
                let frame = frame.map_err(|_| Error::Signal("server silent".into()))?;
                match parse(frame)? {
                    Some(ServerMessage::Error { code: nb_signal_proto::ErrorCode::Unauthorized, message }) => {
                        return Err(Error::Signal(format!("unauthorized: {message}")))
                    }
                    Some(ServerMessage::Pong) | None => {}
                    Some(m) => { let _ = events.send(SignalEvent::Message(m)); }
                }
            }
            _ = ping.tick() => send(&mut sink, &ClientMessage::Ping).await?,
        }
    }
}

type Ws = tokio_tungstenite::WebSocketStream<Box<dyn Stream>>;
pub trait Stream: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin + Send {}
impl<T: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin + Send> Stream for T {}

async fn send(sink: &mut futures::stream::SplitSink<Ws, Message>, m: &ClientMessage) -> Result<(), Error> {
    sink.send(Message::Text(m.to_json().into())).await.map_err(|e| Error::Signal(e.to_string()))
}

fn parse(frame: Option<Result<Message, tokio_tungstenite::tungstenite::Error>>) -> Result<Option<ServerMessage>, Error> {
    match frame {
        Some(Ok(Message::Text(t))) => Ok(serde_json::from_str(&t).ok()),
        Some(Ok(Message::Close(_))) | None => Err(Error::Signal("closed".into())),
        Some(Ok(_)) => Ok(None),
        Some(Err(e)) => Err(Error::Signal(e.to_string())),
    }
}

/// URL 검사 — 평문은 루프백만.
pub fn validate_url(url: &str) -> Result<(bool, String, u16), Error> {
    let uri: Uri = url.parse().map_err(|_| Error::Signal("invalid server URL".into()))?;
    let host = uri.host().ok_or_else(|| Error::Signal("server URL has no host".into()))?.trim_matches(['[', ']']).to_string();
    let tls = match uri.scheme_str() {
        Some("wss") => true,
        Some("ws") => false,
        _ => return Err(Error::Signal("server URL must be wss://".into())),
    };
    let loopback = host == "localhost" || host.parse::<std::net::IpAddr>().map(|ip| ip.is_loopback()).unwrap_or(false);
    if !tls && !loopback {
        return Err(Error::Signal("plain ws:// is only allowed on loopback".into()));
    }
    let port = uri.port_u16().unwrap_or(if tls { 443 } else { 80 });
    Ok((tls, host, port))
}

async fn connect(config: &ServerConfig, ws_config: WebSocketConfig) -> Result<Ws, Error> {
    let (tls, host, port) = validate_url(&config.url)?;
    let tcp = tokio::time::timeout(Duration::from_secs(10), TcpStream::connect((host.as_str(), port)))
        .await
        .map_err(|_| Error::Signal("connect timeout".into()))??;
    let _ = tcp.set_nodelay(true);
    let stream: Box<dyn Stream> = if tls {
        let connector = tokio_rustls::TlsConnector::from(Arc::new(tls_config(config.cert_sha256.as_deref())?));
        let name = rustls::pki_types::ServerName::try_from(host.clone()).map_err(|_| Error::Signal("bad host name".into()))?;
        Box::new(connector.connect(name, tcp).await?)
    } else {
        Box::new(tcp)
    };
    let (ws, _) = tokio_tungstenite::client_async_with_config(config.url.as_str(), stream, Some(ws_config))
        .await
        .map_err(|e| Error::Signal(e.to_string()))?;
    Ok(ws)
}

fn tls_config(pin: Option<&str>) -> Result<rustls::ClientConfig, Error> {
    let builder = rustls::ClientConfig::builder();
    if let Some(pin) = pin {
        let verifier = Arc::new(PinnedVerifier { sha256: pin.to_ascii_lowercase().replace(':', "") });
        return Ok(builder.dangerous().with_custom_certificate_verifier(verifier).with_no_client_auth());
    }
    let mut roots = rustls::RootCertStore::empty();
    for cert in rustls_native_certs::load_native_certs().certs {
        let _ = roots.add(cert);
    }
    if roots.is_empty() {
        roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    }
    Ok(builder.with_root_certificates(roots).with_no_client_auth())
}

#[derive(Debug)]
struct PinnedVerifier {
    sha256: String,
}

impl rustls::client::danger::ServerCertVerifier for PinnedVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &rustls::pki_types::CertificateDer<'_>,
        _intermediates: &[rustls::pki_types::CertificateDer<'_>],
        _server_name: &rustls::pki_types::ServerName<'_>,
        _ocsp: &[u8],
        _now: rustls::pki_types::UnixTime,
    ) -> Result<rustls::client::danger::ServerCertVerified, rustls::Error> {
        use sha2::Digest;
        if hex::encode(sha2::Sha256::digest(end_entity.as_ref())) == self.sha256 {
            Ok(rustls::client::danger::ServerCertVerified::assertion())
        } else {
            Err(rustls::Error::General("server certificate does not match pin".into()))
        }
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &rustls::pki_types::CertificateDer<'_>,
        dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(message, cert, dss, &rustls::crypto::ring::default_provider().signature_verification_algorithms)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &rustls::pki_types::CertificateDer<'_>,
        dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(message, cert, dss, &rustls::crypto::ring::default_provider().signature_verification_algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<rustls::SignatureScheme> {
        rustls::crypto::ring::default_provider().signature_verification_algorithms.supported_schemes()
    }
}

#[cfg(test)]
mod tests {
    use super::validate_url;

    #[test]
    fn plain_ws_only_on_loopback() {
        assert!(validate_url("wss://relay.example.org/v1/signal").is_ok());
        assert_eq!(validate_url("wss://relay.example.org").unwrap().2, 443);
        assert!(validate_url("ws://127.0.0.1:8080").is_ok());
        assert!(validate_url("ws://localhost:8080").is_ok());
        assert!(validate_url("ws://[::1]:8080").is_ok());
        assert!(validate_url("ws://relay.example.org").is_err());
        assert!(validate_url("ws://192.168.0.10:8080").is_err());
        assert!(validate_url("http://relay.example.org").is_err());
        assert!(validate_url("not a url").is_err());
    }
}
