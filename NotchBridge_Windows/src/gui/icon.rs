//! 트레이·창 아이콘 — 파일 없이 그린다(RGBA). 상태별 색: 연결됨(초록) · 전송 중(파랑) · 연결 없음(회색).

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Tone {
    Connected,
    Transferring,
    Idle,
    Attention,
}

impl Tone {
    fn rgb(self) -> [u8; 3] {
        match self {
            Tone::Connected => [52, 199, 89],
            Tone::Transferring => [10, 132, 255],
            Tone::Idle => [142, 142, 147],
            Tone::Attention => [255, 159, 10],
        }
    }
}

/// 둥근 원판 위에 흰 "다리" 무늬(두 기둥과 아치) — `size`×`size` RGBA.
pub fn rgba(size: u32, tone: Tone) -> Vec<u8> {
    let [r, g, b] = tone.rgb();
    let s = size as f32;
    let mut out = vec![0u8; (size * size * 4) as usize];
    for y in 0..size {
        for x in 0..size {
            let (fx, fy) = (x as f32 + 0.5, y as f32 + 0.5);
            let (cx, cy) = (s / 2.0, s / 2.0);
            let d = ((fx - cx).powi(2) + (fy - cy).powi(2)).sqrt();
            let radius = s * 0.47;
            let alpha = (radius - d + 0.5).clamp(0.0, 1.0);
            if alpha <= 0.0 {
                continue;
            }
            // 아치: 중심(cx, 0.78s), 반지름 0.30s, 두께 0.07s / 기둥: x = 0.30s, 0.70s
            let ad = ((fx - cx).powi(2) + (fy - s * 0.78).powi(2)).sqrt();
            let arch = (ad - s * 0.30).abs() < s * 0.055 && fy < s * 0.78;
            let pillar = ((fx - s * 0.30).abs() < s * 0.05 || (fx - s * 0.70).abs() < s * 0.05) && fy > s * 0.35 && fy < s * 0.80;
            let deck = (fy - s * 0.60).abs() < s * 0.04 && fx > s * 0.18 && fx < s * 0.82;
            let white = arch || pillar || deck;
            let i = ((y * size + x) * 4) as usize;
            let (pr, pg, pb) = if white { (255, 255, 255) } else { (r, g, b) };
            out[i] = pr;
            out[i + 1] = pg;
            out[i + 2] = pb;
            out[i + 3] = (alpha * 255.0) as u8;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn draws_opaque_center_and_transparent_corner() {
        let px = rgba(32, Tone::Connected);
        assert_eq!(px.len(), 32 * 32 * 4);
        assert_eq!(px[3], 0, "corner transparent");
        let center = ((16 * 32 + 16) * 4) as usize;
        assert_eq!(px[center + 3], 255);
    }
}
