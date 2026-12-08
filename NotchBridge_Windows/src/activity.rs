//! 통합 활동(v0.1.3 B11, Windows B10 감사 2.1·2.6~2.8·3.1·3.2·4.1~4.3) — 파일·폴더 전송 기록과 텍스트 메시지를
//! 한 목록으로 보이기 위한 순수 규칙. 기록 자체는 합치지 않는다(전송 기록과 메시지 기록은 따로 저장된다) — 화면용 투영이다.
//!
//! 서로 다른 성질을 한 모양으로 뭉치지 않는다:
//! - 방향(보냄·받음) — 화살표 아이콘 + 방향 색 + 문장("…로 보냄" / "…에서 받음").
//! - 상태의 위계(`Level`) — 평상시 · 진행 중 · 행동 필요 · 문제 · 끝남.
//! - 경로(같은 네트워크·원격·USB) — 상태가 아니다. 색 없는 칩.

use crate::display_state::{self, DisplayState};
use crate::view::{TransferView, UiState};
use nb_localsend::message::MessageSummary;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Kind {
    File,
    Folder,
    Text,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Direction {
    Send,
    Receive,
}

/// 상태의 위계(감사 4.2). 색·아이콘·움직임은 창이 이 값으로 정한다.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Level {
    /// 진행 중 — 진행 막대와 숫자.
    Progress,
    /// 사용자 또는 상대의 행동이 필요함(승인 대기 · 가져가기 대기).
    Action,
    /// 문제 — 원인 한 줄 + 바로 할 수 있는 동작 하나.
    Problem,
    /// 끝남(완료·취소) — 가장 조용하게.
    Done,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ActivityItem {
    /// 화면 안에서의 id("t:<기록>" · "m:<메시지>").
    pub id: String,
    /// 원본 기록 id(명령을 보낼 때 쓴다).
    pub record_id: String,
    pub kind: Kind,
    pub direction: Direction,
    pub peer: String,
    pub title: String,
    pub bytes: u64,
    pub done_bytes: u64,
    pub route: Option<String>,
    pub state_label: String,
    pub level: Level,
    /// 아직 끝나지 않았다.
    pub active: bool,
    /// 진행 막대 값 — 진행 중인 파일·폴더 전송만.
    pub progress: Option<f32>,
    /// 목록에 보일 시각(UNIX 초).
    pub at: u64,
    pub error: Option<String>,
    /// 받은 것이 놓인 곳(폴더는 폴더 루트).
    pub location: Option<String>,
    /// 파일 수(텍스트는 줄 수).
    pub count: usize,
}

impl ActivityItem {
    pub fn is_text(&self) -> bool {
        self.kind == Kind::Text
    }

    /// 방향이 들어간 문장: "MacBook Pro로 보냄" · "MacBook Pro에서 받는 중".
    pub fn sentence(&self) -> String {
        let peer = if self.peer.is_empty() { "상대 기기" } else { self.peer.as_str() };
        match (self.direction, self.active) {
            (Direction::Send, true) => format!("{peer}(으)로 보내는 중"),
            (Direction::Send, false) if self.level == Level::Problem => format!("{peer}(으)로 보내지 못함"),
            (Direction::Send, false) => format!("{peer}(으)로 보냄"),
            (Direction::Receive, true) => format!("{peer}에서 받는 중"),
            (Direction::Receive, false) if self.level == Level::Problem => format!("{peer}에서 받지 못함"),
            (Direction::Receive, false) => format!("{peer}에서 받음"),
        }
    }
}

fn transfer_item(t: &TransferView) -> ActivityItem {
    let shown = DisplayState::from_view(t);
    let active = shown.is_active();
    let level = match shown {
        DisplayState::WaitingForApproval => Level::Action,
        DisplayState::Failed | DisplayState::Interrupted => Level::Problem,
        DisplayState::Completed | DisplayState::Cancelled => Level::Done,
        _ => Level::Progress,
    };
    let in_folders: usize = t.folders.iter().map(|f| f.files).sum();
    let kind = if !t.folders.is_empty() && in_folders == t.file_count { Kind::Folder } else { Kind::File };
    let title = match (t.folders.as_slice(), t.names.as_slice()) {
        ([one], _) if in_folders == t.file_count => one.name.clone(),
        ([first, ..], _) => format!("{} 외 {}개", first.name, (t.folders.len() - 1) + t.file_count.saturating_sub(in_folders)),
        (_, [one]) if t.file_count == 1 => one.clone(),
        (_, [first, ..]) => format!("{first} 외 {}개", t.file_count.saturating_sub(1)),
        _ => String::new(),
    };
    ActivityItem {
        id: format!("t:{}", t.id),
        record_id: t.id.clone(),
        kind,
        direction: if t.outgoing { Direction::Send } else { Direction::Receive },
        peer: t.peer_alias.clone(),
        title,
        bytes: t.total_bytes,
        done_bytes: t.done_bytes,
        route: t.route.clone(),
        state_label: shown.label().to_string(),
        level,
        active,
        // 승인을 기다리는 동안은 진행 막대가 없다(아직 보내지 않았다).
        progress: (level == Level::Progress && t.total_bytes > 0).then(|| display_state::progress(t)),
        at: t.completed_at.unwrap_or(if t.updated_at > 0 { t.updated_at } else { t.created_at }),
        error: t.error.clone(),
        location: if t.outgoing { None } else { t.saved_root.clone() },
        count: t.file_count,
    }
}

fn message_item(m: &MessageSummary) -> ActivityItem {
    let (label, level, active) = match m.state.as_str() {
        "RECEIVED" => ("받음", Level::Done, false),
        "RECEIVED_AND_PERSISTED" => ("상대가 받음", Level::Done, false),
        "CONNECTING" | "SENDING" => ("보내는 중", Level::Progress, true),
        "QUEUED" => ("상대가 가져가기를 기다림", Level::Action, true),
        "UNKNOWN_DELIVERY" => ("도착 확인 안 됨", Level::Problem, false),
        "CANCELLED" => ("취소됨", Level::Done, false),
        _ => ("실패", Level::Problem, false),
    };
    ActivityItem {
        id: format!("m:{}", m.id),
        record_id: m.id.clone(),
        kind: Kind::Text,
        direction: if m.outgoing { Direction::Send } else { Direction::Receive },
        peer: m.peer_alias.clone(),
        title: m.title.clone().filter(|t| !t.is_empty()).unwrap_or_else(|| m.preview.clone()),
        bytes: m.bytes,
        done_bytes: 0,
        route: m.route.clone(),
        state_label: label.to_string(),
        level,
        active,
        progress: None,
        at: m.at / 1000,
        error: m.error.clone(),
        location: None,
        count: m.lines as usize,
    }
}

/// 활동 목록: 끝나지 않은 것이 먼저(행동 필요 → 진행 중), 그다음 최신 순.
pub fn project(state: &UiState) -> Vec<ActivityItem> {
    let mut items: Vec<ActivityItem> = state.transfers.iter().map(transfer_item).chain(state.messages.iter().map(message_item)).collect();
    items.sort_by_key(|i| {
        let rank = match (i.active, i.level) {
            (true, Level::Action) => 0,
            (true, _) => 1,
            _ => 2,
        };
        (rank, std::cmp::Reverse(i.at))
    });
    items
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Scope {
    #[default]
    All,
    Active,
    Sent,
    Received,
    Failed,
}

impl Scope {
    pub const ALL: [Scope; 5] = [Scope::All, Scope::Active, Scope::Sent, Scope::Received, Scope::Failed];

    pub fn label(self) -> &'static str {
        match self {
            Scope::All => "전체",
            Scope::Active => "진행 중",
            Scope::Sent => "보냄",
            Scope::Received => "받음",
            Scope::Failed => "실패",
        }
    }

    pub fn includes(self, item: &ActivityItem) -> bool {
        match self {
            Scope::All => true,
            Scope::Active => item.active,
            Scope::Sent => item.direction == Direction::Send,
            Scope::Received => item.direction == Direction::Receive,
            Scope::Failed => item.level == Level::Problem,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum KindFilter {
    #[default]
    All,
    Files,
    Text,
}

impl KindFilter {
    pub const ALL: [KindFilter; 3] = [KindFilter::All, KindFilter::Files, KindFilter::Text];

    pub fn label(self) -> &'static str {
        match self {
            KindFilter::All => "모든 종류",
            KindFilter::Files => "파일·폴더",
            KindFilter::Text => "텍스트",
        }
    }

    pub fn includes(self, item: &ActivityItem) -> bool {
        match self {
            KindFilter::All => true,
            KindFilter::Files => item.kind != Kind::Text,
            KindFilter::Text => item.kind == Kind::Text,
        }
    }
}

/// 검색: 이름·미리보기·상대 기기 이름(대소문자 무시). 빈 검색어는 모두.
pub fn matches(item: &ActivityItem, scope: Scope, kind: KindFilter, query: &str) -> bool {
    if !scope.includes(item) || !kind.includes(item) {
        return false;
    }
    let q = query.trim().to_lowercase();
    q.is_empty() || item.title.to_lowercase().contains(&q) || item.peer.to_lowercase().contains(&q)
}

/// 모든 화면 위에 보이는 진행 요약(감사 3.2).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Summary {
    pub sending: usize,
    pub receiving: usize,
    /// 승인·가져가기를 기다리는 건.
    pub waiting: usize,
    pub done_bytes: u64,
    pub total_bytes: u64,
}

impl Summary {
    pub fn active(&self) -> usize {
        self.sending + self.receiving + self.waiting
    }

    /// 전체 진행률(바이트 기준). 크기를 모르면 None — 임의의 숫자를 만들지 않는다.
    pub fn fraction(&self) -> Option<f32> {
        (self.total_bytes > 0).then(|| (self.done_bytes as f32 / self.total_bytes as f32).clamp(0.0, 0.99))
    }

    /// "↑ 2건 보내는 중 · ↓ 1건 받는 중 · 승인 대기 1건"에서 화살표를 뺀 문장(화살표는 창이 그린다).
    pub fn text(&self) -> String {
        let mut parts = vec![];
        if self.sending > 0 {
            parts.push(format!("{}건 보내는 중", self.sending));
        }
        if self.receiving > 0 {
            parts.push(format!("{}건 받는 중", self.receiving));
        }
        if self.waiting > 0 {
            parts.push(format!("대기 {}건", self.waiting));
        }
        parts.join(" · ")
    }
}

pub fn summarize(items: &[ActivityItem]) -> Summary {
    let mut s = Summary::default();
    for i in items.iter().filter(|i| i.active) {
        match (i.level, i.direction) {
            (Level::Action, _) => s.waiting += 1,
            (_, Direction::Send) => s.sending += 1,
            (_, Direction::Receive) => s.receiving += 1,
        }
        if i.progress.is_some() {
            s.done_bytes += i.done_bytes.min(i.bytes);
            s.total_bytes += i.bytes;
        }
    }
    s
}

// MARK: 속도·남은 시간 — 실제로 잰 값만(감사 3.2)

/// 전송 하나의 속도 측정(지수 이동 평균). 표본이 모자라면 값을 내지 않는다.
#[derive(Debug, Clone, Default)]
pub struct SpeedMeter {
    samples: std::collections::HashMap<String, Sample>,
}

#[derive(Debug, Clone, Copy)]
struct Sample {
    bytes: u64,
    at: f64,
    /// 초당 바이트(평균). 0이면 아직 모른다.
    rate: f64,
    /// 속도를 계산한 횟수.
    measured: u32,
}

impl SpeedMeter {
    /// 지금까지 보낸 바이트를 알린다. `now`는 단조 증가하는 초.
    pub fn observe(&mut self, id: &str, bytes: u64, now: f64) {
        match self.samples.get_mut(id) {
            None => {
                self.samples.insert(id.to_string(), Sample { bytes, at: now, rate: 0.0, measured: 0 });
            }
            Some(s) => {
                let dt = now - s.at;
                // 너무 촘촘한 표본은 모은다(0.5초 미만). 바이트가 줄었으면(다시 시작) 처음부터.
                if bytes < s.bytes {
                    *s = Sample { bytes, at: now, rate: 0.0, measured: 0 };
                } else if dt >= 0.5 {
                    let instant = (bytes - s.bytes) as f64 / dt;
                    s.rate = if s.measured == 0 { instant } else { s.rate * 0.6 + instant * 0.4 };
                    s.measured += 1;
                    s.bytes = bytes;
                    s.at = now;
                }
            }
        }
    }

    /// 끝난 전송의 표본을 버린다.
    pub fn retain(&mut self, active: impl Fn(&str) -> bool) {
        self.samples.retain(|id, _| active(id));
    }

    /// 초당 바이트 — 두 번 이상 잰 뒤에만.
    pub fn rate(&self, id: &str) -> Option<f64> {
        self.samples.get(id).filter(|s| s.measured >= 2 && s.rate > 1.0).map(|s| s.rate)
    }

    /// 남은 시간(초) — 속도를 알 때만.
    pub fn eta(&self, id: &str, done: u64, total: u64) -> Option<u64> {
        let rate = self.rate(id)?;
        (total > done).then(|| ((total - done) as f64 / rate).ceil() as u64)
    }
}

/// "12.3 MB/s"
pub fn speed_text(rate: f64) -> String {
    format!("{}/s", crate::view::human_bytes(rate as u64))
}

/// "약 40초 남음" · "약 3분 남음" · "약 1시간 20분 남음"
pub fn eta_text(seconds: u64) -> String {
    match seconds {
        0..=4 => "곧 끝남".into(),
        5..=59 => format!("약 {}초 남음", seconds.div_ceil(5) * 5),
        60..=3599 => format!("약 {}분 남음", seconds.div_ceil(60)),
        _ => format!("약 {}시간 {}분 남음", seconds / 3600, (seconds % 3600) / 60),
    }
}

// MARK: 받은 것이 놓인 곳(감사 2.6·2.8)

/// 폴더로 받은 파일이면 폴더 루트 경로, 아니면 파일 경로 그대로.
/// `relative_path`는 루트를 포함한 상대 경로("Root/sub/a.txt") — 받는 쪽이 루트 이름을 "Root (1)"로 바꿨어도 실제 경로에서 뒤쪽만 떼어 낸다.
pub fn saved_root(path: &str, relative_path: Option<&str>) -> String {
    let Some(relative) = relative_path else { return path.to_string() };
    let below_root = relative.split(['/', '\\']).filter(|c| !c.is_empty()).count().saturating_sub(1);
    let mut end = path.len();
    for _ in 0..below_root {
        match path[..end].rfind(['/', '\\']) {
            Some(i) => end = i,
            None => return path.to_string(),
        }
    }
    path[..end].to_string()
}

/// 기록에 남은 위치에 지금 무엇이 있는가. 왜 없는지는 추측하지 않는다("지워졌다"고 하지 않는다).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Presence {
    Present,
    /// 기록한 위치에 없다(옮겼거나 지웠을 수 있다).
    Missing,
    /// 그 드라이브(볼륨)가 지금 없다.
    VolumeUnavailable,
    /// 볼 권한이 없다.
    PermissionRequired,
    /// 기록에 위치가 없다(이전 기록 등).
    Unknown,
}

impl Presence {
    pub fn label(self) -> &'static str {
        match self {
            Presence::Present => "",
            Presence::Missing => "기록한 위치에 없음(옮겨졌거나 지워졌을 수 있습니다)",
            Presence::VolumeUnavailable => "저장한 드라이브가 연결되어 있지 않음",
            Presence::PermissionRequired => "이 위치를 볼 권한이 없음",
            Presence::Unknown => "저장 위치 기록 없음",
        }
    }

    /// 탐색기에서 열 수 있는가.
    pub fn can_open(self) -> bool {
        self == Presence::Present
    }
}

pub fn presence(location: Option<&str>) -> Presence {
    let Some(location) = location.filter(|l| !l.is_empty()) else { return Presence::Unknown };
    let path = std::path::Path::new(location);
    match std::fs::symlink_metadata(path) {
        Ok(_) => Presence::Present,
        Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied => Presence::PermissionRequired,
        Err(_) => {
            // 드라이브 문자·볼륨 루트가 없으면 볼륨 문제로 본다.
            let root = path.ancestors().last().filter(|r| !r.as_os_str().is_empty());
            let prefix_only = path.components().next().map(|c| std::path::PathBuf::from(c.as_os_str()).join(std::path::MAIN_SEPARATOR_STR));
            let volume = prefix_only.filter(|p| p.has_root()).or(root.map(|r| r.to_path_buf()));
            match volume {
                Some(v) if !v.as_os_str().is_empty() && !v.exists() => Presence::VolumeUnavailable,
                _ => Presence::Missing,
            }
        }
    }
}

// MARK: 시각(감사 2.7) — 상대 시각과 실제 시각을 함께

/// "방금" · "5분 전" · "3시간 전" · "2일 전"
pub fn ago(at: u64, now: u64) -> String {
    match now.saturating_sub(at) {
        s if s < 60 => "방금".into(),
        s if s < 3600 => format!("{}분 전", s / 60),
        s if s < 86400 => format!("{}시간 전", s / 3600),
        s => format!("{}일 전", s / 86400),
    }
}

/// UNIX 초 + 시간대 차이(초) → (년, 월, 일, 시, 분).
pub fn civil(at: u64, offset_secs: i64) -> (i64, u32, u32, u32, u32) {
    let local = at as i64 + offset_secs;
    let (days, rem) = (local.div_euclid(86400), local.rem_euclid(86400));
    // Howard Hinnant의 civil_from_days.
    let z = days + 719468;
    let era = z.div_euclid(146097);
    let doe = z.rem_euclid(146097);
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let month = (if mp < 10 { mp + 3 } else { mp - 9 }) as u32;
    let year = yoe + era * 400 + i64::from(month <= 2);
    (year, month, day, (rem / 3600) as u32, ((rem % 3600) / 60) as u32)
}

/// "2026-11-23 04:05"
pub fn absolute(at: u64, offset_secs: i64) -> String {
    let (y, mo, d, h, mi) = civil(at, offset_secs);
    format!("{y:04}-{mo:02}-{d:02} {h:02}:{mi:02}")
}

/// 날짜 묶음 이름: "오늘" · "어제" · "11월 21일" · "2025년 12월 31일".
pub fn day_group(at: u64, now: u64, offset_secs: i64) -> String {
    let day = |t: u64| (t as i64 + offset_secs).div_euclid(86400);
    let (y, mo, d, _, _) = civil(at, offset_secs);
    match day(now) - day(at) {
        0 => "오늘".into(),
        1 => "어제".into(),
        _ if civil(now, offset_secs).0 == y => format!("{mo}월 {d}일"),
        _ => format!("{y}년 {mo}월 {d}일"),
    }
}

/// 이 PC의 시간대 차이(초). 알 수 없으면 0(UTC).
pub fn local_offset_secs() -> i64 {
    time::UtcOffset::current_local_offset().map(|o| i64::from(o.whole_seconds())).unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use nb_localsend::folder::FolderSummary;

    fn transfer(id: &str, outgoing: bool, state: &str) -> TransferView {
        TransferView { id: id.into(), outgoing, peer_alias: "MacBook Pro".into(), file_count: 1, names: vec!["a.zip".into()], total_bytes: 1000, done_bytes: 400, state: state.into(), updated_at: 100, ..Default::default() }
    }

    fn message(id: &str, outgoing: bool, state: &str, at: u64) -> MessageSummary {
        MessageSummary { id: id.into(), outgoing, peer_alias: "Galaxy".into(), preview: "감사 보고서 첫 줄".into(), bytes: 64, lines: 3, state: state.into(), at, ..Default::default() }
    }

    #[test]
    fn direction_and_level_are_separate_from_route_and_read_as_a_sentence() {
        let mut state = UiState { transfers: vec![transfer("a", true, "TRANSFERRING"), transfer("b", false, "COMPLETED"), transfer("c", true, "FAILED"), transfer("d", false, "WAITING_FOR_APPROVAL")], ..Default::default() };
        state.transfers[1].route = Some("local".into());
        let items = project(&state);
        let by = |id: &str| items.iter().find(|i| i.record_id == id).unwrap();
        assert_eq!((by("a").direction, by("a").level, by("a").sentence().as_str()), (Direction::Send, Level::Progress, "MacBook Pro(으)로 보내는 중"));
        assert_eq!((by("b").direction, by("b").level, by("b").sentence().as_str()), (Direction::Receive, Level::Done, "MacBook Pro에서 받음"));
        assert_eq!((by("c").level, by("c").sentence().as_str()), (Level::Problem, "MacBook Pro(으)로 보내지 못함"));
        assert_eq!(by("d").level, Level::Action);
        assert_eq!(by("b").route.as_deref(), Some("local"), "route is carried as its own field, not as a state");
        assert!(by("a").progress.is_some_and(|p| (p - 0.4).abs() < 0.01) && by("b").progress.is_none());
        // 행동 필요 → 진행 중 → 끝난 것 순.
        assert_eq!(items.iter().map(|i| i.record_id.as_str()).take(2).collect::<Vec<_>>(), ["d", "a"]);
    }

    #[test]
    fn files_folders_and_text_share_one_list_and_filters() {
        let mut folder = transfer("f", false, "COMPLETED");
        folder.file_count = 2;
        folder.folders = vec![FolderSummary { name: "Windows_NotchBridge".into(), files: 2, bytes: 1000 }];
        folder.saved_root = Some(r"C:\Users\me\Downloads\NotchBridge\Windows_NotchBridge (1)".into());
        folder.updated_at = 300;
        let state = UiState {
            transfers: vec![transfer("x", true, "COMPLETED"), folder],
            messages: vec![message("m1", false, "RECEIVED", 500_000), message("m2", true, "UNKNOWN_DELIVERY", 400_000), message("m3", true, "QUEUED", 1_000)],
            ..Default::default()
        };
        let items = project(&state);
        assert_eq!(items[0].record_id, "m3", "waiting for pull needs attention first");
        let folder = items.iter().find(|i| i.record_id == "f").unwrap();
        assert_eq!((folder.kind, folder.title.as_str()), (Kind::Folder, "Windows_NotchBridge"));
        assert!(folder.location.as_deref().unwrap().ends_with("Windows_NotchBridge (1)"));
        let text = items.iter().find(|i| i.record_id == "m1").unwrap();
        assert_eq!((text.kind, text.title.as_str(), text.at, text.sentence().as_str()), (Kind::Text, "감사 보고서 첫 줄", 500, "Galaxy에서 받음"));
        assert_eq!(items.iter().find(|i| i.record_id == "m2").unwrap().level, Level::Problem);
        let count = |scope, kind, q: &str| items.iter().filter(|i| matches(i, scope, kind, q)).count();
        assert_eq!(count(Scope::All, KindFilter::All, ""), 5);
        assert_eq!(count(Scope::All, KindFilter::Text, ""), 3);
        assert_eq!(count(Scope::Received, KindFilter::Files, ""), 1);
        assert_eq!(count(Scope::Failed, KindFilter::All, ""), 1);
        assert_eq!(count(Scope::Active, KindFilter::All, ""), 1);
        assert_eq!(count(Scope::All, KindFilter::All, "보고서"), 3);
        assert_eq!(count(Scope::All, KindFilter::All, "  GALAXY "), 3);
        assert_eq!(count(Scope::Sent, KindFilter::All, "windows"), 0);
    }

    #[test]
    fn global_summary_counts_what_is_running_and_never_invents_a_percentage() {
        let state = UiState {
            transfers: vec![transfer("a", true, "TRANSFERRING"), transfer("b", false, "TRANSFERRING"), transfer("c", false, "WAITING_FOR_APPROVAL"), transfer("d", true, "COMPLETED")],
            messages: vec![message("m", true, "SENDING", 1)],
            ..Default::default()
        };
        let s = summarize(&project(&state));
        assert_eq!((s.sending, s.receiving, s.waiting, s.active()), (2, 1, 1, 4));
        assert_eq!((s.done_bytes, s.total_bytes), (800, 2000));
        assert!((s.fraction().unwrap() - 0.4).abs() < 0.01);
        assert_eq!(s.text(), "2건 보내는 중 · 1건 받는 중 · 대기 1건");
        assert_eq!(summarize(&[]).fraction(), None);
        assert_eq!(Summary::default().text(), "");
    }

    #[test]
    fn speed_and_eta_come_only_from_measurements() {
        let mut meter = SpeedMeter::default();
        meter.observe("a", 0, 0.0);
        assert_eq!(meter.rate("a"), None, "one sample is not a speed");
        meter.observe("a", 1_000_000, 1.0);
        assert_eq!(meter.rate("a"), None, "a single interval is not shown yet");
        meter.observe("a", 2_000_000, 1.2);
        assert_eq!(meter.rate("a"), None, "samples closer than 0.5s are merged");
        meter.observe("a", 3_000_000, 2.0);
        let rate = meter.rate("a").unwrap();
        assert!((1_000_000.0..=2_100_000.0).contains(&rate), "{rate}");
        assert_eq!(meter.eta("a", 3_000_000, 3_000_000), None);
        assert!(meter.eta("a", 3_000_000, 13_000_000).unwrap() >= 5);
        meter.observe("a", 100, 3.0);
        assert_eq!(meter.rate("a"), None, "a restart measures again");
        meter.retain(|_| false);
        assert_eq!(meter.eta("a", 0, 10), None);
        assert_eq!(eta_text(3), "곧 끝남");
        assert_eq!(eta_text(42), "약 45초 남음");
        assert_eq!(eta_text(150), "약 3분 남음");
        assert_eq!(eta_text(4800), "약 1시간 20분 남음");
        assert_eq!(speed_text(1536.0 * 1024.0), "1.5 MB/s");
    }

    #[test]
    fn a_received_folder_points_at_its_root_not_at_its_first_file() {
        assert_eq!(saved_root(r"C:\Dl\NotchBridge\Windows_NotchBridge (1)\NotchBridge_Personal_CodeSigning.cer", Some("Windows_NotchBridge/NotchBridge_Personal_CodeSigning.cer")), r"C:\Dl\NotchBridge\Windows_NotchBridge (1)");
        assert_eq!(saved_root("/recv/Root (2)/sub/deep/a.txt", Some("Root/sub/deep/a.txt")), "/recv/Root (2)");
        assert_eq!(saved_root("/recv/a.txt", None), "/recv/a.txt");
        assert_eq!(saved_root("a.txt", Some("Root/a.txt")), "a.txt", "a path shorter than the relative path is left alone");
    }

    #[test]
    fn presence_tells_missing_from_present_without_guessing_why() {
        let dir = std::env::temp_dir().join(format!("nb-presence-{:x}", rand::random::<u64>()));
        std::fs::create_dir_all(dir.join("folder")).unwrap();
        std::fs::write(dir.join("a.txt"), b"x").unwrap();
        assert_eq!(presence(dir.join("a.txt").to_str()), Presence::Present);
        assert_eq!(presence(dir.join("folder").to_str()), Presence::Present);
        assert_eq!(presence(dir.join("gone.zip").to_str()), Presence::Missing);
        assert_eq!(presence(None), Presence::Unknown);
        assert_eq!(presence(Some("")), Presence::Unknown);
        assert!(Presence::Present.can_open() && !Presence::Missing.can_open() && !Presence::VolumeUnavailable.can_open());
        assert!(!Presence::Missing.label().contains("삭제됨"), "the reason is not asserted");
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn times_show_both_relative_and_actual_and_group_by_day() {
        // 2026-11-23 04:05:04 KST = 2026-11-22 19:05:04 UTC
        let at = 1_795_374_304;
        let kst = 9 * 3600;
        assert_eq!(civil(at, 0), (2026, 11, 22, 19, 5));
        assert_eq!(absolute(at, kst), "2026-11-23 04:05");
        assert_eq!(ago(at, at + 30), "방금");
        assert_eq!(ago(at, at + 20 * 3600), "20시간 전");
        assert_eq!(day_group(at, at + 3600, kst), "오늘");
        assert_eq!(day_group(at, at + 86400, kst), "어제");
        assert_eq!(day_group(at, at + 3 * 86400, kst), "11월 23일");
        assert_eq!(day_group(at, at + 400 * 86400, kst), "2026년 11월 23일");
        assert_eq!(civil(951_782_400, 0), (2000, 2, 29, 0, 0), "leap day");
    }
}
