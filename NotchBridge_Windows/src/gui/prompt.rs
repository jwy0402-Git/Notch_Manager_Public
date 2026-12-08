//! 받기 확인 창 — Windows는 MessageBox, 그 밖은 rfd 대화상자. 별도 스레드에서 띄운다(호출자가).
//!
//! Agent는 화면 없는 백그라운드 프로세스라 Windows가 앞으로 나오는 것(SetForegroundWindow)을 막는다 — MB_SETFOREGROUND는
//! 작업 표시줄 단추만 깜빡이게 하고 끝난다. 그래서 창이 뜬 뒤 직접 화면에 올린다(`surface`): 최소화돼 있으면 되돌리고,
//! 화면 밖이면 가운데로 옮기고, 맨 위(topmost)로 보이게 한다. 키보드 초점은 뺏지 않는다 — 다른 창에 치던 Enter·Space가
//! "받기"로 들어가면 안 된다(v0.1.3 B10).

/// 예/아니요. `true`는 받기.
pub fn ask(title: &str, text: &str) -> bool {
    imp::ask(title, text)
}

/// 알림 한 줄(결과 보고) — Windows는 MessageBox(정보), 그 밖은 rfd.
pub fn info(title: &str, text: &str) {
    imp::info(title, text)
}

/// 시험(`--prompt-check`): 알림 창을 띄우고, 일부러 최소화한 뒤, 다시 화면에 올라오는지 확인하고 닫는다.
/// Windows가 아니면 확인할 것이 없다.
pub fn selfcheck() -> Result<String, String> {
    imp::selfcheck()
}

/// 뜬 창의 상태(Windows에서 읽는다).
#[cfg_attr(not(windows), allow(dead_code))] // 쓰는 곳은 Windows 쪽 구현이다(판단은 어디서나 시험한다)
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Shown {
    pub visible: bool,
    pub minimized: bool,
    pub topmost: bool,
    /// 창이 화면(모든 모니터를 합친 영역)과 겹치는가.
    pub on_screen: bool,
}

/// 화면에 올리려면 할 일.
#[cfg_attr(not(windows), allow(dead_code))] // 쓰는 곳은 Windows 쪽 구현이다(판단은 어디서나 시험한다)
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Surface {
    pub restore: bool,
    pub recenter: bool,
    pub raise: bool,
}

/// 창 상태 → 할 일. 이미 보이고 맨 위고 화면 안이면 아무것도 하지 않는다.
#[cfg_attr(not(windows), allow(dead_code))] // 쓰는 곳은 Windows 쪽 구현이다(판단은 어디서나 시험한다)
pub fn surface_plan(shown: Shown) -> Surface {
    Surface { restore: shown.minimized, recenter: !shown.on_screen, raise: !shown.visible || shown.minimized || !shown.topmost || !shown.on_screen }
}

/// 사각형(left, top, right, bottom)이 화면과 충분히(가로·세로 40px 이상) 겹치는가 — 제목 표시줄만 걸친 창은 화면 밖으로 본다.
#[cfg_attr(not(windows), allow(dead_code))] // 쓰는 곳은 Windows 쪽 구현이다(판단은 어디서나 시험한다)
pub fn overlaps(window: (i32, i32, i32, i32), screen: (i32, i32, i32, i32)) -> bool {
    let w = window.2.min(screen.2) - window.0.max(screen.0);
    let h = window.3.min(screen.3) - window.1.max(screen.1);
    w >= 40 && h >= 40
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_visible_topmost_on_screen_window_is_left_alone() {
        let ok = Shown { visible: true, minimized: false, topmost: true, on_screen: true };
        assert_eq!(surface_plan(ok), Surface::default());
    }

    #[test]
    fn minimized_hidden_behind_or_off_screen_windows_are_surfaced() {
        let ok = Shown { visible: true, minimized: false, topmost: true, on_screen: true };
        assert_eq!(surface_plan(Shown { minimized: true, ..ok }), Surface { restore: true, recenter: false, raise: true });
        assert_eq!(surface_plan(Shown { topmost: false, ..ok }), Surface { restore: false, recenter: false, raise: true });
        assert_eq!(surface_plan(Shown { visible: false, ..ok }), Surface { restore: false, recenter: false, raise: true });
        assert_eq!(surface_plan(Shown { on_screen: false, ..ok }), Surface { restore: false, recenter: true, raise: true });
    }

    #[test]
    fn a_window_counts_as_on_screen_only_when_enough_of_it_overlaps() {
        let screen = (0, 0, 1920, 1080);
        assert!(overlaps((700, 400, 1100, 600), screen));
        assert!(!overlaps((-32000, -32000, -31600, -31800), screen), "minimized-style coordinates");
        assert!(!overlaps((1900, 400, 2300, 600), screen), "only a sliver on screen");
        assert!(overlaps((-1500, 100, -1100, 300), (-1920, 0, 1920, 1080)), "second monitor on the left");
    }
}

#[cfg(windows)]
mod imp {
    use std::os::windows::ffi::OsStrExt;
    use std::time::Duration;

    use windows_sys::Win32::Foundation::{HWND, RECT};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        FindWindowExW, FlashWindowEx, GetForegroundWindow, GetSystemMetrics, GetWindowLongW, GetWindowRect, GetWindowThreadProcessId, IsIconic, IsWindowVisible,
        MessageBoxW, PostMessageW, SetWindowPos, ShowWindow, FLASHWINFO, FLASHW_ALL, FLASHW_TIMERNOFG, GWL_EXSTYLE, HWND_TOPMOST, IDYES, MB_ICONINFORMATION, MB_ICONQUESTION,
        MB_OK, MB_SETFOREGROUND, MB_TOPMOST, MB_YESNO, SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN, SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN, SWP_NOACTIVATE, SWP_NOMOVE,
        SWP_NOSIZE, SWP_SHOWWINDOW, SW_MINIMIZE, SW_SHOWNOACTIVATE, WM_CLOSE, WS_EX_TOPMOST,
    };

    use super::{overlaps, surface_plan, Shown};

    fn wide(s: &str) -> Vec<u16> {
        std::ffi::OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect()
    }

    /// 이 프로세스가 띄운, 이 제목의 대화상자들.
    fn dialogs(title: &[u16]) -> Vec<HWND> {
        unsafe {
            let class = wide("#32770");
            let (mut found, mut after): (Vec<HWND>, HWND) = (vec![], std::ptr::null_mut());
            loop {
                after = FindWindowExW(std::ptr::null_mut(), after, class.as_ptr(), title.as_ptr());
                if after.is_null() {
                    return found;
                }
                let mut pid = 0u32;
                GetWindowThreadProcessId(after, &mut pid);
                if pid == std::process::id() {
                    found.push(after);
                }
            }
        }
    }

    fn read(hwnd: HWND) -> (Shown, RECT) {
        unsafe {
            let mut rect = RECT { left: 0, top: 0, right: 0, bottom: 0 };
            GetWindowRect(hwnd, &mut rect);
            let (x, y) = (GetSystemMetrics(SM_XVIRTUALSCREEN), GetSystemMetrics(SM_YVIRTUALSCREEN));
            let screen = (x, y, x + GetSystemMetrics(SM_CXVIRTUALSCREEN), y + GetSystemMetrics(SM_CYVIRTUALSCREEN));
            let shown = Shown {
                visible: IsWindowVisible(hwnd) != 0,
                minimized: IsIconic(hwnd) != 0,
                topmost: GetWindowLongW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_TOPMOST != 0,
                on_screen: overlaps((rect.left, rect.top, rect.right, rect.bottom), screen),
            };
            (shown, rect)
        }
    }

    /// 창 하나를 화면에 올린다(초점은 뺏지 않는다). 앞 창이 아니면 작업 표시줄도 깜빡인다.
    fn surface_one(hwnd: HWND) {
        unsafe {
            let (before, rect) = read(hwnd);
            let plan = surface_plan(before);
            if plan.restore || !before.visible {
                ShowWindow(hwnd, SW_SHOWNOACTIVATE); // 최소화·숨김 → 원래 크기로, 활성화 없이
            }
            if plan.recenter {
                let (w, h) = ((rect.right - rect.left).max(200), (rect.bottom - rect.top).max(100));
                let (x, y) = ((GetSystemMetrics(0) - w) / 2, (GetSystemMetrics(1) - h) / 2); // SM_CXSCREEN · SM_CYSCREEN(주 모니터)
                SetWindowPos(hwnd, HWND_TOPMOST, x.max(0), y.max(0), 0, 0, SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
            } else if plan.raise {
                SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
            }
            let front = GetForegroundWindow() == hwnd;
            if !front {
                let flash = FLASHWINFO { cbSize: std::mem::size_of::<FLASHWINFO>() as u32, hwnd, dwFlags: FLASHW_ALL | FLASHW_TIMERNOFG, uCount: 0, dwTimeout: 0 };
                FlashWindowEx(&flash);
            }
            let (after, _) = read(hwnd);
            log::info!("prompt window: before {before:?} → after {after:?}, foreground {front}, acted {plan:?}");
        }
    }

    /// MessageBox는 닫힐 때까지 돌아오지 않는다 — 옆 스레드가 창이 생기기를 기다렸다가 화면에 올린다.
    /// 뜬 직후 한 번, 1.5초 뒤 한 번 더(다른 창이 그 사이에 덮었거나 셸이 늦게 최소화한 경우).
    fn surface_later(title: &str) {
        let title = wide(title);
        std::thread::spawn(move || {
            let mut seen: Vec<HWND> = vec![];
            for _ in 0..50 {
                seen = dialogs(&title);
                if !seen.is_empty() {
                    break;
                }
                std::thread::sleep(Duration::from_millis(100));
            }
            if seen.is_empty() {
                log::warn!("prompt window: not found within 5s — could not check that it is on screen");
                return;
            }
            for pass in 0..2 {
                for hwnd in dialogs(&title) {
                    surface_one(hwnd);
                }
                if pass == 0 {
                    std::thread::sleep(Duration::from_millis(1500));
                }
            }
        });
    }

    pub fn selfcheck() -> Result<String, String> {
        const TITLE: &str = "NotchBridge — 창 표시 확인";
        std::thread::spawn(|| info(TITLE, "이 창은 자동으로 닫힙니다."));
        let title = wide(TITLE);
        let found = (0..50).find_map(|_| {
            std::thread::sleep(Duration::from_millis(100));
            dialogs(&title).first().copied()
        });
        let Some(hwnd) = found else { return Err("창이 5초 안에 생기지 않았습니다".into()) };
        // 첫 번째 올리기(뜬 직후)가 지난 뒤 최소화한다 — 두 번째 올리기(1.5초 뒤)가 되돌려야 한다.
        std::thread::sleep(Duration::from_millis(400));
        unsafe { ShowWindow(hwnd, SW_MINIMIZE) };
        let minimized = read(hwnd).0.minimized;
        std::thread::sleep(Duration::from_millis(2500));
        let (after, rect) = read(hwnd);
        unsafe { PostMessageW(hwnd, WM_CLOSE, 0, 0) };
        let detail = format!("최소화함 {minimized} → {after:?}, 위치 ({}, {})–({}, {})", rect.left, rect.top, rect.right, rect.bottom);
        if minimized && after.visible && !after.minimized && after.topmost && after.on_screen { Ok(detail) } else { Err(detail) }
    }

    pub fn ask(title: &str, text: &str) -> bool {
        let (t, m) = (wide(title), wide(text));
        surface_later(title);
        unsafe { MessageBoxW(std::ptr::null_mut(), m.as_ptr(), t.as_ptr(), MB_YESNO | MB_ICONQUESTION | MB_TOPMOST | MB_SETFOREGROUND) == IDYES }
    }

    pub fn info(title: &str, text: &str) {
        let (t, m) = (wide(title), wide(text));
        surface_later(title);
        unsafe {
            MessageBoxW(std::ptr::null_mut(), m.as_ptr(), t.as_ptr(), MB_OK | MB_ICONINFORMATION | MB_TOPMOST | MB_SETFOREGROUND);
        }
    }
}

#[cfg(not(windows))]
mod imp {
    pub fn ask(title: &str, text: &str) -> bool {
        rfd::MessageDialog::new()
            .set_title(title)
            .set_description(text)
            .set_buttons(rfd::MessageButtons::YesNo)
            .show()
            == rfd::MessageDialogResult::Yes
    }

    pub fn selfcheck() -> Result<String, String> {
        Ok("Windows가 아니라 확인하지 않음".into())
    }

    pub fn info(title: &str, text: &str) {
        let _ = rfd::MessageDialog::new().set_title(title).set_description(text).set_buttons(rfd::MessageButtons::Ok).show();
    }
}
