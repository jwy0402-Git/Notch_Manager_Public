//! 창(UI 프로세스)이 그리는 상태 한 묶음 — Agent가 코어 이벤트로 만들고 IPC로 보낸다(비밀 없음).

use nb_localsend::folder::FolderSummary;
use serde::{Deserialize, Serialize};

use crate::core::{CoreEvent, PairingView, PeerView};
use crate::enroll::EnrollView;

/// 개인용 설치의 대상 Mac(공개 정보).
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct TargetView {
    pub alias: String,
    pub fingerprint: String,
    pub short_code: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct LocalView {
    pub alias: String,
    pub fingerprint: String,
    pub short_code: String,
    pub port: u16,
    pub receive_dir: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct LanDeviceView {
    pub fingerprint: String,
    pub short_code: String,
    pub alias: String,
    pub model: Option<String>,
    pub address: String,
    pub trusted: bool,
    pub revoked: bool,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct TransferView {
    pub id: String,
    pub outgoing: bool,
    pub peer_alias: String,
    pub file_count: usize,
    pub names: Vec<String>,
    pub total_bytes: u64,
    pub done_bytes: u64,
    pub state: String,
    pub error: Option<String>,
    pub route: Option<String>,
    pub updated_at: u64,
    pub first_path: Option<String>,
    /// 파일별 상세(v0.1.3 B3 — 원본 정리·경로 복사·탐색기 보기).
    #[serde(default)]
    pub files: Vec<TransferFileView>,
    /// 폴더로 주고받은 묶음(v0.1.3 B4) — 화면에서 폴더 하나로 보인다.
    #[serde(default)]
    pub folders: Vec<FolderSummary>,
    /// 상대가 폴더 구조를 몰라 파일만 펼쳐 보냈다.
    #[serde(default)]
    pub folder_flattened: bool,
    /// 폴더를 펼칠 때 건너뛴 항목 수(링크·읽을 수 없는 항목).
    #[serde(default)]
    pub skipped_entries: u32,
    /// 원본 휴지통으로 고를 수 있는 파일 수(보낸 완료 기록, 아직 휴지통이 아닌 것) — `files`가 잘려도 전체 기준(v0.1.3 B5).
    #[serde(default)]
    pub trash_selectable: usize,
    /// 휴지통으로 옮긴 파일 수(전체 기준).
    #[serde(default)]
    pub trashed: usize,
    /// 시작·끝난 시각(UNIX 초, v0.1.3 B11 — 활동 목록의 실제 시각).
    #[serde(default)]
    pub created_at: u64,
    #[serde(default)]
    pub completed_at: Option<u64>,
    /// 받은 것이 놓인 곳: 폴더로 받았으면 폴더 루트(첫 파일의 경로가 아니다), 파일이면 그 파일.
    #[serde(default)]
    pub saved_root: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct TransferFileView {
    pub name: String,
    pub size: u64,
    pub path: Option<String>,
    pub sha256: Option<String>,
    /// 받는 쪽 200 확인(보낸 파일).
    pub acknowledged: bool,
    /// 정리 상태 이름("TRASHED" 등), 없으면 정리한 적 없음.
    pub cleanup: Option<String>,
    pub cleanup_error: Option<String>,
    /// 폴더 안 파일이면 루트를 포함한 상대 경로(v0.1.3 B4).
    #[serde(default)]
    pub relative_path: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct IncomingView {
    pub id: String,
    pub sender_alias: String,
    pub sender_short_code: String,
    pub trusted: bool,
    pub via_remote: bool,
    pub file_count: usize,
    pub names: Vec<String>,
    pub total_bytes: u64,
    /// 폴더로 받는 묶음 요약(v0.1.3 B4).
    #[serde(default)]
    pub folders: Vec<FolderSummary>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct UiState {
    pub local: LocalView,
    /// "disabled" | "connecting" | "connected" | "offline"
    pub signal: String,
    pub signal_detail: Option<String>,
    pub remote_configured: bool,
    pub peers: Vec<PeerView>,
    pub lan_devices: Vec<LanDeviceView>,
    pub transfers: Vec<TransferView>,
    pub pending: Option<IncomingView>,
    pub pairing: PairingView,
    /// 있으면 단일 대상 모드 — 기기 선택·등록 코드 UI를 숨긴다.
    #[serde(default)]
    pub target: Option<TargetView>,
    #[serde(default = "not_provisioned")]
    pub enrollment: EnrollView,
    /// 다른 Mac용 설치 파일이 들어와 적용하지 않았을 때 그 Mac 이름.
    #[serde(default)]
    pub provisioning_conflict: Option<String>,
    /// 텍스트 메시지 기록(본문 없는 요약, 최신이 먼저 — v0.1.3 B11). 본문은 `Command::MessageBody`로 읽는다.
    #[serde(default)]
    pub messages: Vec<nb_localsend::message::MessageSummary>,
}

fn not_provisioned() -> EnrollView {
    EnrollView::NotProvisioned
}

impl Default for UiState {
    fn default() -> Self {
        Self {
            local: LocalView::default(),
            signal: "disabled".into(),
            signal_detail: None,
            remote_configured: false,
            peers: vec![],
            lan_devices: vec![],
            transfers: vec![],
            pending: None,
            pairing: PairingView::Idle,
            target: None,
            enrollment: EnrollView::NotProvisioned,
            provisioning_conflict: None,
            messages: vec![],
        }
    }
}

impl UiState {
    /// 코어 이벤트를 반영한다. 바뀌었으면 true.
    pub fn apply(&mut self, event: &CoreEvent) -> bool {
        let before = self.clone();
        match event {
            CoreEvent::Snapshot(s) => {
                self.local.alias = s.local_alias.clone();
                self.local.fingerprint = s.local_fingerprint.clone();
                self.local.short_code = nb_localsend::identity::short_code(&s.local_fingerprint);
                self.local.port = s.running_port.unwrap_or(0);
                self.lan_devices = s
                    .devices
                    .iter()
                    .filter(|d| !d.address.is_empty() && d.last_seen_secs_ago.is_some_and(|t| t < 300))
                    .map(|d| LanDeviceView {
                        fingerprint: d.fingerprint.clone(),
                        short_code: nb_localsend::identity::short_code(&d.fingerprint),
                        alias: d.alias.clone(),
                        model: d.device_model.clone(),
                        address: d.address.clone(),
                        trusted: d.trusted,
                        revoked: d.revoked,
                    })
                    .collect();
                // 기록 전체(엔진 보관 한도 200건)를 보인다 — "모두 선택"이 보이는 일부만 고르지 않게(v0.1.3 B5).
                self.transfers = s.transfers.iter().map(transfer_view).collect();
                self.pending = s.pending.as_ref().map(|r| IncomingView {
                    id: r.id.clone(),
                    sender_alias: r.sender_alias.clone(),
                    sender_short_code: nb_localsend::identity::short_code(&r.sender_fingerprint),
                    trusted: r.trusted,
                    via_remote: r.via_remote,
                    file_count: r.files.len(),
                    names: r.files.iter().take(5).map(|f| f.file_name.clone()).collect(),
                    total_bytes: r.total_bytes(),
                    folders: r.folders.clone(),
                });
            }
            CoreEvent::Peers(p) => self.peers = p.clone(),
            CoreEvent::Signal { state, detail } => {
                self.signal = serde_json::to_value(state).ok().and_then(|v| v.as_str().map(str::to_string)).unwrap_or_default();
                self.signal_detail = detail.clone();
            }
            CoreEvent::Pairing(view) => self.pairing = view.clone(),
            CoreEvent::Enrollment(view) => self.enrollment = view.clone(),
            CoreEvent::Messages(list) => self.messages = list.clone(),
            CoreEvent::Incoming(_) | CoreEvent::Received { .. } | CoreEvent::MessageReceived(_) | CoreEvent::Presence(_) => {}
        }
        *self != before
    }
}

fn transfer_view(r: &nb_localsend::transfer::Record) -> TransferView {
    TransferView {
        id: r.id.clone(),
        outgoing: r.direction == nb_localsend::transfer::Direction::Outgoing,
        peer_alias: r.peer_alias.clone(),
        file_count: r.files.len(),
        names: r.files.iter().take(3).map(|f| f.file_name.clone()).collect(),
        total_bytes: r.total_bytes(),
        done_bytes: r.bytes_transferred,
        state: serde_json::to_value(r.state).ok().and_then(|v| v.as_str().map(str::to_string)).unwrap_or_default(),
        error: r.error.clone(),
        route: r.route.clone(),
        updated_at: r.updated_at,
        first_path: r.files.iter().find_map(|f| f.path.clone()),
        // 파일 상세는 앞쪽 일부만(큰 폴더 기록이 창 갱신마다 수천 줄을 실어 나르지 않게) — 개수는 file_count, 기록 단위 동작은 엔진이 펼친다.
        files: r
            .files
            .iter()
            .take(FILES_IN_VIEW)
            .map(|f| TransferFileView {
                name: f.file_name.clone(),
                size: f.size,
                path: f.path.clone(),
                sha256: f.sha256.clone(),
                acknowledged: f.acknowledged,
                cleanup: f.cleanup.as_ref().and_then(|c| serde_json::to_value(c.state).ok()).and_then(|v| v.as_str().map(str::to_string)),
                cleanup_error: f.cleanup.as_ref().and_then(|c| c.error.clone()),
                relative_path: f.relative_path.clone(),
            })
            .collect(),
        folders: nb_localsend::folder::summarize(r.files.iter().filter_map(|f| f.relative_path.as_deref().map(|p| (p, f.size)))),
        folder_flattened: r.folder_flattened,
        skipped_entries: r.skipped_entries,
        trash_selectable: if r.direction == nb_localsend::transfer::Direction::Outgoing && r.state == nb_localsend::transfer::State::Completed {
            r.files.iter().filter(|f| f.path.is_some() && !is_trashed(f)).count()
        } else {
            0
        },
        trashed: r.files.iter().filter(|f| is_trashed(f)).count(),
        created_at: r.created_at,
        completed_at: r.completed_at,
        saved_root: r.files.iter().find_map(|f| f.path.as_deref().map(|p| crate::activity::saved_root(p, f.relative_path.as_deref()))),
    }
}

/// 기록 하나가 창에 싣는 파일 상세 수.
pub const FILES_IN_VIEW: usize = 50;

fn is_trashed(f: &nb_localsend::transfer::TransferFile) -> bool {
    f.cleanup.as_ref().is_some_and(|c| c.state == nb_localsend::transfer::CleanupState::Trashed)
}

/// 폴더 요약 한 줄: "폴더 Project_Package · 파일 148개 · 2.3 GB".
pub fn describe_folder(f: &FolderSummary) -> String {
    format!("폴더 {} · 파일 {}개 · {}", f.name, f.files, human_bytes(f.bytes))
}

/// 사람이 읽는 크기(1,000 단위가 아닌 1,024 단위).
pub fn human_bytes(n: u64) -> String {
    const UNITS: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut v = n as f64;
    let mut i = 0;
    while v >= 1024.0 && i < UNITS.len() - 1 {
        v /= 1024.0;
        i += 1;
    }
    if i == 0 { format!("{n} B") } else { format!("{v:.1} {}", UNITS[i]) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sizes() {
        assert_eq!(human_bytes(512), "512 B");
        assert_eq!(human_bytes(1536), "1.5 KB");
        assert_eq!(human_bytes(3 << 30), "3.0 GB");
    }

    #[test]
    fn signal_and_pairing_apply() {
        let mut s = UiState::default();
        assert!(s.apply(&CoreEvent::Signal { state: nb_remote::agent::SignalState::Connected, detail: None }));
        assert_eq!(s.signal, "connected");
        assert!(s.apply(&CoreEvent::Pairing(PairingView::Waiting)));
        assert!(!s.apply(&CoreEvent::Pairing(PairingView::Waiting)), "no change → no broadcast");
    }

    /// 큰 폴더 기록: 창에는 파일 상세 앞 50개만 싣고, 개수·정리 후보·휴지통 수는 전체 기준(v0.1.3 B5).
    #[test]
    fn large_records_carry_capped_files_but_full_counts() {
        use nb_localsend::transfer::{Cleanup, CleanupState, Direction, Record, State, TransferFile};
        let files = (0..120).map(|i| TransferFile::new(format!("f{i}"), 10, Some("a".repeat(64)), Some(format!("C:/x/f{i}")), "text/plain".into())).collect();
        let mut r = Record::new(Direction::Outgoing, "AB", "Mac", files);
        r.transition(State::Queued, None);
        r.transition(State::WaitingForDevice, None);
        r.transition(State::WaitingForApproval, None);
        r.transition(State::Transferring, None);
        r.transition(State::Verifying, None);
        r.transition(State::Completed, None);
        r.files[100].cleanup = Some(Cleanup { state: CleanupState::Trashed, operation_id: "x".into(), confirmed: true, requested_at: 0, completed_at: Some(1), error: None });
        let v = transfer_view(&r);
        assert_eq!(v.files.len(), FILES_IN_VIEW);
        assert_eq!(v.file_count, 120);
        assert_eq!(v.trashed, 1, "counted beyond the visible files");
        assert_eq!(v.trash_selectable, 119);
    }
}
