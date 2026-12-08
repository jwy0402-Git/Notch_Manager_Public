//! HTTPS 수신 서버(mTLS 필수) — 요청 하나 처리 후 연결을 닫는다(`Connection: close`, Mac과 같음).
//! 업로드 본문은 읽기 전에 세션·토큰·상대를 확인하고(`open_upload`), 읽는 동안 크기·SHA-256을 staging이 확인한다.

use std::convert::Infallible;
use std::net::{IpAddr, SocketAddr};
use std::sync::Arc;

use bytes::Bytes;
use http_body_util::{BodyExt, Full, Limited};
use hyper::body::Incoming;
use hyper::{Method, Request, Response, StatusCode};
use hyper_util::rt::TokioIo;
use tokio::net::TcpListener;
use tokio::sync::watch;

use crate::dto::API_PREFIX;
use crate::identity::{fingerprint, Identity};
use crate::tls;
use crate::Error;

pub const MAX_JSON_BODY: usize = 16 << 20;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Peer {
    pub address: IpAddr,
    pub fingerprint: String,
}

impl Peer {
    /// 원격 터널은 루프백으로 들어온다 — 같은 기기의 다른 프로그램과 구분하지 않고 더 엄격하게 다룬다.
    pub fn via_loopback(&self) -> bool {
        self.address.is_loopback()
    }

    /// 사설 LAN 주소(RFC1918·링크 로컬·IPv6 ULA/링크 로컬)인지. 그 밖(루프백 터널·공인 주소)은 신뢰 기기만 받는다.
    pub fn from_private_lan(&self) -> bool {
        is_private_lan(self.address)
    }
}

pub fn is_private_lan(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => v4.is_private() || v4.is_link_local(),
        IpAddr::V6(v6) => {
            let first = v6.segments()[0];
            (first & 0xfe00) == 0xfc00 || (first & 0xffc0) == 0xfe80
        }
    }
}

pub struct Reply {
    pub status: u16,
    pub body: Option<Vec<u8>>,
}

impl Reply {
    pub fn json<T: serde::Serialize>(value: &T) -> Self {
        Self { status: 200, body: Some(serde_json::to_vec(value).unwrap_or_default()) }
    }
    pub fn status(status: u16, message: &str) -> Self {
        let body = (!message.is_empty()).then(|| serde_json::to_vec(&crate::dto::ErrorBody { message: message.into() }).unwrap());
        Self { status, body }
    }
}

/// 업로드를 받는 곳. `write`가 실패하면 연결을 끊고 그 결과를 응답한다.
pub trait UploadSink: Send {
    fn write(&mut self, data: &[u8]) -> Result<(), Error>;
    fn finish(self: Box<Self>) -> Reply;
    fn abort(self: Box<Self>);
}

#[async_trait::async_trait]
pub trait RequestHandler: Send + Sync + 'static {
    async fn handle(&self, method: &Method, route: &str, query: &[(String, String)], body: Bytes, peer: &Peer) -> Reply;
    fn open_upload(&self, query: &[(String, String)], content_length: Option<u64>, peer: &Peer) -> Result<Box<dyn UploadSink>, Reply>;
}

pub struct ServerHandle {
    pub port: u16,
    shutdown: watch::Sender<bool>,
}

impl ServerHandle {
    pub fn stop(&self) {
        let _ = self.shutdown.send(true);
    }
}

/// 앞에서부터 열리는 포트를 쓴다(53317 → 53318…). 테스트는 `[0]`.
pub async fn start(identity: &Identity, bind: IpAddr, ports: &[u16], handler: Arc<dyn RequestHandler>) -> Result<ServerHandle, Error> {
    let config = tls::server_config(identity)?;
    let acceptor = tokio_rustls::TlsAcceptor::from(config);
    let mut last = None;
    for &port in ports {
        match TcpListener::bind(SocketAddr::new(bind, port)).await {
            Ok(listener) => {
                let port = listener.local_addr()?.port();
                let (shutdown, rx) = watch::channel(false);
                tokio::spawn(accept_loop(listener, acceptor, handler, rx));
                return Ok(ServerHandle { port, shutdown });
            }
            Err(e) => last = Some(e),
        }
    }
    Err(Error::PortConflict(last.map(|e| e.to_string()).unwrap_or_default()))
}

async fn accept_loop(listener: TcpListener, acceptor: tokio_rustls::TlsAcceptor, handler: Arc<dyn RequestHandler>, mut shutdown: watch::Receiver<bool>) {
    loop {
        let accepted = tokio::select! {
            r = listener.accept() => r,
            _ = shutdown.changed() => return,
        };
        let Ok((tcp, remote)) = accepted else { continue };
        let acceptor = acceptor.clone();
        let handler = handler.clone();
        tokio::spawn(async move {
            let Ok(Ok(tls)) = tokio::time::timeout(std::time::Duration::from_secs(15), acceptor.accept(tcp)).await else { return };
            let Some(cert) = tls.get_ref().1.peer_certificates().and_then(|c| c.first()) else { return };
            let peer = Peer { address: normalize(remote.ip()), fingerprint: fingerprint(cert.as_ref()) };
            let service = hyper::service::service_fn(move |req| {
                let handler = handler.clone();
                let peer = peer.clone();
                async move { Ok::<_, Infallible>(route(req, handler, peer).await) }
            });
            let _ = hyper::server::conn::http1::Builder::new().keep_alive(false).serve_connection(TokioIo::new(tls), service).await;
        });
    }
}

fn normalize(ip: IpAddr) -> IpAddr {
    match ip {
        IpAddr::V6(v6) => v6.to_ipv4_mapped().map(IpAddr::V4).unwrap_or(ip),
        v4 => v4,
    }
}

fn query_pairs(req: &Request<Incoming>) -> Vec<(String, String)> {
    req.uri()
        .query()
        .unwrap_or("")
        .split('&')
        .filter_map(|kv| {
            let (k, v) = kv.split_once('=')?;
            Some((percent_decode(k), percent_decode(v)))
        })
        .collect()
}

fn percent_decode(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'%' if i + 2 < bytes.len() => {
                match std::str::from_utf8(&bytes[i + 1..i + 3]).ok().and_then(|h| u8::from_str_radix(h, 16).ok()).ok_or(()) {
                    Ok(b) => {
                        out.push(b);
                        i += 3;
                        continue;
                    }
                    Err(_) => out.push(b'%'),
                }
            }
            b'+' => out.push(b' '),
            b => out.push(b),
        }
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// `GET /api/notchbridge/v1/capabilities`를 처리기에 넘길 때의 내부 경로(LocalSend 경로와 겹치지 않는다).
pub const CAPABILITIES_ROUTE: &str = "/notchbridge/capabilities";

async fn route(req: Request<Incoming>, handler: Arc<dyn RequestHandler>, peer: Peer) -> Response<Full<Bytes>> {
    let path = req.uri().path().to_string();
    let route = if path == crate::folder::CAPABILITIES_PATH {
        CAPABILITIES_ROUTE.to_string()
    } else if path == crate::message::MESSAGES_PATH {
        crate::message::ROUTE.to_string()
    } else if path == crate::message::OUTBOX_PATH {
        crate::message::OUTBOX_ROUTE.to_string()
    } else if path == crate::message::ACK_PATH {
        crate::message::ACK_ROUTE.to_string()
    } else {
        let Some(route) = path.strip_prefix(API_PREFIX).map(str::to_string) else { return respond(Reply::status(404, "")) };
        route
    };
    let query = query_pairs(&req);
    let method = req.method().clone();
    if method == Method::POST && route == "/upload" {
        let length = req.headers().get(hyper::header::CONTENT_LENGTH).and_then(|v| v.to_str().ok()?.parse::<u64>().ok());
        let mut sink = match handler.open_upload(&query, length, &peer) {
            Ok(s) => s,
            Err(reply) => return respond(reply),
        };
        let mut body = req.into_body();
        while let Some(frame) = body.frame().await {
            match frame {
                Ok(frame) => {
                    if let Some(data) = frame.data_ref()
                        && let Err(e) = sink.write(data) {
                            sink.abort();
                            return respond(match e {
                                Error::ChecksumMismatch => Reply::status(422, "Checksum mismatch"),
                                Error::SizeMismatch => Reply::status(400, "Size mismatch"),
                                _ => Reply::status(500, "Write failed"),
                            });
                        }
                }
                Err(_) => {
                    sink.abort();
                    return respond(Reply::status(400, "Upload interrupted"));
                }
            }
        }
        return respond(sink.finish());
    }
    let body = match Limited::new(req.into_body(), MAX_JSON_BODY).collect().await {
        Ok(b) => b.to_bytes(),
        Err(_) => return respond(Reply::status(413, "Body too large")),
    };
    respond(handler.handle(&method, &route, &query, body, &peer).await)
}

fn respond(reply: Reply) -> Response<Full<Bytes>> {
    let status = StatusCode::from_u16(reply.status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
    let mut builder = Response::builder().status(status).header(hyper::header::CONNECTION, "close");
    if reply.body.is_some() {
        builder = builder.header(hyper::header::CONTENT_TYPE, "application/json; charset=utf-8");
    }
    builder.body(Full::new(Bytes::from(reply.body.unwrap_or_default()))).unwrap()
}

#[cfg(test)]
mod tests {
    use super::percent_decode;

    #[test]
    fn private_lan_classification() {
        use super::is_private_lan;
        for lan in ["192.168.0.10", "10.1.2.3", "172.20.10.2", "169.254.1.1", "fd7a::1", "fe80::1"] {
            assert!(is_private_lan(lan.parse().unwrap()), "{lan}");
        }
        for other in ["127.0.0.1", "8.8.8.8", "100.64.0.1", "2001:db8::1", "::1"] {
            assert!(!is_private_lan(other.parse().unwrap()), "{other}");
        }
    }

    #[test]
    fn decodes_query_values() {
        assert_eq!(percent_decode("a%20b"), "a b");
        assert_eq!(percent_decode("%EA%B0%80"), "가");
        assert_eq!(percent_decode("100%"), "100%");
        assert_eq!(percent_decode("x+y"), "x y");
    }
}
