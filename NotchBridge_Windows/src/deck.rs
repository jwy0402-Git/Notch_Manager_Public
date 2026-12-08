//! Control Deck의 실행자(v0.1.4 B1) — 태블릿이 고른 동작을 이 PC에서 실행한다.
//!
//! 엔진(`nb_localsend::workspace`)이 신뢰·작업 공간 허용·동작 종류를 확인한 뒤에만 여기로 온다. 하는 일은 다섯 가지뿐이다:
//! 시작 메뉴의 앱 열기 · http(s) 주소 열기 · 단축키 · 미디어 키 · 화면 잠금/끄기. 셸 명령을 만들지 않는다(주소·바로 가기는 ShellExecute에 그대로 넘긴다).
//! 누가 무엇을 실행했는지 한 줄씩 남긴다(종류와 대상 이름만).
//!
//! 앱 목록 훑기와 키 표는 플랫폼과 무관해 macOS에서도 시험한다. 실제 실행은 Windows에서만 된다 — **Windows 실기에서 확인하지 않았다**.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use nb_localsend::workspace::{Chord, DeckApp, DeckCommand, DeckHost, DeckRunResult, DeckStats, MediaKey, SystemAction};
use sha2::{Digest, Sha256};

/// 시작 메뉴 폴더들에서 바로 가기(.lnk)를 모은다 — (ID, 이름, 경로). ID는 경로의 해시 앞 16자(경로를 태블릿에 내보내지 않는다).
/// 제거 프로그램·도움말·웹 링크 같은 것은 뺀다. 같은 이름이 여러 번 나오면 먼저 본 것(사용자 폴더가 먼저)을 쓴다.
pub fn scan_start_menu(roots: &[PathBuf]) -> Vec<(String, String, PathBuf)> {
    const SKIP: [&str; 8] = ["uninstall", "제거", "readme", "help", "도움말", "license", "website", "웹 사이트"];
    fn visit(dir: &Path, depth: usize, out: &mut Vec<(String, String, PathBuf)>, seen: &mut std::collections::HashSet<String>) {
        let Ok(entries) = std::fs::read_dir(dir) else { return };
        let mut entries: Vec<PathBuf> = entries.flatten().map(|e| e.path()).collect();
        entries.sort();
        for path in entries {
            if path.is_dir() {
                if depth > 0 {
                    visit(&path, depth - 1, out, seen);
                }
                continue;
            }
            if !path.extension().is_some_and(|e| e.eq_ignore_ascii_case("lnk")) {
                continue;
            }
            let Some(name) = path.file_stem().and_then(|s| s.to_str()).map(str::to_string) else { continue };
            let lower = name.to_lowercase();
            if SKIP.iter().any(|s| lower.contains(s)) || !seen.insert(lower) {
                continue;
            }
            let id = hex::encode(&Sha256::digest(path.to_string_lossy().to_lowercase().as_bytes())[..8]);
            out.push((id, name, path));
        }
    }
    let mut out = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for root in roots {
        visit(root, 3, &mut out, &mut seen);
    }
    out.sort_by(|a, b| a.1.to_lowercase().cmp(&b.1.to_lowercase()));
    out
}

/// 키 이름 → Windows 가상 키 코드와 "확장 키" 여부. 모르는 키(예: f21 이상은 있다, 없는 이름)는 None.
pub fn virtual_key(name: &str) -> Option<(u16, bool)> {
    let bytes = name.as_bytes();
    if bytes.len() == 1 && (bytes[0].is_ascii_lowercase() || bytes[0].is_ascii_digit()) {
        return Some((bytes[0].to_ascii_uppercase() as u16, false));
    }
    if let Some(n) = name.strip_prefix('f').and_then(|n| n.parse::<u16>().ok())
        && (1..=24).contains(&n)
    {
        return Some((0x70 + n - 1, false));
    }
    Some(match name {
        "enter" => (0x0D, false),
        "tab" => (0x09, false),
        "space" => (0x20, false),
        "escape" => (0x1B, false),
        "backspace" => (0x08, false),
        "delete" => (0x2E, true),
        "up" => (0x26, true),
        "down" => (0x28, true),
        "left" => (0x25, true),
        "right" => (0x27, true),
        "home" => (0x24, true),
        "end" => (0x23, true),
        "pageup" => (0x21, true),
        "pagedown" => (0x22, true),
        "minus" => (0xBD, false),
        "equal" => (0xBB, false),
        "comma" => (0xBC, false),
        "period" => (0xBE, false),
        "slash" => (0xBF, false),
        "semicolon" => (0xBA, false),
        "quote" => (0xDE, false),
        "bracketleft" => (0xDB, false),
        "bracketright" => (0xDD, false),
        "backslash" => (0xDC, false),
        "grave" => (0xC0, false),
        _ => return None,
    })
}

/// 단축키를 누르는 순서: 보조 키 누름 → 키 누름 → 키 뗌 → 보조 키 뗌(거꾸로). (가상 키, 확장 키, 누름)
pub fn key_sequence(chord: &Chord) -> Option<Vec<(u16, bool, bool)>> {
    let (key, extended) = virtual_key(&chord.key)?;
    let mut modifiers = Vec::new();
    if chord.control {
        modifiers.push(0x11);
    }
    if chord.alt {
        modifiers.push(0x12);
    }
    if chord.shift {
        modifiers.push(0x10);
    }
    if chord.meta {
        modifiers.push(0x5B);
    }
    let mut out: Vec<(u16, bool, bool)> = modifiers.iter().map(|m| (*m, false, true)).collect();
    out.push((key, extended, true));
    out.push((key, extended, false));
    out.extend(modifiers.iter().rev().map(|m| (*m, false, false)));
    Some(out)
}

pub fn media_key(key: MediaKey) -> u16 {
    match key {
        MediaKey::PlayPause => 0xB3,
        MediaKey::Next => 0xB0,
        MediaKey::Previous => 0xB1,
        MediaKey::VolumeUp => 0xAF,
        MediaKey::VolumeDown => 0xAE,
        MediaKey::Mute => 0xAD,
    }
}

/// 이 PC의 실행자. 앱 목록은 1분 동안 다시 훑지 않는다.
#[derive(Default)]
pub struct PlatformDeck {
    apps: Mutex<Option<(Instant, Vec<(String, String, PathBuf)>)>>,
    cpu: Mutex<Option<(u64, u64)>>,
}

impl PlatformDeck {
    fn scanned(&self) -> Vec<(String, String, PathBuf)> {
        let mut cache = self.apps.lock().unwrap();
        if let Some((at, list)) = cache.as_ref()
            && at.elapsed() < Duration::from_secs(60)
        {
            return list.clone();
        }
        let list = scan_start_menu(&imp::start_menu_roots());
        *cache = Some((Instant::now(), list.clone()));
        list
    }
}

impl DeckHost for PlatformDeck {
    fn apps(&self) -> Vec<DeckApp> {
        self.scanned().into_iter().map(|(id, name, _)| DeckApp { id, name, running: None }).collect()
    }

    fn keys_available(&self) -> bool {
        cfg!(windows)
    }

    fn stats(&self) -> DeckStats {
        imp::stats(&self.cpu)
    }

    /// 앱 아이콘은 아직 내보내지 않는다(v0.1.4 B1) — 태블릿은 이름만 보인다.
    fn icon(&self, _app_id: &str) -> Option<Vec<u8>> {
        None
    }

    fn run(&self, command: &DeckCommand, from: &str) -> DeckRunResult {
        let who: String = from.chars().take(8).collect();
        match command {
            DeckCommand::App(id) => {
                let apps: HashMap<String, (String, PathBuf)> = self.scanned().into_iter().map(|(id, name, path)| (id, (name, path))).collect();
                let Some((name, path)) = apps.get(id) else { return DeckRunResult::failed("앱을 찾지 못했습니다.") };
                log::info!("[Deck] {who} app {name}");
                if imp::shell_open(&path.to_string_lossy()) { DeckRunResult::ok() } else { DeckRunResult::failed("앱을 열지 못했습니다.") }
            }
            DeckCommand::Url(url) => {
                log::info!("[Deck] {who} url");
                if imp::shell_open(url) { DeckRunResult::ok() } else { DeckRunResult::failed("주소를 열지 못했습니다.") }
            }
            DeckCommand::Keys(chord) => {
                log::info!("[Deck] {who} keys {}", chord.canonical());
                match key_sequence(chord) {
                    Some(sequence) if imp::send_keys(&sequence) => DeckRunResult::ok(),
                    Some(_) => DeckRunResult::failed("단축키를 보내지 못했습니다(관리자 권한으로 실행 중인 창에는 보낼 수 없습니다)."),
                    None => DeckRunResult::failed(format!("이 PC에 없는 키입니다({}).", chord.key)),
                }
            }
            DeckCommand::Media(key) => {
                log::info!("[Deck] {who} media {key:?}");
                let vk = media_key(*key);
                if imp::send_keys(&[(vk, true, true), (vk, true, false)]) { DeckRunResult::ok() } else { DeckRunResult::failed("미디어 키를 보내지 못했습니다.") }
            }
            DeckCommand::System(action) => {
                log::info!("[Deck] {who} system {action:?}");
                let done = match action {
                    SystemAction::LockScreen => imp::lock_screen(),
                    SystemAction::SleepDisplay => imp::sleep_display(),
                };
                if done { DeckRunResult::ok() } else { DeckRunResult::failed("실행하지 못했습니다.") }
            }
        }
    }
}

#[cfg(windows)]
mod imp {
    use super::*;
    use windows_sys::Win32::Foundation::{CloseHandle, FILETIME};
    use windows_sys::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;
    use windows_sys::Win32::System::Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS};
    use windows_sys::Win32::System::Shutdown::LockWorkStation;
    use windows_sys::Win32::System::SystemInformation::{GetTickCount64, GlobalMemoryStatusEx, MEMORYSTATUSEX};
    use windows_sys::Win32::System::Threading::{GetSystemTimes, OpenProcess, QueryFullProcessImageNameW, PROCESS_QUERY_LIMITED_INFORMATION};
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{SendInput, INPUT, INPUT_0, INPUT_KEYBOARD, KEYBDINPUT, KEYEVENTF_EXTENDEDKEY, KEYEVENTF_KEYUP};
    use windows_sys::Win32::UI::Shell::ShellExecuteW;
    use windows_sys::Win32::UI::WindowsAndMessaging::{GetForegroundWindow, GetWindowThreadProcessId, PostMessageW, HWND_BROADCAST, SC_MONITORPOWER, SW_SHOWNORMAL, WM_SYSCOMMAND};

    fn wide(s: &str) -> Vec<u16> {
        s.encode_utf16().chain(std::iter::once(0)).collect()
    }

    pub fn start_menu_roots() -> Vec<PathBuf> {
        // 사용자 폴더가 먼저(같은 이름이면 사용자 것을 쓴다).
        ["APPDATA", "ProgramData"].iter().filter_map(|v| std::env::var_os(v)).map(|base| PathBuf::from(base).join("Microsoft\\Windows\\Start Menu\\Programs")).collect()
    }

    /// 바로 가기·주소를 기본 프로그램으로 연다. 인자는 넘기지 않는다.
    pub fn shell_open(target: &str) -> bool {
        let (verb, file) = (wide("open"), wide(target));
        let result = unsafe { ShellExecuteW(std::ptr::null_mut(), verb.as_ptr(), file.as_ptr(), std::ptr::null(), std::ptr::null(), SW_SHOWNORMAL) };
        result as isize > 32
    }

    pub fn send_keys(sequence: &[(u16, bool, bool)]) -> bool {
        let inputs: Vec<INPUT> = sequence
            .iter()
            .map(|(vk, extended, down)| INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 {
                    ki: KEYBDINPUT { wVk: *vk, wScan: 0, dwFlags: (if *extended { KEYEVENTF_EXTENDEDKEY } else { 0 }) | (if *down { 0 } else { KEYEVENTF_KEYUP }), time: 0, dwExtraInfo: 0 },
                },
            })
            .collect();
        let sent = unsafe { SendInput(inputs.len() as u32, inputs.as_ptr(), std::mem::size_of::<INPUT>() as i32) };
        sent as usize == inputs.len()
    }

    pub fn lock_screen() -> bool {
        unsafe { LockWorkStation() != 0 }
    }

    pub fn sleep_display() -> bool {
        // 2 = 화면 끄기.
        unsafe { PostMessageW(HWND_BROADCAST, WM_SYSCOMMAND, SC_MONITORPOWER as usize, 2) != 0 }
    }

    fn filetime(t: &FILETIME) -> u64 {
        ((t.dwHighDateTime as u64) << 32) | t.dwLowDateTime as u64
    }

    pub fn stats(last: &Mutex<Option<(u64, u64)>>) -> DeckStats {
        let mut stats = DeckStats::default();
        unsafe {
            let zero = FILETIME { dwLowDateTime: 0, dwHighDateTime: 0 };
            let (mut idle, mut kernel, mut user) = (zero, zero, zero);
            if GetSystemTimes(&mut idle, &mut kernel, &mut user) != 0 {
                // kernel에는 idle이 들어 있다.
                let total = filetime(&kernel) + filetime(&user);
                let busy = total.saturating_sub(filetime(&idle));
                let previous = last.lock().unwrap().replace((busy, total));
                if let Some((b, t)) = previous
                    && total > t
                    && busy >= b
                {
                    stats.cpu = Some(((busy - b) as f64 / (total - t) as f64).min(1.0));
                }
            }
            let mut memory: MEMORYSTATUSEX = std::mem::zeroed();
            memory.dwLength = std::mem::size_of::<MEMORYSTATUSEX>() as u32;
            if GlobalMemoryStatusEx(&mut memory) != 0 {
                stats.memory_total = Some(memory.ullTotalPhys);
                stats.memory_used = Some(memory.ullTotalPhys.saturating_sub(memory.ullAvailPhys));
            }
            let drive = wide(&std::env::var("SystemDrive").map(|d| format!("{d}\\")).unwrap_or_else(|_| "C:\\".into()));
            let (mut free, mut total) = (0u64, 0u64);
            if GetDiskFreeSpaceExW(drive.as_ptr(), &mut free, &mut total, std::ptr::null_mut()) != 0 {
                stats.disk_free = Some(free);
                stats.disk_total = Some(total);
            }
            let mut power: SYSTEM_POWER_STATUS = std::mem::zeroed();
            // BatteryFlag 128 = 배터리 없음, BatteryLifePercent 255 = 모름.
            if GetSystemPowerStatus(&mut power) != 0 && power.BatteryFlag & 128 == 0 && power.BatteryLifePercent <= 100 {
                stats.battery = Some(power.BatteryLifePercent as f64 / 100.0);
                stats.charging = Some(power.ACLineStatus == 1);
            }
            stats.uptime_seconds = Some(GetTickCount64() / 1000);
            stats.front_app = front_app();
        }
        stats
    }

    /// 맨 앞 창의 프로그램 이름(실행 파일 이름 — 창 제목은 문서 이름이 들어 있을 수 있어 쓰지 않는다).
    unsafe fn front_app() -> Option<String> {
        unsafe {
            let window = GetForegroundWindow();
            if window.is_null() {
                return None;
            }
            let mut pid = 0u32;
            GetWindowThreadProcessId(window, &mut pid);
            let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
            if process.is_null() {
                return None;
            }
            let mut buffer = [0u16; 520];
            let mut length = buffer.len() as u32;
            let ok = QueryFullProcessImageNameW(process, 0, buffer.as_mut_ptr(), &mut length) != 0;
            CloseHandle(process);
            if !ok {
                return None;
            }
            let path = String::from_utf16_lossy(&buffer[..length as usize]);
            Path::new(&path).file_stem().and_then(|s| s.to_str()).map(str::to_string)
        }
    }
}

#[cfg(not(windows))]
mod imp {
    use super::*;

    pub fn start_menu_roots() -> Vec<PathBuf> {
        vec![]
    }
    pub fn shell_open(_target: &str) -> bool {
        false
    }
    pub fn send_keys(_sequence: &[(u16, bool, bool)]) -> bool {
        false
    }
    pub fn lock_screen() -> bool {
        false
    }
    pub fn sleep_display() -> bool {
        false
    }
    pub fn stats(_last: &Mutex<Option<(u64, u64)>>) -> DeckStats {
        DeckStats::default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_contract_key_has_a_virtual_key_and_chords_press_in_order() {
        let contract: serde_json::Value = serde_json::from_str(include_str!("../../NotchBridge_Shared/contracts/deck.json")).unwrap();
        for chord in contract["chords"].as_array().unwrap() {
            let parsed = Chord::parse(chord["canonical"].as_str().unwrap()).unwrap();
            assert!(key_sequence(&parsed).is_some(), "{chord}");
        }
        for name in ["a", "z", "0", "9", "f1", "f24", "enter", "grave", "pagedown"] {
            assert!(virtual_key(name).is_some(), "{name}");
        }
        assert_eq!(virtual_key("a"), Some((0x41, false)));
        assert_eq!(virtual_key("f12"), Some((0x7B, false)));
        assert_eq!(virtual_key("left"), Some((0x25, true)));
        assert_eq!(virtual_key("f25"), None);
        assert_eq!(virtual_key("hyper"), None);
        // ctrl+shift+esc: 보조 키를 먼저 누르고, 거꾸로 뗀다.
        let sequence = key_sequence(&Chord::parse("ctrl+shift+escape").unwrap()).unwrap();
        assert_eq!(sequence, vec![(0x11, false, true), (0x10, false, true), (0x1B, false, true), (0x1B, false, false), (0x10, false, false), (0x11, false, false)]);
        assert_eq!(key_sequence(&Chord::parse("win+d").unwrap()).unwrap()[0], (0x5B, false, true));
        assert_eq!(media_key(MediaKey::Mute), 0xAD);
    }

    #[test]
    fn the_app_list_comes_from_start_menu_shortcuts_without_exposing_paths() {
        let dir = std::env::temp_dir().join(format!("nb-deck-{:x}", rand::random::<u64>()));
        let (user, all) = (dir.join("user"), dir.join("all"));
        std::fs::create_dir_all(user.join("Microsoft Office")).unwrap();
        std::fs::create_dir_all(all.join("Vendor/Tools/Deep/TooDeep")).unwrap();
        for file in ["user/Excel.lnk", "user/Microsoft Office/Word.LNK", "user/Uninstall Tool.lnk", "user/notes.txt", "all/Excel.lnk", "all/메모장.lnk", "all/Vendor/Tools/Deep/TooDeep/Hidden.lnk", "all/Vendor/제품 제거.lnk"] {
            std::fs::write(dir.join(file), b"").unwrap();
        }
        let apps = scan_start_menu(&[user.clone(), all, dir.join("missing")]);
        assert_eq!(apps.iter().map(|a| a.1.as_str()).collect::<Vec<_>>(), ["Excel", "Word", "메모장"]);
        // 같은 이름은 먼저 준 폴더(사용자)의 것.
        assert!(apps[0].2.starts_with(&user));
        for (id, _, _) in &apps {
            assert!(id.len() == 16 && id.chars().all(|c| c.is_ascii_hexdigit()), "{id}");
        }
        assert_eq!(apps.iter().map(|a| &a.0).collect::<std::collections::HashSet<_>>().len(), 3);
        // 실행자는 목록에 없는 앱을 열지 않는다.
        let deck = PlatformDeck::default();
        assert!(!deck.run(&DeckCommand::App("0000000000000000".into()), "AABBCCDDEE").ok);
        let _ = std::fs::remove_dir_all(dir);
    }
}
