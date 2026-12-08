//! 작업 표시줄 단추의 진행 막대(v0.1.3 B11, Windows B10 감사 3.3) — Windows의 ITaskbarList3.
//! 창이 있을 때만 뜻이 있다(트레이만 있을 때는 작업 표시줄 단추가 없다 — 그때는 알림이 알린다).
//! 실패는 조용히 넘어간다(전송과 무관한 꾸밈이다). Windows가 아니면 아무 일도 하지 않는다.

use eframe::egui;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Progress {
    /// 0~100.
    Percent(u8),
    /// 크기를 모른다(대기 등) — 움직이는 표시.
    Busy,
}

/// `None`이면 진행 표시를 지운다.
pub fn set(ctx: &egui::Context, progress: Option<Progress>) {
    imp::set(ctx, progress);
}

#[cfg(windows)]
mod imp {
    use super::Progress;
    use eframe::egui;
    use windows::core::w;
    use windows::Win32::Foundation::HWND;
    use windows::Win32::System::Com::{CoCreateInstance, CoInitializeEx, CLSCTX_INPROC_SERVER, COINIT_APARTMENTTHREADED};
    use windows::Win32::UI::Shell::{ITaskbarList3, TaskbarList, TBPF_INDETERMINATE, TBPF_NOPROGRESS, TBPF_NORMAL};
    use windows::Win32::UI::WindowsAndMessaging::FindWindowW;

    pub fn set(_ctx: &egui::Context, progress: Option<Progress>) {
        unsafe {
            // 이 프로세스의 창(제목 "NotchBridge")을 찾는다 — 창은 하나뿐이다.
            let Ok(hwnd) = FindWindowW(None, w!("NotchBridge")) else { return };
            if hwnd == HWND::default() {
                return;
            }
            let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
            let Ok(taskbar) = CoCreateInstance::<_, ITaskbarList3>(&TaskbarList, None, CLSCTX_INPROC_SERVER) else { return };
            if taskbar.HrInit().is_err() {
                return;
            }
            let _ = match progress {
                None => taskbar.SetProgressState(hwnd, TBPF_NOPROGRESS),
                Some(Progress::Busy) => taskbar.SetProgressState(hwnd, TBPF_INDETERMINATE),
                Some(Progress::Percent(p)) => taskbar.SetProgressState(hwnd, TBPF_NORMAL).and_then(|_| taskbar.SetProgressValue(hwnd, u64::from(p.min(100)), 100)),
            };
        }
    }
}

#[cfg(not(windows))]
mod imp {
    pub fn set(_ctx: &eframe::egui::Context, _progress: Option<super::Progress>) {}
}
