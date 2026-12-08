//! Sculpted Glass 디자인 토큰(v0.1.3 B8, 지시서 §5.3) — 밝은 서리 유리 · 어두운 스모크 유리 · 고대비.
//! 창 본문은 불투명하게 그린다(스왑체인 투명 없음). "유리"는 배경 위에 겹친 반투명 면과 가장자리 빛으로 만든다.
//! 고대비와 OpenGL 대체 렌더러는 완전히 불투명한 토큰만 쓴다(`opaque`).

use eframe::egui::{self, Color32, CornerRadius, Margin, Stroke};
use notchbridge_windows::dashboard::Tone;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Surface {
    /// Level 0 — 창 배경.
    pub background: Color32,
    /// Level 1 — 사이드바·탐색.
    pub base: Color32,
    pub glass_subtle: Color32,
    /// Level 2 — 기기 카드·수신 상태·현재 전송.
    pub glass_functional: Color32,
    /// Level 3 — 고른 기기·수신 승인·활성 작업.
    pub glass_active: Color32,
    /// Level 4 — 확인 창·끌어 놓기 안내.
    pub glass_overlay: Color32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Border {
    pub subtle: Color32,
    pub active: Color32,
    pub focus: Color32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TextTokens {
    pub primary: Color32,
    pub secondary: Color32,
    pub tertiary: Color32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Action {
    /// 주 동작(보내기·받기) — 채운 버튼.
    pub primary: Color32,
    /// 주 동작 버튼 위의 글자.
    pub on_primary: Color32,
    /// 보조 동작 — 옅은 면.
    pub secondary: Color32,
    /// 지우기·해제 — 테두리와 글자만(주 동작과 같은 강조를 주지 않는다).
    pub destructive: Color32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Status {
    pub ready: Color32,
    pub connected: Color32,
    pub trusted: Color32,
    pub pending: Color32,
    pub transferring: Color32,
    pub completed: Color32,
    pub failed: Color32,
    /// 방향 색(v0.1.3 B11, 감사 3.1) — 상태 색과 겹치지 않는다. 화살표 아이콘·문장과 함께 쓴다.
    pub sending: Color32,
    pub receiving: Color32,
    /// 끝난 결과(완료·취소) — 연결됨보다 조용하게(감사 4.2).
    pub done: Color32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Spacing {
    pub xs: f32,
    pub sm: f32,
    pub md: f32,
    pub lg: f32,
    pub xl: f32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Radius {
    pub small: u8,
    pub medium: u8,
    pub large: u8,
}

/// 전환 시간(초).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Motion {
    pub fast: f32,
    pub normal: f32,
    pub reduced: f32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Glass {
    Subtle,
    Functional,
    Active,
    Overlay,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Tokens {
    pub surface: Surface,
    pub border: Border,
    pub text: TextTokens,
    pub action: Action,
    pub status: Status,
    pub spacing: Spacing,
    pub radius: Radius,
    pub motion: Motion,
    /// 유리 면 위쪽 가장자리의 옅은 빛(고대비는 없음).
    pub highlight: Color32,
    pub dark: bool,
    pub high_contrast: bool,
    /// 시스템이 애니메이션을 껐거나 고대비 — `motion.reduced`를 쓴다.
    pub reduce_motion: bool,
}

const SPACING: Spacing = Spacing { xs: 4.0, sm: 8.0, md: 12.0, lg: 16.0, xl: 24.0 };
const RADIUS: Radius = Radius { small: 6, medium: 10, large: 14 };
const MOTION: Motion = Motion { fast: 0.08, normal: 0.16, reduced: 0.0 };

const fn rgb(hex: u32) -> Color32 {
    Color32::from_rgb((hex >> 16) as u8, (hex >> 8) as u8, hex as u8)
}

fn rgba(hex: u32, alpha: u8) -> Color32 {
    Color32::from_rgba_unmultiplied((hex >> 16) as u8, (hex >> 8) as u8, hex as u8, alpha)
}

/// `top`을 불투명한 `under` 위에 겹친 색(불투명).
pub fn over(top: Color32, under: Color32) -> Color32 {
    let [r, g, b, a] = top.to_srgba_unmultiplied();
    let [ur, ug, ub, _] = under.to_srgba_unmultiplied();
    let mix = |t: u8, u: u8| ((t as f32 * a as f32 + u as f32 * (255.0 - a as f32)) / 255.0).round() as u8;
    Color32::from_rgb(mix(r, ur), mix(g, ug), mix(b, ub))
}

impl Tokens {
    /// 밝은 서리 유리.
    pub fn light() -> Self {
        Self {
            surface: Surface {
                background: rgb(0xE8EDF4),
                base: rgb(0xF1F4F9),
                glass_subtle: rgba(0xFFFFFF, 120),
                glass_functional: rgba(0xFFFFFF, 200),
                glass_active: rgba(0xD6E6FC, 240),
                glass_overlay: rgba(0xFFFFFF, 246),
            },
            border: Border { subtle: rgba(0x1B2A44, 46), active: rgba(0x1E63C8, 190), focus: rgb(0x0B57D0) },
            text: TextTokens { primary: rgb(0x121924), secondary: rgb(0x3A4556), tertiary: rgb(0x525E6F) },
            action: Action { primary: rgb(0x1A5BBD), on_primary: rgb(0xFFFFFF), secondary: rgba(0x1B2A44, 20), destructive: rgb(0xA8261D) },
            status: Status {
                ready: rgb(0x465264),
                connected: rgb(0x136A2B),
                trusted: rgb(0x1A5BBD),
                pending: rgb(0x7D4A00),
                transferring: rgb(0x0C5AA8),
                completed: rgb(0x136A2B),
                failed: rgb(0xA8261D),
                sending: rgb(0x6A3FB5),
                receiving: rgb(0x0E6F78),
                done: rgb(0x525E6F),
            },
            spacing: SPACING,
            radius: RADIUS,
            motion: MOTION,
            highlight: rgba(0xFFFFFF, 190),
            dark: false,
            high_contrast: false,
            reduce_motion: false,
        }
    }

    /// 어두운 스모크 유리.
    pub fn dark() -> Self {
        Self {
            surface: Surface {
                background: rgb(0x0E1217),
                base: rgb(0x141920),
                glass_subtle: rgba(0xFFFFFF, 9),
                glass_functional: rgba(0xFFFFFF, 18),
                glass_active: rgba(0x4C8DF6, 56),
                glass_overlay: rgba(0x232B37, 246),
            },
            border: Border { subtle: rgba(0xFFFFFF, 34), active: rgba(0x8AB4F8, 190), focus: rgb(0x8AB4F8) },
            text: TextTokens { primary: rgb(0xF2F5F9), secondary: rgb(0xC5CDD9), tertiary: rgb(0xA3ADBC) },
            action: Action { primary: rgb(0x8AB4F8), on_primary: rgb(0x0A1A33), secondary: rgba(0xFFFFFF, 22), destructive: rgb(0xFF9A8F) },
            status: Status {
                ready: rgb(0xB3BDCB),
                connected: rgb(0x6DD58C),
                trusted: rgb(0x8AB4F8),
                pending: rgb(0xFFB95C),
                transferring: rgb(0x86C0FF),
                completed: rgb(0x6DD58C),
                failed: rgb(0xFF9A8F),
                sending: rgb(0xC5A8FF),
                receiving: rgb(0x6FD6DD),
                done: rgb(0xA3ADBC),
            },
            spacing: SPACING,
            radius: RADIUS,
            motion: MOTION,
            highlight: rgba(0xFFFFFF, 26),
            dark: true,
            high_contrast: false,
            reduce_motion: false,
        }
    }

    /// 고대비 — 모든 면이 불투명하고, 구분은 테두리로 한다.
    pub fn high_contrast() -> Self {
        Self {
            surface: Surface {
                background: rgb(0x000000),
                base: rgb(0x000000),
                glass_subtle: rgb(0x000000),
                glass_functional: rgb(0x000000),
                glass_active: rgb(0x00264D),
                glass_overlay: rgb(0x000000),
            },
            border: Border { subtle: rgb(0xFFFFFF), active: rgb(0xFFFF00), focus: rgb(0x1AEBFF) },
            text: TextTokens { primary: rgb(0xFFFFFF), secondary: rgb(0xFFFFFF), tertiary: rgb(0xE6E6E6) },
            action: Action { primary: rgb(0x1AEBFF), on_primary: rgb(0x000000), secondary: rgb(0x000000), destructive: rgb(0xFF8080) },
            status: Status {
                ready: rgb(0xFFFFFF),
                connected: rgb(0x3FF23F),
                trusted: rgb(0x1AEBFF),
                pending: rgb(0xFFFF00),
                transferring: rgb(0x1AEBFF),
                completed: rgb(0x3FF23F),
                failed: rgb(0xFF8080),
                sending: rgb(0xFF9BFF),
                receiving: rgb(0x1AEBFF),
                done: rgb(0xFFFFFF),
            },
            spacing: SPACING,
            radius: RADIUS,
            motion: MOTION,
            highlight: rgb(0x000000),
            dark: true,
            high_contrast: true,
            reduce_motion: true,
        }
    }

    /// 반투명 면을 배경에 미리 겹쳐 완전히 불투명하게(시스템 배경 효과가 없거나 OpenGL 대체 렌더러).
    pub fn opaque(mut self) -> Self {
        let bg = self.surface.background;
        let s = &mut self.surface;
        for c in [&mut s.glass_subtle, &mut s.glass_functional, &mut s.glass_active, &mut s.glass_overlay] {
            *c = over(*c, bg);
        }
        for c in [&mut self.border.subtle, &mut self.border.active, &mut self.action.secondary, &mut self.highlight] {
            *c = over(*c, bg);
        }
        self
    }

    /// 지금 쓸 토큰: 고대비가 먼저, 그다음 밝기. `opaque`: 반투명 면을 쓰지 않는다.
    pub fn pick(dark: bool, high_contrast: bool, opaque: bool, reduce_motion: bool) -> Self {
        let mut t = match (high_contrast, dark) {
            (true, _) => Self::high_contrast(),
            (false, true) => Self::dark(),
            (false, false) => Self::light(),
        };
        if opaque {
            t = t.opaque();
        }
        t.reduce_motion |= reduce_motion;
        t
    }

    pub fn glass(&self, level: Glass) -> Color32 {
        match level {
            Glass::Subtle => self.surface.glass_subtle,
            Glass::Functional => self.surface.glass_functional,
            Glass::Active => self.surface.glass_active,
            Glass::Overlay => self.surface.glass_overlay,
        }
    }

    /// 유리 면 틀(채움·테두리·모서리·안쪽 여백). 고대비에서는 테두리를 굵게 한다.
    pub fn glass_frame(&self, level: Glass) -> egui::Frame {
        let (border, radius) = match level {
            Glass::Active => (self.border.active, self.radius.medium),
            Glass::Overlay => (self.border.subtle, self.radius.large),
            _ => (self.border.subtle, self.radius.medium),
        };
        let width = if self.high_contrast && level == Glass::Active { 2.0 } else { 1.0 };
        egui::Frame::new().fill(self.glass(level)).stroke(Stroke::new(width, border)).corner_radius(CornerRadius::same(radius)).inner_margin(Margin::same(self.spacing.md as i8))
    }

    pub fn tone(&self, tone: Tone) -> Color32 {
        match tone {
            Tone::Good => self.status.connected,
            Tone::Warn => self.status.pending,
            Tone::Bad => self.status.failed,
            Tone::Neutral => self.text.secondary,
        }
    }

    /// 상태 위계의 색(v0.1.3 B11). 끝난 결과는 조용한 색이다.
    pub fn level(&self, level: notchbridge_windows::activity::Level) -> Color32 {
        use notchbridge_windows::activity::Level;
        match level {
            Level::Progress => self.status.transferring,
            Level::Action => self.status.pending,
            Level::Problem => self.status.failed,
            Level::Done => self.status.done,
        }
    }

    pub fn direction(&self, direction: notchbridge_windows::activity::Direction) -> Color32 {
        match direction {
            notchbridge_windows::activity::Direction::Send => self.status.sending,
            notchbridge_windows::activity::Direction::Receive => self.status.receiving,
        }
    }

    pub fn animation_time(&self) -> f32 {
        if self.reduce_motion { self.motion.reduced } else { self.motion.fast }
    }

    /// 고른 항목(사이드바·탭)의 면.
    pub fn selection_fill(&self) -> Color32 {
        if self.high_contrast { self.action.primary } else { over(self.surface.glass_active, self.surface.background) }
    }

    /// 고른 항목 위의 글자.
    pub fn on_selection(&self) -> Color32 {
        if self.high_contrast { self.action.on_primary } else { self.text.primary }
    }
}

/// 토큰을 egui 스타일로 옮긴다(밝은·어두운 스타일 둘 다 — 고른 토큰이 이미 밝기를 반영한다).
pub fn apply(ctx: &egui::Context, t: &Tokens) {
    ctx.all_styles_mut(|style| configure(style, t));
}

fn configure(style: &mut egui::Style, t: &Tokens) {
    use egui::{FontFamily, FontId, TextStyle};
    let mut v = if t.dark { egui::Visuals::dark() } else { egui::Visuals::light() };
    let small = CornerRadius::same(t.radius.small);
    v.panel_fill = t.surface.background;
    v.window_fill = over(t.surface.glass_overlay, t.surface.background);
    v.window_stroke = Stroke::new(1.0, t.border.subtle);
    v.window_corner_radius = CornerRadius::same(t.radius.large);
    v.extreme_bg_color = t.surface.base;
    v.faint_bg_color = t.surface.glass_subtle;
    v.code_bg_color = t.surface.glass_subtle;
    v.hyperlink_color = t.action.primary;
    v.warn_fg_color = t.status.pending;
    v.error_fg_color = t.status.failed;
    v.weak_text_color = Some(t.text.tertiary);
    v.selection.bg_fill = t.selection_fill();
    v.selection.stroke = Stroke::new(1.0, t.on_selection());
    let hover = if t.high_contrast { t.surface.glass_active } else { over(t.action.secondary, over(t.action.secondary, t.surface.background)) };
    let w = &mut v.widgets;
    w.noninteractive.bg_fill = t.surface.background;
    w.noninteractive.weak_bg_fill = t.surface.background;
    w.noninteractive.bg_stroke = Stroke::new(1.0, t.border.subtle);
    w.noninteractive.fg_stroke = Stroke::new(1.0, t.text.primary);
    for (widget, fill, border, border_width) in [
        (&mut w.inactive, t.action.secondary, t.border.subtle, 1.0),
        (&mut w.open, t.action.secondary, t.border.active, 1.0),
        (&mut w.hovered, hover, t.border.active, 1.0),
        (&mut w.active, t.surface.glass_active, t.border.focus, if t.high_contrast { 2.0 } else { 1.0 }),
    ] {
        widget.bg_fill = fill;
        widget.weak_bg_fill = fill;
        widget.bg_stroke = Stroke::new(border_width, border);
        widget.fg_stroke = Stroke::new(1.0, t.text.primary);
        widget.corner_radius = small;
    }
    w.noninteractive.corner_radius = small;
    style.visuals = v;
    style.animation_time = t.animation_time();
    style.spacing.item_spacing = egui::vec2(t.spacing.sm, t.spacing.sm);
    // 버튼 높이 32(감사 5.2 — Windows 권장 최소). 목록 안의 버튼도 같은 높이를 쓴다(`widgets::action`).
    style.spacing.button_padding = egui::vec2(t.spacing.md, 7.0);
    style.spacing.interact_size.y = 32.0;
    style.text_styles = [
        (TextStyle::Heading, FontId::new(20.0, FontFamily::Proportional)),
        (TextStyle::Body, FontId::new(14.0, FontFamily::Proportional)),
        (TextStyle::Button, FontId::new(14.0, FontFamily::Proportional)),
        (TextStyle::Small, FontId::new(12.0, FontFamily::Proportional)),
        (TextStyle::Monospace, FontId::new(13.0, FontFamily::Monospace)),
    ]
    .into();
}

#[cfg(test)]
mod tests {
    use super::*;

    fn luminance(c: Color32) -> f32 {
        let lin = |v: u8| {
            let s = v as f32 / 255.0;
            if s <= 0.04045 { s / 12.92 } else { ((s + 0.055) / 1.055).powf(2.4) }
        };
        let [r, g, b, _] = c.to_srgba_unmultiplied();
        0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// WCAG 2 명암비.
    fn contrast(a: Color32, b: Color32) -> f32 {
        let (la, lb) = (luminance(a), luminance(b));
        (la.max(lb) + 0.05) / (la.min(lb) + 0.05)
    }

    fn variants() -> Vec<(&'static str, Tokens)> {
        vec![
            ("light", Tokens::light()),
            ("dark", Tokens::dark()),
            ("high-contrast", Tokens::high_contrast()),
            ("light-opaque", Tokens::light().opaque()),
            ("dark-opaque", Tokens::dark().opaque()),
        ]
    }

    /// 글자가 놓이는 면(배경 위에 겹친 실제 색).
    fn surfaces(t: &Tokens) -> Vec<(&'static str, Color32)> {
        let bg = t.surface.background;
        vec![
            ("background", bg),
            ("base", t.surface.base),
            ("glass.subtle", over(t.surface.glass_subtle, bg)),
            ("glass.functional", over(t.surface.glass_functional, bg)),
            ("glass.active", over(t.surface.glass_active, bg)),
            ("glass.overlay", over(t.surface.glass_overlay, bg)),
        ]
    }

    #[test]
    fn text_and_status_colors_meet_wcag_aa_on_every_surface() {
        for (name, t) in variants() {
            let inks = [
                ("text.primary", t.text.primary),
                ("text.secondary", t.text.secondary),
                ("text.tertiary", t.text.tertiary),
                ("action.primary", t.action.primary),
                ("action.destructive", t.action.destructive),
                ("status.ready", t.status.ready),
                ("status.connected", t.status.connected),
                ("status.trusted", t.status.trusted),
                ("status.pending", t.status.pending),
                ("status.transferring", t.status.transferring),
                ("status.completed", t.status.completed),
                ("status.failed", t.status.failed),
            ];
            for (surface, bg) in surfaces(&t) {
                for (ink, color) in inks {
                    let ratio = contrast(color, bg);
                    assert!(ratio >= 4.5, "{name}: {ink} on {surface} = {ratio:.2} (< 4.5)");
                }
            }
            let ratio = contrast(t.action.on_primary, t.action.primary);
            assert!(ratio >= 4.5, "{name}: on_primary on action.primary = {ratio:.2}");
            let ratio = contrast(t.on_selection(), t.selection_fill());
            assert!(ratio >= 4.5, "{name}: selected item text = {ratio:.2}");
        }
    }

    #[test]
    fn high_contrast_and_opaque_tokens_have_no_transparency() {
        for (name, t) in [("high-contrast", Tokens::high_contrast()), ("light-opaque", Tokens::light().opaque()), ("dark-opaque", Tokens::dark().opaque()), ("picked", Tokens::pick(false, true, false, false))] {
            let s = t.surface;
            let all = [
                s.background, s.base, s.glass_subtle, s.glass_functional, s.glass_active, s.glass_overlay, t.border.subtle, t.border.active, t.border.focus, t.text.primary,
                t.text.secondary, t.text.tertiary, t.action.primary, t.action.on_primary, t.action.secondary, t.action.destructive, t.status.ready, t.status.connected,
                t.status.trusted, t.status.pending, t.status.transferring, t.status.completed, t.status.failed, t.highlight,
            ];
            for (i, c) in all.iter().enumerate() {
                assert_eq!(c.a(), 255, "{name}: token #{i} is not opaque");
            }
        }
        // 창 배경과 사이드바는 어느 토큰에서도 불투명하다(본문 뒤로 비치는 것이 없다).
        for (name, t) in variants() {
            assert_eq!((t.surface.background.a(), t.surface.base.a()), (255, 255), "{name}");
        }
    }

    #[test]
    fn high_contrast_separates_surfaces_with_borders_and_drops_motion() {
        let t = Tokens::high_contrast();
        assert!(t.high_contrast && t.reduce_motion);
        assert_eq!(t.animation_time(), 0.0);
        for border in [t.border.subtle, t.border.active, t.border.focus] {
            assert!(contrast(border, t.surface.background) >= 7.0);
        }
        assert!(contrast(t.text.primary, t.surface.background) >= 15.0);
        assert!(Tokens::pick(true, true, false, false).high_contrast, "high contrast wins over light/dark");
        assert!(Tokens::pick(false, false, false, true).reduce_motion);
        assert_eq!(Tokens::pick(false, false, false, true).animation_time(), 0.0);
    }

    /// 유리 단계가 서로 구분된다(고대비는 테두리로 구분하므로 활성 면만 확인).
    #[test]
    fn glass_levels_are_visually_distinct() {
        for (name, t) in [("light", Tokens::light()), ("dark", Tokens::dark())] {
            let bg = t.surface.background;
            let seen: Vec<Color32> = [Glass::Subtle, Glass::Functional, Glass::Active, Glass::Overlay].iter().map(|g| over(t.glass(*g), bg)).collect();
            for i in 0..seen.len() {
                assert_ne!(seen[i], bg, "{name}: level {i} equals the background");
                for j in i + 1..seen.len() {
                    assert_ne!(seen[i], seen[j], "{name}: levels {i} and {j} look the same");
                }
            }
        }
        let hc = Tokens::high_contrast();
        assert_ne!(hc.surface.glass_active, hc.surface.glass_functional);
        assert_ne!(hc.glass_frame(Glass::Active).stroke, hc.glass_frame(Glass::Functional).stroke);
    }

    #[test]
    fn apply_sets_both_egui_styles_from_the_tokens() {
        let ctx = egui::Context::default();
        let t = Tokens::dark();
        apply(&ctx, &t);
        for theme in [egui::Theme::Light, egui::Theme::Dark] {
            let style = ctx.style_of(theme);
            assert_eq!(style.visuals.panel_fill, t.surface.background);
            assert_eq!(style.visuals.widgets.noninteractive.fg_stroke.color, t.text.primary);
            assert_eq!(style.animation_time, t.motion.fast);
        }
    }
}
