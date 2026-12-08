//! USB 직접 연결(v0.1.4 B1, Windows A안) — 케이블만 꽂은 Galaxy와 테더링·Wi-Fi 없이 잇는다.
//!
//! Mac(`BridgeUSBHost.swift`)과 같은 방식: PC가 USB 호스트로서 Galaxy를 "액세서리 모드"(Android Open Accessory)로 바꾸고,
//! 벌크 통로 위에 다중화 계층(`nb_localsend::usblink`)을 올린다. 엔진은 그 문(루프백)으로 평소와 같은 mTLS를 말한다.
//!
//! Windows는 드라이버가 붙은 장치에만 말을 걸 수 있다. 그래서 **한 번**(기기마다, 관리자 권한) Windows에 들어 있는
//! Microsoft의 WinUSB 드라이버(`winusb.inf`의 "WinUsb Device")를 그 Galaxy에 붙인다 — 새 드라이버 파일·인증서를 설치하지 않는다.
//! 붙어 있는 동안 그 PC의 탐색기에서 그 Galaxy의 파일 보기(MTP)는 되지 않는다. `unbind`로 되돌린다.
//!
//! 꽂혀 있다는 것만으로 "연결됨"이 아니다 — 엔진이 문으로 실제로 닿았을 때만 연결로 본다.

use std::sync::atomic::AtomicBool;
use std::sync::Arc;

use nb_localsend::service::Service;

pub const SAMSUNG: u16 = 0x04E8;
pub const GOOGLE: u16 = 0x18D1;
/// 액세서리 모드의 제품 번호: 2D00(액세서리) · 2D01(액세서리 + ADB).
pub const ACCESSORY_PIDS: [u16; 2] = [0x2D00, 0x2D01];
/// Galaxy 휴대폰·태블릿이 쓰는 제품 번호 범위(MTP·PTP·테더링·ADB 조합). 같은 회사의 외장 SSD·모니터 등은 건드리지 않는다.
pub const GALAXY_PIDS: std::ops::RangeInclusive<u16> = 0x6860..=0x686F;
/// WinUSB를 붙인 장치에 주는 장치 인터페이스 GUID(이 값으로 찾아 연다).
pub const INTERFACE_GUID: &str = "{6E42A1D4-3B7C-4F52-9A1E-4E4F54434831}";
/// 액세서리 식별 문자열 — 순서: 제조사 · 모델 · 설명 · 버전 · 주소 · 일련번호(Galaxy의 `accessory_filter.xml`과 맞아야 앱이 열린다). Mac과 같다.
pub const ACCESSORY_STRINGS: [&str; 6] = ["NixusLab", "NotchBridge", "NotchBridge USB Link", "1", "", "notchbridge"];

pub const EXIT_OK: i32 = 0;
pub const EXIT_FAILED: i32 = 1;
pub const EXIT_CANCELLED: i32 = 3;
/// 꽂힌 Galaxy가 없다.
pub const EXIT_NO_DEVICE: i32 = 4;

/// 장치 ID에서 제조사·제품 번호와 인터페이스 번호(`&MI_xx` — 복합 장치의 자식)를 읽는다.
pub fn parse_ids(hardware_id: &str) -> Option<(u16, u16, Option<u8>)> {
    let upper = hardware_id.to_ascii_uppercase();
    let number = |key: &str, digits: usize| upper.find(key).and_then(|i| upper.get(i + key.len()..i + key.len() + digits)).and_then(|h| u16::from_str_radix(h, 16).ok());
    Some((number("VID_", 4)?, number("PID_", 4)?, number("&MI_", 2).map(|n| n as u8)))
}

/// 이 장치를 어떻게 볼 것인가.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    /// 평소 모드의 Galaxy — 액세서리 모드로 바꿀 대상.
    Phone,
    /// 액세서리 모드 — 통로를 열 대상.
    Accessory,
}

/// 장치 자체(복합 장치의 자식이 아닌 것)만, Galaxy 범위와 액세서리 번호만 본다.
pub fn kind_of(hardware_id: &str) -> Option<Kind> {
    // 삼성 복합 드라이버의 자식은 `&MI_xx`가 아니라 `…&REV_0400&Modem` 같은 꼬리가 붙는다(실기 2026-12-08) — 꼬리가 있으면 자식이다.
    let upper = hardware_id.to_ascii_uppercase();
    let tail = upper.find("PID_").map(|i| &upper[i + 8..]).unwrap_or("");
    let plain = tail.is_empty() || (tail.starts_with("&REV_") && tail.len() == 9);
    if !plain {
        return None;
    }
    match parse_ids(hardware_id)? {
        (_, _, Some(_)) => None,
        (GOOGLE, pid, None) if ACCESSORY_PIDS.contains(&pid) => Some(Kind::Accessory),
        (SAMSUNG, pid, None) if GALAXY_PIDS.contains(&pid) => Some(Kind::Phone),
        _ => None,
    }
}

/// 벌크 끝점 한 쌍.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Endpoints {
    pub interface: u8,
    pub input: u8,
    pub output: u8,
    pub max_packet: usize,
}

/// 구성 설명자에서 액세서리 인터페이스(벤더 지정 255/255/0)의 벌크 끝점 한 쌍을 찾는다. ADB 인터페이스(255/66/1)는 건너뛴다.
pub fn accessory_endpoints(configuration: &[u8]) -> Option<Endpoints> {
    let mut index = 0;
    let mut current: Option<(u8, bool)> = None;
    let (mut input, mut output, mut packet) = (None, None, 512usize);
    let result = |current: Option<(u8, bool)>, input: Option<u8>, output: Option<u8>, packet: usize| match (current, input, output) {
        (Some((number, true)), Some(input), Some(output)) => Some(Endpoints { interface: number, input, output, max_packet: packet }),
        _ => None,
    };
    while index + 2 <= configuration.len() {
        let (length, kind) = (configuration[index] as usize, configuration[index + 1]);
        if length < 2 || index + length > configuration.len() {
            break;
        }
        let d = &configuration[index..index + length];
        if kind == 4 && length >= 9 {
            if let Some(found) = result(current, input, output, packet) {
                return Some(found);
            }
            current = Some((d[2], d[5] == 255 && d[6] == 255 && d[7] == 0));
            (input, output) = (None, None);
        } else if kind == 5 && length >= 7 && current.is_some_and(|c| c.1) && d[3] & 0x03 == 2 {
            packet = usize::from(d[4]) | usize::from(d[5]) << 8;
            if d[2] & 0x80 != 0 { input = input.or(Some(d[2])) } else { output = output.or(Some(d[2])) }
        }
        index += length;
    }
    result(current, input, output, packet)
}

/// 벌크 OUT으로 보낼 조각의 길이들: 길이가 패킷 크기의 배수면 Galaxy 쪽 읽기가 끝을 알 수 없어 기다린다 — 마지막 한 바이트를 따로 보낸다.
pub fn write_chunks(length: usize, max_packet: usize) -> Vec<usize> {
    match length {
        0 => vec![],
        n if max_packet > 0 && n % max_packet == 0 && n > 1 => vec![n - 1, 1],
        n => vec![n],
    }
}

/// 꽂힌 장치 하나(진단·설정 화면용).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Attached {
    pub hardware_id: String,
    pub kind: Kind,
    /// 지금 붙은 드라이버(서비스 이름). WinUSB면 "WINUSB".
    pub service: String,
}

impl Attached {
    pub fn bound(&self) -> bool {
        self.service.eq_ignore_ascii_case("WINUSB")
    }
}

/// 설정 화면에 보일 상태 한 줄과, "USB 직접 연결 설정" 버튼을 보일지.
pub fn status_label(devices: &[Attached]) -> (String, bool) {
    let phone = devices.iter().find(|d| d.kind == Kind::Phone);
    let accessory = devices.iter().find(|d| d.kind == Kind::Accessory);
    match (phone, accessory) {
        (_, Some(a)) if a.bound() => ("Galaxy가 케이블로 이어질 준비가 됐습니다(액세서리 모드). Galaxy에서 NotchBridge가 열려 있어야 합니다.".into(), false),
        (_, Some(_)) => ("Galaxy가 액세서리 모드로 꽂혀 있지만 이 PC에 드라이버가 없습니다 — \"USB 직접 연결 설정\"을 눌러 주세요.".into(), true),
        (Some(p), None) if p.bound() => ("Galaxy를 케이블 연결(액세서리 모드)로 바꾸는 중입니다. Galaxy 화면에 \"NotchBridge 열기\"가 뜨면 확인해 주세요.".into(), false),
        (Some(_), None) => ("Galaxy가 USB로 꽂혀 있습니다. 케이블만으로 이으려면 \"USB 직접 연결 설정\"을 한 번 해야 합니다(관리자 권한).".into(), true),
        (None, None) => ("꽂힌 Galaxy가 없습니다. USB 케이블로 Galaxy를 이 PC에 꽂아 주세요.".into(), false),
    }
}

/// 종료 코드를 사용자에게 보일 말로.
pub fn describe(action: &str, code: i32) -> String {
    match (action, code) {
        ("bind", EXIT_OK) => "USB 직접 연결을 설정했습니다. Galaxy 화면에 \"NotchBridge 열기\"가 뜨면 확인해 주세요 — 잠시 뒤 기기 목록에 \"케이블\"로 이어집니다.".into(),
        ("unbind", EXIT_OK) => "USB 직접 연결 설정을 되돌렸습니다. 케이블을 뽑았다 꽂으면 탐색기에서 Galaxy가 다시 보입니다.".into(),
        (_, EXIT_NO_DEVICE) => "꽂힌 Galaxy를 찾지 못했습니다. 케이블로 꽂고 Galaxy의 화면 잠금을 푼 뒤 다시 해 주세요.".into(),
        (_, EXIT_CANCELLED) => "관리자 권한을 허용하지 않아 아무것도 바꾸지 않았습니다.".into(),
        _ => "하지 못했습니다. 회사 PC는 USB 장치 드라이버 변경이 막혀 있을 수 있습니다 — 로그 폴더의 usb.log를 보내 주세요.".into(),
    }
}

/// 지금 꽂힌 Galaxy·액세서리 장치들.
pub fn attached() -> Vec<Attached> {
    imp::attached()
}

/// 관리자 권한: 꽂힌 Galaxy에 Windows의 WinUSB 드라이버를 붙이고, 액세서리 모드로 바꾼 뒤 그 장치에도 붙인다. 한 일을 글줄로 돌려준다.
pub fn bind() -> (i32, Vec<String>) {
    imp::bind()
}

/// 관리자 권한: 붙였던 WinUSB를 떼어 Windows가 원래 드라이버(MTP 등)를 다시 고르게 한다.
pub fn unbind() -> (i32, Vec<String>) {
    imp::unbind()
}

/// Agent가 돌리는 감시: 꽂힌 Galaxy를 액세서리 모드로 바꾸고, 통로가 서면 엔진에 문을 알린다. `stopped`가 설 때까지 돌아오지 않는다.
pub fn watch(service: Service, stopped: Arc<AtomicBool>) {
    imp::watch(service, stopped)
}

#[cfg(windows)]
mod imp {
    use super::*;
    use std::collections::HashSet;
    use std::io;
    use std::sync::atomic::Ordering;
    use std::sync::Mutex;
    use std::time::Duration;

    use nb_localsend::usblink::{self, Channel, Hello};
    use windows_sys::core::GUID;
    use windows_sys::Win32::Devices::DeviceAndDriverInstallation::{
        CM_Locate_DevNodeW, CM_Reenumerate_DevNode, DiInstallDevice, SetupDiBuildDriverInfoList, SetupDiCallClassInstaller, SetupDiDestroyDeviceInfoList, SetupDiEnumDeviceInfo, SetupDiEnumDeviceInterfaces,
        SetupDiEnumDriverInfoW, SetupDiGetClassDevsW, SetupDiGetDeviceInstallParamsW, SetupDiGetDeviceInterfaceDetailW, SetupDiGetDeviceRegistryPropertyW, SetupDiGetDriverInfoDetailW, SetupDiOpenDevRegKey,
        SetupDiSetDeviceInstallParamsW, SetupDiSetDeviceRegistryPropertyW, SetupDiSetSelectedDriverW, SPDRP_CLASSGUID, DICS_FLAG_GLOBAL, DIF_REMOVE, DIGCF_ALLCLASSES, DIGCF_DEVICEINTERFACE, DIGCF_PRESENT, DIREG_DEV, DI_ENUMSINGLEINF, DI_FLAGSEX_ALLOWEXCLUDEDDRVS, HDEVINFO, SPDIT_CLASSDRIVER,
        SPDRP_HARDWAREID, SPDRP_SERVICE, SP_DEVICE_INTERFACE_DATA, SP_DEVICE_INTERFACE_DETAIL_DATA_W, SP_DEVINFO_DATA, SP_DEVINSTALL_PARAMS_W, SP_DRVINFO_DATA_V2_W, SP_DRVINFO_DETAIL_DATA_W,
    };
    use windows_sys::Win32::Devices::Usb::{
        WinUsb_AbortPipe, WinUsb_ControlTransfer, WinUsb_Free, WinUsb_GetAssociatedInterface, WinUsb_GetDescriptor, WinUsb_Initialize, WinUsb_ReadPipe, WinUsb_WritePipe, WINUSB_SETUP_PACKET,
    };
    use windows_sys::Win32::Foundation::{CloseHandle, GetLastError, GENERIC_READ, GENERIC_WRITE, INVALID_HANDLE_VALUE};
    use windows_sys::Win32::Storage::FileSystem::{CreateFileW, FILE_FLAG_OVERLAPPED, FILE_SHARE_READ, FILE_SHARE_WRITE, OPEN_EXISTING};
    use windows_sys::Win32::System::Registry::{RegCloseKey, RegSetValueExW, KEY_SET_VALUE, REG_MULTI_SZ};
    use windows_sys::Win32::System::SystemInformation::GetWindowsDirectoryW;

    const USB_DEVICE_CLASS: GUID = GUID { data1: 0x88BAE032, data2: 0x5A81, data3: 0x49F0, data4: [0xBC, 0x3D, 0xA4, 0xFF, 0x13, 0x82, 0x16, 0xD6] };
    const USB_DEVICE_CLASS_TEXT: &str = "{88BAE032-5A81-49F0-BC3D-A4FF138216D6}";
    const OUR_INTERFACE: GUID = GUID { data1: 0x6E42A1D4, data2: 0x3B7C, data3: 0x4F52, data4: [0x9A, 0x1E, 0x4E, 0x4F, 0x54, 0x43, 0x48, 0x31] };
    const WINUSB_ID: &str = "USB\\MS_COMP_WINUSB";

    fn wide(s: &str) -> Vec<u16> {
        s.encode_utf16().chain(std::iter::once(0)).collect()
    }

    fn fresh() -> SP_DEVINFO_DATA {
        let mut data: SP_DEVINFO_DATA = unsafe { std::mem::zeroed() };
        data.cbSize = std::mem::size_of::<SP_DEVINFO_DATA>() as u32;
        data
    }

    fn last(what: &str) -> String {
        format!("{what} failed ({:#x})", unsafe { GetLastError() })
    }

    /// 꽂힌 USB 장치마다(우리가 보는 것만) 부른다.
    fn for_each(mut each: impl FnMut(HDEVINFO, &mut SP_DEVINFO_DATA, &Attached)) {
        unsafe {
            let set = SetupDiGetClassDevsW(std::ptr::null(), wide("USB").as_ptr(), std::ptr::null_mut(), DIGCF_PRESENT | DIGCF_ALLCLASSES);
            if set as isize == -1 {
                return;
            }
            for index in 0.. {
                let mut data = fresh();
                if SetupDiEnumDeviceInfo(set, index, &mut data) == 0 {
                    break;
                }
                let property = |which: u32| {
                    let mut buffer = [0u16; 512];
                    if SetupDiGetDeviceRegistryPropertyW(set, &data, which, std::ptr::null_mut(), buffer.as_mut_ptr().cast(), (buffer.len() * 2) as u32, std::ptr::null_mut()) == 0 {
                        return String::new();
                    }
                    String::from_utf16_lossy(&buffer[..buffer.iter().position(|c| *c == 0).unwrap_or(0)])
                };
                let hardware_id = property(SPDRP_HARDWAREID);
                if let Some(kind) = kind_of(&hardware_id) {
                    let device = Attached { hardware_id, kind, service: property(SPDRP_SERVICE) };
                    each(set, &mut data, &device);
                }
            }
            SetupDiDestroyDeviceInfoList(set);
        }
    }

    pub fn attached() -> Vec<Attached> {
        let mut list = vec![];
        for_each(|_, _, d| list.push(d.clone()));
        list
    }

    /// 장치의 "Device Parameters"에 우리 인터페이스 GUID를 적는다(WinUSB가 시작할 때 읽어 등록한다).
    fn write_interface_guid(set: HDEVINFO, data: &SP_DEVINFO_DATA) -> Result<(), String> {
        unsafe {
            let key = SetupDiOpenDevRegKey(set, data, DICS_FLAG_GLOBAL, 0, DIREG_DEV, KEY_SET_VALUE);
            if key as isize == -1 {
                return Err(last("SetupDiOpenDevRegKey"));
            }
            // REG_MULTI_SZ: 문자열 + NUL + 끝 NUL.
            let value: Vec<u16> = INTERFACE_GUID.encode_utf16().chain([0, 0]).collect();
            let status = RegSetValueExW(key, wide("DeviceInterfaceGUIDs").as_ptr(), 0, REG_MULTI_SZ, value.as_ptr().cast(), (value.len() * 2) as u32);
            RegCloseKey(key);
            if status != 0 { Err(format!("RegSetValueEx failed ({status})")) } else { Ok(()) }
        }
    }

    /// 장치의 클래스 GUID(레지스트리 속성, 문자열)를 읽는다.
    fn class_guid(set: HDEVINFO, data: &SP_DEVINFO_DATA) -> Option<Vec<u16>> {
        let mut buffer = [0u16; 64];
        let ok = unsafe { SetupDiGetDeviceRegistryPropertyW(set, data, SPDRP_CLASSGUID, std::ptr::null_mut(), buffer.as_mut_ptr().cast(), (buffer.len() * 2) as u32, std::ptr::null_mut()) };
        let len = buffer.iter().position(|&c| c == 0).unwrap_or(0);
        (ok != 0 && len > 0).then(|| buffer[..=len].to_vec())
    }

    fn set_class_guid(set: HDEVINFO, data: &mut SP_DEVINFO_DATA, class: &[u16]) -> bool {
        unsafe { SetupDiSetDeviceRegistryPropertyW(set, data, SPDRP_CLASSGUID, class.as_ptr().cast(), (class.len() * 2) as u32) != 0 }
    }

    /// Windows에 들어 있는 `winusb.inf`의 "WinUsb Device"를 이 장치에 붙인다(장치 관리자의 "목록에서 직접 선택"과 같은 일).
    /// 클래스 드라이버 목록은 장치의 클래스와 INF의 클래스가 같아야 채워진다(실기 2026-12-08: 삼성 복합 장치는 클래스 USB라 0건이었다)
    /// — 장치의 클래스를 winusb.inf의 것(USBDevice)으로 먼저 바꾸고, 실패하면 원래 클래스로 되돌린다.
    fn install_winusb(set: HDEVINFO, data: &mut SP_DEVINFO_DATA) -> Result<bool, String> {
        write_interface_guid(set, data)?;
        let original = class_guid(set, data);
        let class: Vec<u16> = USB_DEVICE_CLASS_TEXT.encode_utf16().chain([0]).collect();
        if !set_class_guid(set, data, &class) {
            return Err(last("SetupDiSetDeviceRegistryProperty(class)"));
        }
        let result = install_winusb_driver(set, data);
        if result.is_err()
            && let Some(original) = original
        {
            set_class_guid(set, data, &original);
        }
        result
    }

    fn install_winusb_driver(set: HDEVINFO, data: &mut SP_DEVINFO_DATA) -> Result<bool, String> {
        unsafe {
            let mut params: SP_DEVINSTALL_PARAMS_W = std::mem::zeroed();
            params.cbSize = std::mem::size_of::<SP_DEVINSTALL_PARAMS_W>() as u32;
            if SetupDiGetDeviceInstallParamsW(set, data, &mut params) == 0 {
                return Err(last("SetupDiGetDeviceInstallParams"));
            }
            let n = GetWindowsDirectoryW(params.DriverPath.as_mut_ptr(), 200) as usize;
            if n == 0 || n >= 200 {
                return Err(last("GetWindowsDirectory"));
            }
            for (i, c) in "\\INF\\winusb.inf".encode_utf16().chain([0]).enumerate() {
                params.DriverPath[n + i] = c;
            }
            params.Flags |= DI_ENUMSINGLEINF;
            params.FlagsEx |= DI_FLAGSEX_ALLOWEXCLUDEDDRVS;
            if SetupDiSetDeviceInstallParamsW(set, data, &params) == 0 {
                return Err(last("SetupDiSetDeviceInstallParams"));
            }
            data.ClassGuid = USB_DEVICE_CLASS;
            if SetupDiBuildDriverInfoList(set, data, SPDIT_CLASSDRIVER) == 0 {
                return Err(last("SetupDiBuildDriverInfoList"));
            }
            let mut node: SP_DRVINFO_DATA_V2_W = std::mem::zeroed();
            node.cbSize = std::mem::size_of::<SP_DRVINFO_DATA_V2_W>() as u32;
            let mut found = false;
            let mut index = 0;
            let mut seen: Vec<String> = Vec::new();
            while SetupDiEnumDriverInfoW(set, data, SPDIT_CLASSDRIVER, index, &mut node) != 0 {
                index += 1;
                // 끝에 길이가 정해지지 않은 장치 ID가 붙는 구조체.
                let mut buffer = [0u64; 512];
                let detail = buffer.as_mut_ptr().cast::<SP_DRVINFO_DETAIL_DATA_W>();
                (*detail).cbSize = std::mem::size_of::<SP_DRVINFO_DETAIL_DATA_W>() as u32;
                if SetupDiGetDriverInfoDetailW(set, data, &node, detail, std::mem::size_of_val(&buffer) as u32, std::ptr::null_mut()) == 0 {
                    seen.push(last("detail"));
                    continue;
                }
                let id = (*detail).HardwareID.as_ptr();
                let len = (0..).take_while(|&i| *id.add(i) != 0).count();
                let id = String::from_utf16_lossy(std::slice::from_raw_parts(id, len));
                if id.eq_ignore_ascii_case(WINUSB_ID) {
                    found = true;
                    break;
                }
                seen.push(id);
            }
            if !found {
                // 목록이 왜 끝났는지(0x103 = 더 없음)와 본 항목을 남긴다.
                return Err(format!("winusb.inf has no WinUsb Device entry ({index} entries seen: {seen:?}; enum ended {:#x})", GetLastError()));
            }
            if SetupDiSetSelectedDriverW(set, data, &mut node) == 0 {
                return Err(last("SetupDiSetSelectedDriver"));
            }
            let mut reboot = 0;
            if DiInstallDevice(std::ptr::null_mut(), set, data, &node, 0, &mut reboot) == 0 {
                return Err(last("DiInstallDevice"));
            }
            Ok(reboot != 0)
        }
    }

    /// `kind`인 장치 가운데 아직 WinUSB가 아닌 것에 붙인다. (본 장치 수, 실패 수)
    fn bind_kind(kind: Kind, log: &mut Vec<String>) -> (usize, usize) {
        let (mut seen, mut failed) = (0, 0);
        for_each(|set, data, device| {
            if device.kind != kind {
                return;
            }
            seen += 1;
            if device.bound() {
                log.push(format!("{} already uses WinUSB", device.hardware_id));
                return;
            }
            match install_winusb(set, data) {
                Ok(reboot) => log.push(format!("{} (was \"{}\") → WinUSB installed{}", device.hardware_id, device.service, if reboot { ", restart requested" } else { "" })),
                Err(e) => {
                    failed += 1;
                    log.push(format!("{} (was \"{}\") → {e}", device.hardware_id, device.service));
                }
            }
        });
        (seen, failed)
    }

    pub fn bind() -> (i32, Vec<String>) {
        let mut log = vec![format!("attached before: {:?}", attached())];
        let (phones, phone_failures) = bind_kind(Kind::Phone, &mut log);
        if phones > 0 && phone_failures == 0 {
            // 드라이버가 올라올 틈을 주고 액세서리 모드로 바꾼다.
            let mut switched = false;
            for attempt in 0..10 {
                std::thread::sleep(Duration::from_millis(500));
                let results = switch_all();
                if !results.is_empty() {
                    log.extend(results.iter().map(|r| format!("switch (try {attempt}): {r}")));
                    switched = results.iter().any(|r| r.contains("started"));
                    if switched {
                        break;
                    }
                }
            }
            if !switched {
                log.push("no phone answered the accessory request — is the screen unlocked?".into());
            }
        }
        // 액세서리 모드로 다시 잡힐 때까지 기다린다(이미 그 모드였다면 바로 있다).
        let mut accessories = (0, 0);
        for _ in 0..24 {
            if attached().iter().any(|d| d.kind == Kind::Accessory) {
                // 새 장치에 Windows가 기본 드라이버를 붙일 틈을 준다.
                std::thread::sleep(Duration::from_millis(1500));
                accessories = bind_kind(Kind::Accessory, &mut log);
                break;
            }
            std::thread::sleep(Duration::from_millis(500));
        }
        log.push(format!("attached after: {:?}", attached()));
        let code = if phones == 0 && accessories.0 == 0 {
            EXIT_NO_DEVICE
        } else if phone_failures > 0 || accessories.1 > 0 || accessories.0 == 0 {
            if accessories.0 == 0 {
                log.push("the accessory device (18D1:2D00/2D01) never appeared".into());
            }
            EXIT_FAILED
        } else {
            EXIT_OK
        };
        (code, log)
    }

    pub fn unbind() -> (i32, Vec<String>) {
        let mut log = vec![];
        let mut failed = false;
        for_each(|set, data, device| {
            if !device.bound() {
                return;
            }
            if unsafe { SetupDiCallClassInstaller(DIF_REMOVE, set, data) } == 0 {
                failed = true;
                log.push(format!("{} → {}", device.hardware_id, last("remove")));
            } else {
                log.push(format!("{} → removed", device.hardware_id));
            }
        });
        // 다시 훑어 Windows가 원래 드라이버를 고르게 한다.
        unsafe {
            let mut root = 0u32;
            if CM_Locate_DevNodeW(&mut root, std::ptr::null(), 0) == 0 {
                CM_Reenumerate_DevNode(root, 0);
            }
        }
        (if failed { EXIT_FAILED } else { EXIT_OK }, log)
    }

    // ── WinUSB로 열기 ───────────────────────────────────────────────────────

    /// 우리 인터페이스 GUID로 등록된(= WinUSB를 붙인) 장치들의 경로.
    fn interface_paths() -> Vec<String> {
        let mut out = vec![];
        unsafe {
            let set = SetupDiGetClassDevsW(&OUR_INTERFACE, std::ptr::null(), std::ptr::null_mut(), DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
            if set as isize == -1 {
                return out;
            }
            for index in 0.. {
                let mut interface: SP_DEVICE_INTERFACE_DATA = std::mem::zeroed();
                interface.cbSize = std::mem::size_of::<SP_DEVICE_INTERFACE_DATA>() as u32;
                if SetupDiEnumDeviceInterfaces(set, std::ptr::null(), &OUR_INTERFACE, index, &mut interface) == 0 {
                    break;
                }
                let mut buffer = [0u64; 256];
                let detail = buffer.as_mut_ptr().cast::<SP_DEVICE_INTERFACE_DETAIL_DATA_W>();
                (*detail).cbSize = std::mem::size_of::<SP_DEVICE_INTERFACE_DETAIL_DATA_W>() as u32;
                if SetupDiGetDeviceInterfaceDetailW(set, &interface, detail, std::mem::size_of_val(&buffer) as u32, std::ptr::null_mut(), std::ptr::null_mut()) == 0 {
                    continue;
                }
                let path = std::ptr::addr_of!((*detail).DevicePath).cast::<u16>();
                let len = (0..).take_while(|&i| *path.add(i) != 0).count();
                out.push(String::from_utf16_lossy(std::slice::from_raw_parts(path, len)));
            }
            SetupDiDestroyDeviceInfoList(set);
        }
        out
    }

    /// 열린 WinUSB 장치.
    struct Device {
        file: usize,
        first: usize,
    }

    impl Device {
        fn open(path: &str) -> Result<Device, String> {
            unsafe {
                let file = CreateFileW(wide(path).as_ptr(), GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, std::ptr::null(), OPEN_EXISTING, FILE_FLAG_OVERLAPPED, std::ptr::null_mut());
                if file == INVALID_HANDLE_VALUE {
                    return Err(last("CreateFile"));
                }
                let mut handle = std::ptr::null_mut();
                if WinUsb_Initialize(file, &mut handle) == 0 {
                    let e = last("WinUsb_Initialize");
                    CloseHandle(file);
                    return Err(e);
                }
                Ok(Device { file: file as usize, first: handle as usize })
            }
        }

        fn descriptor(&self, kind: u8, length: usize) -> Result<Vec<u8>, String> {
            let mut buffer = vec![0u8; length];
            let mut got = 0u32;
            if unsafe { WinUsb_GetDescriptor(self.first as _, kind, 0, 0, buffer.as_mut_ptr(), length as u32, &mut got) } == 0 {
                return Err(last("WinUsb_GetDescriptor"));
            }
            buffer.truncate(got as usize);
            Ok(buffer)
        }

        fn ids(&self) -> Result<(u16, u16), String> {
            let d = self.descriptor(1, 18)?;
            if d.len() < 12 {
                return Err("short device descriptor".into());
            }
            Ok((u16::from_le_bytes([d[8], d[9]]), u16::from_le_bytes([d[10], d[11]])))
        }

        fn control(&self, request_type: u8, request: u8, index: u16, data: &mut [u8]) -> Result<usize, String> {
            let setup = WINUSB_SETUP_PACKET { RequestType: request_type, Request: request, Value: 0, Index: index, Length: data.len() as u16 };
            let mut got = 0u32;
            if unsafe { WinUsb_ControlTransfer(self.first as _, setup, data.as_mut_ptr(), data.len() as u32, &mut got, std::ptr::null()) } == 0 {
                return Err(last(&format!("control request {request}")));
            }
            Ok(got as usize)
        }

        /// 액세서리 모드로 바꾼다: 프로토콜 조회(51) → 식별 문자열(52) → 시작(53).
        fn start_accessory(&self) -> Result<u16, String> {
            let mut version = [0u8; 2];
            if self.control(0xC0, 51, 0, &mut version)? < 2 {
                return Err("no accessory protocol answer".into());
            }
            let version = u16::from_le_bytes(version);
            if version == 0 {
                return Err("accessory protocol 0".into());
            }
            for (index, text) in ACCESSORY_STRINGS.iter().enumerate() {
                let mut bytes: Vec<u8> = text.bytes().chain([0]).collect();
                self.control(0x40, 52, index as u16, &mut bytes)?;
            }
            self.control(0x40, 53, 0, &mut [])?;
            Ok(version)
        }
    }

    impl Drop for Device {
        fn drop(&mut self) {
            unsafe {
                WinUsb_Free(self.first as _);
                CloseHandle(self.file as _);
            }
        }
    }

    /// 열 수 있는 평소 모드 Galaxy를 모두 액세서리 모드로 바꾼다. 결과 글줄.
    fn switch_all() -> Vec<String> {
        interface_paths()
            .into_iter()
            .filter_map(|path| {
                let device = Device::open(&path).ok()?;
                let (vid, pid) = device.ids().ok()?;
                (vid == SAMSUNG).then(|| match device.start_accessory() {
                    Ok(version) => format!("{vid:04X}:{pid:04X} accessory protocol {version}, started"),
                    Err(e) => format!("{vid:04X}:{pid:04X} {e}"),
                })
            })
            .collect()
    }

    /// 액세서리 통로.
    struct Link {
        device: Device,
        interface: usize,
        endpoints: Endpoints,
        closed: AtomicBool,
        writing: Mutex<()>,
    }

    // 핸들은 스레드 사이에서 써도 된다(WinUSB는 읽기·쓰기를 따로 받는다).
    unsafe impl Send for Link {}
    unsafe impl Sync for Link {}

    impl Link {
        fn open(device: Device) -> Result<Link, String> {
            let head = device.descriptor(2, 9)?;
            if head.len() < 4 {
                return Err("short configuration descriptor".into());
            }
            let total = usize::from(u16::from_le_bytes([head[2], head[3]]));
            let endpoints = accessory_endpoints(&device.descriptor(2, total)?).ok_or("no accessory interface in the configuration")?;
            let interface = if endpoints.interface == 0 {
                device.first
            } else {
                let mut handle = std::ptr::null_mut();
                if unsafe { WinUsb_GetAssociatedInterface(device.first as _, endpoints.interface - 1, &mut handle) } == 0 {
                    return Err(last("WinUsb_GetAssociatedInterface"));
                }
                handle as usize
            };
            Ok(Link { device, interface, endpoints, closed: AtomicBool::new(false), writing: Mutex::new(()) })
        }
    }

    impl Channel for Link {
        fn read(&self, buf: &mut [u8]) -> io::Result<usize> {
            loop {
                if self.closed.load(Ordering::SeqCst) {
                    return Err(io::ErrorKind::BrokenPipe.into());
                }
                let mut got = 0u32;
                if unsafe { WinUsb_ReadPipe(self.interface as _, self.endpoints.input, buf.as_mut_ptr(), buf.len() as u32, &mut got, std::ptr::null_mut()) } == 0 {
                    return Err(io::Error::last_os_error());
                }
                // 빈 패킷은 끝이 아니다.
                if got > 0 {
                    return Ok(got as usize);
                }
            }
        }

        fn write_all(&self, data: &[u8]) -> io::Result<()> {
            let _one = self.writing.lock().unwrap();
            let mut at = 0;
            for length in write_chunks(data.len(), self.endpoints.max_packet) {
                let end = at + length;
                while at < end {
                    if self.closed.load(Ordering::SeqCst) {
                        return Err(io::ErrorKind::BrokenPipe.into());
                    }
                    let mut sent = 0u32;
                    if unsafe { WinUsb_WritePipe(self.interface as _, self.endpoints.output, data[at..end].as_ptr(), (end - at) as u32, &mut sent, std::ptr::null_mut()) } == 0 {
                        return Err(io::Error::last_os_error());
                    }
                    at += sent as usize;
                }
            }
            Ok(())
        }

        fn close(&self) {
            if !self.closed.swap(true, Ordering::SeqCst) {
                unsafe {
                    WinUsb_AbortPipe(self.interface as _, self.endpoints.input);
                    WinUsb_AbortPipe(self.interface as _, self.endpoints.output);
                }
            }
        }
    }

    impl Drop for Link {
        fn drop(&mut self) {
            if self.interface != self.device.first {
                unsafe { WinUsb_Free(self.interface as _) };
            }
        }
    }

    pub fn watch(service: Service, stopped: Arc<AtomicBool>) {
        // 이미 다룬 경로(바꿨거나 통로가 선 것) — 뽑히면 잊는다.
        let handled: Arc<Mutex<HashSet<String>>> = Arc::default();
        let mut reported: Option<String> = None;
        while !stopped.load(Ordering::SeqCst) {
            let paths = interface_paths();
            handled.lock().unwrap().retain(|p| paths.contains(p));
            for path in paths {
                if handled.lock().unwrap().contains(&path) {
                    continue;
                }
                let device = match Device::open(&path) {
                    Ok(d) => d,
                    Err(e) => {
                        // 같은 실패를 2초마다 적지 않는다.
                        let line = format!("{path}: {e}");
                        if reported.as_deref() != Some(&line) {
                            log::warn!("[usb] cannot open the bound device: {e}");
                            reported = Some(line);
                        }
                        continue;
                    }
                };
                let Ok((vid, pid)) = device.ids() else { continue };
                handled.lock().unwrap().insert(path.clone());
                if vid == GOOGLE && ACCESSORY_PIDS.contains(&pid) {
                    let (service, stopped, handled) = (service.clone(), stopped.clone(), handled.clone());
                    std::thread::spawn(move || {
                        match Link::open(device) {
                            Ok(link) => {
                                log::info!("[usb] accessory link open ({vid:04X}:{pid:04X}, in {:#x} out {:#x} packet {})", link.endpoints.input, link.endpoints.output, link.endpoints.max_packet);
                                run(Arc::new(link), &service, &stopped);
                            }
                            Err(e) => log::warn!("[usb] accessory device did not open: {e}"),
                        }
                        // 통로가 끝났다 — 아직 꽂혀 있으면 다시 연다.
                        std::thread::sleep(Duration::from_secs(2));
                        handled.lock().unwrap().remove(&path);
                    });
                } else if vid == SAMSUNG {
                    match device.start_accessory() {
                        Ok(version) => log::info!("[usb] galaxy {vid:04X}:{pid:04X} → accessory mode (protocol {version})"),
                        Err(e) => log::warn!("[usb] galaxy {vid:04X}:{pid:04X} did not switch to accessory mode: {e}"),
                    }
                }
            }
            std::thread::sleep(Duration::from_secs(2));
        }
    }

    fn run(link: Arc<Link>, service: &Service, stopped: &AtomicBool) {
        let hello = || Hello { version: 1, fingerprint: service.local_fingerprint(), alias: service.local_alias(), platform: "windows".into(), server_port: service.port().unwrap_or(0), services: None };
        let up = |peer: &Hello, door: u16| {
            // 소개는 힌트다 — 이 문으로 엔진이 mTLS(지문 고정)로 닿아야 연결로 본다.
            log::info!("[usb] link up with {} {} (door {door})", peer.platform, peer.fingerprint.chars().take(8).collect::<String>());
            service.set_usb_door(&peer.fingerprint, Some(door));
            service.nudge_pull();
        };
        let down = |peer: &Hello| {
            log::info!("[usb] link down with {}", peer.fingerprint.chars().take(8).collect::<String>());
            service.set_usb_door(&peer.fingerprint, None);
        };
        let error = usblink::run_link(link.clone(), true, &hello, &|| service.port().unwrap_or(0), &up, &down, stopped);
        link.close();
        log::info!("[usb] accessory link ended: {error}");
    }
}

#[cfg(not(windows))]
mod imp {
    use super::*;

    pub fn attached() -> Vec<Attached> {
        vec![]
    }
    pub fn bind() -> (i32, Vec<String>) {
        (EXIT_FAILED, vec!["Windows에서만 됩니다".into()])
    }
    pub fn unbind() -> (i32, Vec<String>) {
        (EXIT_FAILED, vec!["Windows에서만 됩니다".into()])
    }
    pub fn watch(_service: Service, _stopped: Arc<AtomicBool>) {}
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_galaxy_phones_and_accessory_devices_are_touched() {
        assert_eq!(parse_ids("USB\\VID_04E8&PID_6860&REV_0504"), Some((0x04E8, 0x6860, None)));
        assert_eq!(parse_ids("usb\\vid_18d1&pid_2d01&mi_00"), Some((0x18D1, 0x2D01, Some(0))));
        assert_eq!(kind_of("USB\\VID_04E8&PID_6860&REV_0504"), Some(Kind::Phone));
        assert_eq!(kind_of("USB\\VID_04E8&PID_6864"), Some(Kind::Phone));
        assert_eq!(kind_of("USB\\VID_18D1&PID_2D00"), Some(Kind::Accessory));
        assert_eq!(kind_of("USB\\VID_18D1&PID_2D01&REV_0504"), Some(Kind::Accessory));
        // 복합 장치의 자식, 같은 회사의 외장 SSD, 다른 Google 장치는 건드리지 않는다.
        assert_eq!(kind_of("USB\\VID_18D1&PID_2D01&MI_00"), None);
        // 삼성 복합 드라이버의 자식(실기 로그 그대로) — 건드리지 않는다.
        assert_eq!(kind_of("USB\\VID_04E8&PID_6860&REV_0400&Modem"), None);
        assert_eq!(kind_of("USB\\VID_04E8&PID_6860&REV_0400&MS_COMP_MTP&SAMSUNG_Android"), None);
        assert_eq!(kind_of("USB\\VID_04E8&PID_6863&REV_0400&RNdis"), None);
        assert_eq!(kind_of("USB\\VID_04E8&PID_6863&REV_0400"), Some(Kind::Phone));
        assert_eq!(kind_of("USB\\VID_04E8&PID_4001&REV_0100"), None);
        assert_eq!(kind_of("USB\\VID_18D1&PID_4EE7"), None);
        assert_eq!(kind_of("USB\\ROOT_HUB30"), None);
    }

    #[test]
    fn the_accessory_interface_is_found_and_adb_is_skipped() {
        // 구성(9) + 액세서리 인터페이스(255/255/0) + 벌크 IN 0x81 · OUT 0x01(1024) + ADB 인터페이스(255/66/1) + 끝점.
        let configuration: Vec<u8> = [
            vec![9, 2, 55, 0, 2, 1, 0, 0x80, 250],
            vec![9, 4, 0, 0, 2, 255, 255, 0, 0],
            vec![7, 5, 0x81, 2, 0x00, 0x04, 0],
            vec![7, 5, 0x01, 2, 0x00, 0x04, 0],
            vec![9, 4, 1, 0, 2, 255, 66, 1, 0],
            vec![7, 5, 0x82, 2, 0x00, 0x02, 0],
            vec![7, 5, 0x02, 2, 0x00, 0x02, 0],
        ]
        .concat();
        assert_eq!(accessory_endpoints(&configuration), Some(Endpoints { interface: 0, input: 0x81, output: 0x01, max_packet: 1024 }));
        // ADB가 앞에 있어도 액세서리 것을 고른다.
        let swapped: Vec<u8> = [&configuration[..9], &configuration[32..], &[9, 4, 1, 0, 2, 255, 255, 0, 0][..], &configuration[18..32]].concat();
        assert_eq!(accessory_endpoints(&swapped).map(|e| (e.interface, e.input, e.output)), Some((1, 0x81, 0x01)));
        assert_eq!(accessory_endpoints(&configuration[..18]), None, "no endpoints yet");
        assert_eq!(accessory_endpoints(&[9, 2, 9, 0]), None);
    }

    #[test]
    fn a_write_that_fills_whole_packets_ends_with_a_single_byte() {
        assert_eq!(write_chunks(0, 512), Vec::<usize>::new());
        assert_eq!(write_chunks(100, 512), vec![100]);
        assert_eq!(write_chunks(512, 512), vec![511, 1]);
        assert_eq!(write_chunks(2048, 1024), vec![2047, 1]);
        assert_eq!(write_chunks(1, 1), vec![1]);
        assert_eq!(write_chunks(16393, 512), vec![16393]);
    }

    #[test]
    fn the_status_line_says_what_to_do_next() {
        let device = |id: &str, service: &str| Attached { hardware_id: id.into(), kind: kind_of(id).unwrap(), service: service.into() };
        let phone = "USB\\VID_04E8&PID_6860";
        let accessory = "USB\\VID_18D1&PID_2D01";
        assert_eq!(status_label(&[]).1, false);
        let (text, button) = status_label(&[device(phone, "WUDFWpdMtp")]);
        assert!(button && text.contains("USB 직접 연결 설정"));
        assert!(!status_label(&[device(phone, "WINUSB")]).1);
        assert!(status_label(&[device(accessory, "usbccgp")]).1, "the accessory device needs the driver too");
        let (text, button) = status_label(&[device(accessory, "WinUSB")]);
        assert!(!button && text.contains("준비"));
        assert!(describe("bind", EXIT_OK).contains("NotchBridge 열기"));
        assert!(describe("bind", EXIT_NO_DEVICE).contains("찾지 못했습니다"));
        assert!(describe("bind", EXIT_FAILED).contains("usb.log"));
    }
}
