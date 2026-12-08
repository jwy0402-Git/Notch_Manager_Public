//! 창 화면의 순수 규칙(v0.1.3 B8, 지시서 §4·§7) — 탐색 항목, 사이드바 축소, 연결 상태 한 문장, 수신 상태, 전송 분류.
//! 화면(egui)과 분리해 macOS에서도 시험한다. 상태는 Agent가 보낸 `UiState`만 읽는다.

use crate::core::{ConnectionState, PeerView};
use crate::display_state::DisplayState;
use crate::enroll::{self, EnrollView};
use crate::view::{TransferView, UiState};

/// 사이드바 항목(v0.1.3 B11 — Windows B10 감사 2.1: 7개 → 4개, 받은 파일·전송·기록은 "활동" 한 목록으로 합쳤다).
/// v0.1.3 B13 실기 수리: "보내기"를 다시 둔다 — 홈의 버튼만으로는 텍스트를 보낼 수 있다는 것이 보이지 않았다("받기만 되는 것 같다").
/// 보내기는 보내기 화면(`Page::Send`)을 연다.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum NavItem {
    Home,
    Send,
    Activity,
    Devices,
    Settings,
}

impl NavItem {
    pub const ALL: [NavItem; 5] = [NavItem::Home, NavItem::Send, NavItem::Activity, NavItem::Devices, NavItem::Settings];

    /// Agent·트레이·명령줄·알림이 보내는 화면 이름. 이전 빌드의 이름도 계속 받는다:
    /// "history" · "received" · "transfers" → 활동, "devices"(B7까지의 첫 화면) · "dashboard" · 모르는 이름 → 홈.
    /// ("send"·"text"는 창이 보내기 화면으로 연다 — 여기로 오지 않는다.)
    pub fn from_name(name: &str) -> Self {
        match name {
            "activity" | "history" | "received" | "transfers" => NavItem::Activity,
            "trusted-devices" => NavItem::Devices,
            "settings" => NavItem::Settings,
            _ => NavItem::Home,
        }
    }

    /// 이름은 창 크기와 상관없이 같다(감사 5.3). 좁은 창에서는 아이콘만 남기고 이름은 풍선 도움말로 보인다.
    pub fn label(self) -> &'static str {
        match self {
            NavItem::Home => "홈",
            NavItem::Send => "보내기",
            NavItem::Activity => "활동",
            NavItem::Devices => "기기",
            NavItem::Settings => "설정",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SidebarMode {
    /// 전체 이름.
    Expanded,
    /// 아이콘만(이름은 풍선 도움말).
    Collapsed,
}

/// 창 너비가 이보다 좁으면 사이드바를 아이콘만 남기고 줄인다.
pub const SIDEBAR_COLLAPSE_BELOW: f32 = 720.0;

pub fn sidebar_mode(window_width: f32) -> SidebarMode {
    if window_width < SIDEBAR_COLLAPSE_BELOW { SidebarMode::Collapsed } else { SidebarMode::Expanded }
}

/// 상태 문장의 색조(색은 창의 디자인 토큰이 정한다).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Tone {
    Good,
    Warn,
    Bad,
    Neutral,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ConnectionSummary {
    pub text: String,
    pub tone: Tone,
}

/// 보낼 수 있는 기기(신뢰가 해제되지 않은 기기).
pub fn sendable(p: &PeerView) -> bool {
    p.state != ConnectionState::Unpaired
}

/// 실제로 확인한 연결.
pub fn is_connected(p: &PeerView) -> bool {
    matches!(p.state, ConnectionState::Connected | ConnectionState::Transferring)
}

/// 개인용 설치의 지정 Mac(신뢰 목록에 있을 때).
pub fn provisioned_peer(state: &UiState) -> Option<&PeerView> {
    let t = state.target.as_ref()?;
    state.peers.iter().find(|p| p.fingerprint.eq_ignore_ascii_case(&t.fingerprint))
}

/// 기본 대상: 개인용 설치는 지정 Mac, 아니면 보낼 수 있는 기기가 하나뿐일 때 그 기기.
pub fn default_target(state: &UiState) -> Option<&PeerView> {
    if let Some(p) = provisioned_peer(state).filter(|p| sendable(p)) {
        return Some(p);
    }
    let mut it = state.peers.iter().filter(|p| sendable(p));
    match (it.next(), it.next()) {
        (Some(only), None) => Some(only),
        _ => None,
    }
}

pub fn signal_text(signal: &str) -> &'static str {
    match signal {
        "connected" => "원격 서버 연결됨",
        "connecting" => "원격 서버 연결 중",
        "offline" => "원격 서버 연결 안 됨",
        _ => "원격 꺼짐(같은 네트워크만)",
    }
}

/// 연결 상태 한 문장 — 화면에서 이 문장을 만드는 유일한 곳이다. 창은 한 프레임에 한 번만 그린다
/// (같은 화면에 "연결할 준비가 되었습니다"와 "연결할 수 없습니다"가 함께 보이던 문제, B8).
pub fn connection_summary(state: &UiState, agent_connected: bool) -> ConnectionSummary {
    if !agent_connected {
        return ConnectionSummary { text: "Agent 연결 중…".into(), tone: Tone::Warn };
    }
    if let Some(t) = &state.target {
        let connected = provisioned_peer(state).is_some_and(is_connected);
        let text = enroll::message(&state.enrollment, &t.alias, connected);
        if !text.is_empty() {
            let tone = match (&state.enrollment, connected) {
                (EnrollView::Enrolled { .. }, true) => Tone::Good,
                (EnrollView::Failed { retrying: false, .. }, _) => Tone::Bad,
                (EnrollView::AwaitingMac { .. }, _) | (EnrollView::Failed { .. }, _) | (EnrollView::Enrolled { .. }, false) => Tone::Warn,
                _ => Tone::Neutral,
            };
            return ConnectionSummary { text, tone };
        }
    }
    let connected: Vec<&PeerView> = state.peers.iter().filter(|p| is_connected(p)).collect();
    match connected.as_slice() {
        [one] => ConnectionSummary { text: format!("{} — 연결됨", one.alias), tone: Tone::Good },
        [first, rest @ ..] => ConnectionSummary { text: format!("{} 외 {}대 — 연결됨", first.alias, rest.len()), tone: Tone::Good },
        [] if state.peers.iter().any(sendable) => {
            let remote = if state.remote_configured { state.signal.as_str() } else { "disabled" };
            let tone = if state.remote_configured && state.signal != "connected" { Tone::Warn } else { Tone::Neutral };
            ConnectionSummary { text: format!("연결된 기기가 없습니다 · {}", signal_text(remote)), tone }
        }
        [] => ConnectionSummary { text: "신뢰한 기기가 없습니다 — '기기'에서 등록하거나 신뢰하세요.".into(), tone: Tone::Neutral },
    }
}

/// 수신(받기) 상태 — Agent가 실제로 연 포트 기준.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReceiverState {
    /// Agent에 아직 닿지 않았다.
    Unknown,
    /// 수신 포트가 열리지 않았다(포트 0).
    Off,
    Listening { port: u16 },
}

pub fn receiver_state(state: &UiState, agent_connected: bool) -> ReceiverState {
    match (agent_connected, state.local.port) {
        (false, _) => ReceiverState::Unknown,
        (true, 0) => ReceiverState::Off,
        (true, port) => ReceiverState::Listening { port },
    }
}

impl ReceiverState {
    pub fn label(self) -> &'static str {
        match self {
            ReceiverState::Unknown => "받기 상태 확인 중",
            ReceiverState::Off => "받기 꺼짐",
            ReceiverState::Listening { .. } => "받기 켜짐",
        }
    }

    pub fn tone(self) -> Tone {
        match self {
            ReceiverState::Unknown => Tone::Neutral,
            ReceiverState::Off => Tone::Bad,
            ReceiverState::Listening { .. } => Tone::Good,
        }
    }
}

/// 전송 기록을 화면 구역으로 나눈다(복사하지 않는다 — 기록은 최대 200건, 매 프레임 부른다).
#[derive(Debug, Default)]
pub struct Partition<'a> {
    /// 진행 중(준비·대기·기기 확인·전송·확인).
    pub active: Vec<&'a TransferView>,
    /// 상대의 승인을 기다리는 중.
    pub waiting_approval: Vec<&'a TransferView>,
    /// 끝남(완료·실패·취소).
    pub settled: Vec<&'a TransferView>,
}

impl Partition<'_> {
    /// 아직 끝나지 않은 전송 수.
    pub fn unsettled(&self) -> usize {
        self.active.len() + self.waiting_approval.len()
    }
}

pub fn partition_transfers(transfers: &[TransferView]) -> Partition<'_> {
    let mut out = Partition::default();
    for t in transfers {
        match DisplayState::from_view(t) {
            DisplayState::WaitingForApproval => out.waiting_approval.push(t),
            s if s.is_active() => out.active.push(t),
            _ => out.settled.push(t),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::enroll::Issue;
    use crate::view::TargetView;

    fn peer(fp: &str, alias: &str, state: ConnectionState) -> PeerView {
        PeerView { fingerprint: fp.into(), alias: alias.into(), platform: Some("macos".into()), state, path: "Local Direct".into(), remote_enrolled: false, detail: None, workspace: false, workspace_requested: false, display_active: false }
    }

    fn provisioned(enrollment: EnrollView, peer_state: Option<ConnectionState>) -> UiState {
        UiState {
            target: Some(TargetView { alias: "MacBook Pro".into(), fingerprint: "AA".into(), short_code: "AA".into() }),
            enrollment,
            peers: peer_state.map(|s| peer("aa", "MacBook Pro", s)).into_iter().collect(),
            ..Default::default()
        }
    }

    #[test]
    fn five_menus_and_old_page_names_keep_working() {
        // v0.1.3 B13 수리: 홈 · 보내기 · 활동 · 기기 · 설정("보내기"는 보내기 화면을 연다).
        assert_eq!(NavItem::ALL.len(), 5);
        assert_eq!(NavItem::ALL[1].label(), "보내기");
        assert_eq!(NavItem::from_name("devices"), NavItem::Home);
        assert_eq!(NavItem::from_name("dashboard"), NavItem::Home);
        assert_eq!(NavItem::from_name("home"), NavItem::Home);
        for old in ["history", "received", "transfers", "activity"] {
            assert_eq!(NavItem::from_name(old), NavItem::Activity, "{old}");
        }
        assert_eq!(NavItem::from_name("settings"), NavItem::Settings);
        assert_eq!(NavItem::from_name("trusted-devices"), NavItem::Devices);
        assert_eq!(NavItem::from_name("no-such-page"), NavItem::Home);
        let labels: std::collections::BTreeSet<_> = NavItem::ALL.iter().map(|n| n.label()).collect();
        assert_eq!(labels.len(), 5, "labels are distinct and do not change with the window size");
    }

    #[test]
    fn sidebar_collapses_below_the_threshold() {
        assert_eq!(sidebar_mode(440.0), SidebarMode::Collapsed);
        assert_eq!(sidebar_mode(SIDEBAR_COLLAPSE_BELOW - 1.0), SidebarMode::Collapsed);
        assert_eq!(sidebar_mode(SIDEBAR_COLLAPSE_BELOW), SidebarMode::Expanded);
        assert_eq!(sidebar_mode(1200.0), SidebarMode::Expanded);
    }

    #[test]
    fn summary_waits_for_the_agent_first() {
        let s = provisioned(EnrollView::Enrolled { alias: "MacBook Pro".into() }, Some(ConnectionState::Connected));
        assert_eq!(connection_summary(&s, false), ConnectionSummary { text: "Agent 연결 중…".into(), tone: Tone::Warn });
    }

    /// 등록은 됐지만 연결이 없을 때: 한 문장만, "준비되었습니다"와 섞이지 않는다.
    #[test]
    fn enrolled_but_unreachable_is_one_sentence_without_a_ready_claim() {
        let s = provisioned(EnrollView::Enrolled { alias: "MacBook Pro".into() }, Some(ConnectionState::TrustedOffline));
        let c = connection_summary(&s, true);
        assert_eq!(c.text, "MacBook Pro에 연결할 수 없습니다.");
        assert_eq!(c.tone, Tone::Warn);
        assert!(!c.text.contains("준비"));
        let ok = connection_summary(&provisioned(EnrollView::Enrolled { alias: "MacBook Pro".into() }, Some(ConnectionState::Connected)), true);
        assert_eq!((ok.text.as_str(), ok.tone), ("MacBook Pro — 연결됨", Tone::Good));
    }

    #[test]
    fn enrollment_progress_and_failures_set_the_tone() {
        let c = connection_summary(&provisioned(EnrollView::Searching { attempt: 1 }, None), true);
        assert_eq!(c.tone, Tone::Neutral);
        assert!(c.text.contains("찾는 중"));
        let c = connection_summary(&provisioned(EnrollView::AwaitingMac { sas: "12-34".into(), via: "lan".into() }, None), true);
        assert_eq!(c.tone, Tone::Warn);
        let c = connection_summary(&provisioned(EnrollView::Failed { issue: Issue::MacUnreachable, retrying: true }, None), true);
        assert_eq!(c.tone, Tone::Warn);
        let c = connection_summary(&provisioned(EnrollView::Failed { issue: Issue::Rejected, retrying: false }, None), true);
        assert_eq!(c.tone, Tone::Bad);
    }

    #[test]
    fn general_install_summarises_connected_peers_or_the_remote_state() {
        let mut s = UiState::default();
        assert!(connection_summary(&s, true).text.starts_with("신뢰한 기기가 없습니다"));
        s.peers = vec![peer("AA", "Mac", ConnectionState::TrustedOffline), peer("BB", "Galaxy", ConnectionState::TrustedOffline)];
        let c = connection_summary(&s, true);
        assert_eq!((c.text.as_str(), c.tone), ("연결된 기기가 없습니다 · 원격 꺼짐(같은 네트워크만)", Tone::Neutral));
        s.remote_configured = true;
        s.signal = "offline".into();
        let c = connection_summary(&s, true);
        assert_eq!((c.text.as_str(), c.tone), ("연결된 기기가 없습니다 · 원격 서버 연결 안 됨", Tone::Warn));
        s.peers[1].state = ConnectionState::Connected;
        assert_eq!(connection_summary(&s, true).text, "Galaxy — 연결됨");
        s.peers[0].state = ConnectionState::Transferring;
        let c = connection_summary(&s, true);
        assert_eq!((c.text.as_str(), c.tone), ("Mac 외 1대 — 연결됨", Tone::Good));
        // 신뢰가 해제된 기기만 남으면 신뢰한 기기가 없는 것과 같다.
        s.peers = vec![peer("AA", "Mac", ConnectionState::Unpaired)];
        assert!(connection_summary(&s, true).text.starts_with("신뢰한 기기가 없습니다"));
    }

    #[test]
    fn receiver_is_off_when_no_port_is_open() {
        let mut s = UiState::default();
        assert_eq!(receiver_state(&s, false), ReceiverState::Unknown);
        assert_eq!(receiver_state(&s, true), ReceiverState::Off);
        s.local.port = 53317;
        assert_eq!(receiver_state(&s, true), ReceiverState::Listening { port: 53317 });
        assert_eq!(receiver_state(&s, false), ReceiverState::Unknown, "a stale port is not shown as listening");
        assert_eq!(ReceiverState::Off.tone(), Tone::Bad);
        assert_eq!(ReceiverState::Listening { port: 1 }.label(), "받기 켜짐");
    }

    #[test]
    fn default_target_prefers_the_provisioned_mac_then_a_single_peer() {
        let mut s = provisioned(EnrollView::Enrolled { alias: "MacBook Pro".into() }, Some(ConnectionState::TrustedOffline));
        s.peers.push(peer("BB", "Galaxy", ConnectionState::Connected));
        assert_eq!(default_target(&s).map(|p| p.alias.as_str()), Some("MacBook Pro"), "fingerprint case does not matter");
        s.target = None;
        assert_eq!(default_target(&s), None, "two peers and no provisioned target → the user chooses");
        s.peers.remove(0);
        assert_eq!(default_target(&s).map(|p| p.alias.as_str()), Some("Galaxy"));
        s.peers[0].state = ConnectionState::Unpaired;
        assert_eq!(default_target(&s), None, "a revoked device is not a target");
    }

    #[test]
    fn transfers_split_into_active_waiting_and_settled_without_copying() {
        let t = |id: &str, state: &str, error: Option<&str>| TransferView { id: id.into(), state: state.into(), error: error.map(str::to_string), ..Default::default() };
        let list = vec![
            t("a", "READY", None),
            t("b", "QUEUED", None),
            t("c", "WAITING_FOR_DEVICE", None),
            t("d", "WAITING_FOR_APPROVAL", None),
            t("e", "TRANSFERRING", None),
            t("f", "VERIFYING", None),
            t("g", "COMPLETED", None),
            t("h", "FAILED", Some("TRANSFER_INTERRUPTED")),
            t("i", "CANCELLED", None),
        ];
        let p = partition_transfers(&list);
        let ids = |v: &[&TransferView]| v.iter().map(|t| t.id.as_str()).collect::<Vec<_>>().join("");
        assert_eq!(ids(&p.active), "abcef");
        assert_eq!(ids(&p.waiting_approval), "d");
        assert_eq!(ids(&p.settled), "ghi");
        assert_eq!(p.unsettled(), 6);
        assert!(std::ptr::eq(p.settled[0], &list[6]), "references into the snapshot");
        // 확인 중(VERIFYING)은 끝난 기록이 아니다 — 엔진이 완료라고 할 때까지 진행 중에 남는다.
        assert!(p.settled.iter().all(|t| crate::history_select::settled(t)));
    }
}
