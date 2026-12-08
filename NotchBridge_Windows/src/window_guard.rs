//! 창 프로세스 감시 정책(v0.1.3 B9) — 창은 따로 띄우는 프로세스라 그래픽 드라이버 안에서 죽으면(네이티브 크래시)
//! 창 쪽 코드는 아무것도 못 한다. Agent가 종료 코드를 보고 OpenGL로 다시 띄우거나 사용자에게 알린다.
//! 여기는 판단과 기억(파일)만 — 프로세스를 띄우는 일은 `gui::launcher`.

use std::path::{Path, PathBuf};
use std::time::Duration;

/// 창을 띄운 뒤 이 시간 안에 비정상 종료하면 "시작 실패"로 본다(드라이버 초기화 크래시는 보통 2초 안).
pub const STARTUP: Duration = Duration::from_secs(20);
/// 창 프로세스가 이미 사용자에게 실패를 알리고 끝났다 — Agent는 다시 알리지 않는다.
pub const EXIT_REPORTED: i32 = 3;
/// 시험용 결함 주입: `window-crash`(기본 렌더러만) · `window-crash-all`(OpenGL도) — 창 프로세스가 접근 위반 코드로 끝난다.
pub const FAULT_ENV: &str = "NOTCHBRIDGE_FAULT";
/// Windows 접근 위반(STATUS_ACCESS_VIOLATION) 종료 코드.
pub const ACCESS_VIOLATION: i32 = 0xC000_0005_u32 as i32;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Renderer {
    /// wgpu(Windows에서는 DX12).
    Wgpu,
    /// OpenGL 대체 렌더러(`--glow`).
    Glow,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    Nothing,
    /// OpenGL로 한 번 다시 띄운다.
    RetryGlow,
    /// 같은 렌더러로 창을 다시 연다(시작 구간을 넘겨 쓰던 중에 죽었다 — v0.1.3 B11, 감사 5.1).
    Reopen,
    /// 사용자에게 알린다(다시 띄우지 않는다).
    Report,
}

/// 쓰던 중에 죽은 창을 스스로 다시 여는 횟수의 한도(`REOPEN_WINDOW` 안에서). 넘으면 알리고 멈춘다 — 죽고 뜨기를 되풀이하지 않는다.
pub const MAX_REOPENS: u32 = 2;
pub const REOPEN_WINDOW: Duration = Duration::from_secs(300);

/// 창 프로세스가 끝났을 때 할 일. `code`: 종료 코드(없으면 신호로 끝남), `elapsed`: 띄운 뒤 지난 시간,
/// `recent_reopens`: 최근(`REOPEN_WINDOW`)에 스스로 다시 연 횟수.
/// - 정상 종료(0)·이미 안내한 종료(3): 아무것도 하지 않는다.
/// - 시작 중(20초 안)에 죽음: 기본 렌더러였으면 OpenGL로 한 번, OpenGL도 죽으면 알린다.
/// - 쓰던 중에 죽음(패닉 101·그래픽 장치 분실 등): 한도 안에서 다시 연다. 한도를 넘으면 알린다(반복 방지).
pub fn decide(renderer: Renderer, code: Option<i32>, elapsed: Duration, recent_reopens: u32) -> Action {
    match code {
        Some(0) | Some(EXIT_REPORTED) => Action::Nothing,
        _ if elapsed <= STARTUP && renderer == Renderer::Wgpu => Action::RetryGlow,
        _ if elapsed <= STARTUP => Action::Report,
        _ if recent_reopens < MAX_REOPENS => Action::Reopen,
        _ => Action::Report,
    }
}

/// 종료 코드를 로그·안내에 쓰는 글로(Windows NTSTATUS는 16진수가 읽기 쉽다).
pub fn exit_label(code: Option<i32>) -> String {
    match code {
        None => "종료 코드 없음".into(),
        Some(c) if c == ACCESS_VIOLATION => "0xC0000005(접근 위반)".into(),
        Some(c) if !(0..=255).contains(&c) => format!("0x{:08X}", c as u32),
        Some(c) => c.to_string(),
    }
}

/// 결함 주입 값이 이 렌더러의 창을 죽이라고 하는가.
pub fn fault_crashes(fault: Option<&str>, renderer: Renderer) -> bool {
    match fault {
        Some("window-crash-all") => true,
        Some("window-crash") => renderer == Renderer::Wgpu,
        _ => false,
    }
}

fn memory_file(dir: &Path) -> PathBuf {
    dir.join("window-renderer.txt")
}

/// 이 빌드에서 기본 렌더러가 시작에 실패해 OpenGL로 열렸던 적이 있으면 OpenGL부터 쓴다.
/// 빌드가 바뀌면(업데이트) 기본 렌더러를 다시 시도한다.
pub fn preferred(dir: &Path) -> Renderer {
    match std::fs::read_to_string(memory_file(dir)) {
        Ok(text) if text.trim() == format!("glow\t{}", crate::version_label()) => Renderer::Glow,
        _ => Renderer::Wgpu,
    }
}

pub fn remember_glow(dir: &Path) {
    if let Err(e) = std::fs::write(memory_file(dir), format!("glow\t{}\n", crate::version_label())) {
        log::warn!("renderer preference not saved: {e}");
    }
}

pub fn forget(dir: &Path) {
    let _ = std::fs::remove_file(memory_file(dir));
}

fn probe_file(dir: &Path) -> PathBuf {
    dir.join("window-probe.txt")
}

/// 창 검사(`--window --probe`)가 첫 화면을 그린 뒤 남기는 한 줄(렌더러·그래픽 장치).
pub fn write_probe(dir: &Path, detail: &str) {
    let _ = std::fs::write(probe_file(dir), detail);
}

pub fn clear_probe(dir: &Path) {
    let _ = std::fs::remove_file(probe_file(dir));
}

pub fn read_probe(dir: &Path) -> Option<String> {
    std::fs::read_to_string(probe_file(dir)).ok().map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Scratch(PathBuf);
    impl Scratch {
        fn new() -> Self {
            let dir = std::env::temp_dir().join(format!("nbw-guard-{:x}", rand::random::<u64>()));
            std::fs::create_dir_all(&dir).unwrap();
            Self(dir)
        }
        fn path(&self) -> &Path {
            &self.0
        }
    }
    impl Drop for Scratch {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn clean_exit_does_nothing() {
        assert_eq!(decide(Renderer::Wgpu, Some(0), Duration::from_secs(1), 0), Action::Nothing);
        assert_eq!(decide(Renderer::Glow, Some(0), Duration::from_secs(900), 0), Action::Nothing);
        assert_eq!(decide(Renderer::Glow, Some(EXIT_REPORTED), Duration::from_secs(1), 0), Action::Nothing);
    }

    #[test]
    fn driver_crash_at_startup_retries_with_opengl_once() {
        // 사용자 PC: igvk64.dll 안에서 0xC0000005, 약 2초.
        assert_eq!(decide(Renderer::Wgpu, Some(ACCESS_VIOLATION), Duration::from_secs(2), 0), Action::RetryGlow);
        // OpenGL도 죽으면 더 띄우지 않고 알린다.
        assert_eq!(decide(Renderer::Glow, Some(ACCESS_VIOLATION), Duration::from_secs(2), 0), Action::Report);
        // 외부에서 끝낸 경우(코드 1)·신호 종료도 같다.
        assert_eq!(decide(Renderer::Wgpu, Some(1), Duration::from_secs(1), 0), Action::RetryGlow);
        assert_eq!(decide(Renderer::Wgpu, None, Duration::from_secs(1), 0), Action::RetryGlow);
    }

    #[test]
    fn a_crash_while_in_use_is_reopened_up_to_a_limit() {
        // 쓰던 중에 죽으면 스스로 다시 연다 — 한도(2번)를 넘으면 알리고 멈춘다(반복 방지).
        assert_eq!(decide(Renderer::Wgpu, Some(ACCESS_VIOLATION), STARTUP + Duration::from_secs(1), 0), Action::Reopen);
        assert_eq!(decide(Renderer::Wgpu, Some(101), Duration::from_secs(600), 1), Action::Reopen, "a Rust panic (101) while in use");
        assert_eq!(decide(Renderer::Glow, Some(101), Duration::from_secs(600), 1), Action::Reopen);
        assert_eq!(decide(Renderer::Wgpu, Some(101), Duration::from_secs(600), MAX_REOPENS), Action::Report);
        assert_eq!(decide(Renderer::Wgpu, Some(0), Duration::from_secs(600), MAX_REOPENS), Action::Nothing, "a normal close is never reopened");
    }

    #[test]
    fn exit_labels() {
        assert_eq!(exit_label(Some(ACCESS_VIOLATION)), "0xC0000005(접근 위반)");
        assert_eq!(exit_label(Some(0xC000_0409_u32 as i32)), "0xC0000409");
        assert_eq!(exit_label(Some(1)), "1");
        assert_eq!(exit_label(None), "종료 코드 없음");
    }

    #[test]
    fn fault_injection_targets() {
        assert!(fault_crashes(Some("window-crash"), Renderer::Wgpu));
        assert!(!fault_crashes(Some("window-crash"), Renderer::Glow));
        assert!(fault_crashes(Some("window-crash-all"), Renderer::Glow));
        assert!(!fault_crashes(None, Renderer::Wgpu));
        assert!(!fault_crashes(Some("other"), Renderer::Wgpu));
    }

    #[test]
    fn renderer_memory_is_per_build() {
        let dir = Scratch::new();
        assert_eq!(preferred(dir.path()), Renderer::Wgpu);
        remember_glow(dir.path());
        assert_eq!(preferred(dir.path()), Renderer::Glow);
        // 다른 빌드가 남긴 기억은 따르지 않는다.
        std::fs::write(dir.path().join("window-renderer.txt"), "glow\tv0.0.1 (Build 1)\n").unwrap();
        assert_eq!(preferred(dir.path()), Renderer::Wgpu);
        forget(dir.path());
        assert_eq!(preferred(dir.path()), Renderer::Wgpu);
    }

    #[test]
    fn probe_round_trip() {
        let dir = Scratch::new();
        assert_eq!(read_probe(dir.path()), None);
        write_probe(dir.path(), "wgpu · Dx12 · Intel(R) Iris(R) Xe Graphics\n");
        assert_eq!(read_probe(dir.path()).as_deref(), Some("wgpu · Dx12 · Intel(R) Iris(R) Xe Graphics"));
        clear_probe(dir.path());
        assert_eq!(read_probe(dir.path()), None);
    }
}
