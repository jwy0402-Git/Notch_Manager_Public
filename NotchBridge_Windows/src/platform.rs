//! 플랫폼 경계 — Windows 전용 동작은 여기에만 둔다(나머지 코드는 macOS에서도 컴파일·시험된다).
//!
//! Windows:
//! - 받는 폴더 기본값: Known Folder API(FOLDERID_Downloads) + `\NotchBridge` — 사용자 이름·드라이브를 하드코딩하지 않는다.
//! - 데이터 폴더: FOLDERID_LocalAppData + `\NotchBridge`(사용자별, 관리자 권한 불필요).
//! - 비밀 보호: DPAPI(CryptProtectData, 현재 사용자 범위) — 다른 사용자·다른 PC에서는 풀 수 없다.
//! - 자동 시작: HKCU\Software\Microsoft\Windows\CurrentVersion\Run(현재 사용자만, 사용자가 켤 때만).
//!
//! macOS·기타(개발·시험용): 홈 아래 폴더, 비밀은 0600 파일(운영용 아님).

use std::path::PathBuf;

pub const APP_DIR: &str = "NotchBridge";

pub fn data_dir() -> PathBuf {
    imp::local_app_data().join(APP_DIR)
}

pub fn default_receive_dir() -> PathBuf {
    imp::downloads().join(APP_DIR)
}

/// 현재 사용자만 풀 수 있게 보호한다.
pub fn protect(plain: &[u8]) -> std::io::Result<Vec<u8>> {
    imp::protect(plain)
}

pub fn unprotect(sealed: &[u8]) -> std::io::Result<Vec<u8>> {
    imp::unprotect(sealed)
}

/// 로그인 시 자동 시작(현재 사용자). `exe`는 Agent 실행 파일 경로.
pub fn set_autostart(enabled: bool, exe: &std::path::Path) -> std::io::Result<()> {
    imp::set_autostart(enabled, exe)
}

pub fn autostart_enabled() -> bool {
    imp::autostart_enabled()
}

/// Windows 알림(토스트)과 알림 클릭 처리에 필요한 사용자 계정 등록(v0.1.3 B11) — 관리자 권한 없이 HKCU에만 쓴다:
/// 알림 식별자(`AppUserModelId\<app_id>` — 표시 이름)와 `notchbridge:` 주소 처리기(이 실행 파일). 몇 번 불러도 같다.
/// 제거 프로그램이 두 키를 지운다. 다른 플랫폼은 아무 일도 하지 않는다.
pub fn register_notifications(app_id: &str, exe: &std::path::Path) -> std::io::Result<()> {
    imp::register_notifications(app_id, exe)
}

/// 탐색기(또는 Finder)로 폴더를 연다.
pub fn open_folder(path: &std::path::Path) {
    #[cfg(windows)]
    let _ = std::process::Command::new("explorer.exe").arg(path).spawn();
    #[cfg(target_os = "macos")]
    let _ = std::process::Command::new("open").arg(path).spawn();
}

/// 다른 프로세스(창·Agent)가 앞으로 나올 수 있게 허락한다 — Windows는 포그라운드가 아닌 프로세스의
/// SetForegroundWindow를 막는다. 이 허락은 호출한 쪽이 포그라운드 권한을 가졌을 때만 효과가 있다(최선 노력).
/// `pid`가 없으면 아무 프로세스나.
/// 켜져 있는 어댑터의 IPv4 기본 게이트웨이(Windows). Galaxy 핫스팟에 붙었으면 그 주소가 Galaxy다. 다른 플랫폼은 빈 목록.
pub fn default_gateways() -> Vec<std::net::IpAddr> {
    #[cfg(windows)]
    {
        imp::default_gateways()
    }
    #[cfg(not(windows))]
    {
        vec![]
    }
}

/// 탐색기에서 이 파일을 선택해 보여 준다(Windows). 다른 플랫폼은 폴더를 연다.
pub fn reveal(path: &std::path::Path) {
    #[cfg(windows)]
    {
        let mut arg = std::ffi::OsString::from("/select,");
        arg.push(path.as_os_str());
        let _ = std::process::Command::new("explorer.exe").arg(arg).spawn();
    }
    #[cfg(not(windows))]
    {
        if let Some(dir) = path.parent() {
            open_folder(dir);
        }
    }
}

/// 네트워크 어댑터 이름으로 경로를 가른다(v0.1.3 B11): USB 테더링(RNDIS·NCM·"USB Ethernet")과 USB4·Thunderbolt 네트워킹은 "usb", 그 밖은 "local".
/// 케이블이 꽂혀 있다는 것만으로 USB라고 하지 않는다 — 그 주소로 가는 길이 이 어댑터일 때만이다.
pub fn adapter_transport(description: &str, friendly_name: &str) -> &'static str {
    let text = format!("{description} {friendly_name}").to_lowercase();
    const USB: [&str; 8] = ["remote ndis", "rndis", "usb ethernet", "ncm", "usb4", "thunderbolt", "apple mobile device ethernet", "usb tethering"];
    if USB.iter().any(|k| text.contains(k)) { "usb" } else { "local" }
}

/// IPv4 주소 둘이 같은 서브넷인가(접두사 길이 0~32).
pub fn same_subnet(a: std::net::Ipv4Addr, b: std::net::Ipv4Addr, prefix: u8) -> bool {
    if prefix > 32 {
        return false;
    }
    let mask = if prefix == 0 { 0 } else { u32::MAX << (32 - u32::from(prefix)) };
    (u32::from(a) & mask) == (u32::from(b) & mask)
}

/// 네트워크 어댑터 하나(v0.1.3 B12 — 케이블 링크 찾기·경로 가르기·자가 진단).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Adapter {
    pub description: String,
    pub friendly_name: String,
    pub index: u32,
    pub up: bool,
    /// IPv4 주소와 접두사 길이.
    pub ipv4: Vec<(std::net::Ipv4Addr, u8)>,
}

impl Adapter {
    pub fn transport(&self) -> &'static str {
        adapter_transport(&self.description, &self.friendly_name)
    }
}

/// 모든 어댑터(Windows). 다른 플랫폼은 빈 목록.
pub fn adapters() -> Vec<Adapter> {
    #[cfg(windows)]
    {
        imp::adapters()
    }
    #[cfg(not(windows))]
    {
        vec![]
    }
}

/// 이 주소로 나가는 길: 같은 서브넷인 켜진 어댑터 가운데 USB 계열이 하나라도 있으면 "usb", 아니면 "local".
/// 169.254.0.0/16은 여러 어댑터가 함께 가질 수 있다(케이블 링크 + 연결 안 된 가상 어댑터 등) — 케이블 쪽을 고른다.
pub fn route_among(adapters: &[Adapter], target: std::net::Ipv4Addr) -> &'static str {
    let mut matched = adapters.iter().filter(|a| a.up && a.ipv4.iter().any(|(ip, prefix)| same_subnet(*ip, target, *prefix)));
    if matched.any(|a| a.transport() == "usb") { "usb" } else { "local" }
}

/// 이 주소로 나가는 길(Windows). 다른 플랫폼은 항상 "local".
pub fn route_for(host: &str) -> &'static str {
    match host.parse::<std::net::Ipv4Addr>() {
        Ok(target) => route_among(&adapters(), target),
        Err(_) => "local",
    }
}

/// 켜져 있는 어댑터의 IPv4 주소(루프백 제외) — 탐색 알림을 인터페이스마다 보낸다(v0.1.3 B12).
pub fn ipv4_interfaces() -> Vec<std::net::Ipv4Addr> {
    let mut out: Vec<std::net::Ipv4Addr> = adapters().iter().filter(|a| a.up).flat_map(|a| a.ipv4.iter().map(|(ip, _)| *ip)).filter(|ip| !ip.is_loopback() && !ip.is_unspecified()).collect();
    out.dedup();
    out
}

/// USB 장치 ID가 Galaxy(삼성 휴대폰·태블릿)의 것인가 — 제조사 번호 04E8.
pub fn is_galaxy_usb_id(hardware_id: &str) -> bool {
    hardware_id.to_ascii_uppercase().contains("VID_04E8")
}

/// 지금 USB로 꽂힌 Galaxy가 있는가(Windows). 꽂혀 있다는 것뿐이다 — 통신이 된다는 뜻이 아니다.
pub fn galaxy_usb_attached() -> bool {
    #[cfg(windows)]
    {
        imp::usb_hardware_ids().iter().any(|id| is_galaxy_usb_id(id))
    }
    #[cfg(not(windows))]
    {
        false
    }
}

/// 꽂혀 있는데 이어지지 않은 Galaxy에 보일 안내 — 케이블 위의 네트워크(USB 테더링)가 없을 때만.
pub fn cable_hint(galaxy_attached: bool, usb_network: bool) -> Option<&'static str> {
    (galaxy_attached && !usb_network).then_some("Galaxy가 USB 케이블로 꽂혀 있지만 케이블로는 아직 이어지지 않았습니다. 그 기기에서 USB 테더링을 켜 주세요(설정 › 연결 › 모바일 핫스팟 및 테더링) — 켜면 케이블로 이어집니다.")
}

/// 꽂힌 Galaxy의 USB 장치들을 글줄로(진단용) — 장치 ID · 이름 · 종류 · 드라이버 · 상태(문제 코드). 테더링 장치가 생겼는지, 막혔는지 가려낸다.
pub fn galaxy_usb_summary() -> Vec<String> {
    #[cfg(windows)]
    {
        imp::usb_devices().into_iter().filter(|d| is_galaxy_usb_id(&d[0]) || d[0].to_ascii_uppercase().contains("VID_18D1&PID_2D0")).map(|d| d.join(" · ")).collect()
    }
    #[cfg(not(windows))]
    {
        vec![]
    }
}

/// Windows가 켜진 뒤 지난 시간(초) — 드라이버 설치 뒤 다시 시작했는지 가려낸다. 다른 플랫폼은 0.
pub fn uptime_seconds() -> u64 {
    #[cfg(windows)]
    {
        (unsafe { windows_sys::Win32::System::SystemInformation::GetTickCount64() }) / 1000
    }
    #[cfg(not(windows))]
    {
        0
    }
}

/// 어댑터 목록을 글줄로(진단용) — 설명 · 이름 · 켜짐 · IPv4 · 케이블로 본 여부. 그리고 기본 게이트웨이.
pub fn adapter_summary() -> Vec<String> {
    let mut lines: Vec<String> = adapters()
        .iter()
        .map(|a| {
            let addresses = a.ipv4.iter().map(|(ip, p)| format!("{ip}/{p}")).collect::<Vec<_>>().join(", ");
            format!("{} ({}) #{} {} [{}] {}", a.description, a.friendly_name, a.index, if a.up { "up" } else { "down" }, a.transport(), if addresses.is_empty() { "no IPv4".into() } else { addresses })
        })
        .collect();
    lines.push(format!("gateways: {:?}", default_gateways()));
    lines
}

/// 케이블(Thunderbolt·USB4·USB 테더링) 링크의 IPv4 주소 — 바뀌면(케이블을 꽂으면) 바로 알린다.
pub fn usb_link_addresses() -> Vec<std::net::Ipv4Addr> {
    adapters().iter().filter(|a| a.up && a.transport() == "usb").flat_map(|a| a.ipv4.iter().map(|(ip, _)| *ip)).collect()
}

/// 어댑터의 IPv4 이웃(ARP) 가운데 쓸 만한 것(도달 가능·확인 중·오래됨) — 자가 진단용(Windows). 다른 플랫폼은 빈 목록.
pub fn neighbors(index: u32) -> Vec<std::net::Ipv4Addr> {
    #[cfg(windows)]
    {
        imp::neighbors(index)
    }
    #[cfg(not(windows))]
    {
        let _ = index;
        vec![]
    }
}

pub fn allow_foreground(pid: Option<u32>) {
    #[cfg(windows)]
    unsafe {
        use windows_sys::Win32::UI::WindowsAndMessaging::{AllowSetForegroundWindow, ASFW_ANY};
        AllowSetForegroundWindow(pid.unwrap_or(ASFW_ANY));
    }
    #[cfg(not(windows))]
    let _ = pid;
}

pub fn device_model() -> String {
    if cfg!(windows) { "Windows PC".into() } else { format!("{} (dev)", std::env::consts::OS) }
}

#[cfg(windows)]
mod imp {
    use std::ffi::OsString;
    use std::os::windows::ffi::{OsStrExt, OsStringExt};
    use std::path::{Path, PathBuf};

    use windows_sys::core::GUID;
    use windows_sys::Win32::Foundation::{LocalFree, ERROR_SUCCESS};
    use windows_sys::Win32::Security::Cryptography::{CryptProtectData, CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB};
    use windows_sys::Win32::System::Com::CoTaskMemFree;
    use windows_sys::Win32::System::Registry::*;
    use windows_sys::Win32::UI::Shell::{FOLDERID_Downloads, FOLDERID_LocalAppData, SHGetKnownFolderPath, KF_FLAG_DEFAULT};

    /// 지금 꽂힌 USB 장치들: [하드웨어 ID, 이름, 종류, 드라이버(서비스), 상태].
    pub fn usb_devices() -> Vec<[String; 5]> {
        use windows_sys::Win32::Devices::DeviceAndDriverInstallation::{
            CM_Get_DevNode_Status, SetupDiDestroyDeviceInfoList, SetupDiEnumDeviceInfo, SetupDiGetClassDevsW, SetupDiGetDeviceRegistryPropertyW, DIGCF_ALLCLASSES, DIGCF_PRESENT, SPDRP_CLASS, SPDRP_DEVICEDESC,
            SPDRP_HARDWAREID, SPDRP_SERVICE, SP_DEVINFO_DATA,
        };
        let mut out = vec![];
        let enumerator: Vec<u16> = "USB\0".encode_utf16().collect();
        unsafe {
            let set = SetupDiGetClassDevsW(std::ptr::null(), enumerator.as_ptr(), std::ptr::null_mut(), DIGCF_PRESENT | DIGCF_ALLCLASSES);
            if set as isize == -1 {
                return out;
            }
            for index in 0.. {
                let mut data: SP_DEVINFO_DATA = std::mem::zeroed();
                data.cbSize = std::mem::size_of::<SP_DEVINFO_DATA>() as u32;
                if SetupDiEnumDeviceInfo(set, index, &mut data) == 0 {
                    break;
                }
                let property = |which: u32| {
                    let mut buffer = [0u16; 512];
                    if SetupDiGetDeviceRegistryPropertyW(set, &data, which, std::ptr::null_mut(), buffer.as_mut_ptr().cast(), (buffer.len() * 2) as u32, std::ptr::null_mut()) == 0 {
                        return "-".to_string();
                    }
                    let end = buffer.iter().position(|c| *c == 0).unwrap_or(0);
                    String::from_utf16_lossy(&buffer[..end])
                };
                let (mut status, mut problem) = (0u32, 0u32);
                let state = if CM_Get_DevNode_Status(&mut status, &mut problem, data.DevInst, 0) == 0 { format!("status {status:#x} problem {problem}") } else { "status ?".into() };
                out.push([property(SPDRP_HARDWAREID), property(SPDRP_DEVICEDESC), property(SPDRP_CLASS), property(SPDRP_SERVICE), state]);
            }
            SetupDiDestroyDeviceInfoList(set);
        }
        out
    }

    /// 지금 꽂힌 USB 장치들의 하드웨어 ID.
    pub fn usb_hardware_ids() -> Vec<String> {
        use windows_sys::Win32::Devices::DeviceAndDriverInstallation::{
            SetupDiDestroyDeviceInfoList, SetupDiEnumDeviceInfo, SetupDiGetClassDevsW, SetupDiGetDeviceRegistryPropertyW, DIGCF_ALLCLASSES, DIGCF_PRESENT, SPDRP_HARDWAREID, SP_DEVINFO_DATA,
        };
        let mut out = vec![];
        let enumerator: Vec<u16> = "USB\0".encode_utf16().collect();
        unsafe {
            let set = SetupDiGetClassDevsW(std::ptr::null(), enumerator.as_ptr(), std::ptr::null_mut(), DIGCF_PRESENT | DIGCF_ALLCLASSES);
            if set as isize == -1 {
                return out;
            }
            for index in 0.. {
                let mut data: SP_DEVINFO_DATA = std::mem::zeroed();
                data.cbSize = std::mem::size_of::<SP_DEVINFO_DATA>() as u32;
                if SetupDiEnumDeviceInfo(set, index, &mut data) == 0 {
                    break;
                }
                let mut buffer = [0u16; 512];
                if SetupDiGetDeviceRegistryPropertyW(set, &data, SPDRP_HARDWAREID, std::ptr::null_mut(), buffer.as_mut_ptr().cast(), (buffer.len() * 2) as u32, std::ptr::null_mut()) != 0 {
                    let end = buffer.iter().position(|c| *c == 0).unwrap_or(0);
                    out.push(String::from_utf16_lossy(&buffer[..end]));
                }
            }
            SetupDiDestroyDeviceInfoList(set);
        }
        out
    }

    fn known(id: &GUID) -> PathBuf {
        unsafe {
            let mut raw: windows_sys::core::PWSTR = std::ptr::null_mut();
            if SHGetKnownFolderPath(id, KF_FLAG_DEFAULT as _, std::ptr::null_mut(), &mut raw) == 0 && !raw.is_null() {
                let len = (0..).take_while(|&i| *raw.add(i) != 0).count();
                let path = PathBuf::from(OsString::from_wide(std::slice::from_raw_parts(raw, len)));
                CoTaskMemFree(raw as _);
                return path;
            }
        }
        std::env::temp_dir()
    }

    pub fn default_gateways() -> Vec<std::net::IpAddr> {
        use windows_sys::Win32::NetworkManagement::IpHelper::{
            GetAdaptersAddresses, GAA_FLAG_INCLUDE_GATEWAYS, GAA_FLAG_SKIP_ANYCAST, GAA_FLAG_SKIP_DNS_SERVER, GAA_FLAG_SKIP_MULTICAST, IP_ADAPTER_ADDRESSES_LH,
        };
        use windows_sys::Win32::NetworkManagement::Ndis::IfOperStatusUp;
        use windows_sys::Win32::Networking::WinSock::{AF_INET, SOCKADDR_IN};
        let flags = GAA_FLAG_INCLUDE_GATEWAYS | GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER;
        let mut size: u32 = 16 * 1024;
        for _ in 0..3 {
            // 8바이트 정렬 버퍼(구조체 정렬 요구).
            let mut buf: Vec<u64> = vec![0; (size as usize).div_ceil(8)];
            let head = buf.as_mut_ptr() as *mut IP_ADAPTER_ADDRESSES_LH;
            let rc = unsafe { GetAdaptersAddresses(AF_INET as u32, flags, std::ptr::null(), head, &mut size) };
            if rc == 111 {
                continue; // ERROR_BUFFER_OVERFLOW — size가 필요한 크기로 바뀌었다
            }
            if rc != 0 {
                return vec![];
            }
            let mut out = vec![];
            let mut adapter = head as *const IP_ADAPTER_ADDRESSES_LH;
            while !adapter.is_null() {
                let a = unsafe { &*adapter };
                if a.OperStatus == IfOperStatusUp {
                    let mut gw = a.FirstGatewayAddress as *const windows_sys::Win32::NetworkManagement::IpHelper::IP_ADAPTER_GATEWAY_ADDRESS_LH;
                    while !gw.is_null() {
                        let g = unsafe { &*gw };
                        let sa = g.Address.lpSockaddr;
                        if !sa.is_null() && unsafe { (*sa).sa_family } == AF_INET {
                            let sin = unsafe { &*(sa as *const SOCKADDR_IN) };
                            let raw = unsafe { sin.sin_addr.S_un.S_addr };
                            let ip = std::net::Ipv4Addr::from(u32::from_be(raw));
                            if !ip.is_unspecified() && !out.contains(&std::net::IpAddr::V4(ip)) {
                                out.push(std::net::IpAddr::V4(ip));
                            }
                        }
                        gw = g.Next;
                    }
                }
                adapter = a.Next;
            }
            return out;
        }
        vec![]
    }

    /// 모든 어댑터의 이름·번호·상태·IPv4 주소.
    pub fn adapters() -> Vec<super::Adapter> {
        use windows_sys::Win32::NetworkManagement::IpHelper::{GetAdaptersAddresses, GAA_FLAG_SKIP_ANYCAST, GAA_FLAG_SKIP_DNS_SERVER, GAA_FLAG_SKIP_MULTICAST, IP_ADAPTER_ADDRESSES_LH};
        use windows_sys::Win32::NetworkManagement::Ndis::IfOperStatusUp;
        use windows_sys::Win32::Networking::WinSock::{AF_INET, SOCKADDR_IN};
        let flags = GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER;
        let mut size: u32 = 16 * 1024;
        for _ in 0..3 {
            let mut buf: Vec<u64> = vec![0; (size as usize).div_ceil(8)];
            let head = buf.as_mut_ptr() as *mut IP_ADAPTER_ADDRESSES_LH;
            let rc = unsafe { GetAdaptersAddresses(AF_INET as u32, flags, std::ptr::null(), head, &mut size) };
            if rc == 111 {
                continue;
            }
            if rc != 0 {
                return vec![];
            }
            let mut out = vec![];
            let mut adapter = head as *const IP_ADAPTER_ADDRESSES_LH;
            while !adapter.is_null() {
                let a = unsafe { &*adapter };
                let mut ipv4 = vec![];
                let mut unicast = a.FirstUnicastAddress;
                while !unicast.is_null() {
                    let u = unsafe { &*unicast };
                    let sa = u.Address.lpSockaddr;
                    if !sa.is_null() && unsafe { (*sa).sa_family } == AF_INET {
                        let sin = unsafe { &*(sa as *const SOCKADDR_IN) };
                        ipv4.push((std::net::Ipv4Addr::from(u32::from_be(unsafe { sin.sin_addr.S_un.S_addr })), u.OnLinkPrefixLength));
                    }
                    unicast = u.Next;
                }
                out.push(super::Adapter {
                    description: pwstr(a.Description),
                    friendly_name: pwstr(a.FriendlyName),
                    index: unsafe { a.Anonymous1.Anonymous.IfIndex },
                    up: a.OperStatus == IfOperStatusUp,
                    ipv4,
                });
                adapter = a.Next;
            }
            return out;
        }
        vec![]
    }

    /// 한 어댑터의 IPv4 이웃(ARP 표) — 도달 불가·미완료는 뺀다. 브로드캐스트·멀티캐스트도 뺀다.
    pub fn neighbors(index: u32) -> Vec<std::net::Ipv4Addr> {
        use windows_sys::Win32::NetworkManagement::IpHelper::{FreeMibTable, GetIpNetTable2, MIB_IPNET_TABLE2};
        use windows_sys::Win32::Networking::WinSock::AF_INET;
        let mut table: *mut MIB_IPNET_TABLE2 = std::ptr::null_mut();
        if unsafe { GetIpNetTable2(AF_INET, &mut table) } != 0 || table.is_null() {
            return vec![];
        }
        let rows = unsafe { std::slice::from_raw_parts((*table).Table.as_ptr(), (*table).NumEntries as usize) };
        let mut out = vec![];
        for row in rows.iter().filter(|r| r.InterfaceIndex == index && r.State >= 2) {
            if unsafe { row.Address.si_family } != AF_INET {
                continue;
            }
            let ip = std::net::Ipv4Addr::from(u32::from_be(unsafe { row.Address.Ipv4.sin_addr.S_un.S_addr }));
            let o = ip.octets();
            if ip.is_multicast() || ip.is_broadcast() || o[3] == 255 || ip.is_unspecified() {
                continue;
            }
            out.push(ip);
        }
        unsafe { FreeMibTable(table as *const _) };
        out
    }

    fn pwstr(p: *const u16) -> String {
        if p.is_null() {
            return String::new();
        }
        let mut len = 0;
        while unsafe { *p.add(len) } != 0 && len < 512 {
            len += 1;
        }
        String::from_utf16_lossy(unsafe { std::slice::from_raw_parts(p, len) })
    }

    pub fn local_app_data() -> PathBuf {
        known(&FOLDERID_LocalAppData)
    }

    pub fn downloads() -> PathBuf {
        known(&FOLDERID_Downloads)
    }

    fn crypt(input: &[u8], protect: bool) -> std::io::Result<Vec<u8>> {
        unsafe {
            let blob_in = CRYPT_INTEGER_BLOB { cbData: input.len() as u32, pbData: input.as_ptr() as *mut u8 };
            let mut blob_out = CRYPT_INTEGER_BLOB { cbData: 0, pbData: std::ptr::null_mut() };
            let ok = if protect {
                CryptProtectData(&blob_in, std::ptr::null(), std::ptr::null(), std::ptr::null(), std::ptr::null(), CRYPTPROTECT_UI_FORBIDDEN, &mut blob_out)
            } else {
                CryptUnprotectData(&blob_in, std::ptr::null_mut(), std::ptr::null(), std::ptr::null(), std::ptr::null(), CRYPTPROTECT_UI_FORBIDDEN, &mut blob_out)
            };
            if ok == 0 {
                return Err(std::io::Error::last_os_error());
            }
            let out = std::slice::from_raw_parts(blob_out.pbData, blob_out.cbData as usize).to_vec();
            LocalFree(blob_out.pbData as _);
            Ok(out)
        }
    }

    pub fn protect(plain: &[u8]) -> std::io::Result<Vec<u8>> {
        crypt(plain, true)
    }

    pub fn unprotect(sealed: &[u8]) -> std::io::Result<Vec<u8>> {
        crypt(sealed, false)
    }

    fn wide(s: &str) -> Vec<u16> {
        std::ffi::OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect()
    }

    const RUN_KEY: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Run";
    const VALUE: &str = "NotchBridge";

    fn set_string(path: &str, name: Option<&str>, value: &str) -> std::io::Result<()> {
        unsafe {
            let mut key: HKEY = std::ptr::null_mut();
            let rc = RegCreateKeyExW(HKEY_CURRENT_USER, wide(path).as_ptr(), 0, std::ptr::null(), 0, KEY_SET_VALUE, std::ptr::null(), &mut key, std::ptr::null_mut());
            if rc != ERROR_SUCCESS {
                return Err(std::io::Error::from_raw_os_error(rc as i32));
            }
            let data = wide(value);
            let name = name.map(wide);
            let rc = RegSetValueExW(key, name.as_ref().map_or(std::ptr::null(), |n| n.as_ptr()), 0, REG_SZ, data.as_ptr() as *const u8, (data.len() * 2) as u32);
            RegCloseKey(key);
            if rc != ERROR_SUCCESS { Err(std::io::Error::from_raw_os_error(rc as i32)) } else { Ok(()) }
        }
    }

    pub fn register_notifications(app_id: &str, exe: &Path) -> std::io::Result<()> {
        set_string(&format!("Software\\Classes\\AppUserModelId\\{app_id}"), Some("DisplayName"), "NotchBridge")?;
        set_string(&format!("Software\\Classes\\AppUserModelId\\{app_id}"), Some("IconUri"), &exe.display().to_string())?;
        set_string("Software\\Classes\\notchbridge", None, "URL:NotchBridge")?;
        set_string("Software\\Classes\\notchbridge", Some("URL Protocol"), "")?;
        set_string("Software\\Classes\\notchbridge\\shell\\open\\command", None, &format!("\"{}\" \"%1\"", exe.display()))
    }

    pub fn set_autostart(enabled: bool, exe: &Path) -> std::io::Result<()> {
        unsafe {
            let mut key: HKEY = std::ptr::null_mut();
            let rc = RegCreateKeyExW(HKEY_CURRENT_USER, wide(RUN_KEY).as_ptr(), 0, std::ptr::null(), 0, KEY_SET_VALUE, std::ptr::null(), &mut key, std::ptr::null_mut());
            if rc != ERROR_SUCCESS {
                return Err(std::io::Error::from_raw_os_error(rc as i32));
            }
            let rc = if enabled {
                let command = format!("\"{}\" --background", exe.display());
                let data = wide(&command);
                RegSetValueExW(key, wide(VALUE).as_ptr(), 0, REG_SZ, data.as_ptr() as *const u8, (data.len() * 2) as u32)
            } else {
                let rc = RegDeleteValueW(key, wide(VALUE).as_ptr());
                if rc == windows_sys::Win32::Foundation::ERROR_FILE_NOT_FOUND { ERROR_SUCCESS } else { rc }
            };
            RegCloseKey(key);
            if rc != ERROR_SUCCESS {
                return Err(std::io::Error::from_raw_os_error(rc as i32));
            }
        }
        Ok(())
    }

    pub fn autostart_enabled() -> bool {
        unsafe {
            let mut size: u32 = 0;
            RegGetValueW(HKEY_CURRENT_USER, wide(RUN_KEY).as_ptr(), wide(VALUE).as_ptr(), RRF_RT_REG_SZ, std::ptr::null_mut(), std::ptr::null_mut(), &mut size) == ERROR_SUCCESS
        }
    }
}

#[cfg(not(windows))]
mod imp {
    use std::path::{Path, PathBuf};

    fn home() -> PathBuf {
        std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(std::env::temp_dir)
    }

    pub fn local_app_data() -> PathBuf {
        std::env::var_os("NOTCHBRIDGE_DATA_ROOT").map(PathBuf::from).unwrap_or_else(|| home().join("Library/Application Support"))
    }

    pub fn downloads() -> PathBuf {
        std::env::var_os("NOTCHBRIDGE_DOWNLOADS").map(PathBuf::from).unwrap_or_else(|| home().join("Downloads"))
    }

    /// 개발용: 보호 없이 그대로(파일 권한 0600으로만 막는다). 운영 대상은 Windows DPAPI.
    pub fn protect(plain: &[u8]) -> std::io::Result<Vec<u8>> {
        Ok(plain.to_vec())
    }

    pub fn unprotect(sealed: &[u8]) -> std::io::Result<Vec<u8>> {
        Ok(sealed.to_vec())
    }

    pub fn set_autostart(_enabled: bool, _exe: &Path) -> std::io::Result<()> {
        Err(std::io::Error::new(std::io::ErrorKind::Unsupported, "autostart is a Windows feature"))
    }

    pub fn register_notifications(_app_id: &str, _exe: &Path) -> std::io::Result<()> {
        Ok(())
    }

    pub fn autostart_enabled() -> bool {
        false
    }
}

#[cfg(test)]
mod route_tests {
    use super::{adapter_transport, same_subnet};

    #[test]
    fn a_plugged_in_galaxy_without_a_cable_network_gets_a_tethering_hint() {
        assert!(super::is_galaxy_usb_id("USB\\VID_04E8&PID_6860&REV_0504"));
        assert!(super::is_galaxy_usb_id("usb\\vid_04e8&pid_685d"));
        assert!(!super::is_galaxy_usb_id("USB\\VID_05AC&PID_12A8"));
        assert!(super::cable_hint(true, false).is_some_and(|h| h.contains("USB 테더링")));
        assert_eq!(super::cable_hint(true, true), None, "the cable network is up — nothing to say");
        assert_eq!(super::cable_hint(false, false), None, "nothing plugged in");
    }

    #[test]
    fn cable_link_wins_when_several_adapters_share_the_link_local_subnet() {
        use super::{route_among, Adapter};
        let ip = |s: &str| s.parse::<std::net::Ipv4Addr>().unwrap();
        let adapter = |d: &str, up: bool, v4: &[(&str, u8)]| Adapter { description: d.into(), friendly_name: "이더넷".into(), index: 1, up, ipv4: v4.iter().map(|(a, p)| (ip(a), *p)).collect() };
        let list = vec![
            adapter("Intel(R) Ethernet Connection", true, &[("10.20.1.5", 16)]),
            adapter("Hyper-V Virtual Ethernet Adapter", true, &[("169.254.80.1", 16)]),
            adapter("USB4(TM) P2P Network Adapter", true, &[("169.254.12.34", 16)]),
        ];
        assert_eq!(route_among(&list, ip("169.254.200.7")), "usb", "링크 로컬 상대는 케이블 쪽");
        assert_eq!(route_among(&list, ip("10.20.9.9")), "local", "사내망 상대는 사내망");
        assert_eq!(route_among(&list, ip("8.8.8.8")), "local");
        // 케이블 어댑터가 꺼져 있으면 USB가 아니다.
        let off = vec![adapter("USB4(TM) P2P Network Adapter", false, &[("169.254.12.34", 16)])];
        assert_eq!(route_among(&off, ip("169.254.200.7")), "local");
    }

    #[test]
    fn usb_tethering_and_usb4_adapters_are_usb_and_ordinary_ones_are_local() {
        assert_eq!(adapter_transport("Remote NDIS based Internet Sharing Device", "이더넷 3"), "usb");
        assert_eq!(adapter_transport("SAMSUNG Mobile USB Remote NDIS Network Device", "Ethernet 5"), "usb");
        assert_eq!(adapter_transport("UsbNcm Host Device", "이더넷 4"), "usb");
        assert_eq!(adapter_transport("Thunderbolt(TM) Networking", "Ethernet 6"), "usb");
        assert_eq!(adapter_transport("USB4(TM) P2P Network Adapter", "이더넷 7"), "usb");
        assert_eq!(adapter_transport("Intel(R) Wi-Fi 6E AX211 160MHz", "Wi-Fi"), "local");
        assert_eq!(adapter_transport("Realtek PCIe GbE Family Controller", "이더넷"), "local");
        assert_eq!(adapter_transport("", ""), "local");
    }

    #[test]
    fn subnets() {
        let ip = |s: &str| s.parse::<std::net::Ipv4Addr>().unwrap();
        assert!(same_subnet(ip("192.168.42.100"), ip("192.168.42.129"), 24));
        assert!(!same_subnet(ip("192.168.42.100"), ip("192.168.43.1"), 24));
        assert!(same_subnet(ip("10.1.2.3"), ip("10.9.9.9"), 8));
        assert!(same_subnet(ip("1.2.3.4"), ip("9.9.9.9"), 0));
        assert!(!same_subnet(ip("1.2.3.4"), ip("1.2.3.5"), 32));
        assert!(!same_subnet(ip("1.2.3.4"), ip("1.2.3.4"), 33));
    }
}
