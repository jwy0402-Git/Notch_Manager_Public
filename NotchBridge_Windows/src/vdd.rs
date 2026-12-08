//! 확장 모니터용 가상 디스플레이 드라이버(v0.1.4 B1) — 선택 설치.
//!
//! NotchBridge는 이 드라이버 없이도 PC 화면을 그대로 비춘다. 설치하면 Windows에 모니터가 하나 더 생기고(가상 모니터),
//! 화면 공유는 그 모니터를 보낸다 = 태블릿이 확장 모니터가 된다.
//!
//! 드라이버는 남이 만든 것이다: Virtual Display Driver(MttVDD, MIT, SignPath Foundation 서명) — `vendor/vdd/README.md`.
//! 설치는 관리자 권한이 필요하다(Windows가 한 번 묻는다). 게시자 인증서를 신뢰 저장소에 넣지 않는다 — Windows의 확인 창을 그대로 둔다.
//! 드라이버 설정은 `%ProgramData%\NotchBridge\VDD`에 둔다(드라이버의 기본 `C:\VirtualDisplayDriver` 대신).

use std::path::{Path, PathBuf};

pub const HARDWARE_ID: &str = "Root\\MttVDD";
pub const INF_NAME: &str = "MttVDD.inf";
pub const DRIVER_FILES: [&str; 3] = ["MttVDD.inf", "MttVDD.dll", "MttVDD.cat"];
pub const SETTINGS_NAME: &str = "vdd_settings.xml";

/// 가상 모니터가 낼 수 있는 해상도(첫 줄이 기본). 태블릿(16:10)에 맞춘 것과 흔한 것.
/// 큰 해상도는 PC의 인코딩 부담이 크다 — 기본은 1920×1200.
pub const RESOLUTIONS: [(u32, u32); 5] = [(1920, 1200), (2560, 1600), (2800, 1752), (1920, 1080), (1280, 800)];

/// 드라이버가 준 설정 틀에서 해상도·주사율 목록만 우리 것으로 바꾼다(나머지 설정은 그대로 둔다).
pub fn settings_xml(template: &str, resolutions: &[(u32, u32)]) -> Option<String> {
    let block = |text: &str, tag: &str, body: &str| -> Option<String> {
        let (open, close) = (format!("<{tag}>"), format!("</{tag}>"));
        let start = text.find(&open)?;
        let end = start + text[start..].find(&close)? + close.len();
        Some(format!("{}{open}\n{body}    {close}{}", &text[..start], &text[end..]))
    };
    let list: String = resolutions
        .iter()
        .map(|(w, h)| format!("        <resolution>\n            <width>{w}</width>\n            <height>{h}</height>\n            <refresh_rate>60</refresh_rate>\n        </resolution>\n"))
        .collect();
    let text = block(template, "resolutions", &list)?;
    block(&text, "global", "        <g_refresh_rate>60</g_refresh_rate>\n")
}

/// 실행 파일 옆의 드라이버 폴더(설치본의 `vdd\`).
pub fn bundled_dir() -> Option<PathBuf> {
    let dir = std::env::current_exe().ok()?.parent()?.join("vdd");
    DRIVER_FILES.iter().all(|f| dir.join(f).is_file()).then_some(dir)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Installed {
    Done,
    /// 설치됐지만 Windows를 다시 시작해야 쓴다.
    RebootRequired,
}

/// 명령줄(`notchbridge-cli vdd …`)의 종료 코드.
pub const EXIT_OK: i32 = 0;
pub const EXIT_FAILED: i32 = 1;
pub const EXIT_REBOOT: i32 = 2;
/// 사용자가 관리자 권한 창에서 "아니요"를 눌렀다.
pub const EXIT_CANCELLED: i32 = 3;

/// 드라이버 장치가 있는가(가상 모니터가 켜져 있는지는 화면 목록으로 본다).
pub fn installed() -> bool {
    imp::installed()
}

/// 드라이버 장치의 상태(Windows 장치 관리자가 보는 것).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DeviceState {
    /// 장치가 없다(설치하지 않았다).
    Missing,
    /// 잘 돌고 있다.
    Running,
    /// Windows를 다시 시작해야 돈다.
    NeedsRestart,
    /// 사용자가(또는 정책이) 꺼 두었다.
    Disabled,
    /// 문제가 있다 — 장치 관리자의 "코드 N".
    Problem(u32),
    /// 설치는 됐지만 아직 시작하지 않았다.
    Stopped,
}

/// 장치 상태 비트와 문제 코드를 읽는다(장치 관리자와 같은 규칙).
pub fn device_state(status: u32, problem: u32) -> DeviceState {
    const DN_STARTED: u32 = 0x8;
    const DN_NEED_RESTART: u32 = 0x100;
    const DN_HAS_PROBLEM: u32 = 0x400;
    const CM_PROB_NEED_RESTART: u32 = 14;
    const CM_PROB_DISABLED: u32 = 22;
    if status & DN_HAS_PROBLEM != 0 {
        return match problem {
            CM_PROB_NEED_RESTART => DeviceState::NeedsRestart,
            CM_PROB_DISABLED => DeviceState::Disabled,
            code => DeviceState::Problem(code),
        };
    }
    if status & DN_NEED_RESTART != 0 {
        DeviceState::NeedsRestart
    } else if status & DN_STARTED != 0 {
        DeviceState::Running
    } else {
        DeviceState::Stopped
    }
}

pub fn state() -> DeviceState {
    imp::state()
}

/// 상태를 사용자에게 보일 말로.
pub fn state_label(state: DeviceState, monitor_present: bool) -> String {
    match (state, monitor_present) {
        (_, true) => "가상 모니터가 켜져 있습니다 — 태블릿은 확장 모니터가 됩니다.".into(),
        (DeviceState::Missing, _) => "가상 모니터가 없습니다 — 지금은 주 모니터를 그대로 비춥니다.".into(),
        (DeviceState::NeedsRestart, _) => "드라이버를 설치했습니다. Windows를 다시 시작해야 가상 모니터가 생깁니다.".into(),
        (DeviceState::Disabled, _) => "드라이버 장치가 꺼져 있습니다. 장치 관리자 › 디스플레이 어댑터 › Virtual Display Driver를 \"사용\"으로 바꿔 주세요.".into(),
        (DeviceState::Problem(code), _) => format!("드라이버 장치에 문제가 있습니다(장치 관리자 코드 {code}). 드라이버를 제거한 뒤 다시 설치해 보세요."),
        (DeviceState::Stopped, _) => "드라이버는 설치됐지만 시작되지 않았습니다. Windows를 다시 시작해 보세요.".into(),
        (DeviceState::Running, _) => "드라이버는 돌고 있지만 가상 모니터가 보이지 않습니다. Windows 설정 › 디스플레이에서 \"감지\"를 누르거나 화면을 \"확장\"으로 바꿔 주세요.".into(),
    }
}

/// 드라이버가 스스로 기록을 남기게 설정을 바꾼다(진단용 — 가상 모니터가 왜 안 생기는지 드라이버의 말을 듣는다).
pub fn with_driver_log(xml: &str, on: bool) -> String {
    let (from, to) = if on { ("false", "true") } else { ("true", "false") };
    ["logging", "debuglogging"].iter().fold(xml.to_string(), |text, tag| text.replace(&format!("<{tag}>{from}</{tag}>"), &format!("<{tag}>{to}</{tag}>")))
}

/// 드라이버 기록의 끝부분(가장 새 파일의 마지막 `lines`줄).
pub fn log_tail(dir: &Path, lines: usize) -> String {
    let newest = std::fs::read_dir(dir).ok().into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x == "txt")).max();
    let Some(file) = newest else { return format!("(드라이버 기록 없음: {})", dir.display()) };
    let text = String::from_utf8_lossy(&std::fs::read(&file).unwrap_or_default()).into_owned();
    let all: Vec<&str> = text.lines().collect();
    format!("{} ({}줄)\n{}", file.display(), all.len(), all[all.len().saturating_sub(lines)..].join("\n"))
}

/// 진단(관리자 권한): 드라이버 기록을 켜고 장치를 다시 시작한 뒤, 장치 상태·Windows가 보는 화면 장치·드라이버 기록을 모아 돌려준다.
pub fn diagnose() -> String {
    imp::diagnose()
}

/// 드라이버를 설치한다(관리자 권한으로 실행해야 한다). 이미 있으면 드라이버만 다시 맞춘다.
pub fn install(dir: &Path) -> Result<Installed, String> {
    for name in DRIVER_FILES {
        if !dir.join(name).is_file() {
            return Err(format!("드라이버 파일이 없습니다: {}", dir.join(name).display()));
        }
    }
    imp::install(dir)
}

/// 드라이버 장치를 없앤다(관리자 권한). 설정 폴더는 남긴다.
pub fn remove() -> Result<u32, String> {
    imp::remove()
}

/// 관리자 권한으로 `notchbridge-cli vdd <action>`을 돌리고 끝날 때까지 기다린다(Windows가 권한을 묻는다). 종료 코드를 돌려준다.
pub fn run_elevated(action: &str) -> i32 {
    imp::run_elevated(&format!("vdd {action}"))
}

/// 관리자 권한으로 `notchbridge-cli <command>`를 돌린다(USB 직접 연결 설정 등).
pub fn run_elevated_command(command: &str) -> i32 {
    imp::run_elevated(command)
}

/// 종료 코드를 사용자에게 보일 말로.
pub fn describe(action: &str, code: i32) -> String {
    match (action, code) {
        ("install", EXIT_OK) => "확장 모니터 드라이버를 설치했습니다. Windows 설정 › 디스플레이에 모니터가 하나 더 보입니다.".into(),
        ("install", EXIT_REBOOT) => "확장 모니터 드라이버를 설치했습니다. Windows를 다시 시작하면 쓸 수 있습니다.".into(),
        ("remove", EXIT_OK) => "확장 모니터 드라이버를 제거했습니다.".into(),
        ("reinstall", EXIT_OK) => "확장 모니터 드라이버를 다시 설치했습니다. Windows 설정 › 디스플레이에 모니터가 하나 더 보이는지 확인해 주세요.".into(),
        ("reinstall", EXIT_REBOOT) => "확장 모니터 드라이버를 다시 설치했습니다. Windows를 다시 시작하면 쓸 수 있습니다.".into(),
        ("diagnose", EXIT_OK) => "진단을 마쳤습니다. \"로그 폴더 열기\"의 vdd.log를 보내 주세요.".into(),
        ("remove", EXIT_REBOOT) => "확장 모니터 드라이버를 제거했습니다. Windows를 다시 시작하면 마무리됩니다.".into(),
        (_, EXIT_CANCELLED) => "관리자 권한을 허용하지 않아 아무것도 바꾸지 않았습니다.".into(),
        _ => "하지 못했습니다. 회사 PC는 드라이버 설치가 막혀 있을 수 있습니다 — 로그 폴더의 vdd.log를 확인해 주세요.".into(),
    }
}

#[cfg(windows)]
mod imp {
    use super::*;
    use windows_sys::core::GUID;
    use windows_sys::Win32::Devices::DeviceAndDriverInstallation::{
        SetupDiCallClassInstaller, SetupDiCreateDeviceInfoList, SetupDiCreateDeviceInfoW, SetupDiDestroyDeviceInfoList, SetupDiEnumDeviceInfo, SetupDiGetClassDevsW, SetupDiGetDeviceRegistryPropertyW,
        SetupDiSetDeviceRegistryPropertyW, UpdateDriverForPlugAndPlayDevicesW, SetupDiSetClassInstallParamsW, SP_PROPCHANGE_PARAMS, SP_CLASSINSTALL_HEADER, DIF_PROPERTYCHANGE, DICS_PROPCHANGE, DICS_FLAG_GLOBAL, CM_Get_DevNode_Status, DICD_GENERATE_ID, DIF_REGISTERDEVICE, DIF_REMOVE, HDEVINFO, INSTALLFLAG_FORCE, SPDRP_HARDWAREID, SP_DEVINFO_DATA,
    };
    use windows_sys::Win32::Foundation::{CloseHandle, GetLastError, INVALID_HANDLE_VALUE};
    use windows_sys::Win32::System::Registry::{RegCloseKey, RegCreateKeyExW, RegSetValueExW, HKEY, HKEY_LOCAL_MACHINE, KEY_WRITE, REG_SZ};
    use windows_sys::Win32::System::Threading::{GetExitCodeProcess, WaitForSingleObject, INFINITE};
    use windows_sys::Win32::UI::Shell::{ShellExecuteExW, SEE_MASK_NOCLOSEPROCESS, SHELLEXECUTEINFOW};

    /// Display 클래스.
    const DISPLAY_CLASS: GUID = GUID { data1: 0x4D36E968, data2: 0xE325, data3: 0x11CE, data4: [0xBF, 0xC1, 0x08, 0x00, 0x2B, 0xE1, 0x03, 0x18] };
    const ERROR_CANCELLED: u32 = 1223;

    fn wide(s: &str) -> Vec<u16> {
        s.encode_utf16().chain(std::iter::once(0)).collect()
    }

    fn fresh() -> SP_DEVINFO_DATA {
        let mut data: SP_DEVINFO_DATA = unsafe { std::mem::zeroed() };
        data.cbSize = std::mem::size_of::<SP_DEVINFO_DATA>() as u32;
        data
    }

    /// 우리 하드웨어 ID를 가진 장치마다 `each`를 부른다. 부른 횟수.
    fn for_each_device(mut each: impl FnMut(HDEVINFO, &SP_DEVINFO_DATA)) -> u32 {
        let mut count = 0;
        unsafe {
            // 꺼 둔 장치도 본다(DIGCF_PRESENT를 쓰지 않는다).
            let set = SetupDiGetClassDevsW(&DISPLAY_CLASS, std::ptr::null(), std::ptr::null_mut(), 0);
            if set == INVALID_HANDLE_VALUE as HDEVINFO {
                return 0;
            }
            let mut index = 0;
            loop {
                let mut data = fresh();
                if SetupDiEnumDeviceInfo(set, index, &mut data) == 0 {
                    break;
                }
                index += 1;
                let mut buffer = [0u16; 512];
                let ok = SetupDiGetDeviceRegistryPropertyW(set, &data, SPDRP_HARDWAREID, std::ptr::null_mut(), buffer.as_mut_ptr().cast(), (buffer.len() * 2) as u32, std::ptr::null_mut());
                if ok == 0 {
                    continue;
                }
                // REG_MULTI_SZ: NUL로 나뉜 ID들.
                let ours = buffer.split(|c| *c == 0).take_while(|s| !s.is_empty()).any(|s| String::from_utf16_lossy(s).eq_ignore_ascii_case(HARDWARE_ID));
                if ours {
                    count += 1;
                    each(set, &data);
                }
            }
            SetupDiDestroyDeviceInfoList(set);
        }
        count
    }

    pub fn installed() -> bool {
        for_each_device(|_, _| {}) > 0
    }

    pub fn state() -> DeviceState {
        let mut found = DeviceState::Missing;
        for_each_device(|_, data| {
            let (mut status, mut problem) = (0u32, 0u32);
            let result = unsafe { CM_Get_DevNode_Status(&mut status, &mut problem, data.DevInst, 0) };
            let state = if result == 0 { device_state(status, problem) } else { DeviceState::Stopped };
            // 장치가 여럿이면 도는 것을 앞세운다.
            if found == DeviceState::Missing || state == DeviceState::Running {
                found = state;
            }
        });
        found
    }

    /// 장치를 다시 시작한다(설정을 다시 읽게) — 실패하면 오류 코드.
    fn restart_device() -> Vec<u32> {
        let mut results = vec![];
        for_each_device(|set, data| unsafe {
            let params = SP_PROPCHANGE_PARAMS {
                ClassInstallHeader: SP_CLASSINSTALL_HEADER { cbSize: std::mem::size_of::<SP_CLASSINSTALL_HEADER>() as u32, InstallFunction: DIF_PROPERTYCHANGE },
                StateChange: DICS_PROPCHANGE,
                Scope: DICS_FLAG_GLOBAL,
                HwProfile: 0,
            };
            let ok = SetupDiSetClassInstallParamsW(set, data, &params.ClassInstallHeader, std::mem::size_of::<SP_PROPCHANGE_PARAMS>() as u32) != 0 && SetupDiCallClassInstaller(DIF_PROPERTYCHANGE, set, data) != 0;
            results.push(if ok { 0 } else { GetLastError() });
        });
        results
    }

    pub fn diagnose() -> String {
        let dir = settings_dir();
        let file = dir.join(SETTINGS_NAME);
        let mut out = String::new();
        let command = |program: &str, args: &[&str]| {
            use std::os::windows::process::CommandExt;
            std::process::Command::new(program).args(args).creation_flags(0x0800_0000).output().map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string()).unwrap_or_else(|e| format!("({e})"))
        };
        out.push_str(&format!("windows: {}\n", command("cmd", &["/c", "ver"])));
        out.push_str(&format!("uptime: {} min\n", crate::platform::uptime_seconds() / 60));
        out.push_str(&format!("device before: {:?}\n", state()));
        match std::fs::read_to_string(&file) {
            Ok(text) => {
                let written = std::fs::write(&file, with_driver_log(&text, true));
                out.push_str(&format!("settings: {} ({} bytes), driver log on: {written:?}\n", file.display(), text.len()));
            }
            Err(e) => out.push_str(&format!("settings: {} — {e}\n", file.display())),
        }
        out.push_str(&format!("device restart: {:?} (0 = ok)\n", restart_device()));
        std::thread::sleep(std::time::Duration::from_secs(12));
        out.push_str(&format!("device after: {:?}\n", state()));
        out.push_str("display devices (Windows):\n");
        for line in crate::display::PlatformDisplay::display_devices() {
            out.push_str(&format!("  {line}\n"));
        }
        out.push_str(&format!("driver log: {}\n", log_tail(&dir.join("Logs"), 1500)));
        // 기록은 진단할 때만 켠다(디버그 기록은 파일이 커진다) — 다음에 장치가 시작될 때부터 꺼진다.
        if let Ok(text) = std::fs::read_to_string(&file) {
            let _ = std::fs::write(&file, with_driver_log(&text, false));
        }
        out
    }

    fn settings_dir() -> PathBuf {
        PathBuf::from(std::env::var_os("ProgramData").unwrap_or_else(|| "C:\\ProgramData".into())).join("NotchBridge").join("VDD")
    }

    /// 드라이버가 읽을 설정을 둔다(이미 있으면 사용자가 고쳤을 수 있으니 그대로 둔다)와 그 폴더를 드라이버에 알린다.
    fn prepare_settings(dir: &Path) -> Result<(), String> {
        let target = settings_dir();
        std::fs::create_dir_all(&target).map_err(|e| format!("설정 폴더를 만들지 못했습니다: {e}"))?;
        let file = target.join(SETTINGS_NAME);
        // 늘 새로 쓴다 — 드라이버 판이 바뀌면 설정 틀도 바뀐다(해상도는 Windows 설정에서 고르므로 여기에 사용자 값이 없다).
        {
            let template = std::fs::read_to_string(dir.join(SETTINGS_NAME)).unwrap_or_else(|_| include_str!("../vendor/vdd/vdd_settings.xml").to_string());
            let text = settings_xml(&template, &RESOLUTIONS).ok_or("설정 틀을 읽지 못했습니다")?;
            std::fs::write(&file, text).map_err(|e| format!("설정을 쓰지 못했습니다: {e}"))?;
        }
        unsafe {
            let mut key: HKEY = std::ptr::null_mut();
            let path = wide("SOFTWARE\\MikeTheTech\\VirtualDisplayDriver");
            let status = RegCreateKeyExW(HKEY_LOCAL_MACHINE, path.as_ptr(), 0, std::ptr::null(), 0, KEY_WRITE, std::ptr::null(), &mut key, std::ptr::null_mut());
            if status != 0 {
                return Err(format!("레지스트리에 쓰지 못했습니다({status}) — 관리자 권한이 필요합니다"));
            }
            let value = wide(&target.to_string_lossy());
            let status = RegSetValueExW(key, wide("VDDPATH").as_ptr(), 0, REG_SZ, value.as_ptr().cast(), (value.len() * 2) as u32);
            RegCloseKey(key);
            if status != 0 {
                return Err(format!("레지스트리에 쓰지 못했습니다({status})"));
            }
        }
        Ok(())
    }

    /// 루트 장치를 하나 만든다(devcon install과 같은 순서). 만든 장치의 손잡이를 돌려준다 — 드라이버 설치가 실패하면 지운다.
    fn create_device() -> Result<(HDEVINFO, SP_DEVINFO_DATA), String> {
        unsafe {
            let set = SetupDiCreateDeviceInfoList(&DISPLAY_CLASS, std::ptr::null_mut());
            if set == INVALID_HANDLE_VALUE as HDEVINFO {
                return Err(format!("장치 목록을 만들지 못했습니다({})", GetLastError()));
            }
            let mut data = fresh();
            let fail = |step: &str| {
                let code = GetLastError();
                SetupDiDestroyDeviceInfoList(set);
                Err(format!("{step}({code:#x})"))
            };
            if SetupDiCreateDeviceInfoW(set, wide("Display").as_ptr(), &DISPLAY_CLASS, std::ptr::null(), std::ptr::null_mut(), DICD_GENERATE_ID, &mut data) == 0 {
                return fail("장치를 만들지 못했습니다");
            }
            // REG_MULTI_SZ — NUL 두 개로 끝난다.
            let mut id = wide(HARDWARE_ID);
            id.push(0);
            if SetupDiSetDeviceRegistryPropertyW(set, &mut data, SPDRP_HARDWAREID, id.as_ptr().cast(), (id.len() * 2) as u32) == 0 {
                return fail("장치 ID를 쓰지 못했습니다");
            }
            if SetupDiCallClassInstaller(DIF_REGISTERDEVICE, set, &data) == 0 {
                return fail("장치를 등록하지 못했습니다");
            }
            Ok((set, data))
        }
    }

    pub fn install(dir: &Path) -> Result<Installed, String> {
        prepare_settings(dir)?;
        // 이미 있으면 새 장치를 만들지 않는다(부를 때마다 하나씩 늘어난다).
        let created = if installed() { None } else { Some(create_device()?) };
        let inf = dir.join(INF_NAME);
        let inf = std::fs::canonicalize(&inf).unwrap_or(inf);
        // `\\?\` 접두사는 설치 API가 받지 않는다.
        let inf = inf.to_string_lossy().trim_start_matches("\\\\?\\").to_string();
        let mut reboot = 0;
        let ok = unsafe { UpdateDriverForPlugAndPlayDevicesW(std::ptr::null_mut(), wide(HARDWARE_ID).as_ptr(), wide(&inf).as_ptr(), INSTALLFLAG_FORCE, &mut reboot) };
        let code = unsafe { GetLastError() };
        if let Some((set, data)) = created {
            unsafe {
                if ok == 0 {
                    // 드라이버 없는 장치를 남기지 않는다.
                    SetupDiCallClassInstaller(DIF_REMOVE, set, &data);
                }
                SetupDiDestroyDeviceInfoList(set);
            }
        }
        if ok == 0 {
            return Err(format!("드라이버를 설치하지 못했습니다({code:#x}). 회사 정책이 드라이버 설치를 막았거나, 게시자 확인 창에서 설치를 누르지 않았을 수 있습니다."));
        }
        Ok(if reboot != 0 { Installed::RebootRequired } else { Installed::Done })
    }

    pub fn remove() -> Result<u32, String> {
        let mut failed = 0;
        let found = for_each_device(|set, data| {
            if unsafe { SetupDiCallClassInstaller(DIF_REMOVE, set, data) } == 0 {
                failed = unsafe { GetLastError() };
            }
        });
        if failed != 0 {
            return Err(format!("장치를 제거하지 못했습니다({failed:#x}) — 관리자 권한이 필요합니다"));
        }
        Ok(found)
    }

    pub fn run_elevated(action: &str) -> i32 {
        let Some(cli) = std::env::current_exe().ok().and_then(|p| p.parent().map(|d| d.join("notchbridge-cli.exe"))).filter(|p| p.is_file()) else { return EXIT_FAILED };
        let (verb, file, args) = (wide("runas"), wide(&cli.to_string_lossy()), wide(action));
        unsafe {
            let mut info: SHELLEXECUTEINFOW = std::mem::zeroed();
            info.cbSize = std::mem::size_of::<SHELLEXECUTEINFOW>() as u32;
            info.fMask = SEE_MASK_NOCLOSEPROCESS;
            info.lpVerb = verb.as_ptr();
            info.lpFile = file.as_ptr();
            info.lpParameters = args.as_ptr();
            // 콘솔 창을 띄우지 않는다(SW_HIDE).
            info.nShow = 0;
            if ShellExecuteExW(&mut info) == 0 {
                return if GetLastError() == ERROR_CANCELLED { EXIT_CANCELLED } else { EXIT_FAILED };
            }
            if info.hProcess.is_null() {
                return EXIT_FAILED;
            }
            WaitForSingleObject(info.hProcess, INFINITE);
            let mut code = EXIT_FAILED as u32;
            GetExitCodeProcess(info.hProcess, &mut code);
            CloseHandle(info.hProcess);
            code as i32
        }
    }
}

#[cfg(not(windows))]
mod imp {
    use super::*;

    pub fn installed() -> bool {
        false
    }
    pub fn state() -> DeviceState {
        DeviceState::Missing
    }
    pub fn diagnose() -> String {
        "Windows에서만 됩니다".into()
    }
    pub fn install(_dir: &Path) -> Result<Installed, String> {
        Err("Windows에서만 됩니다".into())
    }
    pub fn remove() -> Result<u32, String> {
        Err("Windows에서만 됩니다".into())
    }
    pub fn run_elevated(_action: &str) -> i32 {
        EXIT_FAILED
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn our_resolutions_replace_the_template_lists_and_nothing_else() {
        let template = include_str!("../vendor/vdd/vdd_settings.xml");
        let text = settings_xml(template, &RESOLUTIONS).unwrap();
        assert_eq!(text.matches("<resolution>").count(), RESOLUTIONS.len());
        assert!(text.contains("<width>2800</width>") && text.contains("<height>1752</height>"));
        assert!(!text.contains("<width>3840</width>"), "the template's own list is gone");
        assert_eq!(text.matches("<g_refresh_rate>").count(), 1);
        // 첫 줄이 기본 해상도다. 나머지 설정(모니터 수·기록·색)은 그대로 남는다.
        assert!(text.find("<width>1920</width>").unwrap() < text.find("<width>2560</width>").unwrap());
        for kept in ["<count>1</count>", "<friendlyname>default</friendlyname>", "<logging>", "</vdd_settings>"] {
            assert!(text.contains(kept), "{kept}");
        }
        assert_eq!(text.matches("<resolutions>").count(), 1);
        assert_eq!(settings_xml("<vdd_settings></vdd_settings>", &RESOLUTIONS), None);
    }

    #[test]
    fn the_bundled_driver_files_are_the_ones_that_were_checked() {
        use sha2::{Digest, Sha256};
        let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("vendor/vdd");
        let sha = |name: &str| hex::encode(Sha256::digest(std::fs::read(dir.join(name)).unwrap()));
        assert_eq!(sha("MttVDD.inf"), "550d211fe481e74dfe3f9d724ed78be48b3a9113405965d683d9373e8d672f5d");
        assert_eq!(sha("MttVDD.dll"), "c9ca837f57a98fbd43bc416a7f535a95843626e7759eaf85cf0cd7ce334dbb05");
        assert_eq!(sha("MttVDD.cat"), "08a0093fc9b2e32b287a6f8a77ca4de0a31830d29fc33d2b13a918dc859468f6");
        // INF가 말하는 장치 ID·클래스가 코드와 같다.
        let inf = std::fs::read(dir.join(INF_NAME)).unwrap();
        let inf = String::from_utf8_lossy(&inf).replace('\0', "");
        assert!(inf.contains(HARDWARE_ID) && inf.contains("{4D36E968-E325-11CE-BFC1-08002BE10318}") && inf.contains("CatalogFile=MttVDD.cat"));
        assert!(dir.join("LICENSE.txt").is_file());
    }

    #[test]
    fn the_device_state_follows_the_device_manager_rules() {
        assert_eq!(device_state(0x8 | 0x2, 0), DeviceState::Running);
        assert_eq!(device_state(0x400, 14), DeviceState::NeedsRestart);
        assert_eq!(device_state(0x8 | 0x100, 0), DeviceState::NeedsRestart);
        assert_eq!(device_state(0x400, 22), DeviceState::Disabled);
        assert_eq!(device_state(0x400, 43), DeviceState::Problem(43));
        assert_eq!(device_state(0, 0), DeviceState::Stopped);
        assert!(state_label(DeviceState::Problem(31), false).contains("코드 31"));
        assert!(state_label(DeviceState::NeedsRestart, false).contains("다시 시작"));
        assert!(state_label(DeviceState::Running, true).contains("확장 모니터"));
        assert!(state_label(DeviceState::Running, false).contains("감지"));
    }

    #[test]
    fn the_driver_log_switch_flips_both_flags_and_back() {
        let template = include_str!("../vendor/vdd/vdd_settings.xml");
        let on = with_driver_log(template, true);
        assert!(on.contains("<logging>true</logging>") && on.contains("<debuglogging>true</debuglogging>"));
        assert_eq!(with_driver_log(&on, false).matches(">true</").count(), template.matches(">true</").count());
        let dir = std::env::temp_dir().join(format!("nb-vddlog-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert!(log_tail(&dir, 5).contains("기록 없음"));
        std::fs::write(dir.join("log_2026-12-07.txt"), "old").unwrap();
        std::fs::write(dir.join("log_2026-12-08.txt"), "a\nb\nc\nd").unwrap();
        let tail = log_tail(&dir, 2);
        assert!(tail.ends_with("c\nd") && tail.contains("12-08") && !tail.contains("\nb"));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn exit_codes_read_as_plain_sentences() {
        assert!(describe("install", EXIT_OK).contains("설치했습니다"));
        assert!(describe("install", EXIT_REBOOT).contains("다시 시작"));
        assert!(describe("remove", EXIT_OK).contains("제거했습니다"));
        assert!(describe("install", EXIT_CANCELLED).contains("바꾸지 않았습니다"));
        assert!(describe("install", EXIT_FAILED).contains("vdd.log"));
    }
}
