//! 창 가장자리 빛(v0.1.3 B13) — 텍스트를 받거나, 보낸 글을 상대가 저장하면 창 테두리가 잠깐 빛난다.
//! 사용자 요청: 파일처럼 텍스트 송수신도 Notch Manager(노치 테두리)와 NotchBridge 화면에서 시각적으로 알린다 — Mac 노치 Glow와 같은 뜻의 색.
//! 표시 전용(누를 수 없음), 8초 뒤 사라진다(v0.1.3 B13 수리 — 사용자: 잘 안 띈다, 이전 2.4초·두께도 두 배). 빛나는 동안만 다시 그린다. 본문은 쓰지 않는다.

use std::collections::HashMap;
use std::time::{Duration, Instant};

use eframe::egui::{self, Color32, CornerRadius, Stroke};
use nb_localsend::message::MessageSummary;

pub const DURATION: Duration = Duration::from_millis(8000);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GlowKind {
    /// 텍스트를 받았다(보라).
    Received,
    /// 보낸 텍스트를 상대가 저장했다(하늘).
    Sent,
    /// 텍스트를 보내지 못했다(빨강).
    Failed,
}

impl GlowKind {
    /// 테두리를 따라 흐르는 그라데이션의 네 색(v0.1.3 B13 — 사용자: 단색이라 촌스럽다). Mac 노치 Glow의 같은 색 팔레트와 맞춘다.
    /// [기본 · 이웃 색 · 반대쪽 이웃 색 · 밝은 색]
    pub fn palette(self) -> [Color32; 4] {
        let c = |r: f32, g: f32, b: f32| Color32::from_rgb((r * 255.0) as u8, (g * 255.0) as u8, (b * 255.0) as u8);
        match self {
            GlowKind::Received => [c(0.62, 0.45, 1.00), c(0.90, 0.50, 0.95), c(0.42, 0.50, 1.00), c(0.86, 0.80, 1.00)],
            GlowKind::Sent => [c(0.20, 0.85, 0.95), c(0.45, 0.98, 0.85), c(0.40, 0.65, 1.00), c(0.80, 0.97, 1.00)],
            GlowKind::Failed => [c(1.00, 0.30, 0.30), c(1.00, 0.36, 0.62), c(1.00, 0.56, 0.30), c(1.00, 0.82, 0.82)],
        }
    }
}

/// 띠에 쓰는 네 색 — 기본·이웃·기본·반대쪽 이웃(밝은 색 제외).
pub fn band_colors(kind: GlowKind) -> [Color32; 4] {
    let p = kind.palette();
    [p[0], p[1], p[0], p[2]]
}

/// 둘레 위치 `x`(0…1, 넘으면 되돈다)의 색 — 네 색을 차례로 섞는다.
pub fn gradient(colors: &[Color32; 4], x: f32) -> Color32 {
    let x = x.rem_euclid(1.0) * 4.0;
    let i = (x.floor() as usize).min(3);
    let f = x - i as f32;
    let (a, b) = (colors[i], colors[(i + 1) % 4]);
    let mix = |p: u8, q: u8| (p as f32 + (q as f32 - p as f32) * f).round() as u8;
    Color32::from_rgb(mix(a.r(), b.r()), mix(a.g(), b.g()), mix(a.b(), b.b()))
}

/// 텍스트 기록이 바뀐 것 가운데 알릴 것(가장 중요한 하나) — `previous`가 없으면(처음 받은 상태) 기준만 잡는다.
pub fn message_event(previous: Option<&HashMap<String, String>>, current: &[MessageSummary]) -> Option<GlowKind> {
    let previous = previous?;
    let mut found: Option<GlowKind> = None;
    for m in current {
        let before = previous.get(&m.id).map(String::as_str);
        let kind = match (m.outgoing, m.state.as_str()) {
            (false, _) if before.is_none() => Some(GlowKind::Received),
            (true, "RECEIVED_AND_PERSISTED") if before != Some("RECEIVED_AND_PERSISTED") => Some(GlowKind::Sent),
            (true, "FAILED") if before.is_some_and(|b| b != "FAILED") => Some(GlowKind::Failed),
            _ => None,
        };
        // 실패가 가장 앞, 그다음 받음, 보냄.
        found = match (found, kind) {
            (Some(GlowKind::Failed), _) | (_, None) => found,
            (_, Some(GlowKind::Failed)) => Some(GlowKind::Failed),
            (Some(GlowKind::Received), _) => found,
            (_, k) => k,
        };
    }
    found
}

/// 기록의 상태 표(다음 비교용).
pub fn states(current: &[MessageSummary]) -> HashMap<String, String> {
    current.iter().map(|m| (m.id.clone(), m.state.clone())).collect()
}

/// 빛의 밝기(0…1): 빠르게 켜지고, 잠시 머물고, 천천히 사라진다.
pub fn level(elapsed: Duration) -> f32 {
    let p = elapsed.as_secs_f32() / DURATION.as_secs_f32();
    if p >= 1.0 {
        0.0
    } else if p < 0.04 {
        p / 0.04
    } else if p > 0.7 {
        (1.0 - p) / 0.3
    } else {
        1.0
    }
}

/// 창 가장자리에 그린다. 아직 빛나는 중이면 true(다시 그리기를 요청한다).
/// 은은한 빛(v0.1.3 B13 — 사용자: 단색이라 촌스럽다): 이웃 색 그라데이션이 둘레를 따라 천천히 흐르고, 안쪽으로 부드럽게 번지는
/// 넓은 빛 · 좁은 색 띠 · 가는 밝은 심 세 겹. 밝기는 아주 조금씩 숨 쉰다. `reduce_motion`이면 흐름·숨쉬기 없이 그대로.
pub fn paint(ctx: &egui::Context, kind: GlowKind, started: Instant, reduce_motion: bool) -> bool {
    let elapsed = started.elapsed();
    let level = level(elapsed);
    if level <= 0.0 {
        return false;
    }
    let t = elapsed.as_secs_f32();
    let (phase, shimmer) = if reduce_motion { (0.0, 1.0) } else { (t / 6.0, 0.86 + 0.14 * (t * std::f32::consts::TAU / 2.6).sin()) };
    let painter = ctx.layer_painter(egui::LayerId::new(egui::Order::Foreground, egui::Id::unique("notchbridge-edge-glow")));
    let rect = ctx.content_rect().shrink(1.0);
    let p = kind.palette();
    // 띠는 진한 색끼리만 섞는다(밝은 색이 섞이면 회색빛으로 탁해진다 — Mac 미리보기로 확인). 밝은 색은 심에만.
    let band = band_colors(kind);
    let mut mesh = egui::Mesh::default();
    // 넓게 번지는 빛, 좁은 색 띠.
    inner_glow(&mut mesh, rect, &band, phase, 40.0, 0.5 * level * shimmer);
    inner_glow(&mut mesh, rect, &band, phase, 9.0, 0.95 * level);
    painter.add(egui::Shape::mesh(mesh));
    // 가는 밝은 심.
    let a = (0.6 * level * shimmer * 255.0).round() as u8;
    painter.rect_stroke(rect, CornerRadius::same(8), Stroke::new(1.2, Color32::from_rgba_unmultiplied(p[3].r(), p[3].g(), p[3].b(), a)), egui::StrokeKind::Inside);
    ctx.request_repaint();
    true
}

/// 둘레(바깥 테두리)에서 안쪽으로 `depth`만큼 사라지는 빛 띠 — 바깥 꼭짓점은 그라데이션 색(`alpha`), 안쪽은 투명.
fn inner_glow(mesh: &mut egui::Mesh, rect: egui::Rect, colors: &[Color32; 4], phase: f32, depth: f32, alpha: f32) {
    let perimeter = 2.0 * (rect.width() + rect.height());
    if perimeter <= 0.0 {
        return;
    }
    let edges = [
        (rect.left_top(), rect.right_top(), egui::vec2(0.0, 1.0)),
        (rect.right_top(), rect.right_bottom(), egui::vec2(-1.0, 0.0)),
        (rect.right_bottom(), rect.left_bottom(), egui::vec2(0.0, -1.0)),
        (rect.left_bottom(), rect.left_top(), egui::vec2(1.0, 0.0)),
    ];
    let a = (alpha.clamp(0.0, 1.0) * 255.0).round() as u8;
    let mut walked = 0.0;
    for (from, to, inward) in edges {
        let length = from.distance(to);
        let steps = ((length / 24.0).ceil() as usize).max(1);
        let base = mesh.vertices.len() as u32;
        for k in 0..=steps {
            let f = k as f32 / steps as f32;
            let p = from + (to - from) * f;
            let c = gradient(colors, (walked + length * f) / perimeter + phase);
            mesh.colored_vertex(p, Color32::from_rgba_unmultiplied(c.r(), c.g(), c.b(), a));
            mesh.colored_vertex(p + inward * depth, Color32::TRANSPARENT);
        }
        for k in 0..steps as u32 {
            let (o0, i0, o1, i1) = (base + 2 * k, base + 2 * k + 1, base + 2 * k + 2, base + 2 * k + 3);
            mesh.add_triangle(o0, i0, o1);
            mesh.add_triangle(i0, i1, o1);
        }
        walked += length;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn m(id: &str, outgoing: bool, state: &str) -> MessageSummary {
        MessageSummary {
            id: id.into(),
            outgoing,
            peer_fingerprint: "AA".into(),
            peer_alias: "MacBook Pro".into(),
            title: None,
            preview: String::new(),
            bytes: 1,
            lines: 1,
            state: state.into(),
            error: None,
            route: None,
            at: 0,
        }
    }

    #[test]
    fn only_real_transitions_light_the_edge() {
        let old = vec![m("old", false, "RECEIVED")];
        assert_eq!(message_event(None, &old), None, "the first list is the baseline");
        let mut before = states(&old);
        assert_eq!(message_event(Some(&before), &old), None);
        let now = vec![m("old", false, "RECEIVED"), m("new", false, "RECEIVED")];
        assert_eq!(message_event(Some(&before), &now), Some(GlowKind::Received));
        before = states(&now);
        let sending = vec![m("old", false, "RECEIVED"), m("out", true, "SENDING")];
        assert_eq!(message_event(Some(&before), &sending), None, "sending is not announced");
        before = states(&sending);
        let acked = vec![m("old", false, "RECEIVED"), m("out", true, "RECEIVED_AND_PERSISTED")];
        assert_eq!(message_event(Some(&before), &acked), Some(GlowKind::Sent));
        before = states(&acked);
        assert_eq!(message_event(Some(&before), &acked), None, "no repeat");
        let failed = vec![m("x", true, "CONNECTING")];
        let b = states(&failed);
        assert_eq!(message_event(Some(&b), &[m("x", true, "FAILED")]), Some(GlowKind::Failed));
        assert_eq!(message_event(Some(&HashMap::new()), &[m("y", true, "FAILED")]), None, "an old failure is not news");
    }

    #[test]
    fn the_gradient_walks_the_four_palette_colors_and_wraps() {
        let p = GlowKind::Received.palette();
        assert_eq!(gradient(&p, 0.0), p[0]);
        assert_eq!(gradient(&p, 0.25), p[1]);
        assert_eq!(gradient(&p, 1.0), p[0], "wraps around the perimeter");
        assert_eq!(gradient(&p, -0.25), p[3]);
        let mid = gradient(&p, 0.125);
        assert!(mid != p[0] && mid != p[1], "blends between neighbours");
        assert_ne!(GlowKind::Sent.palette()[0], GlowKind::Received.palette()[0]);
        assert!(!band_colors(GlowKind::Received).contains(&p[3]), "the light colour is kept for the core only");
    }

    #[test]
    fn the_glow_fades_out_within_its_duration() {
        assert_eq!(DURATION, Duration::from_secs(8), "about 3x the old 2.4 s");
        assert!(level(Duration::from_millis(0)) < 0.1);
        assert_eq!(level(Duration::from_millis(500)), 1.0);
        assert_eq!(level(Duration::from_millis(5500)), 1.0, "bright for the first 70%");
        assert!(level(Duration::from_millis(7600)) < 0.2);
        assert_eq!(level(DURATION), 0.0);
    }
}
