//! 전송 상태 머신과 기록 — Mac `BridgeTransferState`(계약 §6)와 같은 이름·같은 전이 규칙.
//!
//! READY → QUEUED → WAITING_FOR_DEVICE → WAITING_FOR_APPROVAL → TRANSFERRING → VERIFYING → COMPLETED,
//! 어느 단계에서든 FAILED·CANCELLED, FAILED만 다시 QUEUED(재시도). 전송은 COPY다 — 보낸 쪽 원본은 읽기만 한다.

use std::fs;
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum State {
    Ready,
    Queued,
    WaitingForDevice,
    WaitingForApproval,
    Transferring,
    Verifying,
    Completed,
    Failed,
    Cancelled,
}

impl State {
    pub fn is_terminal(self) -> bool {
        matches!(self, State::Completed | State::Cancelled)
    }

    pub fn is_active(self) -> bool {
        !self.is_terminal() && !matches!(self, State::Failed | State::Ready)
    }

    fn order(self) -> Option<usize> {
        [State::Ready, State::Queued, State::WaitingForDevice, State::WaitingForApproval, State::Transferring, State::Verifying]
            .iter()
            .position(|s| *s == self)
    }

    pub fn can_transition(self, next: State) -> bool {
        if self.is_terminal() {
            return false;
        }
        match next {
            State::Failed | State::Cancelled => self != State::Failed || next == State::Cancelled,
            State::Queued => matches!(self, State::Ready | State::Failed),
            State::Completed => self == State::Verifying,
            State::Ready => false,
            _ => matches!((self.order(), next.order()), (Some(a), Some(b)) if b > a),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Direction {
    Outgoing,
    Incoming,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TransferFile {
    pub file_name: String,
    pub size: u64,
    pub sha256: Option<String>,
    /// 송신: 원본 경로 / 수신: 확정된 위치(완료 후).
    pub path: Option<String>,
    pub mime_type: String,
    /// 송신 원본의 수정 시각(UNIX 나노초) — SHA-256을 계산하기 직전에 잰 값(v0.1.3 B3, 이전 기록은 없음).
    #[serde(default)]
    pub modified_ns: Option<u64>,
    /// 송신 원본의 파일 식별자(Windows: 볼륨 일련번호:파일 인덱스, Unix: dev:ino). 같은 경로에 다른 파일이 놓였는지 가린다.
    #[serde(default)]
    pub file_id: Option<String>,
    /// 받는 쪽이 이 파일 업로드에 200으로 답했다(NotchBridge 수신기는 크기·SHA-256 확인 뒤 200). 건너뛴 파일·204는 false.
    #[serde(default)]
    pub acknowledged: bool,
    /// 송신 원본 정리(휴지통) 상태·감사 기록 — 전송 상태와 따로 둔다.
    #[serde(default)]
    pub cleanup: Option<Cleanup>,
    /// 폴더 안의 파일이면 루트를 포함한 상대 경로(NFC, `/` 구분, v0.1.3 B4).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relative_path: Option<String>,
}

impl TransferFile {
    pub fn new(file_name: String, size: u64, sha256: Option<String>, path: Option<String>, mime_type: String) -> Self {
        Self { file_name, size, sha256, path, mime_type, modified_ns: None, file_id: None, acknowledged: false, cleanup: None, relative_path: None }
    }
}

/// 송신 원본 정리 상태(지시서 §3.5). `TRASHED`가 되어도 전송 상태는 `COMPLETED` 그대로다.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum CleanupState {
    NotRequested,
    Eligible,
    ConfirmationRequired,
    Trashing,
    Trashed,
    Unsupported,
    SourceChanged,
    SourceMissing,
    PermissionDenied,
    Failed,
}

/// 정리 한 번의 감사 기록(경로·비밀은 넣지 않는다 — 대상은 기록 id·파일 순번으로 가리킨다).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Cleanup {
    pub state: CleanupState,
    pub operation_id: String,
    /// 사용자가 확인 창에서 승인했는지.
    pub confirmed: bool,
    pub requested_at: u64,
    #[serde(default)]
    pub completed_at: Option<u64>,
    #[serde(default)]
    pub error: Option<String>,
}

/// 오류 코드(Mac `BridgeErrorCode` 이름과 같은 문자열).
pub type ErrorCode = String;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Record {
    pub id: String,
    pub direction: Direction,
    pub peer_fingerprint: String,
    pub peer_alias: String,
    pub files: Vec<TransferFile>,
    pub state: State,
    pub error: Option<ErrorCode>,
    pub retry_count: u32,
    pub bytes_transferred: u64,
    /// 실제로 쓴 경로: "local" | "remote-direct" | "remote-relay" | "local-pull" | "remote-pull"(PC가 Mac에서 가져감, v0.1.3 B2).
    #[serde(default)]
    pub route: Option<String>,
    pub created_at: u64,
    pub updated_at: u64,
    /// `COMPLETED`가 된 시각(v0.1.3 B3).
    #[serde(default)]
    pub completed_at: Option<u64>,
    /// 보낼 빈 폴더(루트 포함 상대 경로, v0.1.3 B4).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub folder_dirs: Vec<String>,
    /// 상대가 폴더 구조를 몰라 파일만 펼쳐 보냈다(v0.1.3 B4) — 화면에 "구조 없이 파일만".
    #[serde(default)]
    pub folder_flattened: bool,
    /// 폴더를 펼칠 때 건너뛴 항목 수(링크·Junction·읽을 수 없는 항목, v0.1.3 B4).
    #[serde(default)]
    pub skipped_entries: u32,
}

pub fn now_secs() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

impl Record {
    pub fn new(direction: Direction, peer_fingerprint: &str, peer_alias: &str, files: Vec<TransferFile>) -> Self {
        let now = now_secs();
        Self {
            id: format!("{:032x}", rand::random::<u128>()),
            direction,
            peer_fingerprint: peer_fingerprint.to_string(),
            peer_alias: peer_alias.to_string(),
            files,
            state: State::Ready,
            error: None,
            retry_count: 0,
            bytes_transferred: 0,
            route: None,
            created_at: now,
            updated_at: now,
            completed_at: None,
            folder_dirs: vec![],
            folder_flattened: false,
            skipped_entries: 0,
        }
    }

    pub fn total_bytes(&self) -> u64 {
        self.files.iter().map(|f| f.size).sum()
    }

    /// 허용되지 않은 전이는 무시하고 false — 중복 완료 이벤트가 상태를 두 번 바꾸지 않게.
    pub fn transition(&mut self, next: State, error: Option<&str>) -> bool {
        if !self.state.can_transition(next) {
            return false;
        }
        if next == State::Queued && self.state == State::Failed {
            self.retry_count += 1;
            self.bytes_transferred = 0;
        }
        self.state = next;
        if next == State::Completed {
            self.completed_at = Some(now_secs());
        }
        self.error = match next {
            State::Failed => Some(error.unwrap_or("TRANSFER_INTERRUPTED").to_string()),
            State::Cancelled => Some(error.unwrap_or("TRANSFER_CANCELLED").to_string()),
            _ => None,
        };
        self.updated_at = now_secs();
        true
    }
}

/// 최근 200건을 JSON 파일에 둔다. 앱을 다시 켜면 끝나지 않은 전송은 중단(FAILED)으로 본다.
pub struct History {
    path: PathBuf,
    limit: usize,
    records: Mutex<Vec<Record>>,
}

impl History {
    pub fn open(path: PathBuf) -> Self {
        let mut records: Vec<Record> = fs::read(&path).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default();
        for r in records.iter_mut() {
            if r.state.is_active() {
                r.transition(State::Failed, Some("TRANSFER_INTERRUPTED"));
            }
            // 정리 도중 앱이 끝났으면 결과를 모른다 — 실패로 남기고 다음 판정이 실제 파일 상태를 다시 본다.
            for f in r.files.iter_mut() {
                if let Some(c) = f.cleanup.as_mut().filter(|c| c.state == CleanupState::Trashing) {
                    c.state = CleanupState::Failed;
                    c.error = Some("INTERRUPTED".into());
                    c.completed_at = Some(now_secs());
                }
            }
        }
        let history = Self { path, limit: 200, records: Mutex::new(records) };
        history.save();
        history
    }

    pub fn all(&self) -> Vec<Record> {
        self.records.lock().unwrap().clone()
    }

    pub fn get(&self, id: &str) -> Option<Record> {
        self.records.lock().unwrap().iter().find(|r| r.id == id).cloned()
    }

    pub fn upsert(&self, record: Record) {
        {
            let mut list = self.records.lock().unwrap();
            match list.iter_mut().find(|r| r.id == record.id) {
                Some(existing) => *existing = record,
                None => {
                    list.insert(0, record);
                    list.truncate(self.limit);
                }
            }
        }
        self.save();
    }

    pub fn update(&self, id: &str, change: impl FnOnce(&mut Record)) -> Option<Record> {
        let updated = {
            let mut list = self.records.lock().unwrap();
            let r = list.iter_mut().find(|r| r.id == id)?;
            change(r);
            r.clone()
        };
        self.save();
        Some(updated)
    }

    /// 기록만 지운다(파일은 건드리지 않는다). 진행 중인 전송은 지우지 않는다. 지운 id를 돌려준다.
    pub fn remove(&self, ids: &[String]) -> Vec<String> {
        let removed: Vec<String> = {
            let mut list = self.records.lock().unwrap();
            let gone: Vec<String> = list.iter().filter(|r| ids.contains(&r.id) && !r.state.is_active()).map(|r| r.id.clone()).collect();
            list.retain(|r| !gone.contains(&r.id));
            gone
        };
        if !removed.is_empty() {
            self.save();
        }
        removed
    }

    fn save(&self) {
        let snapshot = self.records.lock().unwrap().clone();
        if let Some(dir) = self.path.parent() {
            let _ = fs::create_dir_all(dir);
        }
        let tmp = self.path.with_extension("json.tmp");
        if fs::write(&tmp, serde_json::to_vec(&snapshot).unwrap_or_default()).is_ok() {
            let _ = fs::rename(&tmp, &self.path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn transitions_match_mac_contract() {
        use State::*;
        assert!(Ready.can_transition(Queued));
        assert!(Queued.can_transition(WaitingForDevice));
        assert!(WaitingForApproval.can_transition(Transferring));
        assert!(!Transferring.can_transition(Queued));
        assert!(!Transferring.can_transition(Completed));
        assert!(Verifying.can_transition(Completed));
        assert!(Failed.can_transition(Queued));
        assert!(Failed.can_transition(Cancelled));
        assert!(!Failed.can_transition(Failed));
        assert!(!Completed.can_transition(Failed));
        assert!(!Cancelled.can_transition(Queued));
        assert!(!Verifying.can_transition(Transferring), "only forward");
    }

    #[test]
    fn state_names_serialize_like_mac() {
        assert_eq!(serde_json::to_string(&State::WaitingForApproval).unwrap(), "\"WAITING_FOR_APPROVAL\"");
    }

    #[test]
    fn retry_counts_and_resets_progress() {
        let mut r = Record::new(Direction::Outgoing, "F", "Mac", vec![]);
        r.transition(State::Queued, None);
        r.bytes_transferred = 10;
        r.transition(State::Failed, Some("NETWORK_UNREACHABLE"));
        assert_eq!(r.error.as_deref(), Some("NETWORK_UNREACHABLE"));
        assert!(r.transition(State::Queued, None));
        assert_eq!((r.retry_count, r.bytes_transferred, r.error.clone()), (1, 0, None));
    }

    #[test]
    fn history_marks_unfinished_as_interrupted_on_reopen() {
        let dir = std::env::temp_dir().join(format!("nb-hist-{}", rand::random::<u64>()));
        let path = dir.join("history.json");
        let h = History::open(path.clone());
        let mut r = Record::new(Direction::Incoming, "F", "Mac", vec![]);
        r.transition(State::Queued, None);
        r.transition(State::Transferring, None);
        h.upsert(r.clone());
        let reopened = History::open(path);
        assert_eq!(reopened.get(&r.id).unwrap().state, State::Failed);
        let _ = std::fs::remove_dir_all(dir);
    }
}
