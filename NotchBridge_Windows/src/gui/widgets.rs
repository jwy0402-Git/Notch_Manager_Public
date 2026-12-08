//! 화면 공통 조각(v0.1.3 B8) — 유리 카드, 글자 위계, 상태 표시, 동작 버튼. 색·간격은 모두 디자인 토큰에서 온다.

use eframe::egui::{self, Color32, RichText, Stroke};
use notchbridge_windows::activity::{Direction, Kind, Level};
use notchbridge_windows::dashboard::NavItem;

use super::theme::{Glass, Tokens};

/// 유리 카드 — 쓸 수 있는 너비를 다 쓰고, 위쪽 가장자리에 옅은 빛을 얹는다.
pub fn card<R>(ui: &mut egui::Ui, t: &Tokens, level: Glass, add: impl FnOnce(&mut egui::Ui) -> R) -> R {
    let out = t.glass_frame(level).show(ui, |ui| {
        ui.set_width(ui.available_width());
        add(ui)
    });
    if !t.high_contrast {
        let rect = out.response.rect;
        let inset = t.radius.medium as f32;
        if rect.width() > inset * 2.0 {
            ui.painter().hline((rect.left() + inset)..=(rect.right() - inset), rect.top() + 1.0, Stroke::new(1.0, t.highlight));
        }
    }
    out.inner
}

/// 화면 제목.
pub fn title(ui: &mut egui::Ui, t: &Tokens, text: impl Into<String>) {
    ui.label(RichText::new(text).size(20.0).strong().color(t.text.primary));
}

/// 카드·구역 제목.
pub fn section(ui: &mut egui::Ui, t: &Tokens, text: impl Into<String>) {
    ui.label(RichText::new(text).size(13.0).strong().color(t.text.secondary));
}

/// 보조 설명.
pub fn note(ui: &mut egui::Ui, t: &Tokens, text: impl Into<String>) {
    ui.label(RichText::new(text).color(t.text.secondary));
}

/// 기술 정보(지문·포트·경로) — 가장 낮은 강조.
pub fn meta(ui: &mut egui::Ui, t: &Tokens, text: impl Into<String>) {
    ui.label(RichText::new(text).small().color(t.text.tertiary));
}

/// 상태 표시: 색 점 + 글자(색만으로 뜻을 전하지 않는다).
pub fn chip(ui: &mut egui::Ui, color: Color32, text: impl Into<String>) {
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 6.0;
        let (rect, _) = ui.allocate_exact_size(egui::vec2(8.0, 8.0), egui::Sense::hover());
        ui.painter().circle_filled(rect.center(), 4.0, color);
        // 긴 문장은 남은 너비에서 줄을 바꾼다(좁은 창에서 옆으로 넘치지 않게).
        ui.add(egui::Label::new(RichText::new(text).color(color)).wrap());
    });
}

/// 기다리는 중: 도는 표시 + 문장(문장은 남은 너비에서 줄을 바꾼다).
pub fn busy(ui: &mut egui::Ui, text: impl Into<String>) {
    ui.horizontal(|ui| {
        ui.spinner();
        ui.add(egui::Label::new(text.into()).wrap());
    });
}

/// 확인 코드(등록 코드·SAS).
pub fn code(ui: &mut egui::Ui, t: &Tokens, text: &str) {
    ui.label(RichText::new(text).size(28.0).monospace().strong().color(t.text.primary));
}

/// 주 동작(보내기·받기) — 채운 버튼. 화면마다 하나만 쓴다.
pub fn primary<'a>(t: &Tokens, text: impl Into<String>) -> egui::Button<'a> {
    egui::Button::new(RichText::new(text).strong().color(t.action.on_primary)).fill(t.action.primary).stroke(Stroke::new(1.0, t.action.primary))
}

/// 지우기·해제 — 테두리와 글자만.
pub fn destructive<'a>(t: &Tokens, text: impl Into<String>) -> egui::Button<'a> {
    egui::Button::new(RichText::new(text).color(t.action.destructive)).fill(Color32::TRANSPARENT).stroke(Stroke::new(1.0, t.action.destructive))
}

/// 입력 칸 너비: 좁은 창에서는 쓸 수 있는 만큼만.
pub fn field_width(ui: &egui::Ui, max: f32) -> f32 {
    ui.available_width().min(max)
}

// MARK: v0.1.3 B11 — Windows B10 감사 반영(버튼 높이 · 방향 · 상태 위계 · 경로 칩 · 아이콘)

/// 목록·카드 안 동작 버튼의 높이(감사 5.2: 16 → 32 논리 픽셀).
pub const ACTION_HEIGHT: f32 = 32.0;

/// 목록 안의 동작 버튼 — 주 버튼과 같은 높이, 글자가 테두리에 닿지 않는다.
pub fn action(ui: &mut egui::Ui, text: impl Into<String>) -> egui::Response {
    ui.add(egui::Button::new(text.into()).min_size(egui::vec2(0.0, ACTION_HEIGHT)))
}

pub fn action_enabled(ui: &mut egui::Ui, enabled: bool, text: impl Into<String>) -> egui::Response {
    ui.add_enabled(enabled, egui::Button::new(text.into()).min_size(egui::vec2(0.0, ACTION_HEIGHT)))
}

/// 방향 아이콘(감사 3.1): 보냄 = 위 화살표, 받음 = 아래 화살표. 색만이 아니라 모양이 다르다.
pub fn direction_icon(ui: &mut egui::Ui, t: &Tokens, direction: Direction) -> egui::Response {
    let (rect, response) = ui.allocate_exact_size(egui::vec2(28.0, 28.0), egui::Sense::hover());
    let color = t.direction(direction);
    let painter = ui.painter();
    painter.rect_stroke(rect.shrink(0.5), egui::CornerRadius::same(t.radius.small), Stroke::new(1.5, color), egui::StrokeKind::Inside);
    let c = rect.center();
    let (tip, tail) = match direction {
        Direction::Send => (c + egui::vec2(0.0, -7.0), c + egui::vec2(0.0, 7.0)),
        Direction::Receive => (c + egui::vec2(0.0, 7.0), c + egui::vec2(0.0, -7.0)),
    };
    let stroke = Stroke::new(2.0, color);
    painter.line_segment([tail, tip], stroke);
    let back = if direction == Direction::Send { 5.0 } else { -5.0 };
    painter.line_segment([tip, tip + egui::vec2(-5.0, back)], stroke);
    painter.line_segment([tip, tip + egui::vec2(5.0, back)], stroke);
    response.on_hover_text(if direction == Direction::Send { "보냄" } else { "받음" })
}

/// 종류 표시(파일·폴더·텍스트) — 글자 칩. 그림 문자에 기대지 않는다(내장 글꼴에 없다).
pub fn kind_chip(ui: &mut egui::Ui, t: &Tokens, kind: Kind) {
    let text = match kind {
        Kind::File => "파일",
        Kind::Folder => "폴더",
        Kind::Text => "텍스트",
    };
    plain_chip(ui, t, text);
}

/// 색 없는 칩 — 경로(같은 네트워크·원격·USB)처럼 상태가 아닌 속성에 쓴다(감사 4.1·4.2).
pub fn plain_chip(ui: &mut egui::Ui, t: &Tokens, text: impl Into<String>) {
    egui::Frame::new()
        .stroke(Stroke::new(1.0, t.border.subtle))
        .corner_radius(egui::CornerRadius::same(t.radius.small))
        .inner_margin(egui::Margin::symmetric(6, 1))
        .show(ui, |ui| {
            ui.add(egui::Label::new(RichText::new(text.into()).small().color(t.text.secondary)).extend());
        });
}

/// 상태 위계 표시(감사 4.2·4.3): 위계마다 모양이 다른 표식(체크 · 진행 화살표 · 시계 · 느낌표) + 글자.
pub fn level_mark(ui: &mut egui::Ui, t: &Tokens, level: Level, text: impl Into<String>) {
    let color = t.level(level);
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 6.0;
        let (rect, _) = ui.allocate_exact_size(egui::vec2(14.0, 14.0), egui::Sense::hover());
        let (p, c) = (ui.painter(), rect.center());
        let stroke = Stroke::new(1.8, color);
        match level {
            Level::Done => {
                p.line_segment([c + egui::vec2(-5.0, 0.0), c + egui::vec2(-1.5, 4.0)], stroke);
                p.line_segment([c + egui::vec2(-1.5, 4.0), c + egui::vec2(5.5, -4.0)], stroke);
            }
            Level::Progress => {
                for dx in [-4.0, 1.0] {
                    p.line_segment([c + egui::vec2(dx, -4.0), c + egui::vec2(dx + 4.0, 0.0)], stroke);
                    p.line_segment([c + egui::vec2(dx + 4.0, 0.0), c + egui::vec2(dx, 4.0)], stroke);
                }
            }
            Level::Action => {
                p.circle_stroke(c, 6.0, stroke);
                p.line_segment([c, c + egui::vec2(0.0, -3.5)], stroke);
                p.line_segment([c, c + egui::vec2(3.0, 0.0)], stroke);
            }
            Level::Problem => {
                p.add(egui::Shape::closed_line(vec![c + egui::vec2(0.0, -6.5), c + egui::vec2(6.5, 5.5), c + egui::vec2(-6.5, 5.5)], stroke));
                p.line_segment([c + egui::vec2(0.0, -2.0), c + egui::vec2(0.0, 2.0)], stroke);
                p.circle_filled(c + egui::vec2(0.0, 4.0), 0.9, color);
            }
        }
        ui.add(egui::Label::new(RichText::new(text.into()).color(color)).wrap());
    });
}

/// 행동이 필요한 카드(감사 4.2 수준 2): 주황 테두리. 문제 카드(수준 3)는 빨강 테두리.
pub fn level_card<R>(ui: &mut egui::Ui, t: &Tokens, level: Level, add: impl FnOnce(&mut egui::Ui) -> R) -> R {
    let (glass, border) = match level {
        Level::Action => (Glass::Functional, Some(t.status.pending)),
        Level::Problem => (Glass::Functional, Some(t.status.failed)),
        Level::Progress => (Glass::Active, None),
        Level::Done => (Glass::Functional, None),
    };
    let mut frame = t.glass_frame(glass);
    if let Some(color) = border {
        frame = frame.stroke(Stroke::new(if t.high_contrast { 2.0 } else { 1.5 }, color));
    }
    frame
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            add(ui)
        })
        .inner
}

/// 사이드바 아이콘(감사 5.5) — 선으로 그린다(글꼴의 그림 문자에 기대지 않는다).
pub fn nav_icon(painter: &egui::Painter, rect: egui::Rect, item: NavItem, color: Color32) {
    let c = rect.center();
    let s = Stroke::new(1.7, color);
    let v = egui::vec2;
    match item {
        NavItem::Home => {
            painter.add(egui::Shape::line(vec![c + v(-8.0, 0.0), c + v(0.0, -7.5), c + v(8.0, 0.0)], s));
            painter.add(egui::Shape::line(vec![c + v(-5.5, -1.5), c + v(-5.5, 7.0), c + v(5.5, 7.0), c + v(5.5, -1.5)], s));
        }
        NavItem::Send => {
            // 오른쪽 위로 나가는 화살표와 받침(보내기).
            painter.line_segment([c + v(-6.0, 6.0), c + v(6.0, -6.0)], s);
            painter.add(egui::Shape::line(vec![c + v(-0.5, -6.5), c + v(6.5, -6.5), c + v(6.5, 0.5)], s));
            painter.line_segment([c + v(-8.0, 8.0), c + v(2.0, 8.0)], s);
        }
        NavItem::Activity => {
            // 위아래 화살표 한 쌍(보냄·받음).
            painter.line_segment([c + v(-4.0, 7.0), c + v(-4.0, -6.0)], s);
            painter.add(egui::Shape::line(vec![c + v(-7.5, -2.5), c + v(-4.0, -6.5), c + v(-0.5, -2.5)], s));
            painter.line_segment([c + v(4.0, -7.0), c + v(4.0, 6.0)], s);
            painter.add(egui::Shape::line(vec![c + v(0.5, 2.5), c + v(4.0, 6.5), c + v(7.5, 2.5)], s));
        }
        NavItem::Devices => {
            painter.rect_stroke(egui::Rect::from_center_size(c + v(-2.0, -1.5), v(13.0, 9.0)), egui::CornerRadius::same(1), s, egui::StrokeKind::Middle);
            painter.line_segment([c + v(-9.5, 6.0), c + v(5.5, 6.0)], s);
            painter.rect_stroke(egui::Rect::from_center_size(c + v(6.5, 2.0), v(5.0, 9.0)), egui::CornerRadius::same(1), s, egui::StrokeKind::Middle);
        }
        NavItem::Settings => {
            for (y, knob) in [(-5.0, 3.0), (0.0, -3.5), (5.0, 1.0)] {
                painter.line_segment([c + v(-8.0, y), c + v(8.0, y)], s);
                painter.circle_filled(c + v(knob, y), 2.6, color);
            }
        }
    }
}

/// 입력 칸의 안내 글자(감사 5.6) — 입력한 값처럼 보이지 않게 흐리고 기울인다.
pub fn hint(t: &Tokens, text: impl Into<String>) -> RichText {
    RichText::new(text.into()).italics().color(t.text.tertiary.gamma_multiply(0.6))
}

/// 놓을 자리(감사 5.8) — 점선 테두리 영역 + 한 줄 문장.
pub fn drop_zone(ui: &mut egui::Ui, t: &Tokens, text: &str) {
    let (rect, _) = ui.allocate_exact_size(egui::vec2(ui.available_width(), 72.0), egui::Sense::hover());
    let painter = ui.painter();
    let stroke = Stroke::new(1.2, t.border.active);
    let r = rect.shrink(1.0);
    for (a, b) in [(r.left_top(), r.right_top()), (r.right_top(), r.right_bottom()), (r.right_bottom(), r.left_bottom()), (r.left_bottom(), r.left_top())] {
        painter.add(egui::Shape::dashed_line(&[a, b], stroke, 6.0, 5.0));
    }
    painter.text(rect.center(), egui::Align2::CENTER_CENTER, text, egui::FontId::proportional(14.0), t.text.secondary);
}
