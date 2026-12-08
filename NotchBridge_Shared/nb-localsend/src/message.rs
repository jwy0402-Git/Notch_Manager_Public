//! 텍스트 메시지(v0.1.3 B11) — 신뢰한 기기 사이에서 글(보고서·로그·코드)을 원문 그대로 주고받는다.
//!
//! 계약: `docs/release/v0.1.3_B11/MESSAGE_PROTOCOL_CONTRACT.md`, 공통 벡터 `NotchBridge_Shared/contracts/message_vectors.json`.
//! - 파일 전송(LocalSend prepare-upload)과 다른 경로다: `POST /api/notchbridge/v1/messages`(밀어 넣기),
//!   `GET …/messages/outbox` + `POST …/messages/ack`(들어오는 연결이 막힌 PC가 가져가기). 같은 포트·같은 mTLS·같은 신뢰 기록을 쓴다.
//! - 본문은 손대지 않는다(다듬기·줄바꿈 변환·유니코드 정규화 없음). 받는 쪽이 UTF-8 바이트 수와 SHA-256을 확인하고 저장한 뒤에만 확인 응답을 준다.
//! - 같은 id를 다시 받으면 한 번만 저장한다(재시도 안전). 같은 id에 다른 본문이면 거부한다.
//! - 본문은 로그에 쓰지 않는다. 클립보드를 건드리지 않는다. 기록은 파일 전송 기록과 따로 둔다(`messages.json`).

use std::fs;
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::server::{Peer, Reply};
use crate::service::{Endpoint, Event, Inner, Service};
use crate::Error;

pub const MESSAGES_PATH: &str = "/api/notchbridge/v1/messages";
pub const OUTBOX_PATH: &str = "/api/notchbridge/v1/messages/outbox";
pub const ACK_PATH: &str = "/api/notchbridge/v1/messages/ack";
/// 서버 안에서 쓰는 경로 이름(LocalSend 경로와 겹치지 않는다).
pub const ROUTE: &str = "/notchbridge/messages";
pub const OUTBOX_ROUTE: &str = "/notchbridge/messages/outbox";
pub const ACK_ROUTE: &str = "/notchbridge/messages/ack";

pub const PROTOCOL_VERSION: u32 = 1;
/// 본문 상한(UTF-8 바이트). 넘으면 자르지 않고 거부한다 — 보내는 쪽 화면이 파일로 보내기를 권한다.
pub const MAX_TEXT_BYTES: usize = 1 << 20;
const TITLE_LIMIT: usize = 200;
const KEEP: usize = 500;
/// 가져가기를 기다리는 메시지는 이만큼 지나면 실패로 둔다.
const OUTBOX_TTL_MS: u64 = 24 * 60 * 60 * 1000;

pub fn sha256_hex(body: &str) -> String {
    hex::encode(Sha256::digest(body.as_bytes()))
}

pub fn now_ms() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

/// 전선 위의 메시지.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MessageDto {
    #[serde(default = "version_one")]
    pub version: u32,
    pub id: String,
    pub body: String,
    pub bytes: u64,
    pub sha256: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    pub created_at: u64,
    #[serde(default)]
    pub sender_alias: String,
}

fn version_one() -> u32 {
    1
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AckDto {
    pub id: String,
    pub sha256: String,
    pub persisted: bool,
    #[serde(default)]
    pub duplicate: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OutboxDto {
    pub messages: Vec<MessageDto>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Direction {
    Outgoing,
    Incoming,
}

/// 보낸 메시지의 상태. 받은 메시지는 저장된 뒤에만 기록되므로 항상 `Received`다.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum MessageState {
    /// 상대가 가져가기를 기다린다(들어오는 연결이 막힌 PC).
    Queued,
    Connecting,
    Sending,
    /// 상대가 저장하고 확인 응답을 보냈다.
    ReceivedAndPersisted,
    Failed,
    Cancelled,
    /// 보냈지만 확인 응답을 받지 못했다 — 도착했는지 모른다. 같은 id로 다시 보내면 중복 없이 확인된다.
    UnknownDelivery,
    Received,
}

impl MessageState {
    pub fn is_active(self) -> bool {
        matches!(self, Self::Queued | Self::Connecting | Self::Sending)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MessageRecord {
    pub id: String,
    pub direction: Direction,
    pub peer_fingerprint: String,
    pub peer_alias: String,
    #[serde(default)]
    pub title: Option<String>,
    pub body: String,
    pub bytes: u64,
    pub sha256: String,
    /// 보낸 쪽이 쓴 시각(ms).
    pub created_at: u64,
    #[serde(default)]
    pub sent_at: Option<u64>,
    /// 보낸 메시지: 상대의 확인 응답 시각. 받은 메시지: 저장한 시각.
    #[serde(default)]
    pub acked_at: Option<u64>,
    /// 실제로 쓴 경로("local" · "remote-*" · "usb" · "local-pull" …).
    #[serde(default)]
    pub route: Option<String>,
    pub state: MessageState,
    #[serde(default)]
    pub retry_count: u32,
    #[serde(default)]
    pub error: Option<String>,
}

impl MessageRecord {
    fn dto(&self, sender_alias: &str) -> MessageDto {
        MessageDto {
            version: PROTOCOL_VERSION,
            id: self.id.clone(),
            body: self.body.clone(),
            bytes: self.bytes,
            sha256: self.sha256.clone(),
            title: self.title.clone(),
            created_at: self.created_at,
            sender_alias: sender_alias.to_string(),
        }
    }
}

/// 목록용 요약 — 본문을 싣지 않는다(화면·IPC가 기록 전체를 자주 복사하지 않게). 본문은 `Service::message(id)`로 읽는다.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct MessageSummary {
    pub id: String,
    pub outgoing: bool,
    pub peer_fingerprint: String,
    pub peer_alias: String,
    #[serde(default)]
    pub title: Option<String>,
    /// 첫 번째 비어 있지 않은 줄(최대 120자).
    pub preview: String,
    pub bytes: u64,
    /// 줄 수(마지막 줄바꿈 뒤의 빈 줄은 세지 않는다).
    pub lines: u32,
    /// 상태 이름("RECEIVED" · "RECEIVED_AND_PERSISTED" · "FAILED" …).
    pub state: String,
    #[serde(default)]
    pub error: Option<String>,
    #[serde(default)]
    pub route: Option<String>,
    /// 목록에 보일 시각(ms): 받은 것은 저장한 시각, 보낸 것은 쓴 시각.
    pub at: u64,
}

impl MessageRecord {
    pub fn summary(&self) -> MessageSummary {
        let line = self.body.lines().find(|l| !l.trim().is_empty()).unwrap_or(&self.body);
        MessageSummary {
            id: self.id.clone(),
            outgoing: self.direction == Direction::Outgoing,
            peer_fingerprint: self.peer_fingerprint.clone(),
            peer_alias: self.peer_alias.clone(),
            title: self.title.clone(),
            preview: line.trim().chars().take(120).collect(),
            bytes: self.bytes,
            lines: self.body.lines().count().max(1) as u32,
            state: serde_json::to_value(self.state).ok().and_then(|v| v.as_str().map(str::to_string)).unwrap_or_default(),
            error: self.error.clone(),
            route: self.route.clone(),
            at: if self.direction == Direction::Incoming { self.acked_at.unwrap_or(self.created_at) } else { self.created_at },
        }
    }
}

/// 받은 요청의 본문 검사 — 바이트 수·해시·상한. 본문 내용은 바꾸지 않는다.
pub fn validate(dto: &MessageDto) -> Result<(), (u16, &'static str)> {
    if dto.id.is_empty() || dto.id.len() > 64 || !dto.id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') {
        return Err((400, "Invalid message id"));
    }
    if dto.body.len() > MAX_TEXT_BYTES {
        return Err((413, "Message too large"));
    }
    if dto.body.is_empty() {
        return Err((400, "Empty message"));
    }
    if dto.body.len() as u64 != dto.bytes {
        return Err((400, "Size mismatch"));
    }
    if !sha256_hex(&dto.body).eq_ignore_ascii_case(&dto.sha256) {
        return Err((422, "Checksum mismatch"));
    }
    Ok(())
}

/// 저장 결과.
#[derive(Debug, PartialEq, Eq)]
pub enum Stored {
    New,
    Duplicate,
    Conflict,
}

/// 최근 500건을 JSON 파일에 둔다(파일 전송 기록과 따로). 원자적으로 쓴다.
pub struct MessageStore {
    path: PathBuf,
    records: Mutex<Vec<MessageRecord>>,
    /// 기록이 바뀔 때마다 오른다 — 듣는 쪽이 바뀌었을 때만 요약을 다시 만든다.
    revision: std::sync::atomic::AtomicU64,
}

impl MessageStore {
    pub fn open(path: PathBuf) -> Self {
        let mut records: Vec<MessageRecord> = fs::read(&path).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default();
        let mut changed = false;
        for r in records.iter_mut() {
            // 보내던 중에 앱이 끝났다 — 도착했는지 모른다.
            if matches!(r.state, MessageState::Connecting | MessageState::Sending) {
                r.state = MessageState::UnknownDelivery;
                r.error = Some("INTERRUPTED".into());
                changed = true;
            }
        }
        let store = Self { path, records: Mutex::new(records), revision: std::sync::atomic::AtomicU64::new(1) };
        if changed {
            store.save();
        }
        store
    }

    pub fn all(&self) -> Vec<MessageRecord> {
        self.records.lock().unwrap().clone()
    }

    pub fn revision(&self) -> u64 {
        self.revision.load(std::sync::atomic::Ordering::Relaxed)
    }

    /// 본문 없는 요약(최신이 먼저).
    pub fn summaries(&self) -> Vec<MessageSummary> {
        self.records.lock().unwrap().iter().map(MessageRecord::summary).collect()
    }

    pub fn get(&self, id: &str) -> Option<MessageRecord> {
        self.records.lock().unwrap().iter().find(|r| r.id == id).cloned()
    }

    /// 받은 메시지를 저장한다. 같은 id·같은 해시는 중복(다시 저장하지 않음), 같은 id·다른 해시는 충돌.
    /// 디스크에 쓰지 못하면 `Err` — 확인 응답을 보내면 안 된다.
    pub fn store_incoming(&self, record: MessageRecord) -> Result<Stored, Error> {
        {
            let mut list = self.records.lock().unwrap();
            if let Some(existing) = list.iter().find(|r| r.id == record.id) {
                let same = existing.direction == Direction::Incoming && existing.sha256.eq_ignore_ascii_case(&record.sha256) && existing.peer_fingerprint.eq_ignore_ascii_case(&record.peer_fingerprint);
                return Ok(if same { Stored::Duplicate } else { Stored::Conflict });
            }
            list.insert(0, record);
            Self::trim(&mut list);
        }
        self.save_checked()?;
        Ok(Stored::New)
    }

    pub fn upsert(&self, record: MessageRecord) {
        {
            let mut list = self.records.lock().unwrap();
            match list.iter_mut().find(|r| r.id == record.id) {
                Some(existing) => *existing = record,
                None => {
                    list.insert(0, record);
                    Self::trim(&mut list);
                }
            }
        }
        self.save();
    }

    pub fn update(&self, id: &str, change: impl FnOnce(&mut MessageRecord)) -> Option<MessageRecord> {
        let updated = {
            let mut list = self.records.lock().unwrap();
            let r = list.iter_mut().find(|r| r.id == id)?;
            change(r);
            r.clone()
        };
        self.save();
        Some(updated)
    }

    /// 기록을 지운다(보내는 중인 것은 지우지 않는다). 지운 id를 돌려준다.
    pub fn remove(&self, ids: &[String]) -> Vec<String> {
        let removed: Vec<String> = {
            let mut list = self.records.lock().unwrap();
            let gone: Vec<String> = list.iter().filter(|r| ids.contains(&r.id) && !matches!(r.state, MessageState::Connecting | MessageState::Sending)).map(|r| r.id.clone()).collect();
            list.retain(|r| !gone.contains(&r.id));
            gone
        };
        if !removed.is_empty() {
            self.save();
        }
        removed
    }

    /// 오래된 것부터 버린다 — 단, 아직 끝나지 않은 보내기는 남긴다.
    fn trim(list: &mut Vec<MessageRecord>) {
        while list.len() > KEEP {
            match list.iter().rposition(|r| !r.state.is_active()) {
                Some(i) => {
                    list.remove(i);
                }
                None => break,
            }
        }
    }

    fn save_checked(&self) -> Result<(), Error> {
        self.revision.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let snapshot = self.records.lock().unwrap().clone();
        if let Some(dir) = self.path.parent() {
            fs::create_dir_all(dir)?;
        }
        let tmp = self.path.with_extension("json.tmp");
        fs::write(&tmp, serde_json::to_vec(&snapshot).map_err(|e| Error::Protocol(e.to_string()))?)?;
        fs::rename(&tmp, &self.path)?;
        Ok(())
    }

    fn save(&self) {
        if let Err(e) = self.save_checked() {
            log::warn!("[NotchBridge] message store not saved: {e}");
        }
    }
}

// MARK: 받기(서버)

fn gate(inner: &Inner, peer: &Peer) -> Result<(), Reply> {
    if inner.trust.is_revoked(&peer.fingerprint) {
        return Err(Reply::status(403, "Device revoked"));
    }
    if !inner.trust.is_trusted(&peer.fingerprint) {
        return Err(Reply::status(403, "Pairing required"));
    }
    Ok(())
}

/// 받은 메시지 하나를 검사·저장한다(밀어 넣기와 가져가기가 같이 쓴다). 저장에 성공했을 때만 `Ok`.
pub(crate) fn accept(inner: &Inner, dto: MessageDto, fingerprint: &str, route: Option<String>) -> Result<AckDto, (u16, &'static str)> {
    validate(&dto)?;
    let alias = inner.trust.get(fingerprint).map(|d| d.alias).filter(|a| !a.is_empty()).unwrap_or_else(|| dto.sender_alias.clone());
    let record = MessageRecord {
        id: dto.id.clone(),
        direction: Direction::Incoming,
        peer_fingerprint: fingerprint.to_ascii_uppercase(),
        peer_alias: alias,
        title: dto.title.as_ref().map(|t| t.chars().take(TITLE_LIMIT).collect()),
        bytes: dto.bytes,
        sha256: dto.sha256.to_ascii_lowercase(),
        body: dto.body,
        created_at: dto.created_at,
        sent_at: None,
        acked_at: Some(now_ms()),
        route,
        state: MessageState::Received,
        retry_count: 0,
        error: None,
    };
    let (id, sha256) = (record.id.clone(), record.sha256.clone());
    match inner.messages.store_incoming(record.clone()) {
        Ok(Stored::New) => {
            log::info!("[NotchBridge] message received: {} bytes from {}", record.bytes, crate::identity::short_code(fingerprint));
            let _ = inner.events.send(Event::MessageReceived(Box::new(record)));
            inner.publish();
            Ok(AckDto { id, sha256, persisted: true, duplicate: false })
        }
        Ok(Stored::Duplicate) => Ok(AckDto { id, sha256, persisted: true, duplicate: true }),
        Ok(Stored::Conflict) => Err((409, "Message id conflict")),
        Err(e) => {
            log::warn!("[NotchBridge] message not stored: {e}");
            Err((507, "Could not store message"))
        }
    }
}

pub(crate) fn handle_post(inner: &Inner, body: &[u8], peer: &Peer) -> Reply {
    if let Err(reply) = gate(inner, peer) {
        return reply;
    }
    let Ok(dto) = serde_json::from_slice::<MessageDto>(body) else { return Reply::status(400, "Invalid body") };
    let route = if peer.via_loopback() { "remote".to_string() } else { inner.lan_route(&peer.address.to_string()) };
    match accept(inner, dto, &peer.fingerprint, Some(route)) {
        Ok(ack) => Reply::json(&ack),
        Err((status, message)) => Reply::status(status, message),
    }
}

/// 이 기기 앞으로 대기 중인 메시지(가져가기). 신뢰한 기기에게, 그 기기 앞으로 온 것만 준다.
pub(crate) fn handle_outbox(inner: &Inner, peer: &Peer) -> Reply {
    if let Err(reply) = gate(inner, peer) {
        return reply;
    }
    let alias = inner.config.lock().unwrap().alias.clone();
    let now = now_ms();
    let mut expired = vec![];
    let messages: Vec<MessageDto> = inner
        .messages
        .all()
        .into_iter()
        .filter(|r| r.direction == Direction::Outgoing && r.state == MessageState::Queued && r.peer_fingerprint.eq_ignore_ascii_case(&peer.fingerprint))
        .filter(|r| {
            let fresh = now.saturating_sub(r.sent_at.unwrap_or(r.created_at)) < OUTBOX_TTL_MS;
            if !fresh {
                expired.push(r.id.clone());
            }
            fresh
        })
        .map(|r| r.dto(&alias))
        .collect();
    for id in expired {
        inner.messages.update(&id, |r| {
            r.state = MessageState::Failed;
            r.error = Some("DEVICE_OFFLINE".into());
        });
    }
    Reply::json(&OutboxDto { messages })
}

pub(crate) fn handle_ack(inner: &Inner, body: &[u8], peer: &Peer) -> Reply {
    if let Err(reply) = gate(inner, peer) {
        return reply;
    }
    let Ok(ack) = serde_json::from_slice::<AckDto>(body) else { return Reply::status(400, "Invalid body") };
    let matched = inner.messages.get(&ack.id).is_some_and(|r| r.direction == Direction::Outgoing && r.peer_fingerprint.eq_ignore_ascii_case(&peer.fingerprint) && r.sha256.eq_ignore_ascii_case(&ack.sha256));
    if !matched || !ack.persisted {
        return Reply::status(404, "Unknown message");
    }
    inner.messages.update(&ack.id, |r| {
        r.state = MessageState::ReceivedAndPersisted;
        r.acked_at = Some(now_ms());
        r.route = Some("local-pull".into());
        r.error = None;
    });
    inner.publish();
    Reply::status(200, "")
}

// MARK: 보내기

/// 보내기 한 번의 결과(기록에 옮긴다).
enum Outcome {
    Acked,
    Failed(&'static str),
    /// 요청은 나갔는데 응답을 받지 못했다.
    Unknown,
}

impl Service {
    /// 닿지 않는 상대에게 보낸 메시지를 실패로 두지 않고 대기 목록에 둔다(상대가 가져가는 기기일 때 켠다). 기본은 꺼짐.
    pub fn set_message_outbox(&self, on: bool) {
        self.inner.message_outbox.store(on, std::sync::atomic::Ordering::Relaxed);
    }

    pub fn messages(&self) -> Vec<MessageRecord> {
        self.inner.messages.all()
    }

    pub fn message_summaries(&self) -> Vec<MessageSummary> {
        self.inner.messages.summaries()
    }

    pub fn message_revision(&self) -> u64 {
        self.inner.messages.revision()
    }

    pub fn message(&self, id: &str) -> Option<MessageRecord> {
        self.inner.messages.get(id)
    }

    pub fn remove_messages(&self, ids: &[String]) -> Vec<String> {
        let removed = self.inner.messages.remove(ids);
        if !removed.is_empty() {
            self.inner.publish();
        }
        removed
    }

    /// 글을 보낸다. 본문은 그대로 보낸다(다듬지 않는다). 돌려주는 값은 메시지 id.
    /// 상한을 넘거나 비었으면 보내지 않고 오류 — 호출한 화면이 파일로 보내기를 권한다.
    pub fn send_message(&self, body: String, title: Option<String>, fingerprint: &str) -> Result<String, Error> {
        if body.is_empty() {
            return Err(Error::Local("MESSAGE_EMPTY"));
        }
        if body.len() > MAX_TEXT_BYTES {
            return Err(Error::Local("MESSAGE_TOO_LARGE"));
        }
        let Some(device) = self.inner.trust.get(fingerprint).filter(|d| d.is_trusted()) else { return Err(Error::Local("UNTRUSTED_DEVICE")) };
        let id = new_id();
        let record = MessageRecord {
            id: id.clone(),
            direction: Direction::Outgoing,
            peer_fingerprint: device.fingerprint.to_ascii_uppercase(),
            peer_alias: device.alias.clone(),
            title: title.map(|t| t.chars().take(TITLE_LIMIT).collect()),
            bytes: body.len() as u64,
            sha256: sha256_hex(&body),
            body,
            created_at: now_ms(),
            sent_at: None,
            acked_at: None,
            route: None,
            state: MessageState::Connecting,
            retry_count: 0,
            error: None,
        };
        self.inner.messages.upsert(record);
        self.inner.publish();
        self.spawn_delivery(id.clone());
        Ok(id)
    }

    /// 실패했거나 도착을 모르는 메시지를 같은 id로 다시 보낸다(받는 쪽이 이미 받았으면 중복 없이 확인만 온다).
    pub fn retry_message(&self, id: &str) -> bool {
        let retryable = self.inner.messages.get(id).is_some_and(|r| r.direction == Direction::Outgoing && matches!(r.state, MessageState::Failed | MessageState::UnknownDelivery | MessageState::Cancelled | MessageState::Queued));
        if !retryable {
            return false;
        }
        self.inner.messages.update(id, |r| {
            r.state = MessageState::Connecting;
            r.retry_count += 1;
            r.error = None;
        });
        self.inner.publish();
        self.spawn_delivery(id.to_string());
        true
    }

    /// 가져가기를 기다리는(또는 아직 나가지 않은) 메시지를 취소한다.
    pub fn cancel_message(&self, id: &str) -> bool {
        let done = self.inner.messages.update(id, |r| {
            if r.direction == Direction::Outgoing && r.state == MessageState::Queued {
                r.state = MessageState::Cancelled;
            }
        });
        self.inner.publish();
        done.is_some_and(|r| r.state == MessageState::Cancelled)
    }

    fn spawn_delivery(&self, id: String) {
        let service = self.clone();
        tokio::spawn(async move { service.deliver(&id).await });
    }

    async fn deliver(&self, id: &str) {
        let Some(record) = self.inner.messages.get(id) else { return };
        let alias = self.inner.config.lock().unwrap().alias.clone();
        let dto = record.dto(&alias);
        let endpoints = self.endpoints_for(&record.peer_fingerprint);
        let mut outcome = Outcome::Failed("DEVICE_OFFLINE");
        let mut used = None;
        let outbox = self.inner.message_outbox.load(std::sync::atomic::Ordering::Relaxed);
        for endpoint in endpoints {
            self.inner.messages.update(id, |r| r.state = MessageState::Sending);
            match self.push_message(&endpoint, &record.peer_fingerprint, &dto).await {
                Outcome::Failed("DEVICE_OFFLINE") => continue,
                other => {
                    outcome = other;
                    used = Some(endpoint.route);
                    break;
                }
            }
        }
        self.inner.messages.update(id, |r| {
            r.sent_at = Some(now_ms());
            match &outcome {
                Outcome::Acked => {
                    r.state = MessageState::ReceivedAndPersisted;
                    r.acked_at = Some(now_ms());
                    r.route = used.clone();
                    r.error = None;
                }
                Outcome::Unknown => {
                    r.state = MessageState::UnknownDelivery;
                    r.route = used.clone();
                    r.error = Some("NO_ACK".into());
                }
                // 닿지 않는 상대가 가져가기를 쓰는 기기면 대기 목록에 둔다(상대가 확인하러 올 때 가져간다).
                Outcome::Failed("DEVICE_OFFLINE") if outbox => {
                    r.state = MessageState::Queued;
                    r.error = None;
                }
                Outcome::Failed(code) => {
                    r.state = MessageState::Failed;
                    r.error = Some((*code).into());
                }
            }
        });
        if let Outcome::Acked = outcome {
            log::info!("[NotchBridge] message delivered: {} bytes to {}", record.bytes, crate::identity::short_code(&record.peer_fingerprint));
        }
        self.inner.publish();
    }

    async fn push_message(&self, endpoint: &Endpoint, fingerprint: &str, dto: &MessageDto) -> Outcome {
        let timeout = if crate::service::is_lan_route(&endpoint.route) { Duration::from_secs(15) } else { Duration::from_secs(60) };
        match self.inner.client.post_json_path_tracked(&endpoint.host, endpoint.port, fingerprint, MESSAGES_PATH, dto, timeout).await {
            Ok(r) if r.status == 200 => match serde_json::from_slice::<AckDto>(&r.body) {
                Ok(ack) if ack.persisted && ack.id == dto.id && ack.sha256.eq_ignore_ascii_case(&dto.sha256) => Outcome::Acked,
                _ => Outcome::Unknown,
            },
            Ok(r) => Outcome::Failed(match r.status {
                403 => "UNTRUSTED_DEVICE",
                404 => "MESSAGE_UNSUPPORTED",
                409 => "MESSAGE_ID_CONFLICT",
                413 => "MESSAGE_TOO_LARGE",
                422 => "CHECKSUM_MISMATCH",
                507 => "RECEIVER_STORAGE",
                _ => "REJECTED",
            }),
            Err((true, _)) => Outcome::Unknown,
            Err((false, _)) => Outcome::Failed("DEVICE_OFFLINE"),
        }
    }

    /// 가져가기: 상대의 대기 목록을 받아 저장하고 확인을 보낸다. 받은 개수를 돌려준다. 404(이전 버전)는 0.
    pub async fn pull_messages(&self, host: &str, port: u16, fingerprint: &str, route: &str, timeout: Duration) -> Result<usize, Error> {
        let r = self.inner.client.get_path(host, port, fingerprint, OUTBOX_PATH, timeout).await?;
        if r.status == 404 {
            return Ok(0);
        }
        if r.status != 200 {
            return Err(Error::Rejected { code: "REJECTED", status: r.status });
        }
        let outbox: OutboxDto = serde_json::from_slice(&r.body).map_err(|_| Error::Protocol("message outbox".into()))?;
        let mut stored = 0;
        for dto in outbox.messages {
            let label = format!("{route}-pull");
            match accept(&self.inner, dto, fingerprint, Some(label)) {
                Ok(ack) => {
                    if !ack.duplicate {
                        stored += 1;
                    }
                    let _ = self.inner.client.post_json_path(host, port, fingerprint, ACK_PATH, &ack, timeout).await;
                }
                Err((status, reason)) => log::warn!("[NotchBridge] pulled message rejected: {status} {reason}"),
            }
        }
        Ok(stored)
    }
}

fn new_id() -> String {
    let b: [u8; 16] = rand::random();
    format!(
        "{}-{}-{}-{}-{}",
        hex::encode(&b[0..4]),
        hex::encode(&b[4..6]),
        hex::encode([(b[6] & 0x0f) | 0x40, b[7]]),
        hex::encode([(b[8] & 0x3f) | 0x80, b[9]]),
        hex::encode(&b[10..16])
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Deserialize)]
    struct Vector {
        name: String,
        body: String,
        bytes: u64,
        sha256: String,
    }
    #[derive(Deserialize)]
    struct Vectors {
        #[serde(rename = "maxTextBytes")]
        max_text_bytes: usize,
        vectors: Vec<Vector>,
    }

    fn dto(body: &str) -> MessageDto {
        MessageDto { version: 1, id: new_id(), body: body.into(), bytes: body.len() as u64, sha256: sha256_hex(body), title: None, created_at: 1, sender_alias: "a".into() }
    }

    #[test]
    fn shared_vectors_keep_bytes_and_hash_through_json() {
        let vectors: Vectors = serde_json::from_str(include_str!("../../contracts/message_vectors.json")).unwrap();
        assert_eq!(vectors.max_text_bytes, MAX_TEXT_BYTES);
        assert!(vectors.vectors.len() >= 12);
        for v in vectors.vectors {
            assert_eq!(v.body.len() as u64, v.bytes, "{}", v.name);
            assert_eq!(sha256_hex(&v.body), v.sha256, "{}", v.name);
            let wire = serde_json::to_vec(&dto(&v.body)).unwrap();
            let back: MessageDto = serde_json::from_slice(&wire).unwrap();
            assert_eq!(back.body, v.body, "{}: body survives the wire byte for byte", v.name);
            assert!(validate(&back).is_ok(), "{}", v.name);
        }
    }

    #[test]
    fn validation_rejects_tampering_and_oversize_without_truncating() {
        let mut d = dto("hello\n");
        assert!(validate(&d).is_ok());
        d.body.push(' ');
        assert_eq!(validate(&d), Err((400, "Size mismatch")));
        d.bytes += 1;
        assert_eq!(validate(&d), Err((422, "Checksum mismatch")));
        let big = dto(&"가".repeat(MAX_TEXT_BYTES / 3 + 1));
        assert_eq!(validate(&big), Err((413, "Message too large")));
        let exact = dto(&"a".repeat(MAX_TEXT_BYTES));
        assert!(validate(&exact).is_ok());
        assert_eq!(validate(&dto("")), Err((400, "Empty message")));
        let mut bad = dto("x");
        bad.id = "../etc".into();
        assert_eq!(validate(&bad), Err((400, "Invalid message id")));
    }

    #[test]
    fn store_deduplicates_by_id_and_rejects_a_different_body() {
        let dir = std::env::temp_dir().join(format!("nb-msg-{:x}", rand::random::<u64>()));
        let store = MessageStore::open(dir.join("messages.json"));
        let record = |id: &str, body: &str| MessageRecord {
            id: id.into(),
            direction: Direction::Incoming,
            peer_fingerprint: "AA".into(),
            peer_alias: "Mac".into(),
            title: None,
            body: body.into(),
            bytes: body.len() as u64,
            sha256: sha256_hex(body),
            created_at: 1,
            sent_at: None,
            acked_at: Some(2),
            route: None,
            state: MessageState::Received,
            retry_count: 0,
            error: None,
        };
        assert_eq!(store.store_incoming(record("m1", "본문")).unwrap(), Stored::New);
        assert_eq!(store.store_incoming(record("m1", "본문")).unwrap(), Stored::Duplicate);
        assert_eq!(store.store_incoming(record("m1", "다른 본문")).unwrap(), Stored::Conflict);
        assert_eq!(store.all().len(), 1);
        // 다시 열어도 그대로다. 보내던 중이던 것은 "도착 모름"이 된다.
        let mut sending = record("m2", "x");
        sending.direction = Direction::Outgoing;
        sending.state = MessageState::Sending;
        store.upsert(sending);
        let reopened = MessageStore::open(dir.join("messages.json"));
        assert_eq!(reopened.get("m1").unwrap().body, "본문");
        assert_eq!(reopened.get("m2").unwrap().state, MessageState::UnknownDelivery);
        assert_eq!(reopened.remove(&["m1".into(), "nope".into()]), vec!["m1".to_string()]);
        let _ = std::fs::remove_dir_all(dir);
    }
}
