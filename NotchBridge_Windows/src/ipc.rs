//! Agent ↔ 창·Send To·명령줄 사이의 로컬 IPC.
//!
//! - TCP 127.0.0.1(무작위 포트). Agent가 데이터 폴더에 `ipc.json`({port, token, pid})을 쓴다(유닉스 0600, Windows는 사용자별
//!   %LOCALAPPDATA% ACL). 접속한 쪽은 첫 줄로 토큰을 보내야 하고, 틀리면 바로 끊는다.
//! - 줄 단위 JSON. 요청 `{"req":n,"cmd":…}` → 응답 `{"req":n,"ok":…}`/`{"req":n,"error":…}`, 구독자에게는 `{"state":…}`·`{"focus":…}`.
//! - 창이 Agent에 보낼 수 있는 명령은 아래 목록뿐이다(임의 명령 실행·파일 탐색 없음). 태블릿의 Control Deck은 이 IPC가 아니라
//!   엔진의 작업 공간 문지기(`nb_localsend::workspace`)를 거친다 — 기기마다 사용자가 허용을 켜야 한다(v0.1.4 B1).

use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use rand::RngCore;
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{broadcast, watch};

use crate::store::Settings;
use crate::view::UiState;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(tag = "cmd", rename_all = "snake_case")]
pub enum Command {
    /// 창으로 구독(상태·포커스를 계속 받는다). 구독자는 "열린 창"으로 센다.
    Subscribe,
    /// 지금 상태 한 번(구독하지 않음 — Send To가 연결을 기다릴 때. 창으로 세지 않는다).
    State,
    /// 창을 열거나 앞으로(이미 열린 창이 있으면 그 창이 받는다).
    Show {
        page: Option<String>,
        /// 보내기 화면에 미리 넣을 파일(Send To에서 기기를 골라야 할 때).
        #[serde(default)]
        files: Vec<String>,
    },
    /// 기기를 고르지 않으면 신뢰한 Mac이 하나일 때만 바로 보낸다(아니면 `choose_device` 오류).
    Send { fingerprint: Option<String>, paths: Vec<String> },
    PairStart,
    PairJoin { code: String },
    PairDecide { accept: bool },
    PairCancel,
    /// "다시 연결" — 사전 설정 등록 재시도를 바로 시작하고 LAN 알림을 다시 보낸다.
    Reconnect,
    Revoke { fingerprint: String },
    /// 작업 공간 허용(v0.1.4 B1): 그 기기가 이 PC의 Control Deck(앱 열기·단축키·미디어·상태)을 쓰게 한다. 신뢰와 별개다.
    SetWorkspace { fingerprint: String, allowed: bool },
    /// 그 기기로 보내던 화면을 끝낸다(v0.1.4 B1).
    StopDisplay { fingerprint: String },
    TrustLan { fingerprint: String },
    /// IP·호스트 이름으로 기기 찾기(v0.1.3 B3) — TLS로 실제 인증서 지문을 확인해 돌려준다. 신뢰는 사용자가 지문을 확인한 뒤 `TrustLan`으로.
    AddDevice { host: String, port: u16 },
    /// 보낸 원본 정리: 확인 창에 보일 판정(파일을 바꾸지 않음).
    CleanupPreview { targets: Vec<nb_localsend::cleanup::CleanupTarget> },
    /// 보낸 원본 정리(v0.1.3 B5): 기록 단위 선택("모두 선택" 포함)은 엔진이 파일로 펼치고 파일 단위 선택과 합쳐 판정한다.
    CleanupPreviewSelection { record_ids: Vec<String>, targets: Vec<nb_localsend::cleanup::CleanupTarget> },
    /// 보낸 원본 정리: 사용자가 확인한 항목을 휴지통으로(항목마다 다시 판정).
    CleanupExecute { targets: Vec<nb_localsend::cleanup::CleanupTarget> },
    /// 기록만 지우기(파일은 그대로).
    RemoveHistory { ids: Vec<String> },
    /// 기록의 파일을 탐색기에서 보기(기록에 남은 경로만).
    Reveal { record_id: String, file_index: usize },
    Cancel { id: String },
    Retry { id: String },
    /// "accept" | "reject" | "trust"
    Resolve { id: String, decision: String },
    /// 텍스트 보내기(v0.1.3 B11) — 본문은 그대로 보낸다(다듬지 않는다). 응답 `{ "id": … }`.
    SendText { fingerprint: String, text: String, #[serde(default)] title: Option<String> },
    /// 메시지 본문 읽기(목록에는 요약만 있다). 응답 `{ "id": …, "body": … }`.
    MessageBody { id: String },
    MessageRetry { id: String },
    /// 가져가기를 기다리는 메시지 취소.
    MessageCancel { id: String },
    /// 메시지 기록 지우기(보내는 중인 것은 지우지 않는다).
    RemoveMessages { ids: Vec<String> },
    SettingsGet,
    SettingsSet { settings: Box<Settings>, access_key: Option<String>, autostart: Option<bool> },
    OpenReceiveFolder,
    /// Mac이 만든 연결 파일 열기(v0.1.3 B13) — 검사 뒤 Agent를 다시 시작해 입력 없이 등록한다. 응답 `{ "alias": … }`.
    ImportConnectionFile { path: String },
    Restart,
    Quit,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Request {
    pub req: u64,
    #[serde(flatten)]
    pub command: Command,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SettingsReply {
    pub settings: Settings,
    pub access_key_set: bool,
    pub autostart: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(untagged)]
pub enum Message {
    Reply { req: u64, ok: serde_json::Value },
    Failure { req: u64, error: String },
    State { state: Box<UiState> },
    /// 창 앞으로(페이지, 미리 넣을 파일 — Send To로 연 경우).
    Focus {
        focus: String,
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        files: Vec<String>,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Endpoint {
    pub port: u16,
    pub token: String,
    pub pid: u32,
}

pub fn endpoint_path(data_dir: &Path) -> PathBuf {
    data_dir.join("ipc.json")
}

pub fn read_endpoint(data_dir: &Path) -> Option<Endpoint> {
    serde_json::from_slice(&std::fs::read(endpoint_path(data_dir)).ok()?).ok()
}

/// Agent 쪽 명령 처리기.
#[async_trait::async_trait]
pub trait Handler: Send + Sync + 'static {
    async fn handle(&self, command: Command) -> Result<serde_json::Value, String>;
    /// 구독(창) 접속·종료 — 창이 열려 있는지 알기 위해.
    fn subscribed(&self, _attached: bool) {}
}

pub struct Server {
    pub port: u16,
    endpoint_file: PathBuf,
}

impl Drop for Server {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.endpoint_file);
    }
}

/// IPC 서버를 띄우고 `ipc.json`을 쓴다. `state`는 최신 UI 상태, `focus`는 창 앞으로 요청.
pub async fn serve(
    data_dir: &Path,
    handler: Arc<dyn Handler>,
    state: watch::Receiver<UiState>,
    focus: broadcast::Sender<(String, Vec<String>)>,
) -> std::io::Result<Server> {
    let listener = TcpListener::bind("127.0.0.1:0").await?;
    let port = listener.local_addr()?.port();
    let mut raw = [0u8; 24];
    rand::rngs::OsRng.fill_bytes(&mut raw);
    let token = hex::encode(raw);
    let endpoint = Endpoint { port, token: token.clone(), pid: std::process::id() };
    let file = endpoint_path(data_dir);
    write_private(&file, &serde_json::to_vec(&endpoint)?)?;
    tokio::spawn(async move {
        loop {
            let Ok((stream, _)) = listener.accept().await else { continue };
            let (handler, state, focus, token) = (handler.clone(), state.clone(), focus.subscribe(), token.clone());
            tokio::spawn(async move {
                let _ = session(stream, &token, handler, state, focus).await;
            });
        }
    });
    Ok(Server { port, endpoint_file: file })
}

fn write_private(path: &Path, data: &[u8]) -> std::io::Result<()> {
    let tmp = path.with_extension("tmp");
    std::fs::write(&tmp, data)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600))?;
    }
    std::fs::rename(tmp, path)
}

async fn session(
    stream: TcpStream,
    token: &str,
    handler: Arc<dyn Handler>,
    mut state: watch::Receiver<UiState>,
    mut focus: broadcast::Receiver<(String, Vec<String>)>,
) -> std::io::Result<()> {
    let (read, mut write) = stream.into_split();
    let mut lines = BufReader::new(read).lines();
    let first = tokio::time::timeout(Duration::from_secs(5), lines.next_line()).await.ok().and_then(|l| l.ok()).flatten();
    let authed = first
        .and_then(|l| serde_json::from_str::<serde_json::Value>(&l).ok())
        .and_then(|v| v.get("auth").and_then(|t| t.as_str()).map(|t| constant_time_eq(t.as_bytes(), token.as_bytes())))
        .unwrap_or(false);
    if !authed {
        return Ok(()); // 토큰이 틀리면 아무 말 없이 끊는다
    }
    let mut subscribed = false;
    let result = session_loop(&mut lines, &mut write, &handler, &mut state, &mut focus, &mut subscribed).await;
    if subscribed {
        handler.subscribed(false);
    }
    result
}

async fn session_loop(
    lines: &mut tokio::io::Lines<BufReader<tokio::net::tcp::OwnedReadHalf>>,
    write: &mut tokio::net::tcp::OwnedWriteHalf,
    handler: &Arc<dyn Handler>,
    state: &mut watch::Receiver<UiState>,
    focus: &mut broadcast::Receiver<(String, Vec<String>)>,
    subscribed: &mut bool,
) -> std::io::Result<()> {
    loop {
        tokio::select! {
            line = lines.next_line() => {
                let Some(line) = line? else { return Ok(()) };
                let Ok(request) = serde_json::from_str::<Request>(&line) else {
                    send(write, &Message::Failure { req: 0, error: "bad request".into() }).await?;
                    continue;
                };
                if request.command == Command::Subscribe {
                    if !*subscribed {
                        handler.subscribed(true);
                    }
                    *subscribed = true;
                    let snapshot = state.borrow_and_update().clone();
                    send(write, &Message::Reply { req: request.req, ok: serde_json::Value::Bool(true) }).await?;
                    send(write, &Message::State { state: Box::new(snapshot) }).await?;
                    continue;
                }
                let reply = match handler.handle(request.command).await {
                    Ok(ok) => Message::Reply { req: request.req, ok },
                    Err(error) => Message::Failure { req: request.req, error },
                };
                send(write, &reply).await?;
            }
            changed = state.changed(), if *subscribed => {
                if changed.is_err() { return Ok(()) }
                let snapshot = state.borrow_and_update().clone();
                send(write, &Message::State { state: Box::new(snapshot) }).await?;
            }
            page = focus.recv(), if *subscribed => {
                if let Ok((page, files)) = page { send(write, &Message::Focus { focus: page, files }).await?; }
            }
        }
    }
}

async fn send(write: &mut tokio::net::tcp::OwnedWriteHalf, message: &Message) -> std::io::Result<()> {
    let mut line = serde_json::to_vec(message)?;
    line.push(b'\n');
    write.write_all(&line).await
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

/// 클라이언트(창·Send To·명령줄).
pub struct Client {
    lines: tokio::io::Lines<BufReader<tokio::net::tcp::OwnedReadHalf>>,
    write: tokio::net::tcp::OwnedWriteHalf,
    next: u64,
    /// 요청 응답을 기다리는 동안 받은 상태·포커스 메시지.
    pub backlog: Vec<Message>,
}

impl Client {
    /// `ipc.json`으로 접속. 파일이 없거나 접속이 안 되면(낡은 파일) None — Agent가 실행 중이 아니다.
    pub async fn connect(data_dir: &Path) -> Option<Self> {
        let endpoint = read_endpoint(data_dir)?;
        let addr = SocketAddr::from(([127, 0, 0, 1], endpoint.port));
        let stream = tokio::time::timeout(Duration::from_secs(2), TcpStream::connect(addr)).await.ok()?.ok()?;
        let (read, mut write) = stream.into_split();
        let auth = format!("{}\n", serde_json::json!({ "auth": endpoint.token }));
        write.write_all(auth.as_bytes()).await.ok()?;
        Some(Self { lines: BufReader::new(read).lines(), write, next: 1, backlog: vec![] })
    }

    pub async fn request(&mut self, command: Command) -> Result<serde_json::Value, String> {
        let req = self.next;
        self.next += 1;
        let mut line = serde_json::to_vec(&Request { req, command }).map_err(|e| e.to_string())?;
        line.push(b'\n');
        self.write.write_all(&line).await.map_err(|e| e.to_string())?;
        loop {
            // 응답은 소켓에서만 기다린다(backlog에서 다시 꺼내면 같은 메시지를 끝없이 돌린다).
            let message = self.read_message().await.ok_or("agent closed the connection")?;
            match message {
                Message::Reply { req: r, ok } if r == req => return Ok(ok),
                Message::Failure { req: r, error } if r == req || r == 0 => return Err(error),
                other => self.backlog.push(other),
            }
        }
    }

    /// 다음 상태·포커스 메시지(요청 중에 쌓인 것부터).
    pub async fn next_message(&mut self) -> Option<Message> {
        if !self.backlog.is_empty() {
            return Some(self.backlog.remove(0));
        }
        self.read_message().await
    }

    async fn read_message(&mut self) -> Option<Message> {
        loop {
            let line = self.lines.next_line().await.ok()??;
            if let Ok(message) = serde_json::from_str(&line) {
                return Some(message);
            }
        }
    }
}

/// Agent가 없으면 띄우고(`--background`) 접속될 때까지 기다린다.
pub async fn connect_or_spawn(data_dir: &Path, agent_exe: &Path) -> Option<Client> {
    if let Some(client) = Client::connect(data_dir).await {
        return Some(client);
    }
    let _ = std::process::Command::new(agent_exe).arg("--background").spawn();
    for _ in 0..100 {
        tokio::time::sleep(Duration::from_millis(150)).await;
        if let Some(client) = Client::connect(data_dir).await {
            return Some(client);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wire_format() {
        let r = Request { req: 3, command: Command::Send { fingerprint: None, paths: vec!["C:\\a.jpg".into()] } };
        let json = serde_json::to_string(&r).unwrap();
        assert!(json.contains("\"cmd\":\"send\"") && json.contains("\"req\":3"), "{json}");
        assert_eq!(serde_json::from_str::<Request>(&json).unwrap(), r);
        let m: Message = serde_json::from_str(r#"{"req":3,"error":"choose_device"}"#).unwrap();
        assert_eq!(m, Message::Failure { req: 3, error: "choose_device".into() });
        let m: Message = serde_json::from_str(r#"{"focus":"send"}"#).unwrap();
        assert_eq!(m, Message::Focus { focus: "send".into(), files: vec![] });
        let m = Message::Focus { focus: "send".into(), files: vec!["C:\\a.jpg".into()] };
        assert_eq!(serde_json::from_str::<Message>(&serde_json::to_string(&m).unwrap()).unwrap(), m);
        assert!(serde_json::from_str::<Request>(r#"{"req":1,"cmd":"exec","program":"cmd"}"#).is_err(), "no arbitrary commands");
    }

    #[test]
    fn token_compare() {
        assert!(constant_time_eq(b"abc", b"abc"));
        assert!(!constant_time_eq(b"abc", b"abd"));
        assert!(!constant_time_eq(b"abc", b"ab"));
    }
}
