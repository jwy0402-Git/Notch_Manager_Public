//! 파일 로그 — `%LOCALAPPDATA%\NotchBridge\logs\<agent|window>.log`(2MB마다 돌려 3개 보관, 프로세스별 파일).
//! 비밀(개인키·페어링 키·접근 키·등록 코드)은 어디서도 로그로 보내지 않는다 — 사용자 문제 보고용.

use std::fs::{File, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

const MAX_BYTES: u64 = 2 * 1024 * 1024;
const KEEP: usize = 3;

struct FileLogger {
    path: PathBuf,
    file: Mutex<Option<File>>,
    level: log::LevelFilter,
}

impl FileLogger {
    fn rotate(&self) {
        for i in (1..KEEP).rev() {
            let _ = std::fs::rename(self.path.with_extension(format!("log.{i}")), self.path.with_extension(format!("log.{}", i + 1)));
        }
        let _ = std::fs::rename(&self.path, self.path.with_extension("log.1"));
    }

    fn open(&self) -> Option<File> {
        OpenOptions::new().create(true).append(true).open(&self.path).ok()
    }
}

impl log::Log for FileLogger {
    fn enabled(&self, metadata: &log::Metadata) -> bool {
        metadata.level() <= self.level && (own_target(metadata.target()) || metadata.level() <= log::Level::Warn)
    }

    fn log(&self, record: &log::Record) {
        if !self.enabled(record.metadata()) {
            return;
        }
        let mut guard = self.file.lock().unwrap();
        if guard.as_ref().and_then(|f| f.metadata().ok()).is_some_and(|m| m.len() > MAX_BYTES) {
            *guard = None;
            self.rotate();
        }
        if guard.is_none() {
            *guard = self.open();
        }
        if let Some(f) = guard.as_mut() {
            let now = nb_localsend::transfer::now_secs();
            let _ = writeln!(f, "{now} {:<5} {}: {}", record.level(), record.target(), record.args());
        }
    }

    fn flush(&self) {
        if let Some(f) = self.file.lock().unwrap().as_mut() {
            let _ = f.flush();
        }
    }
}

/// 우리 코드의 로그인가 — 라이브러리(`notchbridge_windows`), 실행 파일(`NotchBridge` — 크레이트 이름이 대문자), 공유 크레이트(`nb_*`).
/// B8까지는 소문자 접두사만 봐서 실행 파일 쪽 INFO(창 시작·렌더러)가 모두 빠졌다.
fn own_target(target: &str) -> bool {
    let head = target.split("::").next().unwrap_or(target);
    head.to_ascii_lowercase().starts_with("notchbridge") || head.starts_with("nb_")
}

/// 전역 로그를 파일로 보낸다. 이미 설치돼 있으면 무시.
pub fn init(data_dir: &Path, name: &str) -> PathBuf {
    let dir = data_dir.join("logs");
    let _ = std::fs::create_dir_all(&dir);
    let path = dir.join(format!("{name}.log"));
    let level = if std::env::var("NOTCHBRIDGE_DEBUG").is_ok() { log::LevelFilter::Debug } else { log::LevelFilter::Info };
    let logger = FileLogger { path: path.clone(), file: Mutex::new(None), level };
    if log::set_boxed_logger(Box::new(logger)).is_ok() {
        log::set_max_level(level);
    }
    path
}

#[cfg(test)]
mod tests {
    #[test]
    fn binary_crate_info_is_kept() {
        assert!(super::own_target("NotchBridge::gui::window"));
        assert!(super::own_target("NotchBridge"));
        assert!(super::own_target("notchbridge_windows::agent"));
        assert!(super::own_target("nb_localsend::service"));
        assert!(!super::own_target("wgpu_core::device"));
        assert!(!super::own_target("eframe::native::run"));
    }
}
