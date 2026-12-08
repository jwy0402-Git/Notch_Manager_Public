//! 한글 글꼴 — egui 기본 글꼴에는 한글이 없어 그대로면 네모로 보인다. 시스템 글꼴을 찾아 앞쪽 대체 글꼴로 넣는다.

use eframe::egui;

fn candidates() -> Vec<std::path::PathBuf> {
    let mut list = vec![];
    if cfg!(windows) {
        let windir = std::env::var("WINDIR").unwrap_or_else(|_| "C:\\Windows".into());
        list.push(std::path::PathBuf::from(&windir).join("Fonts").join("malgun.ttf")); // 맑은 고딕(Windows 10/11 기본)
        list.push(std::path::PathBuf::from(&windir).join("Fonts").join("gulim.ttc"));
    } else {
        list.push("/System/Library/Fonts/AppleSDGothicNeo.ttc".into());
        list.push("/System/Library/Fonts/Supplemental/AppleGothic.ttf".into());
        list.push("/usr/share/fonts/truetype/nanum/NanumGothic.ttf".into());
    }
    list
}

/// 찾은 글꼴 경로(없으면 None — 로그에 남긴다).
pub fn install(ctx: &egui::Context) -> Option<std::path::PathBuf> {
    let path = candidates().into_iter().find(|p| p.exists());
    let Some(path) = path else {
        log::warn!("Korean font not found — Hangul may render as boxes");
        return None;
    };
    let Ok(bytes) = std::fs::read(&path) else { return None };
    let mut fonts = egui::FontDefinitions::default();
    fonts.font_data.insert("korean".into(), egui::FontData::from_owned(bytes).into());
    for family in [egui::FontFamily::Proportional, egui::FontFamily::Monospace] {
        fonts.families.entry(family).or_default().insert(1, "korean".into());
    }
    ctx.set_fonts(fonts);
    Some(path)
}
