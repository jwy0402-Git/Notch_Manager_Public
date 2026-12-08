//! NotchBridge for Windows — 코어(트레이·창과 분리, macOS에서도 컴파일·시험 가능).

/// 릴리스 빌드 번호(앱 타깃 CURRENT_PROJECT_VERSION과 같은 값, build.rs가 넣는다). "0" = 개발 빌드.
pub const RELEASE_BUILD: &str = env!("NOTCHBRIDGE_BUILD");

/// 만든 시각(월일-시분, build.rs) — 같은 버전·빌드 번호의 시험 후보를 가려낸다.
pub const BUILD_STAMP: &str = env!("NOTCHBRIDGE_STAMP");

/// 화면·로그 표기(v0.1.3 B5): "v0.1.3 (Build 5)" — 빌드 번호를 모르는 개발 빌드는 "v0.1.3 (개발 빌드)".
pub fn version_label() -> String {
    match RELEASE_BUILD {
        "0" | "" => format!("v{} (개발 빌드)", env!("CARGO_PKG_VERSION")),
        b => format!("v{} (Build {b})", env!("CARGO_PKG_VERSION")),
    }
}

pub mod agent;
pub mod core;
pub mod dashboard;
pub mod deck;
pub mod display;
pub mod vdd;
pub mod usb;
pub mod display_state;
pub mod enroll;
pub mod history_select;
pub mod ipc;
pub mod logfile;
pub mod platform;
pub mod presence;
pub mod release_notes;
pub mod selftest;
pub mod store;
pub mod trash;
pub mod view;
pub mod activity;
pub mod window_guard;

#[cfg(test)]
mod tests {
    /// 화면의 빌드 번호 = 앱 타깃 CURRENT_PROJECT_VERSION(릴리스 빌드). 게시 빌드는 build-windows.sh가 같은 값을 넘긴다.
    #[test]
    fn version_label_matches_project_build() {
        let pbx = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../Notch_Management/Notch_Management.xcodeproj/project.pbxproj")).unwrap();
        let build = pbx.lines().find_map(|l| l.trim().strip_prefix("CURRENT_PROJECT_VERSION = ").map(|v| v.trim_end_matches(';').trim().to_string())).unwrap();
        if std::env::var("NOTCHBRIDGE_BUILD").is_err() {
            assert_eq!(super::RELEASE_BUILD, build);
        }
        assert_eq!(super::version_label(), format!("v{} (Build {})", env!("CARGO_PKG_VERSION"), super::RELEASE_BUILD));
    }
}
