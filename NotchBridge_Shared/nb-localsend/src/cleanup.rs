//! 송신 원본 정리(v0.1.3 B3, 지시서 §3·§6) — 보낸 기록에서 고른 **이 기기의** 원본 파일을 OS 휴지통으로 옮긴다.
//!
//! - 상대 기기에는 아무 요청도 보내지 않는다(원격 삭제 없음).
//! - 자격: 보낸 기록이 `COMPLETED` + 그 파일의 200 수신 확인 + 전송 당시 SHA-256·수정 시각 기록 + 원본이 그대로(크기·수정 시각·파일 식별자,
//!   실행 직전 SHA-256 재확인) + 같은 원본을 보내는 중이 아님 + 휴지통을 쓸 수 있는 위치 + 사용자 확인(실행 = 확인 뒤에만 부른다).
//! - 휴지통으로 옮길 수 없으면 원본을 그대로 둔다. 영구 삭제로 바꾸지 않는다(백엔드 계약).
//! - 증거가 없는 이전 기록은 "전송 완료 확인 불가"로 두고 보완하지 않는다.
//! - 전송 상태와 정리 상태는 따로다: 휴지통으로 옮겨도 기록은 `COMPLETED`로 남는다. 기록만 지우기는 파일을 건드리지 않는다.

use std::path::{Path, PathBuf};
use std::sync::Arc;

use serde::{Deserialize, Serialize};

use crate::service::{Inner, Service};
use crate::source;
use crate::transfer::{now_secs, Cleanup, CleanupState, Direction, State};

/// 휴지통 백엔드(플랫폼). `trash`의 `Ok`는 "휴지통에 들어간 것을 확인함"만 뜻한다 — 확인할 수 없으면 오류를 돌려주고,
/// 휴지통에 넣을 수 없는 항목을 영구 삭제하지 않는다.
pub trait TrashBackend: Send + Sync {
    /// 이 위치가 휴지통을 쓸 수 있는지(사전 확인 — 드라이브 종류·휴지통 존재 등). 파일을 바꾸지 않는다.
    fn support(&self, path: &Path) -> Result<(), TrashError>;
    /// 휴지통으로 옮긴다(블로킹). 호출하는 쪽은 블로킹 스레드에서 부른다.
    fn trash(&self, path: &Path) -> Result<(), TrashError>;
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TrashError {
    /// 휴지통이 없는 위치(네트워크 공유·이동식 USB 등) 또는 이 플랫폼에서 지원하지 않음.
    Unsupported(String),
    PermissionDenied,
    /// 다른 프로그램이 파일을 쓰는 중(잠김).
    InUse,
    Missing,
    Failed(String),
}

/// 휴지통을 지원하지 않는 플랫폼의 기본값 — 언제나 원본을 그대로 둔다.
pub struct NoTrash;

impl TrashBackend for NoTrash {
    fn support(&self, _path: &Path) -> Result<(), TrashError> {
        Err(TrashError::Unsupported("platform".into()))
    }
    fn trash(&self, _path: &Path) -> Result<(), TrashError> {
        Err(TrashError::Unsupported("platform".into()))
    }
}

/// 정리 대상 — 기록 id와 그 기록 안 파일 순번(경로로 가리키지 않는다).
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct CleanupTarget {
    pub record_id: String,
    pub file_index: usize,
}

/// 사전 판정(확인 창에 보이는 분류, 지시서 §4.3).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum Verdict {
    /// 휴지통 이동 가능
    Eligible,
    /// 이미 휴지통으로 옮김
    AlreadyTrashed,
    /// 원본 없음(옮겨졌거나 지워짐)
    SourceMissing,
    /// 보낸 뒤 원본이 바뀜(크기·수정 시각·파일 식별자·SHA-256 중 하나가 다름)
    SourceChanged,
    /// 전송 완료 확인 불가(받는 쪽 확인 없음·이전 기록이라 증거 없음)
    NotAcknowledged,
    /// 권한 부족
    PermissionDenied,
    /// 휴지통 미지원 위치
    Unsupported,
    /// 같은 원본을 보내는 중이거나 정리하는 중
    InUse,
    /// 보낸 완료 기록이 아님(받은 기록·실패·취소 등)
    NotEligible,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Candidate {
    pub target: CleanupTarget,
    pub file_name: String,
    pub size: u64,
    pub peer_alias: String,
    pub verdict: Verdict,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Outcome {
    pub target: CleanupTarget,
    pub file_name: String,
    pub size: u64,
    /// 실행한 항목은 기록된 정리 상태, 실행하지 않은 항목은 사전 판정에서 온 상태.
    pub state: CleanupState,
    pub verdict: Verdict,
    pub error: Option<String>,
}

fn same_path(a: &str, b: &str) -> bool {
    if cfg!(windows) {
        a.eq_ignore_ascii_case(b)
    } else {
        a == b
    }
}

fn busy_paths(inner: &Arc<Inner>) -> Vec<String> {
    let ids: Vec<String> = {
        let st = inner.state.lock().unwrap();
        st.send_queue.iter().cloned().chain(st.active.as_ref().map(|a| a.id.clone())).collect()
    };
    ids.iter().filter_map(|id| inner.history.get(id)).flat_map(|r| r.files.into_iter().filter_map(|f| f.path)).collect()
}

fn judge(inner: &Arc<Inner>, target: &CleanupTarget, busy: &[String]) -> (Candidate, Option<PathBuf>) {
    let record = inner.history.get(&target.record_id);
    let file = record.as_ref().and_then(|r| r.files.get(target.file_index).cloned());
    let mut candidate = Candidate {
        target: target.clone(),
        file_name: file.as_ref().map(|f| f.file_name.clone()).unwrap_or_default(),
        size: file.as_ref().map(|f| f.size).unwrap_or(0),
        peer_alias: record.as_ref().map(|r| r.peer_alias.clone()).unwrap_or_default(),
        verdict: Verdict::NotEligible,
    };
    let (Some(record), Some(file)) = (record, file) else { return (candidate, None) };
    if record.direction != Direction::Outgoing || record.state != State::Completed {
        return (candidate, None);
    }
    match file.cleanup.as_ref().map(|c| c.state) {
        Some(CleanupState::Trashed) => {
            candidate.verdict = Verdict::AlreadyTrashed;
            return (candidate, None);
        }
        Some(CleanupState::Trashing) => {
            candidate.verdict = Verdict::InUse;
            return (candidate, None);
        }
        _ => {}
    }
    let (true, Some(_), Some(recorded_mtime), Some(path)) = (file.acknowledged, file.sha256.as_ref(), file.modified_ns, file.path.clone()) else {
        candidate.verdict = Verdict::NotAcknowledged;
        return (candidate, None);
    };
    if busy.iter().any(|b| same_path(b, &path)) {
        candidate.verdict = Verdict::InUse;
        return (candidate, None);
    }
    let path = PathBuf::from(path);
    candidate.verdict = match source::identity(&path) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Verdict::SourceMissing,
        Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied => Verdict::PermissionDenied,
        Err(_) => Verdict::SourceChanged, // 일반 파일이 아님(폴더·링크로 바뀜)
        Ok(now) => {
            let id_changed = matches!((&file.file_id, &now.file_id), (Some(a), Some(b)) if a != b);
            if now.size != file.size || now.modified_ns != Some(recorded_mtime) || id_changed {
                Verdict::SourceChanged
            } else {
                match inner.trash.lock().unwrap().support(&path) {
                    Ok(()) => Verdict::Eligible,
                    Err(TrashError::PermissionDenied) => Verdict::PermissionDenied,
                    Err(TrashError::Missing) => Verdict::SourceMissing,
                    Err(TrashError::InUse) => Verdict::InUse,
                    Err(_) => Verdict::Unsupported,
                }
            }
        }
    };
    let path = (candidate.verdict == Verdict::Eligible).then_some(path);
    (candidate, path)
}

fn state_for(verdict: Verdict) -> Option<CleanupState> {
    match verdict {
        Verdict::SourceMissing => Some(CleanupState::SourceMissing),
        Verdict::SourceChanged => Some(CleanupState::SourceChanged),
        Verdict::PermissionDenied => Some(CleanupState::PermissionDenied),
        Verdict::Unsupported => Some(CleanupState::Unsupported),
        _ => None,
    }
}

fn error_text(e: &TrashError) -> (CleanupState, String) {
    match e {
        TrashError::Unsupported(why) => (CleanupState::Unsupported, format!("UNSUPPORTED:{why}")),
        TrashError::PermissionDenied => (CleanupState::PermissionDenied, "PERMISSION_DENIED".into()),
        TrashError::InUse => (CleanupState::Failed, "FILE_IN_USE".into()),
        TrashError::Missing => (CleanupState::SourceMissing, "SOURCE_MISSING".into()),
        TrashError::Failed(why) => (CleanupState::Failed, format!("FAILED:{why}")),
    }
}

impl Service {
    /// 휴지통 백엔드를 정한다(Windows Agent는 시작할 때 Shell 휴지통 백엔드를 넣는다). 기본값은 `NoTrash`.
    pub fn set_trash_backend(&self, backend: Arc<dyn TrashBackend>) {
        *self.inner.trash.lock().unwrap() = backend;
    }

    /// 기록 단위로 고른 보낸 기록(v0.1.3 B5 "모두 선택")을 파일 대상으로 펼친다 — 화면은 파일 목록 일부만 갖고 있으므로 엔진이 펼친다.
    /// 보낸 기록의 파일 중 이미 휴지통으로 옮긴 것은 빼고, 나머지 판정(완료·수신 확인·원본 그대로)은 `cleanup_preview`가 이유와 함께 한다.
    /// `extra`(자세히에서 파일 단위로 고른 것)와 합치고 겹침은 없앤다.
    pub fn cleanup_targets(&self, record_ids: &[String], extra: &[CleanupTarget]) -> Vec<CleanupTarget> {
        let mut out: Vec<CleanupTarget> = vec![];
        let mut seen = std::collections::HashSet::new();
        for id in record_ids {
            let Some(r) = self.inner.history.get(id) else { continue };
            if r.direction != Direction::Outgoing {
                continue;
            }
            for (i, f) in r.files.iter().enumerate() {
                if f.cleanup.as_ref().is_some_and(|c| c.state == CleanupState::Trashed) {
                    continue;
                }
                if seen.insert((id.clone(), i)) {
                    out.push(CleanupTarget { record_id: id.clone(), file_index: i });
                }
            }
        }
        for t in extra {
            if seen.insert((t.record_id.clone(), t.file_index)) {
                out.push(t.clone());
            }
        }
        out
    }

    /// 확인 창에 보일 사전 판정. 파일을 바꾸지 않는다.
    pub fn cleanup_preview(&self, targets: &[CleanupTarget]) -> Vec<Candidate> {
        let busy = busy_paths(&self.inner);
        targets.iter().map(|t| judge(&self.inner, t, &busy).0).collect()
    }

    /// 사용자가 확인 창에서 승인한 뒤에만 부른다. 항목마다 다시 판정하고, 실행 직전 SHA-256을 다시 확인한 뒤 휴지통으로 옮긴다.
    /// 일부가 실패해도 나머지를 계속하고 결과를 항목별로 기록한다.
    pub async fn cleanup_execute(&self, targets: Vec<CleanupTarget>) -> Vec<Outcome> {
        let inner = self.inner.clone();
        let operation_id = format!("{:016x}", rand::random::<u64>());
        let mut outcomes = Vec::with_capacity(targets.len());
        for target in targets {
            let busy = busy_paths(&inner);
            let (candidate, path) = judge(&inner, &target, &busy);
            let mut outcome = Outcome {
                target: target.clone(),
                file_name: candidate.file_name.clone(),
                size: candidate.size,
                state: state_for(candidate.verdict).unwrap_or(CleanupState::NotRequested),
                verdict: candidate.verdict,
                error: None,
            };
            let Some(path) = path else {
                if let Some(state) = state_for(candidate.verdict) {
                    record(&inner, &target, &operation_id, state, None, true);
                }
                outcomes.push(outcome);
                continue;
            };
            // 같은 파일을 두 번 동시에 정리하지 않게, 기록 잠금 안에서 TRASHING으로 표시한다.
            let mut claimed = false;
            inner.history.update(&target.record_id, |r| {
                let Some(f) = r.files.get_mut(target.file_index) else { return };
                if matches!(f.cleanup.as_ref().map(|c| c.state), Some(CleanupState::Trashing | CleanupState::Trashed)) {
                    return;
                }
                f.cleanup = Some(Cleanup { state: CleanupState::Trashing, operation_id: operation_id.clone(), confirmed: true, requested_at: now_secs(), completed_at: None, error: None });
                claimed = true;
            });
            if !claimed {
                outcome.verdict = Verdict::InUse;
                outcomes.push(outcome);
                continue;
            }
            inner.publish();
            let expected = inner.history.get(&target.record_id).and_then(|r| r.files.get(target.file_index).and_then(|f| f.sha256.clone()));
            let backend = inner.trash.lock().unwrap().clone();
            let result = tokio::task::spawn_blocking(move || -> Result<(), (CleanupState, String)> {
                let actual = crate::send::sha256_file(&path).map_err(|_| (CleanupState::SourceMissing, "SOURCE_UNREADABLE".to_string()))?;
                if Some(actual.as_str()) != expected.as_deref().map(|s| s.to_ascii_lowercase()).as_deref() {
                    return Err((CleanupState::SourceChanged, "CHECKSUM_CHANGED".into()));
                }
                backend.trash(&path).map_err(|e| error_text(&e))?;
                if path.exists() {
                    return Err((CleanupState::Failed, "STILL_PRESENT".into()));
                }
                Ok(())
            })
            .await
            .unwrap_or_else(|_| Err((CleanupState::Failed, "INTERRUPTED".into())));
            let (state, error) = match result {
                Ok(()) => (CleanupState::Trashed, None),
                Err((state, error)) => (state, Some(error)),
            };
            record(&inner, &target, &operation_id, state, error.clone(), true);
            log::info!("[cleanup] op {operation_id} record {} file #{} -> {state:?}", &target.record_id[..target.record_id.len().min(8)], target.file_index);
            outcome.state = state;
            outcome.error = error;
            if state != CleanupState::Trashed {
                outcome.verdict = match state {
                    CleanupState::SourceChanged => Verdict::SourceChanged,
                    CleanupState::SourceMissing => Verdict::SourceMissing,
                    CleanupState::PermissionDenied => Verdict::PermissionDenied,
                    CleanupState::Unsupported => Verdict::Unsupported,
                    _ => outcome.verdict,
                };
            }
            outcomes.push(outcome);
        }
        inner.publish();
        outcomes
    }

    /// 기록만 지운다 — 파일(원본·받은 파일)은 건드리지 않는다. 진행 중인 전송은 지우지 않는다.
    pub fn remove_history(&self, ids: &[String]) -> Vec<String> {
        let removed = self.inner.history.remove(ids);
        if !removed.is_empty() {
            self.inner.publish();
        }
        removed
    }
}

fn record(inner: &Arc<Inner>, target: &CleanupTarget, operation_id: &str, state: CleanupState, error: Option<String>, confirmed: bool) {
    inner.history.update(&target.record_id, |r| {
        if let Some(f) = r.files.get_mut(target.file_index) {
            let requested_at = f.cleanup.as_ref().filter(|c| c.operation_id == operation_id).map(|c| c.requested_at).unwrap_or_else(now_secs);
            f.cleanup = Some(Cleanup { state, operation_id: operation_id.to_string(), confirmed, requested_at, completed_at: Some(now_secs()), error });
        }
    });
}
