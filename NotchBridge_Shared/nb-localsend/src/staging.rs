//! 수신 staging — 받는 중인 파일은 받는 폴더 안의 숨김 staging 폴더(같은 볼륨)에만 쓴다.
//! 크기·SHA-256을 확인한 뒤에만 정리한 이름으로 원자적으로 옮긴다(rename). 검증 전 파일은 받는 폴더에 보이지 않는다.

use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

use sha2::{Digest, Sha256};

use crate::filename;
use crate::Error;

pub const STAGING_DIR: &str = ".notchbridge-staging";

pub struct Writer {
    path: PathBuf,
    file: Option<File>,
    expected_size: u64,
    expected_sha256: Option<String>,
    hasher: Sha256,
    written: u64,
}

impl Writer {
    pub fn create(receive_root: &Path, session: &str, file_id: &str, size: u64, sha256: Option<String>) -> Result<Self, Error> {
        let dir = receive_root.join(STAGING_DIR);
        fs::create_dir_all(&dir)?;
        let safe = |s: &str| s.chars().filter(|c| c.is_ascii_alphanumeric() || *c == '-').take(64).collect::<String>();
        let path = dir.join(format!("{}-{}.part", safe(session), safe(file_id)));
        let file = OpenOptions::new().write(true).create(true).truncate(true).open(&path)?;
        Ok(Self { path, file: Some(file), expected_size: size, expected_sha256: sha256, hasher: Sha256::new(), written: 0 })
    }

    pub fn written(&self) -> u64 {
        self.written
    }

    /// 선언한 크기를 넘으면 바로 거부한다(무한 업로드·디스크 고갈 방어).
    pub fn append(&mut self, data: &[u8]) -> Result<(), Error> {
        if self.written + data.len() as u64 > self.expected_size {
            return Err(Error::SizeMismatch);
        }
        self.file.as_mut().ok_or(Error::Aborted)?.write_all(data)?;
        self.hasher.update(data);
        self.written += data.len() as u64;
        Ok(())
    }

    /// 크기·SHA-256 확인. 성공하면 SHA-256(소문자 hex)을 돌려준다.
    pub fn verify(&mut self) -> Result<String, Error> {
        if self.written != self.expected_size {
            return Err(Error::SizeMismatch);
        }
        if let Some(f) = self.file.as_mut() {
            f.flush()?;
            f.sync_all()?;
        }
        let digest = hex::encode(self.hasher.clone().finalize());
        match &self.expected_sha256 {
            Some(want) if !want.eq_ignore_ascii_case(&digest) => Err(Error::ChecksumMismatch),
            _ => Ok(digest),
        }
    }

    /// 검증된 파일을 받는 폴더(날짜 하위 폴더 없음)로 옮긴다. 이름이 겹치면 " (n)"을 붙인다.
    pub fn finalize(mut self, file_name: &str, destination: &Path) -> Result<PathBuf, Error> {
        drop(self.file.take());
        fs::create_dir_all(destination)?;
        let name = filename::sanitize(file_name);
        for n in 0..10_000 {
            let candidate = destination.join(filename::numbered(&name, n));
            // 자리 예약: 새로 만들 수 있을 때만 그 이름을 쓴다(다른 수신과의 경쟁 방지).
            match OpenOptions::new().write(true).create_new(true).open(&candidate) {
                Ok(placeholder) => {
                    drop(placeholder);
                    // 예약한 빈 파일을 검증된 파일로 원자적으로 바꾼다(Windows: MoveFileEx REPLACE_EXISTING).
                    if let Err(e) = fs::rename(&self.path, &candidate) {
                        let _ = fs::remove_file(&candidate);
                        return Err(e.into());
                    }
                    return Ok(candidate);
                }
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
                Err(e) => return Err(e.into()),
            }
        }
        Err(Error::Io(std::io::Error::other("no free file name")))
    }

    /// 검증된 파일을 정해진 위치로 옮긴다(폴더 임시 트리 — 받는 쪽만 쓰는 폴더라 이미 있으면 오류).
    pub fn move_to(mut self, dest: &Path) -> Result<PathBuf, Error> {
        drop(self.file.take());
        if let Some(parent) = dest.parent() {
            fs::create_dir_all(parent)?;
        }
        if fs::symlink_metadata(dest).is_ok() {
            return Err(Error::Io(std::io::Error::new(std::io::ErrorKind::AlreadyExists, "folder entry exists")));
        }
        fs::rename(&self.path, dest)?;
        Ok(dest.to_path_buf())
    }

    pub fn discard(mut self) {
        drop(self.file.take());
        let _ = fs::remove_file(&self.path);
    }
}

impl Drop for Writer {
    fn drop(&mut self) {
        if self.file.is_some() {
            self.file.take();
            let _ = fs::remove_file(&self.path);
        }
    }
}

/// 이전 실행에서 남은 조각 파일을 지운다(받는 폴더의 다른 파일은 건드리지 않는다).
pub fn cleanup_leftovers(receive_root: &Path) {
    let dir = receive_root.join(STAGING_DIR);
    if let Ok(entries) = fs::read_dir(&dir) {
        for e in entries.flatten() {
            if e.path().extension().is_some_and(|x| x == "part") {
                let _ = fs::remove_file(e.path());
            }
        }
    }
}

/// 받기 전에 남은 공간을 본다(여유 64MB).
pub fn has_capacity(receive_root: &Path, bytes: u64) -> bool {
    match available_space(receive_root) {
        Some(free) => free > bytes.saturating_add(64 << 20),
        None => true, // 알 수 없으면 쓰기 단계에서 실패를 처리한다
    }
}

#[cfg(unix)]
fn available_space(path: &Path) -> Option<u64> {
    use std::ffi::CString;
    let probe = if path.exists() { path.to_path_buf() } else { path.parent()?.to_path_buf() };
    let c = CString::new(probe.to_string_lossy().as_bytes()).ok()?;
    let mut st: libc::statvfs = unsafe { std::mem::zeroed() };
    let rc = unsafe { libc::statvfs(c.as_ptr(), &mut st) };
    #[allow(clippy::unnecessary_cast)]
    (rc == 0).then(|| st.f_bavail as u64 * st.f_frsize as u64)
}

#[cfg(windows)]
fn available_space(path: &Path) -> Option<u64> {
    use std::os::windows::ffi::OsStrExt;
    let probe = if path.exists() { path.to_path_buf() } else { path.parent()?.to_path_buf() };
    let wide: Vec<u16> = probe.as_os_str().encode_wide().chain(std::iter::once(0)).collect();
    let mut free: u64 = 0;
    let ok = unsafe { GetDiskFreeSpaceExW(wide.as_ptr(), &mut free, std::ptr::null_mut(), std::ptr::null_mut()) };
    (ok != 0).then_some(free)
}

#[cfg(windows)]
unsafe extern "system" {
    fn GetDiskFreeSpaceExW(dir: *const u16, free_to_caller: *mut u64, total: *mut u64, total_free: *mut u64) -> i32;
}
