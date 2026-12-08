//! 가져가기(Pull) 받기 — 들어오는 연결이 막힌 PC(회사 보안 프로그램의 방화벽 등)에서 Mac → PC 파일을 받는다 (v0.1.3 Build 2).
//!
//! PC가 신뢰한 Mac에 먼저 접속해(서버 지문 고정 mTLS, 나가는 연결만) "보낼 목록"을 확인하고, 기존 받기 승인 창으로 묻고,
//! 승인하면 내려받아 기존 staging(크기·SHA-256 확인 → 원자적 확정)으로 받는 폴더에 둔 뒤 결과를 Mac에 알린다.
//! 방화벽을 끄거나 우회하지 않는다 — PC에 들어오는 포트가 필요 없을 뿐이다.

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use tokio::sync::oneshot;

use crate::dto::FileDto;
use crate::filename;
use crate::folder::{self, Assembly};
use crate::service::{Decision, Event, IncomingRequest, Pending, Service};
use crate::staging::{self, Writer};
use crate::transfer::{Direction, Record, State, TransferFile};
use crate::Error;

pub const PULL_PREFIX: &str = "/api/notchbridge/v1/inbox";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PullFile {
    pub id: String,
    pub file_name: String,
    pub size: u64,
    pub file_type: String,
    pub sha256: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PullOffer {
    pub id: String,
    pub sender_alias: String,
    pub sender_fingerprint: String,
    pub files: Vec<PullFile>,
    /// "offered" | "accepted"
    pub state: String,
    /// 폴더 구조(v0.1.3 B4) — 이 PC가 `?caps=folder1`로 확인했을 때만 온다.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub folder: Option<crate::folder::FolderManifest>,
}

#[derive(Deserialize)]
struct Inbox {
    offers: Vec<PullOffer>,
}

/// 가져가기 대상 Mac의 주소(고정 지문으로만 접속한다).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PullSource {
    pub host: String,
    pub port: u16,
    pub fingerprint: String,
    /// 후보 주소의 경로 라벨("local" | "remote-*") — 기록에 local-pull / remote-pull로 남긴다.
    pub route: String,
}

#[derive(Debug, PartialEq, Eq)]
pub enum PullOutcome {
    Completed,
    Rejected,
    /// 다른 받기·승인이 진행 중 — 다음 확인 때 다시.
    Busy,
    Failed(&'static str),
}

const IDLE: Duration = Duration::from_secs(60);

fn query_escape(s: &str) -> String {
    s.chars().filter(|c| c.is_ascii_alphanumeric() || *c == '-').collect()
}

impl Service {
    /// 보낼 목록 확인. 이 요청 자체가 Mac에 "이 PC는 가져가기로 받는다"는 표시가 된다.
    pub async fn pull_inbox(&self, source: &PullSource, timeout: Duration) -> Result<Vec<PullOffer>, Error> {
        let client = self.client();
        // `caps=folder1`: 이 PC는 폴더 manifest를 이해한다 — 보내는 쪽은 그때만 제안에 `folder`를 넣는다(이전 서버는 쿼리를 무시).
        let path = format!("{PULL_PREFIX}?caps={}", folder::PULL_CAPS);
        let r = client.get_path(&source.host, source.port, &source.fingerprint, &path, timeout).await?;
        if r.status != 200 {
            return Err(Error::Rejected { code: crate::client::error_for_status(r.status).unwrap_or("CONNECTION_REJECTED"), status: r.status });
        }
        let inbox: Inbox = serde_json::from_slice(&r.body).map_err(|_| Error::Protocol("inbox body".into()))?;
        Ok(inbox.offers)
    }

    /// 한 건을 받는다: 승인 창 → 결정 알림 → 파일마다 내려받기·확인·확정 → 결과 알림.
    pub async fn pull_receive(&self, source: &PullSource, offer: PullOffer) -> PullOutcome {
        let inner = self.inner.clone();
        let fp = source.fingerprint.to_ascii_uppercase();
        if inner.trust.is_revoked(&fp) || !inner.trust.is_trusted(&fp) {
            return PullOutcome::Failed("TLS_VERIFICATION_FAILED");
        }
        if offer.files.is_empty() || offer.files.iter().any(|f| f.file_name.is_empty() || f.sha256.len() != 64) {
            return PullOutcome::Failed("PROTOCOL_INCOMPATIBLE");
        }
        // 폴더 구조: 받기 전에 manifest 전체를 검사한다 — 어기면 아무것도 받지 않는다.
        let valid_folder = match &offer.folder {
            Some(m) => {
                let dtos = offer
                    .files
                    .iter()
                    .map(|f| (f.id.clone(), FileDto { id: f.id.clone(), file_name: f.file_name.clone(), size: f.size as i64, file_type: f.file_type.clone(), sha256: Some(f.sha256.clone()), preview: None, metadata: None }))
                    .collect();
                match folder::validate(m, &dtos) {
                    Ok(v) => Some(v),
                    Err(why) => {
                        log::warn!("pull offer folder manifest rejected: {why}");
                        self.pull_decide(source, &offer.id, false).await;
                        return PullOutcome::Failed("PROTOCOL_INCOMPATIBLE");
                    }
                }
            }
            None => None,
        };
        let total: u64 = offer.files.iter().map(|f| f.size).sum();
        let receive_root = inner.config.lock().unwrap().receive_root.clone();
        if !staging::has_capacity(&receive_root, total) {
            self.pull_decide(source, &offer.id, false).await;
            return PullOutcome::Failed("STORAGE_INSUFFICIENT");
        }
        let files: Vec<FileDto> = offer
            .files
            .iter()
            .map(|f| FileDto { id: f.id.clone(), file_name: filename::sanitize(&f.file_name), size: f.size as i64, file_type: f.file_type.clone(), sha256: Some(f.sha256.clone()), preview: None, metadata: None })
            .collect();
        let incoming = IncomingRequest {
            id: format!("pull-{}", query_escape(&offer.id)),
            sender_alias: offer.sender_alias.clone(),
            sender_model: None,
            sender_fingerprint: fp.clone(),
            sender_address: source.host.clone(),
            trusted: true,
            via_remote: false,
            files: files.clone(),
            folders: valid_folder.as_ref().map(|v| v.summaries.clone()).unwrap_or_default(),
        };
        // 승인: 기존 받기 승인 창과 같은 경로(신뢰한 Mac 자동 받기 설정이면 묻지 않음). 다른 받기가 진행 중이면 다음에.
        let (decide_tx, decide_rx) = oneshot::channel();
        let auto = {
            let mut st = inner.state.lock().unwrap();
            if st.pending.is_some() || st.session.as_ref().is_some_and(|s| s.idle_for() < Duration::from_secs(120)) {
                return PullOutcome::Busy;
            }
            let auto = st.auto_accept_trusted;
            if !auto {
                st.pending = Some(Pending { request: incoming.clone(), decide: decide_tx });
            }
            auto
        };
        let mut record = Record::new(
            Direction::Incoming,
            &fp,
            &offer.sender_alias,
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
        record.route = Some(match source.route.as_str() {
            "usb" => "usb-pull",
            "local" => "local-pull",
            _ => "remote-pull",
        }
        .into());
        record.transition(State::WaitingForApproval, None);
        inner.history.upsert(record);
        let decision = if auto {
            Decision::Accept
        } else {
            let _ = inner.events.send(Event::Incoming(incoming.clone()));
            inner.publish();
            let timeout = inner.config.lock().unwrap().approval_timeout;
            let d = tokio::time::timeout(timeout, decide_rx).await.ok().and_then(|r| r.ok());
            let mut st = inner.state.lock().unwrap();
            if st.pending.as_ref().is_some_and(|p| p.request.id == incoming.id) {
                st.pending = None;
            }
            d.unwrap_or(Decision::Reject)
        };
        if decision == Decision::Reject {
            self.pull_decide(source, &offer.id, false).await;
            inner.update(&incoming.id, |r| {
                r.transition(State::Cancelled, Some("CONNECTION_REJECTED"));
            });
            inner.publish();
            return PullOutcome::Rejected;
        }
        if !self.pull_decide(source, &offer.id, true).await {
            inner.update(&incoming.id, |r| {
                r.transition(State::Failed, Some("TRANSFER_CANCELLED"));
            });
            inner.publish();
            return PullOutcome::Failed("TRANSFER_CANCELLED");
        }
        inner.update(&incoming.id, |r| {
            r.transition(State::Transferring, None);
        });
        inner.publish();
        let client = self.client();
        let assembly = valid_folder.map(|v| Assembly::new(&receive_root, &incoming.id, v));
        // 폴더 안 파일의 결과 알림은 폴더가 확정된 뒤에 보낸다(확정 실패면 실패로 — 보낸 쪽 원본 정리 근거가 어긋나지 않게).
        let mut deferred: Vec<String> = vec![];
        let mut base = 0u64;
        for (index, file) in offer.files.iter().enumerate() {
            let in_folder = assembly.as_ref().is_some_and(|a| a.holds(&file.id));
            let result = async {
                let mut writer = Writer::create(&receive_root, &incoming.id, &file.id, file.size, Some(file.sha256.clone()))?;
                let path = format!("{PULL_PREFIX}/file?id={}&file={}", query_escape(&offer.id), query_escape(&file.id));
                let progress_id = incoming.id.clone();
                let progress_inner = inner.clone();
                client
                    .download_path(&source.host, source.port, &source.fingerprint, &path, IDLE, |chunk| {
                        writer.append(chunk)?;
                        progress_inner.set_progress(&progress_id, base + writer.written());
                        Ok(())
                    })
                    .await?;
                let sha = writer.verify()?;
                let final_path = match assembly.as_ref().filter(|_| in_folder) {
                    Some(a) => a.place(writer, &file.id)?,
                    None => writer.finalize(&files[index].file_name, &receive_root)?,
                };
                Ok::<_, Error>((sha, final_path))
            }
            .await;
            match result {
                Ok((sha, path)) => {
                    let text = path.to_string_lossy().into_owned();
                    inner.update(&incoming.id, |r| {
                        if let Some(f) = r.files.get_mut(index) {
                            f.path = Some(text.clone());
                            f.sha256 = Some(sha.clone());
                        }
                    });
                    if in_folder {
                        deferred.push(file.id.clone());
                    } else {
                        let _ = inner.events.send(Event::FileReceived { path, from: offer.sender_alias.clone() });
                        self.pull_done(source, &offer.id, &file.id, None).await;
                    }
                    base += file.size;
                }
                Err(e) => {
                    let code = match e {
                        Error::ChecksumMismatch => "CHECKSUM_MISMATCH",
                        Error::SizeMismatch => "TRANSFER_INTERRUPTED",
                        Error::Rejected { code, .. } => code,
                        Error::Io(_) => "STORAGE_INSUFFICIENT",
                        _ => "TRANSFER_INTERRUPTED",
                    };
                    self.pull_done(source, &offer.id, &file.id, Some(code)).await;
                    if let Some(a) = &assembly {
                        a.discard();
                        for id in &deferred {
                            self.pull_done(source, &offer.id, id, Some(code)).await;
                        }
                    }
                    inner.settle_progress(&incoming.id);
                    inner.update(&incoming.id, |r| {
                        r.transition(State::Failed, Some(code));
                    });
                    inner.publish();
                    return PullOutcome::Failed(code);
                }
            }
        }
        if let Some(a) = &assembly {
            let committed = crate::receive::commit_folder(&inner, &incoming.id, a, &offer.sender_alias);
            let error = committed.err();
            for id in &deferred {
                self.pull_done(source, &offer.id, id, error).await;
            }
            if let Some(code) = error {
                inner.settle_progress(&incoming.id);
                inner.update(&incoming.id, |r| {
                    r.transition(State::Failed, Some(code));
                });
                inner.publish();
                return PullOutcome::Failed(code);
            }
        }
        inner.settle_progress(&incoming.id);
        inner.update(&incoming.id, |r| {
            r.transition(State::Verifying, None);
            r.transition(State::Completed, None);
        });
        inner.publish();
        PullOutcome::Completed
    }

    async fn pull_decide(&self, source: &PullSource, id: &str, accept: bool) -> bool {
        let body = serde_json::json!({ "id": id, "accept": accept });
        let path = format!("{PULL_PREFIX}/decision");
        matches!(self.client().post_json_path(&source.host, source.port, &source.fingerprint, &path, &body, Duration::from_secs(10)).await,
                 Ok(r) if r.status == 204 || r.status == 200)
    }

    async fn pull_done(&self, source: &PullSource, id: &str, file: &str, error: Option<&str>) {
        let body = serde_json::json!({ "id": id, "file": file, "ok": error.is_none(), "error": error });
        let path = format!("{PULL_PREFIX}/done");
        let _ = self.client().post_json_path(&source.host, source.port, &source.fingerprint, &path, &body, Duration::from_secs(10)).await;
    }
}

/// 가져가기 확인 간격 — Mac은 최근 20초 안에 확인해 간 기기에만 가져가기로 보낸다.
pub const POLL_INTERVAL: Duration = Duration::from_secs(2);
/// 닿는 주소가 없을 때 다시 찾는 간격.
const UNREACHABLE_BACKOFF: Duration = Duration::from_secs(10);
/// 케이블 어댑터가 살아 있는데 Mac에 아직 닿지 않을 때 다시 찾는 간격 — Mac은 케이블을 꽂고 주소를 얻기까지 약 18초 걸린다(실기).
const CABLE_RETRY: Duration = Duration::from_secs(2);
/// 닿지 않는 Android(휴대폰)를 다시 찾는 간격.
const ANDROID_UNREACHABLE_BACKOFF: Duration = Duration::from_secs(30);
/// 가져가기를 모르는(이전 버전) Mac은 이만큼 쉬었다 다시 확인한다 — Mac을 나중에 업데이트해도 30초 안에 가져가기로 바뀐다.
const UNSUPPORTED_BACKOFF: Duration = Duration::from_secs(30);

#[derive(Default)]
struct PollerState {
    /// 기기별로 마지막에 응답한 주소.
    working: HashMap<String, PullSource>,
    next_at: HashMap<String, Instant>,
    /// 이미 맡은 건(진행 중이거나 끝난 것) — 같은 건을 두 번 받지 않는다.
    handled: HashSet<String>,
    /// 지금 확인 중인 기기 — 기기마다 하나씩만, 서로 기다리지 않는다(v0.1.3 B13 2차 수리).
    in_flight: HashSet<String>,
}

impl Service {
    /// 가져가기 대상: 개인용 설치의 지정 Mac + 신뢰한(해제되지 않은) macOS·Android 기기(v0.1.3 B3 — Galaxy도 "보낼 목록"을 둔다).
    /// 다른 LocalSend 기기는 목록 경로가 없으므로 확인하지 않는다.
    pub fn pull_targets(&self) -> Vec<String> {
        let only = self.inner.state.lock().unwrap().only_peer.clone();
        self.trust_store()
            .all()
            .into_iter()
            .filter(|d| d.is_trusted())
            .filter(|d| only.as_deref().is_some_and(|o| o.eq_ignore_ascii_case(&d.fingerprint)) || matches!(d.platform.as_deref(), Some("macos" | "android")))
            .map(|d| d.fingerprint.to_ascii_uppercase())
            .collect()
    }

    /// 가져가기 받기를 켠다: 대상 Mac의 보낼 목록을 주기적으로 확인하고 새 건마다 받기를 시작한다.
    /// 서비스가 멈추면(`port()`가 None) 함께 끝난다.
    ///
    /// v0.1.3 B13 2차 수리: 기기마다 따로 확인한다. 예전에는 차례로 기다려서, 닿지 않는 휴대폰을 찾는 동안(후보 여러 개 × 4초)
    /// Mac 확인이 22초씩 멈췄다(실기: 51초마다) — Mac은 그동안 이 PC를 끊긴 것으로 보였다.
    pub fn spawn_pull_poller(&self, interval: Duration) -> tokio::task::JoinHandle<()> {
        let service = self.clone();
        let state = Arc::new(Mutex::new(PollerState::default()));
        tokio::spawn(async move {
            let mut nudges = 0u64;
            loop {
                if service.port().is_none() {
                    break;
                }
                let nudge = service.inner.state.lock().unwrap().pull_nudges;
                if nudge != nudges {
                    nudges = nudge;
                    // 케이블이 새로 생겼다 — 쉬던 기기를 바로 다시 찾는다(휴대폰은 제 간격을 지킨다).
                    let android: HashSet<String> = service
                        .trust_store()
                        .all()
                        .into_iter()
                        .filter(|d| d.platform.as_deref() == Some("android"))
                        .map(|d| d.fingerprint.to_ascii_uppercase())
                        .collect();
                    state.lock().unwrap().next_at.retain(|fp, _| android.contains(fp));
                }
                for fp in service.pull_targets() {
                    let due = {
                        let mut st = state.lock().unwrap();
                        let due = !st.in_flight.contains(&fp) && st.next_at.get(&fp).is_none_or(|t| Instant::now() >= *t);
                        if due {
                            st.in_flight.insert(fp.clone());
                        }
                        due
                    };
                    if due {
                        let (service, state) = (service.clone(), state.clone());
                        tokio::spawn(async move {
                            service.poll_once(&fp, &state, interval).await;
                            state.lock().unwrap().in_flight.remove(&fp);
                        });
                    }
                }
                tokio::time::sleep(interval).await;
            }
        })
    }

    async fn poll_once(&self, fp: &str, state: &Arc<Mutex<PollerState>>, interval: Duration) {
        let remembered = state.lock().unwrap().working.get(fp).cloned();
        let mut sources: Vec<PullSource> = remembered.into_iter().collect();
        for ep in self.endpoints_for(fp) {
            if !sources.iter().any(|s| s.host == ep.host && s.port == ep.port) {
                sources.push(PullSource { host: ep.host, port: ep.port, fingerprint: fp.to_string(), route: ep.route });
            }
        }
        for source in sources {
            let timeout = if crate::service::is_lan_route(&source.route) { Duration::from_secs(4) } else { Duration::from_secs(45) };
            match self.pull_inbox(&source, timeout).await {
                Ok(offers) => {
                    {
                        let mut st = state.lock().unwrap();
                        st.working.insert(fp.to_string(), source.clone());
                        st.next_at.remove(fp);
                    }
                    {
                        let mut st = self.inner.state.lock().unwrap();
                        st.pull_seen.insert(fp.to_ascii_uppercase(), (Instant::now(), source.route.clone()));
                        if source.route == "usb" {
                            st.cable_known.insert(fp.to_ascii_uppercase());
                        }
                    }
                    // 같은 길로 텍스트 메시지 대기 목록도 가져온다(v0.1.3 B11). 이전 버전(404)·실패는 파일 가져가기를 막지 않는다.
                    if let Err(e) = self.pull_messages(&source.host, source.port, fp, &source.route, timeout).await {
                        log::debug!("[NotchBridge] message outbox not read: {e}");
                    }
                    for offer in offers.into_iter().filter(|o| o.state == "offered") {
                        if !state.lock().unwrap().handled.insert(offer.id.clone()) {
                            continue;
                        }
                        let service = self.clone();
                        let source = source.clone();
                        let state = state.clone();
                        tokio::spawn(async move {
                            let id = offer.id.clone();
                            if service.pull_receive(&source, offer).await == PullOutcome::Busy {
                                // 다른 받기·승인이 끝나면 다음 확인 때 다시.
                                state.lock().unwrap().handled.remove(&id);
                            }
                        });
                    }
                    return;
                }
                Err(Error::Rejected { status: 404, .. }) => {
                    // 가져가기를 모르는 Mac(이전 버전) — 밀어 넣기만 쓴다.
                    state.lock().unwrap().next_at.insert(fp.to_string(), Instant::now() + UNSUPPORTED_BACKOFF);
                    return;
                }
                Err(_) => continue,
            }
        }
        // 휴대폰은 자주 자리를 비운다 — 닿지 않는 Android는 더 드물게 다시 찾는다(게이트웨이 후보 확인도 그만큼만).
        let android = self.trust_store().get(fp).is_some_and(|d| d.platform.as_deref() == Some("android"));
        let hint = self.inner.state.lock().unwrap().cable_hint.clone();
        let cable = !android && hint.is_some_and(|h| h());
        let backoff = if android { ANDROID_UNREACHABLE_BACKOFF } else if cable { CABLE_RETRY } else { UNREACHABLE_BACKOFF };
        let mut st = state.lock().unwrap();
        st.working.remove(fp);
        st.next_at.insert(fp.to_string(), Instant::now() + backoff.max(interval));
    }
}
