//! 활동 화면(v0.1.3 B11, Windows B10 감사 2.1·2.4~2.9·3.1·3.2·4.1~4.4·5.2·5.3) — 진행 중인 전송과 끝난 기록,
//! 파일·폴더·텍스트를 한 목록으로 보인다. 예전의 받은 파일 · 전송 · 기록 화면을 합쳤다(기능은 그대로: 취소 · 다시 보내기 ·
//! 탐색기에서 보기 · 경로 복사 · 자세히 · 원본 휴지통 · 기록 지우기 · 여러 건 선택).
//!
//! 카드의 글자는 3단계다: ① 이름(굵게) ② 방향 문장 · 종류 · 크기 · 시각(보조색) ③ 저장 위치(작게, 한 줄).
//! 방향은 화살표 아이콘 + 방향 색 + 문장으로, 상태는 위계별 표식(체크 · 진행 · 시계 · 느낌표)으로 구분한다.
//! 줄마다 빨간 삭제 버튼을 두지 않는다 — "기록에서 지우기…"는 "더 보기" 안과 위쪽 선택 막대에만 있다.

use std::time::{Duration, Instant};

use eframe::egui::{self, RichText};
use nb_localsend::cleanup::CleanupTarget;
use notchbridge_windows::activity::{self, ActivityItem, Kind, KindFilter, Level, Presence, Scope};
use notchbridge_windows::history_select as sel;
use notchbridge_windows::ipc::Command;
use notchbridge_windows::view::{human_bytes, TransferView};

use super::bridge::Tag;
use super::history::selectable;
use super::labels;
use super::shell::View;
use super::theme::{Glass, Tokens};
use super::widgets;
use super::window::{Confirm, Page, SendMode, WindowApp};

/// 받은 파일의 위치를 다시 확인하는 간격.
const PRESENCE_TTL: Duration = Duration::from_secs(5);

impl WindowApp {
    pub(super) fn activity_page(&mut self, ui: &mut egui::Ui, v: &View) {
        let t = &v.t;
        widgets::title(ui, t, "활동");
        // 받은 텍스트 옆에서 바로 보낸다(Android 활동 › 텍스트와 같다 — v0.1.3 B13 수리).
        let any_sendable = v.state.peers.iter().any(notchbridge_windows::dashboard::sendable);
        if ui.add_enabled(any_sendable, egui::Button::new("텍스트 보내기…")).on_hover_text("글(보고서·로그·코드)을 원문 그대로 보냅니다").on_disabled_hover_text("신뢰한 기기가 없습니다 — '기기'에서 먼저 신뢰하세요").clicked() {
            self.send_mode = super::window::SendMode::Text;
            self.go(Page::SEND);
        }
        let transfers: &[TransferView] = &v.state.transfers;
        sel::retain_existing(&mut self.history_selected, transfers);
        self.message_selected.retain(|id| v.state.messages.iter().any(|m| &m.id == id));
        self.cleanup_selected.retain(|(id, i)| transfers.iter().any(|x| &x.id == id && x.files.get(*i).is_some_and(|f| selectable(x, f))));
        self.filter_bar(ui, v);
        let shown: Vec<&ActivityItem> = v.items.iter().filter(|i| activity::matches(i, self.activity_scope, self.activity_kind, &self.activity_query)).collect();
        self.selection_bar(ui, v, &shown);
        if self.cleanup_busy {
            widgets::busy(ui, "원본 정리 중 — 파일마다 원본이 보낸 그대로인지(SHA-256) 다시 확인합니다. 파일이 많으면 오래 걸릴 수 있습니다.");
        }
        if let Some(results) = self.cleanup_results.take()
            && !self.results_box(ui, t, &results)
        {
            self.cleanup_results = Some(results);
        }
        if shown.is_empty() {
            widgets::card(ui, t, Glass::Functional, |ui| {
                let empty = v.items.is_empty();
                widgets::note(ui, t, if empty { "아직 주고받은 것이 없습니다." } else { "조건에 맞는 활동이 없습니다." });
                ui.horizontal_wrapped(|ui| {
                    if empty && ui.add(widgets::primary(t, "보내기")).clicked() {
                        self.go(Page::SEND);
                    }
                    if !empty && widgets::action(ui, "필터 지우기").clicked() {
                        self.activity_scope = Scope::All;
                        self.activity_kind = KindFilter::All;
                        self.activity_query.clear();
                    }
                });
            });
            return;
        }
        // 끝나지 않은 것이 맨 위(행동 필요 → 진행 중), 끝난 것은 날짜로 묶는다(감사 2.7).
        let mut group = String::new();
        for item in shown {
            let heading = if item.active { "진행 중 · 대기".to_string() } else { activity::day_group(item.at, v.now, v.tz) };
            if heading != group {
                widgets::section(ui, t, heading.as_str());
                group = heading;
            }
            self.activity_row(ui, v, item, true);
        }
    }

    /// 필터: [전체|진행 중|보냄|받음|실패] · 종류 · 검색.
    fn filter_bar(&mut self, ui: &mut egui::Ui, v: &View) {
        ui.horizontal_wrapped(|ui| {
            for scope in Scope::ALL {
                let n = v.items.iter().filter(|i| scope.includes(i)).count();
                ui.selectable_value(&mut self.activity_scope, scope, format!("{} {n}", scope.label()));
            }
        });
        ui.horizontal_wrapped(|ui| {
            for kind in KindFilter::ALL {
                ui.selectable_value(&mut self.activity_kind, kind, kind.label());
            }
            let width = widgets::field_width(ui, 240.0);
            ui.add(egui::TextEdit::singleline(&mut self.activity_query).hint_text("이름·기기 검색").desired_width(width)).on_hover_text("파일·폴더 이름, 텍스트 첫 줄, 상대 기기 이름에서 찾습니다");
            if !self.activity_query.is_empty() && widgets::action(ui, "지우기").clicked() {
                self.activity_query.clear();
            }
        });
    }

    /// 선택 막대(여러 건): 보이는 끝난 기록 모두 선택 · 원본 휴지통(보낸 파일) · 기록에서 지우기.
    fn selection_bar(&mut self, ui: &mut egui::Ui, v: &View, shown: &[&ActivityItem]) {
        let t = &v.t;
        let selectable_items: Vec<&&ActivityItem> = shown.iter().filter(|i| !i.active).collect();
        if selectable_items.is_empty() {
            return;
        }
        let transfers: &[TransferView] = &v.state.transfers;
        let chosen_files: Vec<String> = selectable_items.iter().filter(|i| !i.is_text() && self.history_selected.contains(&i.record_id)).map(|i| i.record_id.clone()).collect();
        let chosen_texts: Vec<String> = selectable_items.iter().filter(|i| i.is_text() && self.message_selected.contains(&i.record_id)).map(|i| i.record_id.clone()).collect();
        let chosen = chosen_files.len() + chosen_texts.len();
        widgets::card(ui, t, Glass::Subtle, |ui| {
            ui.horizontal_wrapped(|ui| {
                let mut all = chosen == selectable_items.len();
                if ui.checkbox(&mut all, "보이는 기록 모두 선택").changed() {
                    for i in &selectable_items {
                        let set = if i.is_text() { &mut self.message_selected } else { &mut self.history_selected };
                        if all {
                            set.insert(i.record_id.clone());
                        } else {
                            set.remove(&i.record_id);
                        }
                    }
                }
                ui.label(format!("{chosen}건 선택"));
                let records = sel::trash_record_ids(transfers, &self.history_selected);
                let can_trash = (!records.is_empty() || !self.cleanup_selected.is_empty()) && !self.cleanup_busy;
                if widgets::action_enabled(ui, can_trash, "원본 휴지통으로…").on_hover_text("이 PC의 보낸 원본만 Windows 휴지통으로 옮깁니다(받은 기기의 파일은 그대로)").clicked() {
                    let targets: Vec<CleanupTarget> = self.cleanup_selected.iter().map(|(id, i)| CleanupTarget { record_id: id.clone(), file_index: *i }).collect();
                    self.cleanup_busy = true;
                    self.request(Tag::CleanupPreview, Command::CleanupPreviewSelection { record_ids: records, targets });
                }
                if widgets::action_enabled(ui, chosen > 0, "기록에서 지우기…").on_hover_text("기록만 지웁니다 — 보낸 원본·받은 파일은 그대로 남습니다").clicked() {
                    let outgoing = chosen_files.iter().any(|id| transfers.iter().any(|x| &x.id == id && x.outgoing));
                    let first = selectable_items.iter().find(|i| chosen_files.contains(&i.record_id) || chosen_texts.contains(&i.record_id)).map(|i| i.title.clone()).unwrap_or_default();
                    let label = if chosen == 1 { first } else { format!("{first} 외 {}건", chosen - 1) };
                    self.confirm = Some(Confirm::RemoveHistory { ids: chosen_files.clone(), messages: chosen_texts.clone(), label, outgoing });
                }
                if (chosen > 0 || !self.cleanup_selected.is_empty()) && widgets::action(ui, "선택 해제").clicked() {
                    self.history_selected.clear();
                    self.message_selected.clear();
                    self.cleanup_selected.clear();
                }
            });
            let (n, _) = sel::trash_summary(transfers, &self.history_selected);
            let files = self.cleanup_selected.len();
            if n + files > 0 {
                widgets::meta(ui, t, format!("원본 휴지통 후보: 고른 기록의 원본 {n}개{}", if files > 0 { format!(" + 자세히에서 고른 파일 {files}개") } else { String::new() }));
            }
        });
    }

    fn presence_of(&mut self, location: Option<&str>) -> Presence {
        let Some(location) = location else { return Presence::Unknown };
        match self.presence.get(location) {
            Some((p, at)) if at.elapsed() < PRESENCE_TTL => *p,
            _ => {
                let p = activity::presence(Some(location));
                self.presence.insert(location.to_string(), (p, Instant::now()));
                p
            }
        }
    }

    /// 활동 한 줄(카드). `selectable`: 선택 칸을 보일지(홈의 최근 활동에는 없다).
    pub(super) fn activity_row(&mut self, ui: &mut egui::Ui, v: &View, item: &ActivityItem, selectable: bool) {
        let t = &v.t;
        let transfer = (!item.is_text()).then(|| v.state.transfers.iter().find(|x| x.id == item.record_id)).flatten();
        let presence = if item.direction == activity::Direction::Receive && !item.is_text() && !item.active && item.level == Level::Done { self.presence_of(item.location.as_deref()) } else { Presence::Present };
        let missing = !presence.can_open() && presence != Presence::Unknown;
        widgets::level_card(ui, t, item.level, |ui| {
            if self.highlight.as_deref() == Some(item.record_id.as_str()) {
                ui.scroll_to_cursor(Some(egui::Align::TOP));
                self.highlight = None;
            }
            if missing {
                // 기록한 위치에 없는 받은 파일은 흐리게(감사 2.8).
                ui.set_opacity(0.72);
            }
            ui.horizontal(|ui| {
                if selectable && !item.active {
                    let set = if item.is_text() { &mut self.message_selected } else { &mut self.history_selected };
                    let mut on = set.contains(&item.record_id);
                    if ui.checkbox(&mut on, "").on_hover_text("이 기록 선택").changed() {
                        if on {
                            set.insert(item.record_id.clone());
                        } else {
                            set.remove(&item.record_id);
                        }
                    }
                }
                widgets::direction_icon(ui, t, item.direction);
                ui.vertical(|ui| {
                    // ① 이름
                    let title = if item.title.is_empty() { "(이름 없음)" } else { item.title.as_str() };
                    ui.add(egui::Label::new(RichText::new(title).strong().size(15.0).color(t.text.primary)).wrap());
                    // ② 방향 문장 · 종류 · 크기 · 시각
                    ui.horizontal_wrapped(|ui| {
                        ui.label(RichText::new(item.sentence()).color(t.direction(item.direction)));
                        widgets::kind_chip(ui, t, item.kind);
                        ui.label(RichText::new(describe_size(item)).color(t.text.secondary));
                        if item.at > 0 {
                            ui.label(RichText::new(format!("{} ({})", activity::absolute(item.at, v.tz), activity::ago(item.at, v.now))).color(t.text.secondary));
                        }
                    });
                    // ③ 저장 위치
                    if let Some(location) = item.location.as_deref() {
                        ui.add(egui::Label::new(RichText::new(location).small().color(t.text.tertiary)).truncate()).on_hover_text(location);
                    }
                });
            });
            ui.horizontal_wrapped(|ui| {
                widgets::level_mark(ui, t, item.level, state_text(item, transfer));
                if let Some(route) = item.route.as_deref().map(labels::route).filter(|r| !r.is_empty()) {
                    widgets::plain_chip(ui, t, route);
                }
            });
            if let Some(progress) = item.progress {
                // 엔진이 완료라고 하기 전에는 100%로 보이지 않는다(확인·저장이 남았다).
                ui.add(egui::ProgressBar::new(progress).show_percentage());
                let mut line = format!("{} / {}", human_bytes(item.done_bytes), human_bytes(item.bytes));
                if let Some(rate) = self.speed.rate(&item.record_id) {
                    line.push_str(&format!(" · {}", activity::speed_text(rate)));
                }
                if let Some(eta) = self.speed.eta(&item.record_id, item.done_bytes, item.bytes) {
                    line.push_str(&format!(" · {}", activity::eta_text(eta)));
                }
                if item.done_bytes >= item.bytes && item.bytes > 0 {
                    line.push_str(" · 받는 쪽 확인을 기다리는 중");
                }
                widgets::meta(ui, t, line);
            }
            if let Some(e) = item.error.as_deref().filter(|_| item.level == Level::Problem || item.is_text()) {
                let text = if item.is_text() { labels::message_error(e) } else { labels::error_text(e) };
                ui.label(RichText::new(text).color(t.status.failed));
            }
            if missing {
                ui.label(RichText::new(presence.label()).color(t.status.pending));
            }
            if let Some(x) = transfer {
                if x.folder_flattened {
                    ui.label(RichText::new("구조 없이 파일만 보냄 — 상대 앱이 폴더 구조를 지원하지 않습니다(이전 버전·LocalSend)").color(t.status.pending));
                }
                if x.skipped_entries > 0 {
                    ui.label(RichText::new(format!("건너뛴 항목 {}개(바로 가기·링크·읽을 수 없는 항목)", x.skipped_entries)).color(t.status.pending));
                }
            }
            self.row_actions(ui, v, item, transfer, presence);
            if let Some(x) = transfer.filter(|_| self.expanded.contains(&item.record_id)) {
                self.details(ui, t, x);
            }
            if item.is_text() && self.open_messages.contains(&item.record_id) {
                self.message_body(ui, t, &item.record_id);
            }
        });
    }

    /// 줄의 동작: 가장 쓸 만한 동작 하나가 앞에, 나머지는 "더 보기" 안에.
    fn row_actions(&mut self, ui: &mut egui::Ui, v: &View, item: &ActivityItem, transfer: Option<&TransferView>, presence: Presence) {
        let id = item.record_id.clone();
        ui.horizontal_wrapped(|ui| {
            match (item.is_text(), transfer) {
                (true, _) => {
                    let retryable = item.direction == activity::Direction::Send && item.level == Level::Problem;
                    if retryable && ui.add(widgets::primary(&v.t, "다시 보내기")).on_hover_text("같은 메시지로 다시 보냅니다 — 상대가 이미 받았으면 중복되지 않습니다").clicked() {
                        self.request(Tag::Plain, Command::MessageRetry { id: id.clone() });
                    }
                    if item.state_label.contains("가져가기") && widgets::action(ui, "보내기 취소").clicked() {
                        self.request(Tag::Plain, Command::MessageCancel { id: id.clone() });
                    }
                    if widgets::action(ui, "전체 복사").on_hover_text("받은(보낸) 글 전체를 그대로 클립보드에 복사합니다").clicked() {
                        match self.bodies.get(&id) {
                            Some(body) => self.copy_text = Some(body.clone()),
                            None => self.request(Tag::MessageCopy, Command::MessageBody { id: id.clone() }),
                        }
                    }
                    let open = self.open_messages.contains(&id);
                    if widgets::action(ui, if open { "접기" } else { "내용 보기" }).clicked() {
                        if open {
                            self.open_messages.remove(&id);
                        } else {
                            self.open_messages.insert(id.clone());
                            if !self.bodies.contains_key(&id) {
                                self.request(Tag::MessageView, Command::MessageBody { id: id.clone() });
                            }
                        }
                    }
                }
                (false, Some(x)) => {
                    if item.active && widgets::action(ui, "취소").clicked() {
                        self.request(Tag::Plain, Command::Cancel { id: id.clone() });
                    }
                    if x.outgoing && x.state == "FAILED" && ui.add(widgets::primary(&v.t, "다시 보내기")).clicked() {
                        self.request(Tag::Plain, Command::Retry { id: id.clone() });
                    }
                    let saved = x.files.iter().position(|f| f.path.is_some());
                    if let (false, Some(index), true) = (x.outgoing, saved, x.state == "COMPLETED") {
                        // 기록한 위치에 없으면 열지 않는다(감사 2.8).
                        if widgets::action_enabled(ui, presence.can_open(), "탐색기에서 보기").on_disabled_hover_text(presence.label()).clicked() {
                            self.request(Tag::Plain, Command::Reveal { record_id: id.clone(), file_index: index });
                        }
                    }
                    let open = self.expanded.contains(&id);
                    if widgets::action(ui, if open { "접기" } else { "자세히" }).clicked() {
                        if open {
                            self.expanded.remove(&id);
                        } else {
                            self.expanded.insert(id.clone());
                        }
                    }
                }
                _ => {}
            }
            ui.menu_button("더 보기", |ui| {
                if let Some(location) = item.location.as_deref()
                    && ui.button("경로 복사").clicked()
                {
                    ui.ctx().copy_text(location.to_string());
                    self.notify("경로를 복사했습니다.", false);
                    ui.close();
                }
                if item.is_text() && item.direction == activity::Direction::Receive && ui.button("이 기기로 답장 쓰기").clicked() {
                    self.send_mode = SendMode::Text;
                    self.target = v.state.messages.iter().find(|m| m.id == id).map(|m| m.peer_fingerprint.clone());
                    self.go(Page::SEND);
                    ui.close();
                }
                if !item.active && ui.button("기록에서 지우기…").on_hover_text("기록만 지웁니다 — 파일은 그대로 남습니다").clicked() {
                    let (ids, messages) = if item.is_text() { (vec![], vec![id.clone()]) } else { (vec![id.clone()], vec![]) };
                    self.confirm = Some(Confirm::RemoveHistory { ids, messages, label: format!("{} · {}", item.peer, item.title), outgoing: item.direction == activity::Direction::Send && !item.is_text() });
                    ui.close();
                }
            });
        });
    }

    /// 펼친 텍스트 메시지: 원문 그대로(고정폭, 줄바꿈·들여쓰기 유지). 긴 글은 안쪽에서 스크롤한다.
    fn message_body(&mut self, ui: &mut egui::Ui, t: &Tokens, id: &str) {
        ui.separator();
        match self.bodies.get(id) {
            None => widgets::busy(ui, "내용을 읽는 중…"),
            Some(body) => {
                let mut shown = body.as_str();
                let response = egui::ScrollArea::vertical()
                    .id_salt(("message-body", id))
                    .max_height(260.0)
                    .auto_shrink([false, true])
                    .show(ui, |ui| {
                        // 읽기 전용(고칠 수 없다) — 끌어서 고른 뒤 Ctrl+C, 또는 오른쪽 클릭으로 복사한다.
                        ui.add(egui::TextEdit::multiline(&mut shown).font(egui::TextStyle::Monospace).desired_width(f32::INFINITY).desired_rows(3))
                    })
                    .inner;
                // egui 글 상자에는 오른쪽 클릭 메뉴가 없다 — 복사가 안 되는 것처럼 보이지 않게 직접 단다(v0.1.3 B13 실기 수리).
                let selected = egui::text_edit::TextEditState::load(ui.ctx(), response.id)
                    .and_then(|state| state.cursor.char_range())
                    .filter(|range| !range.is_empty())
                    .map(|range| range.as_sorted_char_range())
                    .map(|range| super::clipboard::slice_chars(body, range.start.0, range.end.0));
                let body = body.clone();
                response.context_menu(|ui| {
                    if let Some(part) = &selected
                        && ui.button("고른 부분 복사").clicked()
                    {
                        self.copy_text = Some(part.clone());
                        ui.close();
                    }
                    if ui.button("전체 복사").clicked() {
                        self.copy_text = Some(body.clone());
                        ui.close();
                    }
                });
                widgets::meta(ui, t, format!("{} · {}줄 · 원문 그대로 보관 · 끌어서 고른 뒤 Ctrl+C로 일부만 복사", human_bytes(body.len() as u64), body.lines().count().max(1)));
            }
        }
    }
}

/// 크기·개수: 끝난 것은 한 번만(감사 2.5), 진행 중인 것은 막대 아래에 따로 보인다.
fn describe_size(item: &ActivityItem) -> String {
    match item.kind {
        Kind::Text => format!("{} · {}줄", human_bytes(item.bytes), item.count),
        Kind::Folder => format!("파일 {}개 · {}", item.count, human_bytes(item.bytes)),
        Kind::File if item.count > 1 => format!("파일 {}개 · {}", item.count, human_bytes(item.bytes)),
        Kind::File => human_bytes(item.bytes),
    }
}

/// 상태 문구 — 보낸 원본을 휴지통으로 옮긴 기록은 그 사실을 함께 말한다.
fn state_text(item: &ActivityItem, transfer: Option<&TransferView>) -> String {
    match transfer {
        Some(x) if x.outgoing && x.state == "COMPLETED" && x.trashed > 0 && x.trashed == x.file_count => "완료 · 원본 휴지통 이동됨".into(),
        Some(x) if x.outgoing && x.state == "COMPLETED" && x.trashed > 0 => format!("완료 · 원본 {}/{}개 휴지통 이동됨", x.trashed, x.file_count),
        _ => item.state_label.clone(),
    }
}
