//! Windows 휴지통 백엔드(v0.1.3 B3, 지시서 §4) — 보낸 원본을 Windows Shell 휴지통으로 옮긴다. 영구 삭제로 바뀌지 않게 세 겹으로 막는다.
//!
//! 1. 사전 확인: UNC(`\\server\share`)·네트워크 드라이브·이동식 드라이브(USB 메모리는 휴지통이 없다)·휴지통이 없는 볼륨은 미지원.
//!    고정 디스크(외장 HDD 포함)이고 `SHQueryRecycleBinW`가 그 볼륨의 휴지통을 확인할 때만 진행한다.
//! 2. `IFileOperation` + `FOFX_RECYCLEONDELETE`, 진행 sink의 `PreDeleteItem`에서 `TSF_DELETE_RECYCLE_IF_POSSIBLE`이 없는 항목
//!    (휴지통에 넣을 수 없어 영구 삭제될 항목 — 휴지통 크기보다 큰 파일 등)을 `E_ABORT`로 멈춘다.
//! 3. 사후 확인: `PostDeleteItem`의 결과가 성공이고 휴지통 쪽 새 항목(`psiNewlyCreated`)이 있을 때만 성공으로 본다.
//!
//! COM은 작업마다 전용 STA 스레드에서 연다(tokio 블로킹 스레드는 이미 다른 COM 모드일 수 있다 — `RPC_E_CHANGED_MODE`).

use std::path::Path;

use nb_localsend::cleanup::{TrashBackend, TrashError};

pub struct ShellRecycleBin;

impl TrashBackend for ShellRecycleBin {
    fn support(&self, path: &Path) -> Result<(), TrashError> {
        imp::support(path)
    }

    fn trash(&self, path: &Path) -> Result<(), TrashError> {
        let owned = path.to_path_buf();
        std::thread::Builder::new()
            .name("nb-recycle".into())
            .spawn(move || imp::trash(&owned))
            .map_err(|e| TrashError::Failed(format!("thread:{e}")))?
            .join()
            .unwrap_or_else(|_| Err(TrashError::Failed("thread-panic".into())))
    }
}

/// UNC·장치 경로 표기(`\\server\share`, `\\?\UNC\…`, `//server/share`)는 네트워크 위치로 본다.
pub fn is_unc(path: &Path) -> bool {
    let s = path.to_string_lossy();
    let lower = s.to_ascii_lowercase();
    if lower.starts_with(r"\\?\unc\") || lower.starts_with("//") {
        return true;
    }
    s.starts_with(r"\\") && !s.starts_with(r"\\?\") && !s.starts_with(r"\\.\")
}

#[cfg(not(windows))]
mod imp {
    use super::*;

    pub fn support(path: &Path) -> Result<(), TrashError> {
        if is_unc(path) {
            return Err(TrashError::Unsupported("network".into()));
        }
        Err(TrashError::Unsupported("platform".into()))
    }

    pub fn trash(path: &Path) -> Result<(), TrashError> {
        support(path)
    }
}

#[cfg(windows)]
mod imp {
    use std::os::windows::ffi::OsStrExt;
    use std::sync::{Arc, Mutex};

    use windows::core::{implement, Ref, HRESULT, PCWSTR};
    use windows::Win32::Foundation::{E_ABORT, RPC_E_CHANGED_MODE};
    use windows::Win32::Storage::FileSystem::{GetDriveTypeW, GetVolumePathNameW};
    use windows::Win32::System::Com::{CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_ALL, COINIT_APARTMENTTHREADED, COINIT_DISABLE_OLE1DDE};
    use windows::Win32::System::WindowsProgramming::{DRIVE_FIXED, DRIVE_REMOTE, DRIVE_REMOVABLE};
    use windows::Win32::UI::Shell::{
        FileOperation, IFileOperation, IFileOperationProgressSink, IFileOperationProgressSink_Impl, IShellItem, SHCreateItemFromParsingName,
        SHQueryRecycleBinW, FOFX_EARLYFAILURE, FOFX_RECYCLEONDELETE, FOF_ALLOWUNDO, FOF_NO_UI, SHQUERYRBINFO, TSF_DELETE_RECYCLE_IF_POSSIBLE,
    };

    use super::*;

    const E_FILE_NOT_FOUND: u32 = 0x8007_0002;
    const E_PATH_NOT_FOUND: u32 = 0x8007_0003;
    const E_ACCESS_DENIED: u32 = 0x8007_0005;
    const E_SHARING_VIOLATION: u32 = 0x8007_0020;
    const E_LOCK_VIOLATION: u32 = 0x8007_0021;
    const E_CANCELLED: u32 = 0x8007_04C7;

    fn wide(s: &std::ffi::OsStr) -> Vec<u16> {
        s.encode_wide().chain(std::iter::once(0)).collect()
    }

    pub fn support(path: &Path) -> Result<(), TrashError> {
        if is_unc(path) {
            return Err(TrashError::Unsupported("network".into()));
        }
        if !path.is_absolute() {
            return Err(TrashError::Unsupported("relative-path".into()));
        }
        let file = wide(path.as_os_str());
        let mut root = vec![0u16; 1024];
        unsafe { GetVolumePathNameW(PCWSTR(file.as_ptr()), &mut root) }.map_err(|_| TrashError::Missing)?;
        let end = root.iter().position(|c| *c == 0).unwrap_or(root.len());
        let root_text = String::from_utf16_lossy(&root[..end]);
        if is_unc(Path::new(&root_text)) {
            return Err(TrashError::Unsupported("network".into()));
        }
        root.truncate(end);
        root.push(0);
        match unsafe { GetDriveTypeW(PCWSTR(root.as_ptr())) } {
            DRIVE_FIXED => {}
            DRIVE_REMOTE => return Err(TrashError::Unsupported("network".into())),
            DRIVE_REMOVABLE => return Err(TrashError::Unsupported("removable".into())),
            other => return Err(TrashError::Unsupported(format!("drive-type-{other}"))),
        }
        let mut info = SHQUERYRBINFO { cbSize: std::mem::size_of::<SHQUERYRBINFO>() as u32, ..Default::default() };
        unsafe { SHQueryRecycleBinW(PCWSTR(root.as_ptr()), &mut info) }.map_err(|_| TrashError::Unsupported("no-recycle-bin".into()))?;
        Ok(())
    }

    #[derive(Default)]
    struct SinkState {
        /// 휴지통에 넣을 수 없는 항목이라 멈췄다.
        refused: bool,
        /// (삭제 결과, 휴지통에 새 항목이 생겼는지)
        post: Option<(HRESULT, bool)>,
    }

    #[implement(IFileOperationProgressSink)]
    struct Sink {
        state: Arc<Mutex<SinkState>>,
    }

    #[allow(non_snake_case)]
    impl IFileOperationProgressSink_Impl for Sink_Impl {
        fn StartOperations(&self) -> windows::core::Result<()> {
            Ok(())
        }
        fn FinishOperations(&self, _hr: HRESULT) -> windows::core::Result<()> {
            Ok(())
        }
        fn PreRenameItem(&self, _f: u32, _i: Ref<IShellItem>, _n: &PCWSTR) -> windows::core::Result<()> {
            Ok(())
        }
        fn PostRenameItem(&self, _f: u32, _i: Ref<IShellItem>, _n: &PCWSTR, _hr: HRESULT, _c: Ref<IShellItem>) -> windows::core::Result<()> {
            Ok(())
        }
        fn PreMoveItem(&self, _f: u32, _i: Ref<IShellItem>, _d: Ref<IShellItem>, _n: &PCWSTR) -> windows::core::Result<()> {
            Ok(())
        }
        fn PostMoveItem(&self, _f: u32, _i: Ref<IShellItem>, _d: Ref<IShellItem>, _n: &PCWSTR, _hr: HRESULT, _c: Ref<IShellItem>) -> windows::core::Result<()> {
            Ok(())
        }
        fn PreCopyItem(&self, _f: u32, _i: Ref<IShellItem>, _d: Ref<IShellItem>, _n: &PCWSTR) -> windows::core::Result<()> {
            Ok(())
        }
        fn PostCopyItem(&self, _f: u32, _i: Ref<IShellItem>, _d: Ref<IShellItem>, _n: &PCWSTR, _hr: HRESULT, _c: Ref<IShellItem>) -> windows::core::Result<()> {
            Ok(())
        }
        fn PreDeleteItem(&self, flags: u32, _item: Ref<IShellItem>) -> windows::core::Result<()> {
            // 휴지통에 넣을 수 없는 항목은 이 플래그가 없다 — 영구 삭제되기 전에 멈춘다.
            if flags & (TSF_DELETE_RECYCLE_IF_POSSIBLE.0 as u32) == 0 {
                self.state.lock().unwrap().refused = true;
                return Err(E_ABORT.into());
            }
            Ok(())
        }
        fn PostDeleteItem(&self, _flags: u32, _item: Ref<IShellItem>, hr: HRESULT, created: Ref<IShellItem>) -> windows::core::Result<()> {
            self.state.lock().unwrap().post = Some((hr, !created.is_null()));
            Ok(())
        }
        fn PreNewItem(&self, _f: u32, _d: Ref<IShellItem>, _n: &PCWSTR) -> windows::core::Result<()> {
            Ok(())
        }
        fn PostNewItem(&self, _f: u32, _d: Ref<IShellItem>, _n: &PCWSTR, _t: &PCWSTR, _a: u32, _hr: HRESULT, _c: Ref<IShellItem>) -> windows::core::Result<()> {
            Ok(())
        }
        fn UpdateProgress(&self, _total: u32, _done: u32) -> windows::core::Result<()> {
            Ok(())
        }
        fn ResetTimer(&self) -> windows::core::Result<()> {
            Ok(())
        }
        fn PauseTimer(&self) -> windows::core::Result<()> {
            Ok(())
        }
        fn ResumeTimer(&self) -> windows::core::Result<()> {
            Ok(())
        }
    }

    fn map_hr(hr: HRESULT, refused: bool) -> TrashError {
        if refused {
            return TrashError::Unsupported("not-recyclable".into());
        }
        match hr.0 as u32 {
            E_FILE_NOT_FOUND | E_PATH_NOT_FOUND => TrashError::Missing,
            E_ACCESS_DENIED => TrashError::PermissionDenied,
            E_SHARING_VIOLATION | E_LOCK_VIOLATION => TrashError::InUse,
            E_CANCELLED => TrashError::Failed("cancelled".into()),
            code => TrashError::Failed(format!("0x{code:08X}")),
        }
    }

    struct ComGuard;
    impl Drop for ComGuard {
        fn drop(&mut self) {
            unsafe { CoUninitialize() };
        }
    }

    pub fn trash(path: &Path) -> Result<(), TrashError> {
        support(path)?;
        match std::fs::symlink_metadata(path) {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Err(TrashError::Missing),
            Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied => return Err(TrashError::PermissionDenied),
            Err(e) => return Err(TrashError::Failed(e.to_string())),
            Ok(m) if !m.is_file() => return Err(TrashError::Failed("not-a-file".into())),
            Ok(_) => {}
        }
        let hr = unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE) };
        if hr == RPC_E_CHANGED_MODE || hr.is_err() {
            return Err(TrashError::Failed(format!("com-init:0x{:08X}", hr.0 as u32)));
        }
        let _com = ComGuard;
        let state = Arc::new(Mutex::new(SinkState::default()));
        let result = (|| -> windows::core::Result<bool> {
            let op: IFileOperation = unsafe { CoCreateInstance(&FileOperation, None, CLSCTX_ALL)? };
            unsafe { op.SetOperationFlags(FOF_NO_UI | FOF_ALLOWUNDO | FOFX_RECYCLEONDELETE | FOFX_EARLYFAILURE)? };
            let file = wide(path.as_os_str());
            let item: IShellItem = unsafe { SHCreateItemFromParsingName(PCWSTR(file.as_ptr()), None)? };
            let sink: IFileOperationProgressSink = Sink { state: state.clone() }.into();
            unsafe { op.DeleteItem(&item, &sink)? };
            unsafe { op.PerformOperations()? };
            let aborted = unsafe { op.GetAnyOperationsAborted()? };
            Ok(aborted.as_bool())
        })();
        let st = state.lock().unwrap();
        match result {
            Err(e) => Err(map_hr(e.code(), st.refused)),
            Ok(true) => Err(if st.refused { TrashError::Unsupported("not-recyclable".into()) } else { TrashError::Failed("aborted".into()) }),
            Ok(false) => match st.post {
                Some((hr, true)) if hr.is_ok() => Ok(()),
                Some((hr, _)) if hr.is_err() => Err(map_hr(hr, st.refused)),
                // 성공했다는데 휴지통에 새 항목이 없다 — 영구 삭제였을 수 있으니 성공으로 보고하지 않는다.
                Some(_) => Err(TrashError::Failed("not-in-recycle-bin".into())),
                None => Err(TrashError::Failed("no-delete-callback".into())),
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unc_forms_are_network() {
        assert!(is_unc(Path::new(r"\\server\share\a.txt")));
        assert!(is_unc(Path::new(r"\\?\UNC\server\share\a.txt")));
        assert!(is_unc(Path::new("//server/share/a.txt")));
        assert!(!is_unc(Path::new(r"\\?\C:\a.txt")));
        assert!(!is_unc(Path::new(r"C:\Users\a.txt")));
        assert!(!is_unc(Path::new("/tmp/a.txt")));
        assert_eq!(ShellRecycleBin.support(Path::new(r"\\server\share\a.txt")), Err(TrashError::Unsupported("network".into())));
    }

    /// 실제 Windows 휴지통(러너·실기). 사용자 파일이 아닌 임시 폴더의 시험 파일만 쓴다.
    #[cfg(windows)]
    mod windows_runtime {
        use super::*;
        use windows::core::PCWSTR;
        use windows::Win32::UI::Shell::{SHQueryRecycleBinW, SHQUERYRBINFO};

        fn temp_file(name: &str, len: usize) -> std::path::PathBuf {
            let dir = std::env::temp_dir().join(format!("nb-recycle-{:x}", rand::random::<u64>()));
            std::fs::create_dir_all(&dir).unwrap();
            let p = dir.join(name);
            std::fs::write(&p, vec![0x5Au8; len]).unwrap();
            p
        }

        fn recycle_count(path: &Path) -> i64 {
            let root: Vec<u16> = format!("{}\\", &path.to_string_lossy()[..2]).encode_utf16().chain(std::iter::once(0)).collect();
            let mut info = SHQUERYRBINFO { cbSize: std::mem::size_of::<SHQUERYRBINFO>() as u32, ..Default::default() };
            unsafe { SHQueryRecycleBinW(PCWSTR(root.as_ptr()), &mut info) }.unwrap();
            info.i64NumItems
        }

        #[test]
        fn fixed_disk_file_goes_to_recycle_bin() {
            let p = temp_file("nb-recycle-시험.txt", 4096);
            assert_eq!(ShellRecycleBin.support(&p), Ok(()), "temp dir is on a fixed disk with a recycle bin");
            let before = recycle_count(&p);
            assert_eq!(ShellRecycleBin.trash(&p), Ok(()));
            assert!(!p.exists(), "moved out of place");
            assert!(recycle_count(&p) > before, "recycle bin item count increased (restorable)");
        }

        #[test]
        fn several_files_one_by_one_and_missing_file() {
            let a = temp_file("a.bin", 10);
            let b = temp_file("b.bin", 20);
            assert_eq!(ShellRecycleBin.trash(&a), Ok(()));
            assert_eq!(ShellRecycleBin.trash(&b), Ok(()));
            assert_eq!(ShellRecycleBin.trash(&a), Err(TrashError::Missing), "already gone");
        }

        #[test]
        fn unc_path_to_same_file_is_refused_and_file_stays() {
            let p = temp_file("unc.bin", 128);
            let s = p.to_string_lossy().to_string();
            let unc = std::path::PathBuf::from(format!(r"\\localhost\{}$\{}", &s[..1], &s[3..]));
            assert_eq!(ShellRecycleBin.support(&unc), Err(TrashError::Unsupported("network".into())));
            assert_eq!(ShellRecycleBin.trash(&unc), Err(TrashError::Unsupported("network".into())));
            assert!(p.exists(), "never deleted through the network path");
        }

        #[test]
        fn locked_file_is_not_trashed() {
            use std::os::windows::fs::OpenOptionsExt;
            let p = temp_file("locked.bin", 64);
            // 공유 없이 연다(다른 프로그램이 쓰는 중과 같음).
            let lock = std::fs::OpenOptions::new().read(true).write(true).share_mode(0).open(&p).unwrap();
            let r = ShellRecycleBin.trash(&p);
            assert!(matches!(r, Err(TrashError::InUse) | Err(TrashError::Failed(_))), "{r:?}");
            drop(lock);
            assert!(p.exists(), "locked file kept");
        }

        #[test]
        fn read_only_file_behavior_is_recorded() {
            let p = temp_file("readonly.bin", 64);
            let mut perm = std::fs::metadata(&p).unwrap().permissions();
            perm.set_readonly(true);
            std::fs::set_permissions(&p, perm).unwrap();
            let r = ShellRecycleBin.trash(&p);
            eprintln!("[recycle] read-only file -> {r:?} (exists after: {})", p.exists());
            // 결과가 무엇이든 "성공인데 파일이 남음" 또는 "실패인데 파일이 사라짐"은 없어야 한다.
            assert_eq!(r.is_ok(), !p.exists());
        }
    }
}
