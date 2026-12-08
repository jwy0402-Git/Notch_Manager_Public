//! 수신 — register·info·prepare-upload·upload·cancel.
//!
//! 승인 규칙(Windows Agent):
//! - 신뢰를 해제(폐기)한 지문: 승인 창 없이 403.
//! - 원격 터널(루프백)·공인 주소에서 온 미신뢰 지문: 403 — 원격으로는 등록된 기기만 보낼 수 있다.
//! - 같은 LAN의 미신뢰 기기: 승인 창(짧은 코드 확인 후 "신뢰하고 받기" 가능).
//! - 신뢰한 Mac: 설정에서 "자동 받기"를 켠 경우에만 승인 창 없이 받는다(기본은 매번 묻기).
//!
//! 업로드 토큰은 prepare-upload를 보낸 IP·클라이언트 인증서에 묶인다.

use std::collections::{BTreeMap, HashSet};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use bytes::Bytes;
use hyper::Method;
use tokio::sync::oneshot;

use crate::dto::{self, PrepareUploadRequest, PrepareUploadResponse, Register};
use crate::filename;
use crate::folder::{self, Assembly};
use crate::identity::matches;
use crate::server::{Peer, Reply, RequestHandler, UploadSink};
use crate::service::{Decision, Event, IncomingRequest, Inner, Pending};
use crate::staging::{self, Writer};
use crate::transfer::{Direction, Record, State, TransferFile};
use crate::trust::TrustedDevice;
use crate::Error;

pub(crate) struct Handler(pub Arc<Inner>);

pub(crate) struct Session {
    pub id: String,
    pub record_id: String,
    pub peer_address: std::net::IpAddr,
    pub peer_fingerprint: String,
    pub sender_alias: String,
    pub files: BTreeMap<String, dto::FileDto>,
    pub tokens: BTreeMap<String, String>,
    pub receive_root: PathBuf,
    /// 폴더로 받는 파일을 모으는 임시 트리(v0.1.3 B4) — 모두 확인되면 확정, 실패·취소면 지운다.
    pub folder: Option<Assembly>,
    done: Mutex<HashSet<String>>,
    progress: Mutex<BTreeMap<String, u64>>,
    last_activity: Mutex<Instant>,
}

impl Session {
    fn touch(&self) {
        *self.last_activity.lock().unwrap() = Instant::now();
    }
    pub(crate) fn idle_for(&self) -> Duration {
        self.last_activity.lock().unwrap().elapsed()
    }
    fn is_done(&self, file_id: &str) -> bool {
        self.done.lock().unwrap().contains(file_id)
    }
    fn mark_done(&self, file_id: &str) -> bool {
        let mut done = self.done.lock().unwrap();
        done.insert(file_id.to_string());
        done.len() == self.files.len()
    }
    fn received(&self, file_id: &str, written: u64) -> u64 {
        let mut p = self.progress.lock().unwrap();
        p.insert(file_id.to_string(), written);
        p.values().sum()
    }
    pub fn abort_all(&self) {
        self.done.lock().unwrap().clear();
        self.discard_folder();
    }
    pub(crate) fn discard_folder(&self) {
        if let Some(a) = &self.folder {
            a.discard();
        }
    }
}

fn q<'a>(query: &'a [(String, String)], key: &str) -> Option<&'a str> {
    query.iter().find(|(k, _)| k == key).map(|(_, v)| v.as_str())
}

#[async_trait::async_trait]
impl RequestHandler for Handler {
    async fn handle(&self, method: &Method, route: &str, query: &[(String, String)], body: Bytes, peer: &Peer) -> Reply {
        let inner = &self.0;
        match (method.as_str(), route) {
            ("POST", "/register") => {
                let Ok(dto) = serde_json::from_slice::<Register>(&body) else { return Reply::status(400, "Invalid body") };
                if !matches(&inner.identity.fingerprint, &peer.fingerprint) && dto::is_compatible(&dto.version) && !peer.via_loopback() {
                    let info = dto::Info {
                        alias: dto.alias.clone(),
                        version: dto.version.clone(),
                        device_model: dto.device_model.clone(),
                        device_type: dto.device_type,
                        fingerprint: peer.fingerprint.clone(),
                        download: dto.download,
                    };
                    let device = inner.device_from(&peer.fingerprint, &info, &peer.address.to_string(), dto.port);
                    inner.state.lock().unwrap().discovered.insert(peer.fingerprint.clone(), (device, Instant::now()));
                    inner.trust.seen(&peer.fingerprint, &peer.address.to_string(), dto.port);
                    inner.note_address(&peer.fingerprint, &peer.address.to_string(), dto.port);
                    inner.publish();
                }
                Reply::json(&inner.local_info())
            }
            ("GET", "/info") => Reply::json(&inner.local_info()),
            ("GET", crate::server::CAPABILITIES_ROUTE) => Reply::json(&folder::Capabilities::local()),
            ("POST", crate::message::ROUTE) => crate::message::handle_post(inner, &body, peer),
            ("GET", crate::message::OUTBOX_ROUTE) => crate::message::handle_outbox(inner, peer),
            ("POST", crate::message::ACK_ROUTE) => crate::message::handle_ack(inner, &body, peer),
            ("POST", "/prepare-upload") => prepare_upload(inner, body, peer).await,
            ("POST", "/cancel") => {
                cancel(inner, q(query, "sessionId"), peer);
                Reply::status(200, "")
            }
            _ => Reply::status(404, ""),
        }
    }

    fn open_upload(&self, query: &[(String, String)], content_length: Option<u64>, peer: &Peer) -> Result<Box<dyn UploadSink>, Reply> {
        let inner = &self.0;
        let (Some(sid), Some(fid), Some(token)) = (q(query, "sessionId"), q(query, "fileId"), q(query, "token")) else {
            return Err(Reply::status(400, "Missing parameters"));
        };
        let session = inner.state.lock().unwrap().session.clone();
        let Some(session) = session.filter(|s| s.id == sid) else { return Err(Reply::status(409, "Blocked by another session")) };
        let file = session.files.get(fid);
        let valid = session.tokens.get(fid).map(String::as_str) == Some(token)
            && session.peer_address == peer.address
            && matches(&session.peer_fingerprint, &peer.fingerprint)
            && file.is_some()
            && !session.is_done(fid);
        if !valid {
            return Err(Reply::status(403, "Invalid token or IP address"));
        }
        let file = file.unwrap();
        if content_length.is_some_and(|len| len != file.size as u64) {
            return Err(Reply::status(400, "Content-Length does not match size"));
        }
        let writer = Writer::create(&session.receive_root, &session.id, fid, file.size as u64, file.sha256.clone())
            .map_err(|_| Reply::status(500, "Staging failed"))?;
        session.touch();
        Ok(Box::new(Sink { inner: inner.clone(), session, file_id: fid.to_string(), writer: Some(writer) }))
    }
}

async fn prepare_upload(inner: &Arc<Inner>, body: Bytes, peer: &Peer) -> Reply {
    let Ok(request) = serde_json::from_slice::<PrepareUploadRequest>(&body) else { return Reply::status(400, "Invalid body") };
    if request.files.values().any(|f| f.size < 0 || f.file_name.is_empty()) {
        return Reply::status(400, "Invalid body");
    }
    if !dto::is_compatible(&request.info.version) {
        return Reply::status(400, "Unsupported version");
    }
    // 폴더 구조: 승인 창을 띄우기 전에 manifest 전체를 검사한다 — 하나라도 어기면 아무것도 받지 않는다.
    let valid_folder = match &request.nb_folder {
        Some(m) => match folder::validate(m, &request.files) {
            Ok(v) => Some(v),
            Err(why) => return Reply::status(400, &format!("invalid folder manifest: {why}")),
        },
        None => None,
    };
    let fp = peer.fingerprint.clone();
    if inner.trust.is_revoked(&fp) {
        return Reply::status(403, "Device revoked — pair again");
    }
    let trusted = inner.trust.is_trusted(&fp);
    if !trusted && !peer.from_private_lan() {
        // 루프백(원격 터널)·공인 주소에서 온 미신뢰 기기는 승인 창을 띄우지 않고 거부한다.
        return Reply::status(403, "Remote transfer requires a paired device");
    }
    if request.files.is_empty() {
        return Reply::status(204, "");
    }
    let total: u64 = request.files.values().map(|f| f.size as u64).sum();
    let receive_root = inner.config.lock().unwrap().receive_root.clone();
    let (decide_tx, decide_rx) = oneshot::channel();
    let files: Vec<dto::FileDto> = request
        .files
        .values()
        .map(|f| {
            let mut c = f.clone();
            c.file_name = filename::sanitize(&f.file_name);
            c
        })
        .collect();
    let incoming = IncomingRequest {
        id: format!("{:032x}", rand::random::<u128>()),
        sender_alias: request.info.alias.clone(),
        sender_model: request.info.device_model.clone(),
        sender_fingerprint: fp.clone(),
        sender_address: peer.address.to_string(),
        trusted,
        via_remote: peer.via_loopback(),
        files: files.clone(),
        folders: valid_folder.as_ref().map(|v| v.summaries.clone()).unwrap_or_default(),
    };
    let auto = {
        let mut st = inner.state.lock().unwrap();
        let now = Instant::now();
        let log = st.prepare_log.entry(peer.address).or_default();
        log.retain(|t| now.duration_since(*t) < Duration::from_secs(10));
        log.push(now);
        if log.len() > 5 {
            return Reply::status(429, "Too many requests");
        }
        if st.session.as_ref().is_some_and(|s| s.idle_for() < Duration::from_secs(120)) || st.pending.is_some() {
            return Reply::status(409, "Blocked by another session");
        }
        if !staging::has_capacity(&receive_root, total) {
            return Reply::status(500, "Storage insufficient");
        }
        if let Some(stale) = st.session.take() {
            stale.abort_all();
        }
        let auto = trusted && st.auto_accept_trusted;
        if !auto {
            st.pending = Some(Pending { request: incoming.clone(), decide: decide_tx });
        }
        auto
    };
    let mut record = Record::new(
        Direction::Incoming,
        &fp,
        &request.info.alias,
        files
            .iter()
            .map(|f| {
                let mut t = TransferFile::new(f.file_name.clone(), f.size as u64, f.sha256.clone(), None, f.file_type.clone());
                t.relative_path = valid_folder.as_ref().and_then(|v| v.files.get(&f.id).cloned());
                t
            })
            .collect(),
    );
    record.id = incoming.id.clone();
    record.route = Some(if peer.via_loopback() { "remote".into() } else { inner.lan_route(&peer.address.to_string()) });
    record.transition(State::WaitingForApproval, None);
    inner.history.upsert(record);
    let decision = if auto {
        Decision::Accept
    } else {
        let _ = inner.events.send(Event::Incoming(incoming.clone()));
        inner.publish();
        let timeout = inner.config.lock().unwrap().approval_timeout;
        let decision = tokio::time::timeout(timeout, decide_rx).await.ok().and_then(|r| r.ok());
        {
            let mut st = inner.state.lock().unwrap();
            if st.pending.as_ref().is_some_and(|p| p.request.id == incoming.id) {
                st.pending = None;
            }
        }
        decision.unwrap_or(Decision::Reject)
    };
    // 처음 보는 기기: 신뢰(페어링)해야 받는다 — "이번만 받기"는 거절로 본다.
    let decision = if !trusted && decision == Decision::Accept && inner.state.lock().unwrap().require_pairing { Decision::Reject } else { decision };
    if decision == Decision::Reject {
        inner.update(&incoming.id, |r| {
            r.transition(State::Cancelled, Some("CONNECTION_REJECTED"));
        });
        inner.publish();
        return Reply::status(403, "Rejected");
    }
    if decision == Decision::TrustAndAccept {
        inner.trust.trust(TrustedDevice {
            fingerprint: fp.clone(),
            alias: request.info.alias.clone(),
            device_model: request.info.device_model.clone(),
            platform: dto::platform_hint(request.info.device_type, request.info.device_model.as_deref()).map(str::to_string),
            last_address: (!peer.via_loopback()).then(|| peer.address.to_string()),
            last_port: Some(request.info.port),
            trusted_at: crate::transfer::now_secs(),
            last_seen: None,
            remote_enrolled: false,
            revoked_at: None,
            workspace: false,
        });
    }
    let tokens: BTreeMap<String, String> = files.iter().map(|f| (f.id.clone(), format!("{:032x}", rand::random::<u128>()))).collect();
    let session_id = format!("{:032x}", rand::random::<u128>());
    let folder = valid_folder.map(|v| Assembly::new(&receive_root, &session_id, v));
    let session = Arc::new(Session {
        id: session_id,
        record_id: incoming.id.clone(),
        peer_address: peer.address,
        peer_fingerprint: fp,
        sender_alias: request.info.alias.clone(),
        files: files.iter().map(|f| (f.id.clone(), f.clone())).collect(),
        tokens: tokens.clone(),
        receive_root,
        folder,
        done: Mutex::new(HashSet::new()),
        progress: Mutex::new(BTreeMap::new()),
        last_activity: Mutex::new(Instant::now()),
    });
    inner.state.lock().unwrap().session = Some(session.clone());
    if session.folder.is_some() {
        watch_folder_session(inner.clone(), session.clone());
    }
    inner.update(&incoming.id, |r| {
        r.transition(State::Transferring, None);
    });
    inner.publish();
    Reply::json(&PrepareUploadResponse { session_id: session.id.clone(), files: tokens })
}

/// 보내는 쪽이 파일 사이에서 사라지면(열린 연결이 없어 abort도 오지 않는다) 한도 뒤 임시 트리를 지우고 실패로 둔다.
fn watch_folder_session(inner: Arc<Inner>, session: Arc<Session>) {
    tokio::spawn(async move {
        loop {
            let limit = inner.state.lock().unwrap().folder_idle_timeout;
            tokio::time::sleep((limit / 4).max(Duration::from_millis(50))).await;
            {
                let mut st = inner.state.lock().unwrap();
                if !st.session.as_ref().is_some_and(|s| Arc::ptr_eq(s, &session)) {
                    return; // 끝났거나(확정·실패·취소) 다른 세션으로 바뀜
                }
                if session.idle_for() < limit {
                    continue;
                }
                st.session = None;
            }
            log::warn!("folder session {} idle; discarding", &session.id[..8]);
            session.discard_folder();
            inner.settle_progress(&session.record_id);
            inner.update(&session.record_id, |r| {
                r.transition(State::Failed, Some("TRANSFER_INTERRUPTED"));
            });
            inner.publish();
            return;
        }
    });
}

fn cancel(inner: &Arc<Inner>, session_id: Option<&str>, peer: &Peer) {
    let mut st = inner.state.lock().unwrap();
    let matching = st.session.as_ref().is_some_and(|s| Some(s.id.as_str()) == session_id && s.peer_address == peer.address && matches(&s.peer_fingerprint, &peer.fingerprint));
    if matching {
        let s = st.session.take().unwrap();
        drop(st);
        s.discard_folder();
        inner.update(&s.record_id, |r| {
            r.transition(State::Cancelled, Some("TRANSFER_CANCELLED"));
        });
        inner.publish();
        return;
    }
    if session_id.is_none() {
        // 승인 대기 중에는 sessionId가 없다 — 같은 송신자의 대기 요청을 닫는다.
        let same = st.pending.as_ref().is_some_and(|p| matches(&p.request.sender_fingerprint, &peer.fingerprint));
        if same
            && let Some(p) = st.pending.take() {
                let _ = p.decide.send(Decision::Reject);
            }
    }
}

struct Sink {
    inner: Arc<Inner>,
    session: Arc<Session>,
    file_id: String,
    writer: Option<Writer>,
}

impl UploadSink for Sink {
    fn write(&mut self, data: &[u8]) -> Result<(), Error> {
        let writer = self.writer.as_mut().ok_or(Error::Aborted)?;
        writer.append(data)?;
        let total = self.session.received(&self.file_id, writer.written());
        self.session.touch();
        self.inner.set_progress(&self.session.record_id, total);
        Ok(())
    }

    fn finish(mut self: Box<Self>) -> Reply {
        let Some(mut writer) = self.writer.take() else { return Reply::status(500, "") };
        let Some(file) = self.session.files.get(&self.file_id).cloned() else { return Reply::status(403, "") };
        let assembly = self.session.folder.as_ref().filter(|a| a.holds(&self.file_id));
        let result = writer.verify().and_then(|sha| match assembly {
            // 폴더 안의 파일: 임시 트리의 제자리로(최종 폴더는 모두 확인된 뒤 한 번에 나타난다).
            Some(a) => a.place(writer, &self.file_id).map(|p| (sha, p)),
            None => writer.finalize(&file.file_name, &self.session.receive_root).map(|p| (sha, p)),
        });
        match result {
            Ok((sha, path)) => {
                let all_done = self.session.mark_done(&self.file_id);
                let index = self.session.files.keys().position(|k| *k == self.file_id);
                let path_text = path.to_string_lossy().into_owned();
                self.inner.update(&self.session.record_id, |r| {
                    if let Some(f) = index.and_then(|i| r.files.get_mut(i)) {
                        f.path = Some(path_text.clone());
                        f.sha256 = Some(sha.clone());
                    }
                });
                if assembly.is_none() {
                    let _ = self.inner.events.send(Event::FileReceived { path, from: self.session.sender_alias.clone() });
                }
                if all_done {
                    if let Some(a) = &self.session.folder
                        && let Err(code) = commit_folder(&self.inner, &self.session.record_id, a, &self.session.sender_alias) {
                            self.fail(code);
                            return Reply::status(500, code);
                        }
                    self.inner.settle_progress(&self.session.record_id);
                    self.inner.update(&self.session.record_id, |r| {
                        r.transition(State::Verifying, None);
                        r.transition(State::Completed, None);
                    });
                    let mut st = self.inner.state.lock().unwrap();
                    if st.session.as_ref().is_some_and(|s| Arc::ptr_eq(s, &self.session)) {
                        st.session = None;
                    }
                }
                self.inner.publish();
                Reply::status(200, "")
            }
            Err(e) => {
                let code = match e {
                    Error::ChecksumMismatch => "CHECKSUM_MISMATCH",
                    Error::SizeMismatch => "TRANSFER_INTERRUPTED",
                    _ => "STORAGE_INSUFFICIENT",
                };
                self.fail(code);
                Reply::status(if matches!(e, Error::ChecksumMismatch) { 422 } else if matches!(e, Error::SizeMismatch) { 400 } else { 500 }, code)
            }
        }
    }

    fn abort(mut self: Box<Self>) {
        if let Some(w) = self.writer.take() {
            w.discard();
        }
        self.fail("TRANSFER_INTERRUPTED");
    }
}

/// 모든 파일이 확인된 폴더를 확정한다: 루트 rename → 기록의 파일 위치를 최종 위치로 → 루트마다 받은 알림.
pub(crate) fn commit_folder(inner: &Arc<Inner>, record_id: &str, assembly: &Assembly, from: &str) -> Result<(), &'static str> {
    let placed = match assembly.commit() {
        Ok(p) => p,
        Err(_) => {
            assembly.discard();
            return Err("STORAGE_INSUFFICIENT");
        }
    };
    inner.update(record_id, |r| {
        for f in r.files.iter_mut() {
            if let Some(p) = f.relative_path.as_deref().and_then(|rel| Assembly::final_path(&placed, rel)) {
                f.path = Some(p.to_string_lossy().into_owned());
            }
        }
    });
    for path in placed.into_values() {
        let _ = inner.events.send(Event::FileReceived { path, from: from.to_string() });
    }
    Ok(())
}

impl Sink {
    fn fail(&self, code: &str) {
        self.session.discard_folder();
        self.inner.settle_progress(&self.session.record_id);
        self.inner.update(&self.session.record_id, |r| {
            r.transition(State::Failed, Some(code));
        });
        let mut st = self.inner.state.lock().unwrap();
        if st.session.as_ref().is_some_and(|s| Arc::ptr_eq(s, &self.session)) {
            st.session = None;
        }
        drop(st);
        self.inner.publish();
    }
}
