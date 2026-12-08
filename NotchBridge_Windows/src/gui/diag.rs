//! 창 좌표 진단(v0.1.3 B13 실기 수리 7 — 진단 단계).
//!
//! 실기(2026-11-26): 처음 켰을 때는 정상인데 파일을 몇 번 주고받으면 버튼 위에서는 반응이 없고 그 아래에서 반응한다(앱을 다시 켜면 정상).
//! 원인을 코드만으로 확정할 수 없어(PC 환경에서만, 간헐적) 증거를 모은다. 고치는 코드는 아니다.
//!
//! - 늘 켜짐: 창 모양(화면 영역·안쪽/바깥 영역·배율·확대율)과 패널 영역이 바뀔 때마다 `window.log`에 한 줄. 이름·주소 같은 내용은 쓰지 않는다.
//! - Ctrl+Shift+D로 켜고 끄는 표시: egui가 아는 커서 위치에 십자(실제 커서와 어긋나면 입력 좌표 문제, 겹치는데 버튼이 반응하지 않으면 배치·판정 문제),
//!   egui가 지금 그 자리에서 누를 위젯의 판정 영역(하늘색)과 커서가 걸친 위젯들(노란색), 누를 때마다 그 자리·맨 위 레이어·누를 위젯 영역을 기록.
//!   (egui의 디버그 테두리 옵션은 디버그 빌드에만 있어 배포 빌드에서는 판정 결과를 직접 그린다.)

use std::time::{Duration, Instant};

use eframe::egui::{self, Color32, Pos2, Rect, Stroke};

/// 셸이 프레임마다 채우는 패널 영역(진단용).
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct Panels {
    pub top: Option<Rect>,
    pub central: Option<Rect>,
    /// ScrollArea가 실제로 그리는 오프셋(범위를 넘을 수 있다).
    pub scroll_y: f32,
    /// 범위를 넘은 정도(고무줄 스크롤 중에만 0이 아니어야 한다).
    pub overscroll_y: f32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
struct Geometry {
    screen: Rect,
    inner: Option<Rect>,
    outer: Option<Rect>,
    ppp: f32,
    native: Option<f32>,
    zoom: f32,
}

#[derive(Default)]
pub struct Diag {
    pub enabled: bool,
    pub panels: Panels,
    last_geometry: Option<Geometry>,
    last_panels: Option<Panels>,
    last_move_log: Option<Instant>,
}

fn round(r: Rect) -> Rect {
    Rect::from_min_max(Pos2::new(r.min.x.round(), r.min.y.round()), Pos2::new(r.max.x.round(), r.max.y.round()))
}

fn fmt(r: Option<Rect>) -> String {
    r.map(|r| format!("{:.0},{:.0} {:.0}x{:.0}", r.min.x, r.min.y, r.width(), r.height())).unwrap_or_else(|| "-".into())
}

impl Diag {
    /// 프레임마다(그리기 전) — 단축키, 디버그 표시, 창 모양 기록.
    pub fn begin(&mut self, ctx: &egui::Context) {
        if ctx.input_mut(|i| i.consume_key(egui::Modifiers::CTRL | egui::Modifiers::SHIFT, egui::Key::D)) {
            self.enabled = !self.enabled;
            log::info!("[diag] window diagnostics {}", if self.enabled { "on" } else { "off" });
        }
        let enabled = self.enabled;
        // 확대율은 입력 잠금 밖에서 읽는다(안에서 읽으면 같은 문맥 잠금이 겹쳐 멈춘다 — 시험에서 잡힘).
        let zoom = (ctx.zoom_factor() * 100.0).round() / 100.0;
        let geometry = ctx.input(|i| Geometry {
            screen: round(i.content_rect()),
            inner: i.viewport().inner_rect.map(round),
            outer: i.viewport().outer_rect.map(round),
            ppp: (i.pixels_per_point() * 100.0).round() / 100.0,
            native: i.viewport().native_pixels_per_point.map(|p| (p * 100.0).round() / 100.0),
            zoom,
        });
        if let Some(last) = self.last_geometry
            && last != geometry
        {
            // 창을 끌어 옮길 때(바깥 위치만 바뀜)는 1초에 한 줄만.
            let moved_only = Geometry { outer: last.outer, ..geometry } == last;
            let now = Instant::now();
            if !moved_only || self.last_move_log.is_none_or(|t| now.duration_since(t) >= Duration::from_secs(1)) {
                self.last_move_log = Some(now);
                log::info!(
                    "[diag] window screen {} inner {} outer {} ppp {} native {:?} zoom {}",
                    fmt(Some(geometry.screen)),
                    fmt(geometry.inner),
                    fmt(geometry.outer),
                    geometry.ppp,
                    geometry.native,
                    geometry.zoom
                );
            }
        } else if self.last_geometry.is_none() {
            log::info!("[diag] window start screen {} inner {} ppp {} native {:?} zoom {}", fmt(Some(geometry.screen)), fmt(geometry.inner), geometry.ppp, geometry.native, geometry.zoom);
        }
        self.last_geometry = Some(geometry);
        if enabled && let Some(pos) = ctx.input(|i| if i.pointer.primary_pressed() { i.pointer.interact_pos() } else { None }) {
            let target = ctx.viewport(|vp| vp.hits.click.map(|w| (w.interact_rect, w.layer_id)));
            log::info!(
                "[diag] press at {:.0},{:.0} top layer {:?} click target {}",
                pos.x,
                pos.y,
                ctx.layer_id_at(pos),
                target.map(|(r, layer)| format!("{} {:?}", fmt(Some(r)), layer.order)).unwrap_or_else(|| "none".into())
            );
        }
    }

    /// 프레임마다(그린 뒤) — 패널 영역 기록, 켜져 있으면 커서 십자와 요약.
    pub fn end(&mut self, ctx: &egui::Context) {
        let panels = Panels {
            top: self.panels.top.map(round),
            central: self.panels.central.map(round),
            scroll_y: self.panels.scroll_y.round(),
            overscroll_y: self.panels.overscroll_y.round(),
        };
        if self.last_panels != Some(panels) {
            // 스크롤은 사용자가 굴릴 때마다 바뀐다 — 진단을 켰을 때만 스크롤 변화도 남긴다.
            // 범위를 넘은 스크롤이 남아 있으면(고무줄이 멈춤) 늘 남긴다 — 보이는 자리와 누르는 자리가 어긋나는 후보다.
            let layout_changed = self.last_panels.is_none_or(|p| p.top != panels.top || p.central != panels.central || (p.overscroll_y != 0.0) != (panels.overscroll_y != 0.0));
            if layout_changed || self.enabled {
                log::info!("[diag] panels top {} central {} scroll {} overscroll {}", fmt(panels.top), fmt(panels.central), panels.scroll_y, panels.overscroll_y);
            }
            self.last_panels = Some(panels);
        }
        if !self.enabled {
            return;
        }
        let painter = ctx.layer_painter(egui::LayerId::new(egui::Order::Debug, egui::Id::unique("notchbridge-diag")));
        let color = Color32::from_rgb(255, 64, 160);
        // egui가 지금 커서 자리에서 누를 위젯(하늘색)과 커서가 걸친 위젯들(노란색) — 보이는 버튼과 겹치지 않으면 판정이 어긋난 것이다.
        let (click, contains) = ctx.viewport(|vp| (vp.hits.click.map(|w| w.interact_rect), vp.hits.contains_pointer.iter().map(|w| w.interact_rect).collect::<Vec<_>>()));
        for r in contains {
            painter.rect_stroke(r, 2.0, Stroke::new(1.0, Color32::from_rgb(255, 210, 60)), egui::StrokeKind::Outside);
        }
        if let Some(r) = click {
            painter.rect_stroke(r, 2.0, Stroke::new(2.0, Color32::from_rgb(60, 200, 255)), egui::StrokeKind::Outside);
        }
        if let Some(pos) = ctx.input(|i| i.pointer.latest_pos()) {
            painter.circle_stroke(pos, 7.0, Stroke::new(1.5, color));
            painter.line_segment([pos - egui::vec2(12.0, 0.0), pos + egui::vec2(12.0, 0.0)], Stroke::new(1.0, color));
            painter.line_segment([pos - egui::vec2(0.0, 12.0), pos + egui::vec2(0.0, 12.0)], Stroke::new(1.0, color));
            painter.text(pos + egui::vec2(10.0, 10.0), egui::Align2::LEFT_TOP, format!("egui {:.0},{:.0}", pos.x, pos.y), egui::FontId::monospace(11.0), color);
        }
        if let Some(g) = self.last_geometry {
            let text = format!(
                "진단(Ctrl+Shift+D로 끔) · 화면 {} · 안쪽 {} · 배율 {} · 확대 {} · 상단 패널 {} · 스크롤 {} · 범위 넘음 {}",
                fmt(Some(g.screen)),
                fmt(g.inner),
                g.ppp,
                g.zoom,
                fmt(panels.top),
                panels.scroll_y,
                panels.overscroll_y
            );
            let at = g.screen.left_bottom() + egui::vec2(8.0, -22.0);
            let galley = painter.layout_no_wrap(text, egui::FontId::monospace(11.0), Color32::WHITE);
            painter.rect_filled(Rect::from_min_size(at - egui::vec2(4.0, 2.0), galley.size() + egui::vec2(8.0, 4.0)), 3.0, Color32::from_black_alpha(200));
            painter.galley(at, galley, Color32::WHITE);
        }
    }
}
