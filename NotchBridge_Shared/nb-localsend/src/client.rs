//! HTTPS 송신 클라이언트 — 항상 자기 인증서를 내고(mTLS), 서버 지문을 고정한다. 요청마다 새 연결.

use std::net::IpAddr;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration;

use bytes::Bytes;
use futures::StreamExt;
use http_body_util::combinators::BoxBody;
use http_body_util::{BodyExt, Empty, Full, Limited, StreamBody};
use hyper::body::Frame;
use hyper::{Method, Request};
use hyper_util::rt::TokioIo;
use tokio::net::TcpStream;
use tokio_rustls::rustls::pki_types::ServerName;

use crate::dto::{Info, PrepareUploadRequest, PrepareUploadResponse, Register, API_PREFIX, PREPARE_UPLOAD_TIMEOUT_SECS};
use crate::identity::Identity;
use crate::tls;
use crate::Error;

#[derive(Clone)]
pub struct Client {
    identity: Arc<Identity>,
}

pub struct Response {
    pub status: u16,
    pub body: Bytes,
    /// 실제로 본 서버 인증서 지문(TOFU register용).
    pub server_fingerprint: Option<String>,
}

type Body = BoxBody<Bytes, std::io::Error>;

/// 수신기 HTTP 상태 → 송신 오류(Mac `fromReceiverStatus`와 같은 대응).
pub fn error_for_status(status: u16) -> Option<&'static str> {
    match status {
        200 | 204 => None,
        401 | 403 | 409 | 429 => Some("CONNECTION_REJECTED"),
        400 | 404 | 405 => Some("PROTOCOL_INCOMPATIBLE"),
        422 => Some("CHECKSUM_MISMATCH"),
        500 => Some("STORAGE_INSUFFICIENT"),
        _ => Some("TRANSFER_INTERRUPTED"),
    }
}

/// 업로드 본문을 다 보낸 뒤 200을 기다리는 시간 — Mac·Android와 같은 규칙.
pub fn upload_response_timeout(bytes: u64) -> Duration {
    Duration::from_secs_f64((bytes as f64 / 20_000_000.0).max(120.0))
}

/// 폴더의 마지막 업로드 뒤 기다릴 시간(v0.1.3 B4): 받는 쪽은 그때 폴더 전체를 확정하고 답한다
/// (Android는 MediaStore로 파일마다 옮긴다). Android 보내는 쪽과 같은 식 — 전체 크기 기준 + 파일당 50ms.
pub fn folder_commit_timeout(total_bytes: u64, files: usize) -> Duration {
    upload_response_timeout(total_bytes) + Duration::from_millis(50 * files as u64)
}

impl Client {
    pub fn new(identity: Arc<Identity>) -> Self {
        Self { identity }
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn request(
        &self,
        host: &str,
        port: u16,
        pin: Option<&str>,
        method: Method,
        path_and_query: &str,
        body: Body,
        content_length: Option<u64>,
        timeout: Duration,
    ) -> Result<Response, Error> {
        self.request_uri(host, port, pin, method, &format!("{API_PREFIX}{path_and_query}"), body, content_length, timeout).await
    }

    /// LocalSend 접두사 밖의 경로(NotchBridge 확장 — 사전 설정 등록)에 JSON을 POST한다. 서버 지문 고정 필수.
    pub async fn post_json_path(&self, host: &str, port: u16, pin: &str, path: &str, value: &impl serde::Serialize, timeout: Duration) -> Result<Response, Error> {
        let (body, len) = Self::json_body(value);
        self.request_uri(host, port, Some(pin), Method::POST, path, body, Some(len), timeout).await
    }

    #[allow(clippy::too_many_arguments)]
    async fn connect(&self, host: &str, port: u16, pin: Option<&str>) -> Result<(hyper::client::conn::http1::SendRequest<Body>, Arc<tls::PinVerifier>), Error> {
        let (config, verifier) = tls::client_config(&self.identity, pin)?;
        let tcp = tokio::time::timeout(Duration::from_secs(10), TcpStream::connect((host, port)))
            .await
            .map_err(|_| Error::Network("DEVICE_OFFLINE".into()))?
            .map_err(|e| Error::Network(if e.kind() == std::io::ErrorKind::ConnectionRefused { "DEVICE_OFFLINE".into() } else { "NETWORK_UNREACHABLE".into() }))?;
        let _ = tcp.set_nodelay(true);
        let name = match host.parse::<IpAddr>() {
            Ok(ip) => ServerName::IpAddress(ip.into()),
            Err(_) => ServerName::try_from(host.to_string()).map_err(|_| Error::Network("DEVICE_NOT_FOUND".into()))?,
        };
        let tls = tokio_rustls::TlsConnector::from(config).connect(name, tcp).await.map_err(|e| {
            let pinned_mismatch = e.to_string().contains("fingerprint mismatch");
            Error::Tls(if pinned_mismatch { "fingerprint mismatch".into() } else { e.to_string() })
        })?;
        let (sender, conn) = hyper::client::conn::http1::handshake(TokioIo::new(tls)).await.map_err(|e| Error::Network(e.to_string()))?;
        tokio::spawn(conn);
        Ok((sender, verifier))
    }

    /// 연결을 하나 열어 HTTP를 떠난다(화면 흐름, v0.1.4 B1): `POST path` + `Upgrade: <protocol>` → 101이면 그 뒤의 날 흐름을 돌려준다.
    /// 서버 지문 고정 필수. 101이 아니면 `Rejected`.
    pub async fn upgrade(&self, host: &str, port: u16, pin: &str, path_and_query: &str, protocol: &str) -> Result<tokio_rustls::client::TlsStream<TcpStream>, Error> {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let (config, _) = tls::client_config(&self.identity, Some(pin))?;
        let tcp = tokio::time::timeout(Duration::from_secs(10), TcpStream::connect((host, port)))
            .await
            .map_err(|_| Error::Network("DEVICE_OFFLINE".into()))?
            .map_err(|_| Error::Network("NETWORK_UNREACHABLE".into()))?;
        let _ = tcp.set_nodelay(true);
        let name = match host.parse::<IpAddr>() {
            Ok(ip) => ServerName::IpAddress(ip.into()),
            Err(_) => ServerName::try_from(host.to_string()).map_err(|_| Error::Network("DEVICE_NOT_FOUND".into()))?,
        };
        let mut tls = tokio::time::timeout(Duration::from_secs(10), tokio_rustls::TlsConnector::from(config).connect(name, tcp))
            .await
            .map_err(|_| Error::Network("DEVICE_OFFLINE".into()))?
            .map_err(|e| Error::Tls(e.to_string()))?;
        let head = format!("POST {path_and_query} HTTP/1.1\r\nHost: {host}:{port}\r\nUpgrade: {protocol}\r\nConnection: Upgrade\r\nContent-Length: 0\r\n\r\n");
        tls.write_all(head.as_bytes()).await.map_err(|e| Error::Network(e.to_string()))?;
        tls.flush().await.map_err(|e| Error::Network(e.to_string()))?;
        // 응답 머리를 한 바이트씩 읽는다 — 그 뒤의 바이트(흐름)를 먹지 않으려고.
        let mut response = Vec::with_capacity(128);
        let mut byte = [0u8; 1];
        while !response.ends_with(b"\r\n\r\n") {
            if response.len() > 4096 {
                return Err(Error::Protocol("upgrade response".into()));
            }
            match tokio::time::timeout(Duration::from_secs(10), tls.read(&mut byte)).await {
                Ok(Ok(1)) => response.push(byte[0]),
                _ => return Err(Error::Network("NETWORK_UNREACHABLE".into())),
            }
        }
        let status = std::str::from_utf8(&response).ok().and_then(|t| t.split(' ').nth(1)).and_then(|s| s.parse::<u16>().ok()).ok_or_else(|| Error::Protocol("upgrade status".into()))?;
        if status != 101 {
            return Err(Error::Rejected { code: error_for_status(status).unwrap_or("CONNECTION_REJECTED"), status });
        }
        Ok(tls)
    }

    fn build_request(host: &str, port: u16, method: Method, uri: &str, body: Body, content_length: Option<u64>) -> Result<Request<Body>, Error> {
        let mut builder = Request::builder()
            .method(method)
            .uri(uri)
            .header(hyper::header::HOST, format!("{host}:{port}"))
            .header(hyper::header::CONNECTION, "close");
        if let Some(len) = content_length {
            builder = builder.header(hyper::header::CONTENT_LENGTH, len);
        }
        builder.body(body).map_err(|e| Error::Network(e.to_string()))
    }

    #[allow(clippy::too_many_arguments)]
    async fn request_uri(
        &self,
        host: &str,
        port: u16,
        pin: Option<&str>,
        method: Method,
        uri: &str,
        body: Body,
        content_length: Option<u64>,
        timeout: Duration,
    ) -> Result<Response, Error> {
        let (mut sender, verifier) = self.connect(host, port, pin).await?;
        let request = Self::build_request(host, port, method, uri, body, content_length)?;
        let exchange = async {
            let response = sender.send_request(request).await.map_err(|_| Error::Network("TRANSFER_INTERRUPTED".into()))?;
            let status = response.status().as_u16();
            let body = Limited::new(response.into_body(), 16 << 20).collect().await.map_err(|_| Error::Network("TRANSFER_INTERRUPTED".into()))?;
            Ok::<_, Error>((status, body.to_bytes()))
        };
        let (status, body) = tokio::time::timeout(timeout, exchange).await.map_err(|_| Error::Network("DEVICE_OFFLINE".into()))??;
        let server_fingerprint = verifier.observed.lock().unwrap().clone();
        Ok(Response { status, body, server_fingerprint })
    }

    /// `post_json_path`와 같지만 실패가 "연결하기 전"인지 "요청을 보낸 뒤"인지 알려 준다(메시지 — 보낸 뒤 실패는 도착 여부를 모른다).
    /// `Err((true, _))` = 연결은 됐고 요청이 나갔을 수 있다.
    pub async fn post_json_path_tracked(&self, host: &str, port: u16, pin: &str, path: &str, value: &impl serde::Serialize, timeout: Duration) -> Result<Response, (bool, Error)> {
        let (mut sender, verifier) = self.connect(host, port, Some(pin)).await.map_err(|e| (false, e))?;
        let (body, len) = Self::json_body(value);
        let request = Self::build_request(host, port, Method::POST, path, body, Some(len)).map_err(|e| (false, e))?;
        let exchange = async {
            let response = sender.send_request(request).await.map_err(|_| Error::Network("TRANSFER_INTERRUPTED".into()))?;
            let status = response.status().as_u16();
            let body = Limited::new(response.into_body(), 16 << 20).collect().await.map_err(|_| Error::Network("TRANSFER_INTERRUPTED".into()))?;
            Ok::<_, Error>((status, body.to_bytes()))
        };
        let (status, body) = match tokio::time::timeout(timeout, exchange).await {
            Ok(Ok(done)) => done,
            Ok(Err(e)) => return Err((true, e)),
            Err(_) => return Err((true, Error::Network("DEVICE_OFFLINE".into()))),
        };
        let server_fingerprint = verifier.observed.lock().unwrap().clone();
        Ok(Response { status, body, server_fingerprint })
    }

    /// LocalSend 접두사 밖 경로 GET(NotchBridge 확장 — 가져가기 목록). 서버 지문 고정 필수.
    pub async fn get_path(&self, host: &str, port: u16, pin: &str, path_and_query: &str, timeout: Duration) -> Result<Response, Error> {
        let body = Empty::new().map_err(|never| match never {}).boxed();
        self.request_uri(host, port, Some(pin), Method::GET, path_and_query, body, None, timeout).await
    }

    /// 파일 내려받기(가져가기) — 본문을 메모리에 모으지 않고 조각마다 `on_chunk`로 넘긴다. 조각 사이가 `idle`보다 길면 끊는다.
    /// 200이 아니면 그 상태 코드를 `Error::Rejected`로 돌려준다.
    pub async fn download_path(
        &self,
        host: &str,
        port: u16,
        pin: &str,
        path_and_query: &str,
        idle: Duration,
        mut on_chunk: impl FnMut(&[u8]) -> Result<(), Error>,
    ) -> Result<u64, Error> {
        let (mut sender, _verifier) = self.connect(host, port, Some(pin)).await?;
        let request = Self::build_request(host, port, Method::GET, path_and_query, Empty::new().map_err(|never| match never {}).boxed(), None)?;
        let response = tokio::time::timeout(idle, sender.send_request(request))
            .await
            .map_err(|_| Error::Network("DEVICE_OFFLINE".into()))?
            .map_err(|_| Error::Network("TRANSFER_INTERRUPTED".into()))?;
        let status = response.status().as_u16();
        if status != 200 {
            return Err(Error::Rejected { code: error_for_status(status).unwrap_or("TRANSFER_INTERRUPTED"), status });
        }
        let mut body = response.into_body();
        let mut total = 0u64;
        loop {
            let frame = tokio::time::timeout(idle, body.frame()).await.map_err(|_| Error::Network("TRANSFER_INTERRUPTED".into()))?;
            let Some(frame) = frame else { break };
            let frame = frame.map_err(|_| Error::Network("TRANSFER_INTERRUPTED".into()))?;
            if let Ok(data) = frame.into_data() {
                on_chunk(&data)?;
                total += data.len() as u64;
            }
        }
        Ok(total)
    }

    fn json_body(value: &impl serde::Serialize) -> (Body, u64) {
        let bytes = Bytes::from(serde_json::to_vec(value).unwrap_or_default());
        let len = bytes.len() as u64;
        (Full::new(bytes).map_err(|never| match never {}).boxed(), len)
    }

    fn check(response: &Response) -> Result<(), Error> {
        match error_for_status(response.status) {
            None => Ok(()),
            Some(code) => Err(Error::Rejected { code, status: response.status }),
        }
    }

    /// register — 지문을 모르면 `pin`을 비우고, 돌려받은 지문을 사용자에게 확인시킨다.
    pub async fn register(&self, host: &str, port: u16, pin: Option<&str>, payload: &Register) -> Result<(Info, String), Error> {
        let (body, len) = Self::json_body(payload);
        let r = self.request(host, port, pin, Method::POST, "/register", body, Some(len), Duration::from_secs(10)).await?;
        Self::check(&r)?;
        let info: Info = serde_json::from_slice(&r.body).map_err(|_| Error::Protocol("register body".into()))?;
        if !crate::dto::is_compatible(&info.version) {
            return Err(Error::Protocol(info.version));
        }
        let fp = r.server_fingerprint.unwrap_or_else(|| info.fingerprint.clone());
        Ok((info, fp))
    }

    /// 고정 지문으로 살아 있는지 확인(경로 선택용).
    /// 상대의 NotchBridge 기능(v0.1.3 B4). 404·연결 실패·JSON 오류 = 폴더 구조 미지원(이전 NotchBridge·LocalSend 앱).
    pub async fn capabilities(&self, host: &str, port: u16, pin: &str, timeout: Duration) -> Option<crate::folder::Capabilities> {
        let r = self.get_path(host, port, pin, crate::folder::CAPABILITIES_PATH, timeout).await.ok()?;
        if r.status != 200 {
            return None;
        }
        serde_json::from_slice(&r.body).ok()
    }

    pub async fn probe(&self, host: &str, port: u16, pin: &str, timeout: Duration) -> Result<Info, Error> {
        let body = Empty::new().map_err(|never| match never {}).boxed();
        let r = self.request(host, port, Some(pin), Method::GET, "/info", body, None, timeout).await?;
        Self::check(&r)?;
        serde_json::from_slice(&r.body).map_err(|_| Error::Protocol("info body".into()))
    }

    /// 200이면 토큰, 204면 None(보낼 파일 없음).
    pub async fn prepare_upload(&self, host: &str, port: u16, pin: &str, request: &PrepareUploadRequest) -> Result<Option<PrepareUploadResponse>, Error> {
        let (body, len) = Self::json_body(request);
        let timeout = Duration::from_secs(PREPARE_UPLOAD_TIMEOUT_SECS);
        let r = self.request(host, port, Some(pin), Method::POST, "/prepare-upload", body, Some(len), timeout).await?;
        Self::check(&r)?;
        if r.status == 204 {
            return Ok(None);
        }
        serde_json::from_slice(&r.body).map(Some).map_err(|_| Error::Protocol("prepare-upload body".into()))
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn upload(
        &self,
        host: &str,
        port: u16,
        pin: &str,
        session: &str,
        file_id: &str,
        token: &str,
        path: &Path,
        progress: Arc<AtomicU64>,
    ) -> Result<(), Error> {
        self.upload_with_timeout(host, port, pin, session, file_id, token, path, progress, None).await
    }

    /// `upload`과 같고, 본문을 다 보낸 뒤의 응답 대기 시간만 정할 수 있다(폴더의 마지막 파일).
    #[allow(clippy::too_many_arguments)]
    pub async fn upload_with_timeout(
        &self,
        host: &str,
        port: u16,
        pin: &str,
        session: &str,
        file_id: &str,
        token: &str,
        path: &Path,
        progress: Arc<AtomicU64>,
        response_timeout: Option<Duration>,
    ) -> Result<(), Error> {
        let file = tokio::fs::File::open(path).await.map_err(|_| Error::Local("FILE_NOT_FOUND"))?;
        let size = file.metadata().await.map_err(|_| Error::Local("FILE_ACCESS_REVOKED"))?.len();
        let stream = tokio_util::io::ReaderStream::with_capacity(file, 64 * 1024).map(move |chunk| {
            let chunk = chunk?;
            progress.fetch_add(chunk.len() as u64, Ordering::Relaxed);
            Ok::<_, std::io::Error>(Frame::data(chunk))
        });
        let body = BodyExt::boxed(StreamBody::new(stream));
        let query = format!("/upload?sessionId={}&fileId={}&token={}", enc(session), enc(file_id), enc(token));
        let wait = upload_response_timeout(size).max(response_timeout.unwrap_or_default());
        let r = self.request(host, port, Some(pin), Method::POST, &query, body, Some(size), wait).await?;
        Self::check(&r)
    }

    pub async fn cancel(&self, host: &str, port: u16, pin: &str, session: Option<&str>) {
        let query = match session {
            Some(s) => format!("/cancel?sessionId={}", enc(s)),
            None => "/cancel".into(),
        };
        let body = Empty::new().map_err(|never| match never {}).boxed();
        let _ = self.request(host, port, Some(pin), Method::POST, &query, body, Some(0), Duration::from_secs(5)).await;
    }
}

fn enc(s: &str) -> String {
    s.bytes()
        .map(|b| if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") })
        .collect()
}
