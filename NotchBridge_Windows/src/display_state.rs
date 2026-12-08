//! 전송 상태 표시 계약(v0.1.3 B8, 지시서 §8) — 엔진 기록의 상태를 화면 상태로 옮기는 순수 규칙.
//! 단일 진실 소스는 엔진 기록(`TransferView.state`·`error`)이다. 여기서는 새 상태를 만들지 않고 이름만 옮긴다.
//! - 엔진에 없는 COMMITTING은 쓰지 않는다(Windows 엔진은 검증 뒤 바로 완료한다).
//! - INTERRUPTED는 저장된 FAILED + 오류 `TRANSFER_INTERRUPTED`에서 화면용으로만 끌어낸다.
//! - 선택·다시 보내기·정리 조건은 계속 원래 `state` 문자열로 판단한다(`history_select`).

use crate::view::TransferView;

/// 엔진이 "중간에 끊김"으로 남기는 오류 코드.
pub const INTERRUPTED_ERROR: &str = "TRANSFER_INTERRUPTED";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum DisplayState {
    Created,
    Queued,
    Connecting,
    WaitingForApproval,
    Transferring,
    Verifying,
    Completed,
    Failed,
    Cancelled,
    Interrupted,
}

impl DisplayState {
    /// 엔진 상태 이름과 오류 코드에서. 모르는 이름(더 새 Agent)은 준비로 본다 — 완료로 보이는 일은 없다.
    pub fn from_engine(state: &str, error: Option<&str>) -> Self {
        match state {
            "QUEUED" => Self::Queued,
            "WAITING_FOR_DEVICE" => Self::Connecting,
            "WAITING_FOR_APPROVAL" => Self::WaitingForApproval,
            "TRANSFERRING" => Self::Transferring,
            "VERIFYING" => Self::Verifying,
            "COMPLETED" => Self::Completed,
            "FAILED" if error == Some(INTERRUPTED_ERROR) => Self::Interrupted,
            "FAILED" => Self::Failed,
            "CANCELLED" => Self::Cancelled,
            _ => Self::Created,
        }
    }

    pub fn from_view(t: &TransferView) -> Self {
        Self::from_engine(&t.state, t.error.as_deref())
    }

    /// 공통 계약 이름(지시서 §8).
    pub fn contract_name(self) -> &'static str {
        match self {
            Self::Created => "CREATED",
            Self::Queued => "QUEUED",
            Self::Connecting => "CONNECTING",
            Self::WaitingForApproval => "WAITING_FOR_APPROVAL",
            Self::Transferring => "TRANSFERRING",
            Self::Verifying => "VERIFYING",
            Self::Completed => "COMPLETED",
            Self::Failed => "FAILED",
            Self::Cancelled => "CANCELLED",
            Self::Interrupted => "INTERRUPTED",
        }
    }

    /// 화면 문구.
    pub fn label(self) -> &'static str {
        match self {
            Self::Created => "준비",
            Self::Queued => "대기",
            Self::Connecting => "기기 확인 중",
            Self::WaitingForApproval => "승인 대기",
            Self::Transferring => "전송 중",
            Self::Verifying => "확인 중",
            Self::Completed => "완료",
            Self::Failed => "실패",
            Self::Cancelled => "취소됨",
            Self::Interrupted => "중단됨",
        }
    }

    /// 아직 끝나지 않았다(취소할 수 있다).
    pub fn is_active(self) -> bool {
        !matches!(self, Self::Completed | Self::Failed | Self::Cancelled | Self::Interrupted)
    }
}

/// 진행 막대 값(0.0~1.0). 엔진이 완료라고 하기 전에는 바이트가 다 갔어도 100%로 보이지 않는다(확인·저장이 남았다).
pub fn progress(t: &TransferView) -> f32 {
    let state = DisplayState::from_view(t);
    if state == DisplayState::Completed {
        return 1.0;
    }
    if t.total_bytes == 0 {
        return 0.0;
    }
    (t.done_bytes as f32 / t.total_bytes as f32).clamp(0.0, 0.99)
}

#[cfg(test)]
mod tests {
    use super::*;
    use nb_localsend::transfer::State;

    fn engine_name(s: State) -> String {
        serde_json::to_value(s).unwrap().as_str().unwrap().to_string()
    }

    /// 엔진 상태 9개 전부 — 엔진에 상태가 늘면 이 match가 컴파일되지 않는다.
    fn expected(s: State) -> DisplayState {
        match s {
            State::Ready => DisplayState::Created,
            State::Queued => DisplayState::Queued,
            State::WaitingForDevice => DisplayState::Connecting,
            State::WaitingForApproval => DisplayState::WaitingForApproval,
            State::Transferring => DisplayState::Transferring,
            State::Verifying => DisplayState::Verifying,
            State::Completed => DisplayState::Completed,
            State::Failed => DisplayState::Failed,
            State::Cancelled => DisplayState::Cancelled,
        }
    }

    const ALL: [State; 9] =
        [State::Ready, State::Queued, State::WaitingForDevice, State::WaitingForApproval, State::Transferring, State::Verifying, State::Completed, State::Failed, State::Cancelled];

    #[test]
    fn every_engine_state_maps_to_its_display_state() {
        for s in ALL {
            let name = engine_name(s);
            assert_eq!(DisplayState::from_engine(&name, None), expected(s), "{name}");
            // 오류 코드는 FAILED에서만 뜻이 있다.
            if s != State::Failed {
                assert_eq!(DisplayState::from_engine(&name, Some(INTERRUPTED_ERROR)), expected(s), "{name} with error");
            }
        }
    }

    #[test]
    fn interrupted_is_derived_only_from_failed_with_the_interrupted_error() {
        assert_eq!(DisplayState::from_engine("FAILED", Some("TRANSFER_INTERRUPTED")), DisplayState::Interrupted);
        assert_eq!(DisplayState::from_engine("FAILED", Some("CHECKSUM_MISMATCH")), DisplayState::Failed);
        assert_eq!(DisplayState::from_engine("FAILED", None), DisplayState::Failed);
        let t = TransferView { state: "FAILED".into(), error: Some(INTERRUPTED_ERROR.into()), ..Default::default() };
        assert_eq!(DisplayState::from_view(&t), DisplayState::Interrupted);
        // 원래 상태 문자열은 그대로 — 선택·다시 보내기 조건은 이것으로 판단한다.
        assert!(crate::history_select::settled(&t));
        assert!(!DisplayState::Interrupted.is_active());
    }

    #[test]
    fn unknown_and_committing_never_read_as_completed() {
        for name in ["", "COMMITTING", "SOMETHING_NEW"] {
            assert_eq!(DisplayState::from_engine(name, None), DisplayState::Created, "{name:?}");
        }
    }

    #[test]
    fn active_matches_the_engine_notion_of_unsettled() {
        for s in ALL {
            let t = TransferView { state: engine_name(s), ..Default::default() };
            assert_eq!(DisplayState::from_view(&t).is_active(), !crate::history_select::settled(&t), "{:?}", s);
        }
    }

    #[test]
    fn contract_names_are_from_the_shared_list_and_committing_is_unused() {
        let shared = ["CREATED", "QUEUED", "CONNECTING", "WAITING_FOR_APPROVAL", "TRANSFERRING", "VERIFYING", "COMMITTING", "COMPLETED", "FAILED", "CANCELLED", "INTERRUPTED"];
        let mut used: Vec<&str> = ALL.iter().map(|s| expected(*s).contract_name()).collect();
        used.push(DisplayState::Interrupted.contract_name());
        assert!(used.iter().all(|n| shared.contains(n)));
        assert!(!used.contains(&"COMMITTING"));
    }

    #[test]
    fn full_bytes_are_not_shown_as_done_before_the_engine_completes() {
        let mut t = TransferView { state: "VERIFYING".into(), total_bytes: 100, done_bytes: 100, ..Default::default() };
        assert!(progress(&t) < 1.0);
        t.state = "TRANSFERRING".into();
        t.done_bytes = 50;
        assert_eq!(progress(&t), 0.5);
        t.state = "COMPLETED".into();
        assert_eq!(progress(&t), 1.0);
        let empty = TransferView { state: "QUEUED".into(), ..Default::default() };
        assert_eq!(progress(&empty), 0.0);
    }
}
