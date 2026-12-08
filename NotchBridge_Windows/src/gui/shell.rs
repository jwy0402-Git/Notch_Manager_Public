//! 창 틀(v0.1.3 B8) — 왼쪽 사이드바, 상태 줄 하나, 받기 승인 띠, 본문, 알림 줄. 상태는 Agent가 보낸 `UiState`만 그린다.
//! 연결 상태 문장은 프레임마다 한 번 만들어 상태 줄에만 그린다(화면 여러 곳에 되풀이하지 않는다).

use eframe::egui::{self, Align, Layout, Margin, RichText, Stroke};
use notchbridge_windows::dashboard::{self, ConnectionSummary, NavItem, SidebarMode};
use notchbridge_windows::ipc::Command;
use notchbridge_windows::view::{human_bytes, UiState};

use super::bridge::Tag;
use super::theme::{Glass, Tokens};
use super::widgets;
use super::window::{Confirm, Page, WindowApp};

/// 한 프레임 동안 화면들이 함께 읽는 것(상태 참조·토큰·통합 활동).
pub(super) struct View<'a> {
    pub state: &'a UiState,
    pub t: Tokens,
    /// 파일·폴더·텍스트를 합친 활동 목록(v0.1.3 B11) — 프레임마다 한 번 만든다.
    pub items: Vec<notchbridge_windows::activity::ActivityItem>,
    pub progress: notchbridge_windows::activity::Summary,
    /// 지금 시각(UNIX 초)과 이 PC의 시간대 차이.
    pub now: u64,
    pub tz: i64,
}

const SIDEBAR_EXPANDED: f32 = 172.0;
const SIDEBAR_COLLAPSED: f32 = 56.0;

impl WindowApp {
    /// 연결 상태 문장 — 프레임마다 여기서 한 번만 만든다.
    fn summary(&self, state: &UiState) -> ConnectionSummary {
        self.summaries.set(self.summaries.get() + 1);
        dashboard::connection_summary(state, self.connected)
    }

    pub(super) fn draw(&mut self, ui: &mut egui::Ui) {
        let state = self.state.clone();
        let items = notchbridge_windows::activity::project(&state);
        let progress = notchbridge_windows::activity::summarize(&items);
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
        let v = View { state: &state, t: self.tokens, items, progress, now, tz: self.tz_offset };
        let t = v.t;
        self.summaries.set(0);
        self.sync_taskbar(ui.ctx(), &v);
        let mode = dashboard::sidebar_mode(ui.max_rect().width());
        let width = if mode == SidebarMode::Expanded { SIDEBAR_EXPANDED } else { SIDEBAR_COLLAPSED };
        let plain = |x: f32, y: f32| egui::Frame::new().fill(t.surface.background).inner_margin(Margin::symmetric(x as i8, y as i8));
        egui::Panel::left("nav")
            .resizable(false)
            .exact_size(width)
            .frame(egui::Frame::new().fill(t.surface.base).inner_margin(Margin::same(t.spacing.sm as i8)))
            .show(ui, |ui| self.sidebar(ui, &v, mode));
        if !self.gone {
            let summary = self.summary(&state);
            let top = egui::Panel::top("status").show_separator_line(false).frame(plain(t.spacing.lg, t.spacing.sm)).show(ui, |ui| {
                // 연결 상태 한 줄, 그 아래 진행 요약 한 줄(있을 때만). 한 줄에 섞지 않는다 — 긴 상태 문장이 좁은 창에서 줄을 바꿔야 한다.
                widgets::chip(ui, t.tone(summary.tone), summary.text.as_str());
                if v.progress.active() > 0 {
                    ui.horizontal_wrapped(|ui| self.progress_summary(ui, &v));
                }
                self.approval_strip(ui, &v);
            });
            self.diag.panels.top = Some(top.response.rect);
        }
        // 아래 줄은 알림이 있을 때와, 끌어다 놓기 안내가 뜻이 있는 화면(홈·보내기)에서만 보인다(감사 2.10).
        let hint = matches!(self.page, Page::Nav(NavItem::Home) | Page::Send);
        if self.notice.is_some() || hint {
            egui::Panel::bottom("notice").show_separator_line(false).frame(plain(t.spacing.lg, t.spacing.xs)).show(ui, |ui| self.notice_line(ui, &t));
        }
        // 설정을 바꿨을 때만 창 아래에 고정되는 저장 띠(감사 5.6) — 어디까지가 저장 대상인지, 바꾼 것이 있는지 보인다.
        if self.page == Page::SETTINGS && self.settings_dirty() {
            egui::Panel::bottom("settings-save").show_separator_line(true).frame(plain(t.spacing.lg, t.spacing.sm)).show(ui, |ui| {
                ui.horizontal_wrapped(|ui| {
                    widgets::level_mark(ui, &t, notchbridge_windows::activity::Level::Action, "저장하지 않은 변경이 있습니다.");
                    if ui.add(widgets::primary(&t, "저장")).clicked() {
                        self.save_settings();
                    }
                    if ui.button("되돌리기").clicked() {
                        self.revert_settings();
                    }
                });
            });
        }
        let central = egui::CentralPanel::default().frame(plain(t.spacing.lg, t.spacing.xs)).show(ui, |ui| {
            if self.gone {
                self.gone_page(ui, &t);
                return;
            }
            self.confirm_box(ui, &t);
            let scroll = egui::ScrollArea::vertical().auto_shrink([false, false]).show(ui, |ui| match self.page {
                Page::Nav(NavItem::Home) => self.home_page(ui, &v),
                Page::Nav(NavItem::Activity) => self.activity_page(ui, &v),
                Page::Nav(NavItem::Devices) => self.devices_page(ui, &v),
                Page::Nav(NavItem::Settings) => self.settings_page(ui, &v),
                Page::Send | Page::Nav(NavItem::Send) => self.send_page(ui, &v),
                Page::ReleaseNotes => self.release_notes_page(ui, &t),
            });
            // 그리는 자리(범위 밖으로 늘어날 수 있다 — egui 0.37 고무줄 스크롤)와 범위를 넘은 정도를 진단에 남긴다.
            self.diag.panels.scroll_y = scroll.state.unclamped_offset().y;
            self.diag.panels.overscroll_y = scroll.state.overscroll().y;
        });
        self.diag.panels.central = Some(central.response.rect);
        if ui.ctx().input(|i| !i.raw.hovered_files.is_empty()) {
            egui::Area::new(egui::Id::unique("notchbridge-drop")).fixed_pos(egui::pos2(width + 24.0, 96.0)).show(ui.ctx(), |ui| {
                t.glass_frame(Glass::Overlay).show(ui, |ui| ui.label(RichText::new("놓으면 보낼 목록에 넣습니다").size(18.0).strong()));
            });
        }
    }

    /// 모든 화면 위의 진행 요약(감사 3.2): 방향별 건수 · 전체 진행률 · 속도 · 남은 시간. 실제로 잰 값만 보인다.
    fn progress_summary(&mut self, ui: &mut egui::Ui, v: &View) {
        let (t, p) = (&v.t, v.progress);
        if p.active() == 0 {
            return;
        }
        let response = ui
            .scope(|ui| {
                ui.spacing_mut().item_spacing.x = 6.0;
                widgets::level_mark(ui, t, if p.sending + p.receiving > 0 { notchbridge_windows::activity::Level::Progress } else { notchbridge_windows::activity::Level::Action }, p.text());
                if let Some(fraction) = p.fraction() {
                    ui.add(egui::ProgressBar::new(fraction).desired_width(110.0).desired_height(8.0));
                    ui.label(RichText::new(format!("{:.0}%", fraction * 100.0)).color(t.text.secondary));
                }
                let (mut rate, mut remaining) = (0.0, 0u64);
                for i in v.items.iter().filter(|i| i.progress.is_some()) {
                    if let Some(r) = self.speed.rate(&i.record_id) {
                        rate += r;
                        remaining += i.bytes.saturating_sub(i.done_bytes);
                    }
                }
                if rate > 1.0 {
                    widgets::meta(ui, t, format!("{} · {}", notchbridge_windows::activity::speed_text(rate), notchbridge_windows::activity::eta_text((remaining as f64 / rate).ceil() as u64)));
                }
            })
            .response;
        if self.page != Page::ACTIVITY && response.interact(egui::Sense::click()).on_hover_text("활동 보기").clicked() {
            self.activity_scope = notchbridge_windows::activity::Scope::Active;
            self.go(Page::ACTIVITY);
        }
    }

    /// 사이드바(감사 2.1·5.4·5.5): 항목마다 아이콘 + 이름 + 배지. 좁으면 아이콘만(이름은 풍선 도움말) — 글자가 음절로 꺾이지 않는다.
    /// 아래에 버전 표기(보조색 글자 — 누르면 릴리스 노트, 감사 2.11).
    fn sidebar(&mut self, ui: &mut egui::Ui, v: &View, mode: SidebarMode) {
        let t = &v.t;
        let expanded = mode == SidebarMode::Expanded;
        ui.with_layout(Layout::top_down_justified(Align::LEFT), |ui| {
            ui.add_space(t.spacing.xs);
            ui.label(RichText::new(if expanded { "NotchBridge" } else { "NB" }).size(if expanded { 17.0 } else { 14.0 }).strong().color(t.text.primary));
            ui.add_space(t.spacing.sm);
            for item in NavItem::ALL {
                let page = Page::of(item);
                let selected = self.page == page;
                let count = match item {
                    NavItem::Activity => v.progress.active(),
                    _ => 0,
                };
                if self.nav_button(ui, t, item, selected, count, expanded).clicked() {
                    self.go(page);
                }
            }
        });
        ui.with_layout(Layout::bottom_up(Align::LEFT).with_cross_justify(true), |ui| {
            let full = notchbridge_windows::version_label();
            let short = match notchbridge_windows::RELEASE_BUILD {
                "0" | "" => "dev".to_string(),
                b => format!("B{b}"),
            };
            let label = if expanded { full.clone() } else { short };
            let selected = self.page == Page::ReleaseNotes;
            let color = if selected { t.text.primary } else { t.text.tertiary };
            let version = egui::Button::new(RichText::new(label).small().color(color)).frame(false);
            if ui.add(version).on_hover_text(format!("NotchBridge {full} — 누르면 이 빌드의 릴리스 노트를 봅니다")).clicked() {
                self.go(Page::ReleaseNotes);
            }
        });
    }

    /// 사이드바 항목 하나(높이 40): 아이콘, 이름(넓을 때), 배지.
    fn nav_button(&self, ui: &mut egui::Ui, t: &Tokens, item: NavItem, selected: bool, count: usize, expanded: bool) -> egui::Response {
        let (rect, response) = ui.allocate_exact_size(egui::vec2(ui.available_width(), 40.0), egui::Sense::click());
        let name = if count > 0 { format!("{} — 진행 중·대기 {count}건", item.label()) } else { item.label().to_string() };
        response.widget_info(|| egui::WidgetInfo::selected(egui::Role::Button, true, selected, name.as_str()));
        if ui.is_rect_visible(rect) {
            let painter = ui.painter();
            let fill = if selected { t.selection_fill() } else if response.hovered() { t.action.secondary } else { egui::Color32::TRANSPARENT };
            painter.rect_filled(rect, egui::CornerRadius::same(t.radius.small), fill);
            if response.has_focus() {
                painter.rect_stroke(rect, egui::CornerRadius::same(t.radius.small), Stroke::new(2.0, t.border.focus), egui::StrokeKind::Inside);
            }
            let color = if selected { t.on_selection() } else { t.text.primary };
            let icon = if expanded { egui::Rect::from_min_size(rect.left_center() + egui::vec2(8.0, -12.0), egui::vec2(24.0, 24.0)) } else { egui::Rect::from_center_size(rect.center(), egui::vec2(24.0, 24.0)) };
            widgets::nav_icon(painter, icon, item, color);
            if expanded {
                painter.text(rect.left_center() + egui::vec2(42.0, 0.0), egui::Align2::LEFT_CENTER, item.label(), egui::FontId::proportional(14.0), color);
            }
            if count > 0 {
                let text = if count > 99 { "99+".to_string() } else { count.to_string() };
                let center = if expanded { rect.right_center() + egui::vec2(-16.0, 0.0) } else { rect.right_top() + egui::vec2(-9.0, 9.0) };
                painter.circle_filled(center, 9.0, t.action.primary);
                painter.text(center, egui::Align2::CENTER_CENTER, text, egui::FontId::proportional(11.0), t.action.on_primary);
            }
        }
        if expanded { response } else { response.on_hover_text(name) }
    }

    /// 작업 표시줄 단추의 진행 막대(감사 3.3) — 값이 바뀔 때만 알린다.
    fn sync_taskbar(&mut self, ctx: &egui::Context, v: &View) {
        let state = match (v.progress.active(), v.progress.fraction()) {
            (0, _) => None,
            (_, Some(f)) => Some(((f * 100.0) as u8, 0)),
            (n, None) => Some((255, n as u64)),
        };
        if state == self.taskbar {
            return;
        }
        self.taskbar = state;
        super::taskbar::set(ctx, state.map(|(percent, _)| if percent == 255 { super::taskbar::Progress::Busy } else { super::taskbar::Progress::Percent(percent) }));
    }

    /// 받기 승인 띠(활성 유리) — 어느 화면에서나 본문 위에 보인다.
    fn approval_strip(&mut self, ui: &mut egui::Ui, v: &View) {
        let Some(p) = v.state.pending.as_ref() else { return };
        let t = &v.t;
        ui.add_space(t.spacing.xs);
        widgets::card(ui, t, Glass::Active, |ui| {
            let who = if p.trusted { p.sender_alias.clone() } else { format!("처음 보는 기기 {} (지문 {})", p.sender_alias, p.sender_short_code) };
            ui.label(RichText::new(format!("{who}에서 파일 {}개({}) 받기 요청", p.file_count, human_bytes(p.total_bytes))).strong());
            for f in &p.folders {
                widgets::note(ui, t, format!("· {}", notchbridge_windows::view::describe_folder(f)));
            }
            if p.folders.is_empty() {
                for name in &p.names {
                    widgets::note(ui, t, format!("· {name}"));
                }
            }
            if !p.trusted {
                ui.label(RichText::new("보낸 기기 화면에 보이는 지문과 같을 때만 신뢰하세요. 처음 보는 기기는 신뢰해야 받을 수 있습니다.").color(t.status.pending));
            }
            ui.horizontal_wrapped(|ui| {
                let (label, decision) = if p.trusted { ("받기", "accept") } else { ("신뢰하고 받기", "trust") };
                if ui.add(widgets::primary(t, label)).clicked() {
                    self.request(Tag::Plain, Command::Resolve { id: p.id.clone(), decision: decision.into() });
                }
                if ui.button("거절").clicked() {
                    self.request(Tag::Plain, Command::Resolve { id: p.id.clone(), decision: "reject".into() });
                }
            });
        });
    }

    fn notice_line(&self, ui: &mut egui::Ui, t: &Tokens) {
        match &self.notice {
            Some(n) => widgets::chip(ui, if n.error { t.status.failed } else { t.status.completed }, n.text.as_str()),
            None => widgets::meta(ui, t, "파일·폴더를 이 창에 끌어다 놓으면 보낼 목록에 넣습니다. 창을 닫아도 트레이에서 계속 받습니다."),   // 홈·보내기 화면에서만(감사 2.10)
        }
    }

    fn gone_page(&mut self, ui: &mut egui::Ui, t: &Tokens) {
        ui.add_space(t.spacing.xl);
        widgets::card(ui, t, Glass::Functional, |ui| {
            widgets::title(ui, t, "NotchBridge Agent가 실행 중이 아닙니다");
            widgets::note(ui, t, "트레이 아이콘에서 종료했거나 시작하지 못했습니다. 로그: 데이터 폴더의 logs\\agent.log");
            ui.horizontal_wrapped(|ui| {
                if ui.button("로그 폴더 열기").clicked() {
                    notchbridge_windows::platform::open_folder(&self.dir.join("logs"));
                }
                if ui.button("창 닫기").clicked() {
                    ui.ctx().send_viewport_cmd(egui::ViewportCommand::Close);
                }
            });
        });
    }

    /// 확인 창(임시 겹침 면). 지우기·해제는 주 동작과 다른 강조를 쓴다.
    fn confirm_box(&mut self, ui: &mut egui::Ui, t: &Tokens) {
        let Some(confirm) = self.confirm.take() else { return };
        let (text, action, command, destructive) = match &confirm {
            Confirm::Cleanup { candidates } => {
                let candidates = candidates.clone();
                if !self.cleanup_confirm(ui, t, &candidates) {
                    self.confirm = Some(confirm);
                }
                return;
            }
            Confirm::Revoke { fingerprint, alias } => (
                format!("{alias}의 신뢰를 해제합니다. 이후 이 기기에서 오는 전송은 거부되고, 다시 쓰려면 새로 신뢰해야 합니다."),
                "신뢰 해제",
                Command::Revoke { fingerprint: fingerprint.clone() },
                true,
            ),
            Confirm::TrustLan { fingerprint, alias, short_code } => (
                format!("{alias}을(를) 신뢰합니다. 그 기기 화면에 보이는 자기 지문(NotchManager 기기 목록 · Galaxy NotchBridge 첫 화면)이 {short_code}와 같은지 먼저 확인하세요."),
                "지문 확인함 · 신뢰",
                Command::TrustLan { fingerprint: fingerprint.clone() },
                false,
            ),
            Confirm::RemoveHistory { ids, messages, label, outgoing } => {
                // 한 가지 이름("기록에서 지우기")으로 통일했다(감사 5.3). 파일은 어느 쪽도 지우지 않는다.
                let mut text = format!("기록 {}건을 지웁니다(기록만): {label}.\n보낸 원본·받은 파일은 그대로 남습니다.", ids.len() + messages.len());
                if *outgoing {
                    text.push_str(" 지운 보낸 기록의 원본은 이후 '원본 휴지통으로'를 쓸 수 없습니다.");
                }
                if !messages.is_empty() {
                    text.push_str(" 텍스트 메시지는 이 PC의 기록에서 내용까지 지워집니다(상대 기기의 기록은 그대로).");
                }
                if !messages.is_empty() {
                    self.pending_message_removal = messages.clone();
                }
                (text, "기록에서 지우기", Command::RemoveHistory { ids: ids.clone() }, true)
            }
        };
        let tag = if matches!(confirm, Confirm::RemoveHistory { .. }) { Tag::RemoveHistory } else { Tag::Plain };
        let mut done = false;
        widgets::card(ui, t, Glass::Overlay, |ui| {
            ui.label(text);
            ui.horizontal_wrapped(|ui| {
                let button = if destructive { widgets::destructive(t, action) } else { widgets::primary(t, action) };
                if ui.add(button).clicked() {
                    self.request(tag, command);
                    if matches!(confirm, Confirm::RemoveHistory { .. }) && !self.pending_message_removal.is_empty() {
                        let ids = std::mem::take(&mut self.pending_message_removal);
                        self.request(Tag::RemoveMessages, Command::RemoveMessages { ids });
                    }
                    done = true;
                }
                if ui.button("취소").clicked() {
                    done = true;
                }
            });
        });
        ui.add_space(t.spacing.xs);
        if !done {
            self.confirm = Some(confirm);
        }
    }

    /// 릴리스 노트(v0.1.3 B6): 실행 파일에 넣은 RELEASES.md의 이 빌드 항목 + 이전 빌드 몇 개.
    fn release_notes_page(&mut self, ui: &mut egui::Ui, t: &Tokens) {
        widgets::title(ui, t, format!("릴리스 노트 — NotchBridge {}", notchbridge_windows::version_label()));
        widgets::meta(ui, t, "이 실행 파일에 들어 있는 저장소 RELEASES.md의 항목입니다(Mac NotchManager와 같은 기록).");
        widgets::card(ui, t, Glass::Functional, |ui| match notchbridge_windows::release_notes::current() {
            Some(e) => notes_entry(ui, &e, true),
            None => {
                ui.label(RichText::new("이 빌드의 릴리스 노트 항목이 없습니다(개발 빌드이거나 기록 전).").color(t.status.pending));
            }
        });
        let earlier = notchbridge_windows::release_notes::earlier(5);
        if !earlier.is_empty() {
            widgets::section(ui, t, "이전 빌드");
            for e in &earlier {
                // 머리글은 줄을 바꾸지 못한다 — 빌드 이름만 두고 제목은 펼친 안쪽에 보인다(좁은 창).
                egui::CollapsingHeader::new(e.id.as_str()).id_salt(&e.id).show(ui, |ui| notes_entry(ui, e, true));
            }
        }
        if ui.button("홈으로").clicked() {
            self.go(Page::HOME);
        }
    }
}

fn notes_entry(ui: &mut egui::Ui, e: &notchbridge_windows::release_notes::Entry, heading: bool) {
    if heading {
        ui.label(RichText::new(format!("{} — {}", e.id, e.title)).strong().size(16.0));
    }
    for line in &e.lines {
        ui.label(notchbridge_windows::release_notes::display_line(line));
    }
}
