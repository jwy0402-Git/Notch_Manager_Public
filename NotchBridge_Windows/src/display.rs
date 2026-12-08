//! 화면 공유(v0.1.4 B1) — 이 PC의 모니터 하나를 태블릿으로 보낸다.
//!
//! 가상 모니터(Indirect Display 드라이버)가 있으면 그것을 보낸다 = 태블릿이 **확장 모니터**가 된다.
//! 없으면 주 모니터를 그대로 비춘다(드라이버를 요구하지 않는다 — 설치는 사용자가 고른다).
//!
//! 잡기: DXGI Desktop Duplication(바뀐 화면만 온다) → BGRA를 NV12로 → Media Foundation H.264(소프트웨어, 지연 낮춤) → Annex-B.
//! 커서는 복제 화면에 들어 있지 않아 직접 그린다. 입력: 태블릿의 터치·펜을 마우스로 옮긴다(SendInput).
//! 흐름·문지기는 엔진(`nb_localsend::display`)이 맡는다. 순수한 계산(모니터 고르기·커서 그리기·마우스 순서)은 어디서나 시험한다.

use std::sync::Mutex;

use nb_localsend::display::{DisplayHost, DisplayInput, DisplayIo, DisplayOffer, DisplayRequest, ACTION_CANCEL, ACTION_DOWN, ACTION_SCROLL, ACTION_UP};

/// 보낼 수 있는 모니터 하나(픽셀, 가상 바탕 화면 좌표).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Monitor {
    /// `\\.\DISPLAY3` 같은 이름.
    pub device: String,
    pub left: i32,
    pub top: i32,
    pub width: i32,
    pub height: i32,
    /// 가상 모니터(확장 화면용 드라이버가 만든 것).
    pub is_virtual: bool,
}

/// 가상 모니터를 만드는 드라이버의 모니터 ID 조각(`MONITOR\<ID>\…`). 대소문자 무시.
pub const VIRTUAL_MONITOR_IDS: [&str; 3] = ["MTT1337", "LNX0000", "PSCCDD0"];

pub fn is_virtual_monitor(device_id: &str, device_string: &str) -> bool {
    let (id, name) = (device_id.to_ascii_uppercase(), device_string.to_ascii_uppercase());
    VIRTUAL_MONITOR_IDS.iter().any(|v| id.contains(v)) || name.contains("VIRTUAL DISPLAY") || name.contains("IDDSAMPLE")
}

/// 보낼 모니터: 가상 모니터가 있으면 그것(확장), 없으면 주 모니터(왼쪽 위가 0,0).
pub fn choose(monitors: &[Monitor]) -> Option<&Monitor> {
    monitors.iter().find(|m| m.is_virtual).or_else(|| primary(monitors))
}

fn primary(monitors: &[Monitor]) -> Option<&Monitor> {
    monitors.iter().find(|m| !m.is_virtual && m.left == 0 && m.top == 0).or_else(|| monitors.iter().find(|m| !m.is_virtual)).or_else(|| monitors.first())
}

/// 태블릿이 고른 방식대로(v0.1.4 B2): "mirror"는 주 모니터(가상 모니터가 아닌 것), "extend"는 가상 모니터만 — 없으면 이유를 돌려준다.
/// 방식이 없으면(v0.1.4 B1 태블릿) 이전처럼 고른다.
pub fn choose_for<'a>(monitors: &'a [Monitor], mode: Option<&str>) -> Result<&'a Monitor, String> {
    match mode {
        Some("mirror") => primary(monitors).ok_or_else(|| "no monitor".to_string()),
        Some("extend") => monitors.iter().find(|m| m.is_virtual).ok_or_else(|| {
            "no virtual monitor is active — install the driver in Settings and set that monitor to \"Extend\" in Windows display settings".to_string()
        }),
        _ => choose(monitors).ok_or_else(|| "no monitor".to_string()),
    }
}

/// 초당 60장으로 보내는 가장 큰 화면(1920×1200) — 그보다 크면 인코딩(소프트웨어)이 따라가지 못해 30장으로 둔다.
pub const SMOOTH_PIXELS: u32 = 1920 * 1200;

/// 그 모니터를 보낼 조건. 크기는 짝수로 맞춘다(인코더). 초당 60장(작은 화면)·30장(큰 화면)까지 — 실제로는 화면이 바뀔 때만 보낸다.
pub fn offer_for(monitor: &Monitor, request: &DisplayRequest) -> Result<DisplayOffer, String> {
    let (width, height) = ((monitor.width & !1) as u32, (monitor.height & !1) as u32);
    if width < 320 || height < 200 || width > 4096 || height > 2304 {
        return Err(format!("unsupported monitor size {}x{}", monitor.width, monitor.height));
    }
    if !request.codecs.is_empty() && !request.codecs.iter().any(|c| c == "h264") {
        return Err("the tablet cannot decode H.264".into());
    }
    let fps = if request.refresh_rate >= 60.0 && width * height <= SMOOTH_PIXELS {
        60
    } else if request.refresh_rate >= 30.0 {
        30
    } else {
        24
    };
    Ok(DisplayOffer { token: None, width, height, fps, codec: "h264".into(), scale: 1, extended: monitor.is_virtual })
}

// ── 커서 ────────────────────────────────────────────────────────────────────

/// 복제 API가 주는 커서 모양의 종류.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CursorKind {
    /// 1bpp AND 마스크 + XOR 마스크(높이가 두 배로 온다).
    Monochrome,
    /// 32bpp BGRA(알파).
    Color,
    /// 32bpp: 알파 0이면 그 색으로 바꾸고, 아니면 XOR.
    MaskedColor,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CursorShape {
    pub kind: CursorKind,
    pub width: usize,
    /// 그릴 높이(단색은 받은 높이의 절반).
    pub height: usize,
    pub pitch: usize,
    pub data: Vec<u8>,
}

/// 커서를 BGRA 화면(`stride`=width*4) 위에 그린다. 바뀐 자리의 원래 픽셀(자리, 값)을 돌려준다 — 인코딩한 뒤 되돌린다.
pub fn draw_cursor(frame: &mut [u8], frame_width: usize, frame_height: usize, cursor: &CursorShape, left: i32, top: i32) -> Vec<(usize, [u8; 4])> {
    let mut saved = Vec::new();
    for cy in 0..cursor.height {
        let y = top + cy as i32;
        if y < 0 || y as usize >= frame_height {
            continue;
        }
        for cx in 0..cursor.width {
            let x = left + cx as i32;
            if x < 0 || x as usize >= frame_width {
                continue;
            }
            let at = (y as usize * frame_width + x as usize) * 4;
            let old = [frame[at], frame[at + 1], frame[at + 2], frame[at + 3]];
            let new = match cursor.kind {
                CursorKind::Color => {
                    let Some(src) = cursor.data.get(cy * cursor.pitch + cx * 4..cy * cursor.pitch + cx * 4 + 4) else { continue };
                    let a = src[3] as u32;
                    if a == 0 {
                        continue;
                    }
                    let mix = |s: u8, d: u8| ((s as u32 * a + d as u32 * (255 - a) + 127) / 255) as u8;
                    [mix(src[0], old[0]), mix(src[1], old[1]), mix(src[2], old[2]), 255]
                }
                CursorKind::MaskedColor => {
                    let Some(src) = cursor.data.get(cy * cursor.pitch + cx * 4..cy * cursor.pitch + cx * 4 + 4) else { continue };
                    if src[3] == 0 {
                        [src[0], src[1], src[2], 255]
                    } else {
                        [old[0] ^ src[0], old[1] ^ src[1], old[2] ^ src[2], 255]
                    }
                }
                CursorKind::Monochrome => {
                    let bit = |row: usize| cursor.data.get(row * cursor.pitch + cx / 8).is_some_and(|b| b & (0x80 >> (cx % 8)) != 0);
                    let (and, xor) = (bit(cy), bit(cy + cursor.height));
                    match (and, xor) {
                        (false, false) => [0, 0, 0, 255],
                        (false, true) => [255, 255, 255, 255],
                        (true, false) => continue,
                        (true, true) => [!old[0], !old[1], !old[2], 255],
                    }
                }
            };
            if new != old {
                saved.push((at, old));
                frame[at..at + 4].copy_from_slice(&new);
            }
        }
    }
    saved
}

pub fn restore(frame: &mut [u8], saved: &[(usize, [u8; 4])]) {
    for (at, old) in saved {
        frame[*at..*at + 4].copy_from_slice(old);
    }
}

// ── 입력 ────────────────────────────────────────────────────────────────────

/// 마우스에 넣을 한 걸음. 좌표는 가상 바탕 화면 전체를 0…65535로 본 값.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MouseStep {
    Move(i32, i32),
    LeftDown,
    LeftUp,
    RightDown,
    RightUp,
    Wheel(i32),
    HorizontalWheel(i32),
}

/// 누르고 있는 버튼.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Held {
    #[default]
    None,
    Left,
    Right,
}

/// 가상 바탕 화면(모든 모니터를 감싼 사각형).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Desktop {
    pub left: i32,
    pub top: i32,
    pub width: i32,
    pub height: i32,
}

/// 태블릿 픽셀 1칸을 휠 단위로(휠 한 칸 = 120 ≈ 세 줄).
pub const WHEEL_PER_PIXEL: i32 = 3;

/// 입력 하나를 마우스 순서로 바꾼다. 첫 손가락·펜만 포인터다(두 손가락 끌기는 태블릿이 scroll로 보낸다).
pub fn mouse_steps(input: &DisplayInput, monitor: &Monitor, desktop: Desktop, held: &mut Held) -> Vec<MouseStep> {
    if input.action == ACTION_SCROLL {
        let mut steps = Vec::new();
        if input.delta_y != 0 {
            steps.push(MouseStep::Wheel(input.delta_y as i32 * WHEEL_PER_PIXEL));
        }
        if input.delta_x != 0 {
            // Windows의 가로 휠은 오른쪽이 양수다(Mac과 반대).
            steps.push(MouseStep::HorizontalWheel(-(input.delta_x as i32) * WHEEL_PER_PIXEL));
        }
        return steps;
    }
    if input.pointer != 0 {
        return Vec::new();
    }
    let px = monitor.left + nb_localsend::display::to_pixel(input.x, monitor.width);
    let py = monitor.top + nb_localsend::display::to_pixel(input.y, monitor.height);
    let scale = |v: i32, origin: i32, size: i32| if size <= 1 { 0 } else { (((v - origin) as i64 * 65535 + (size as i64 - 1) / 2) / (size as i64 - 1)).clamp(0, 65535) as i32 };
    let mut steps = vec![MouseStep::Move(scale(px, desktop.left, desktop.width), scale(py, desktop.top, desktop.height))];
    let release = |held: &mut Held, steps: &mut Vec<MouseStep>| {
        match *held {
            Held::Left => steps.push(MouseStep::LeftUp),
            Held::Right => steps.push(MouseStep::RightUp),
            Held::None => {}
        }
        *held = Held::None;
    };
    match input.action {
        ACTION_DOWN => {
            release(held, &mut steps);
            if input.buttons & 2 != 0 {
                steps.push(MouseStep::RightDown);
                *held = Held::Right;
            } else {
                steps.push(MouseStep::LeftDown);
                *held = Held::Left;
            }
        }
        ACTION_UP | ACTION_CANCEL => release(held, &mut steps),
        _ => {}
    }
    steps
}

// ── 호스트 ──────────────────────────────────────────────────────────────────

/// 이 PC의 화면 공유. 준비([`DisplayHost::prepare`]) 때 고른 모니터를 [`DisplayHost::run`]이 보낸다.
#[derive(Default)]
pub struct PlatformDisplay {
    chosen: Mutex<Option<Monitor>>,
}

impl PlatformDisplay {
    /// 지금 연결된 모니터들(화면 표시용).
    pub fn monitors() -> Vec<Monitor> {
        imp::monitors()
    }

    /// Windows가 아는 화면 장치 전부(꺼진 것·바탕 화면에 붙지 않은 것 포함) — 진단용 글줄.
    pub fn display_devices() -> Vec<String> {
        imp::display_devices()
    }
}

impl DisplayHost for PlatformDisplay {
    fn available(&self) -> bool {
        cfg!(windows)
    }

    fn prepare(&self, request: &DisplayRequest) -> Result<DisplayOffer, String> {
        let monitors = imp::monitors();
        let monitor = choose_for(&monitors, request.mode.as_deref())
            .inspect_err(|e| log::info!("[display] cannot offer mode {:?}: {e} (monitors: {})", request.mode, monitors.iter().map(|m| format!("{}{}", m.device, if m.is_virtual { "(virtual)" } else { "" })).collect::<Vec<_>>().join(", ")))?
            .clone();
        let offer = offer_for(&monitor, request)?;
        log::info!("[display] offering {} {}x{} at {},{} extended={} (asked {:?})", monitor.device, offer.width, offer.height, monitor.left, monitor.top, offer.extended, request.mode);
        *self.chosen.lock().unwrap() = Some(monitor);
        Ok(offer)
    }

    fn run(&self, offer: &DisplayOffer, io: &DisplayIo) -> String {
        let Some(monitor) = self.chosen.lock().unwrap().clone() else { return "no monitor chosen".into() };
        imp::run(&monitor, offer, io)
    }
}

#[cfg(windows)]
mod imp {
    use std::mem::ManuallyDrop;
    use std::time::{Duration, Instant};

    use windows::core::{Interface, GUID, PCWSTR};
    use windows::Win32::Foundation::{HMODULE, RECT};
    use windows::Win32::Graphics::Direct3D::D3D_DRIVER_TYPE_UNKNOWN;
    use windows::Win32::Graphics::Direct3D11::{
        D3D11CreateDevice, ID3D11Device, ID3D11DeviceContext, ID3D11Texture2D, D3D11_CPU_ACCESS_READ, D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_MAPPED_SUBRESOURCE, D3D11_MAP_READ, D3D11_SDK_VERSION,
        D3D11_TEXTURE2D_DESC, D3D11_USAGE_STAGING,
    };
    use windows::Win32::Graphics::Dxgi::{
        CreateDXGIFactory1, IDXGIAdapter1, IDXGIFactory1, IDXGIOutput, IDXGIOutput1, IDXGIOutputDuplication, IDXGIResource, DXGI_ERROR_ACCESS_LOST, DXGI_ERROR_WAIT_TIMEOUT, DXGI_OUTDUPL_FRAME_INFO,
        DXGI_OUTDUPL_POINTER_SHAPE_INFO,
    };
    use windows::Win32::Graphics::Gdi::{EnumDisplayDevicesW, DISPLAY_DEVICEW};
    use windows::Win32::Media::MediaFoundation::{
        eAVEncH264VProfile_Main, ICodecAPI, IMFMediaType, IMFSample, IMFTransform, MFCreateMediaType, MFCreateMemoryBuffer, MFCreateSample, MFMediaType_Video, MFSampleExtension_CleanPoint, MFShutdown, MFStartup,
        MFVideoFormat_H264, MFVideoFormat_NV12, MFVideoInterlace_Progressive, CLSID_MSH264EncoderMFT, CODECAPI_AVEncCommonMeanBitRate, CODECAPI_AVEncMPVGOPSize, CODECAPI_AVEncVideoForceKeyFrame,
        CODECAPI_AVLowLatencyMode, MFSTARTUP_LITE, MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, MFT_MESSAGE_NOTIFY_START_OF_STREAM, MFT_OUTPUT_DATA_BUFFER, MFT_OUTPUT_STREAM_PROVIDES_SAMPLES, MF_E_TRANSFORM_NEED_MORE_INPUT,
        MF_E_TRANSFORM_STREAM_CHANGE, MF_MT_AVG_BITRATE, MF_MT_FRAME_RATE, MF_MT_FRAME_SIZE, MF_MT_INTERLACE_MODE, MF_MT_MAJOR_TYPE, MF_MT_MPEG2_PROFILE, MF_MT_MPEG_SEQUENCE_HEADER, MF_MT_PIXEL_ASPECT_RATIO,
        MF_MT_SUBTYPE, MF_VERSION,
    };
    use windows::Win32::System::Com::{CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED};
    use windows::Win32::System::Variant::VARIANT;
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
        SendInput, INPUT, INPUT_0, INPUT_MOUSE, MOUSEEVENTF_ABSOLUTE, MOUSEEVENTF_HWHEEL, MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP, MOUSEEVENTF_MOVE, MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP,
        MOUSEEVENTF_VIRTUALDESK, MOUSEEVENTF_WHEEL, MOUSEINPUT,
    };
    use windows_sys::Win32::UI::WindowsAndMessaging::{GetSystemMetrics, SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN, SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN};

    use super::*;
    use nb_localsend::display::{self as stream, DisplayEvent};

    fn text(wide: &[u16]) -> String {
        String::from_utf16_lossy(&wide[..wide.iter().position(|c| *c == 0).unwrap_or(wide.len())])
    }

    /// 그 출력에 달린 모니터가 가상 모니터인가(모니터의 장치 ID·이름으로 본다).
    fn virtual_output(device: &[u16; 32]) -> bool {
        let mut info = DISPLAY_DEVICEW { cb: std::mem::size_of::<DISPLAY_DEVICEW>() as u32, ..Default::default() };
        let found = unsafe { EnumDisplayDevicesW(PCWSTR(device.as_ptr()), 0, &mut info, 0) }.as_bool();
        found && is_virtual_monitor(&text(&info.DeviceID), &text(&info.DeviceString))
    }

    fn outputs() -> Vec<(IDXGIAdapter1, IDXGIOutput, Monitor)> {
        let mut list = Vec::new();
        let Ok(factory) = (unsafe { CreateDXGIFactory1::<IDXGIFactory1>() }) else { return list };
        let mut a = 0;
        while let Ok(adapter) = unsafe { factory.EnumAdapters1(a) } {
            a += 1;
            let mut o = 0;
            while let Ok(output) = unsafe { adapter.EnumOutputs(o) } {
                o += 1;
                let Ok(desc) = (unsafe { output.GetDesc() }) else { continue };
                if !desc.AttachedToDesktop.as_bool() {
                    continue;
                }
                let RECT { left, top, right, bottom } = desc.DesktopCoordinates;
                let monitor = Monitor { device: text(&desc.DeviceName), left, top, width: right - left, height: bottom - top, is_virtual: virtual_output(&desc.DeviceName) };
                list.push((adapter.clone(), output, monitor));
            }
        }
        list
    }

    pub fn monitors() -> Vec<Monitor> {
        outputs().into_iter().map(|(_, _, m)| m).collect()
    }

    pub fn display_devices() -> Vec<String> {
        let mut lines = Vec::new();
        for a in 0.. {
            let mut adapter = DISPLAY_DEVICEW { cb: std::mem::size_of::<DISPLAY_DEVICEW>() as u32, ..Default::default() };
            if !unsafe { EnumDisplayDevicesW(PCWSTR::null(), a, &mut adapter, 0) }.as_bool() {
                break;
            }
            lines.push(format!("adapter {} \"{}\" flags {:#x} id {}", text(&adapter.DeviceName), text(&adapter.DeviceString), adapter.StateFlags.0, text(&adapter.DeviceID)));
            for m in 0.. {
                let mut monitor = DISPLAY_DEVICEW { cb: std::mem::size_of::<DISPLAY_DEVICEW>() as u32, ..Default::default() };
                if !unsafe { EnumDisplayDevicesW(PCWSTR(adapter.DeviceName.as_ptr()), m, &mut monitor, 0) }.as_bool() {
                    break;
                }
                lines.push(format!("  monitor \"{}\" flags {:#x} id {}", text(&monitor.DeviceString), monitor.StateFlags.0, text(&monitor.DeviceID)));
            }
        }
        lines
    }

    // ── 잡기 ────────────────────────────────────────────────────────────────

    struct Capture {
        device: ID3D11Device,
        context: ID3D11DeviceContext,
        duplication: IDXGIOutputDuplication,
        staging: Option<ID3D11Texture2D>,
    }

    /// 한 번 기다린 결과.
    #[derive(Default)]
    struct Frame {
        /// 화면이 바뀌어 `desktop`을 새로 채웠다.
        image: bool,
        /// 커서가 움직였거나 모양이 바뀌었다.
        pointer: bool,
    }

    #[derive(Default)]
    struct Pointer {
        shape: Option<CursorShape>,
        hotspot: (i32, i32),
        position: (i32, i32),
        visible: bool,
    }

    impl Capture {
        fn open(device_name: &str) -> windows::core::Result<(Capture, Monitor)> {
            let (adapter, output, monitor) = outputs().into_iter().find(|(_, _, m)| m.device == device_name).ok_or_else(|| windows::core::Error::from(DXGI_ERROR_ACCESS_LOST))?;
            let (mut device, mut context) = (None, None);
            unsafe { D3D11CreateDevice(&adapter, D3D_DRIVER_TYPE_UNKNOWN, HMODULE::default(), D3D11_CREATE_DEVICE_BGRA_SUPPORT, None, D3D11_SDK_VERSION, Some(&mut device), None, Some(&mut context))? };
            let (device, context): (ID3D11Device, ID3D11DeviceContext) = (device.ok_or_else(|| windows::core::Error::from(DXGI_ERROR_ACCESS_LOST))?, context.ok_or_else(|| windows::core::Error::from(DXGI_ERROR_ACCESS_LOST))?);
            let duplication = unsafe { output.cast::<IDXGIOutput1>()?.DuplicateOutput(&device)? };
            Ok((Capture { device, context, duplication, staging: None }, monitor))
        }

        /// 다음 변화를 `wait_ms`까지 기다린다. 화면이 바뀌었으면 `desktop`(width*height*4, BGRA)을 채운다.
        fn next(&mut self, wait_ms: u32, width: usize, height: usize, desktop: &mut [u8], pointer: &mut Pointer) -> windows::core::Result<Frame> {
            let mut info = DXGI_OUTDUPL_FRAME_INFO::default();
            let mut resource: Option<IDXGIResource> = None;
            match unsafe { self.duplication.AcquireNextFrame(wait_ms, &mut info, &mut resource) } {
                Ok(()) => {}
                Err(e) if e.code() == DXGI_ERROR_WAIT_TIMEOUT => return Ok(Frame::default()),
                Err(e) => return Err(e),
            }
            let result = self.read(&info, resource, width, height, desktop, pointer);
            let _ = unsafe { self.duplication.ReleaseFrame() };
            result
        }

        fn read(&mut self, info: &DXGI_OUTDUPL_FRAME_INFO, resource: Option<IDXGIResource>, width: usize, height: usize, desktop: &mut [u8], pointer: &mut Pointer) -> windows::core::Result<Frame> {
            let mut frame = Frame::default();
            if info.LastMouseUpdateTime != 0 {
                pointer.position = (info.PointerPosition.Position.x, info.PointerPosition.Position.y);
                pointer.visible = info.PointerPosition.Visible.as_bool();
                frame.pointer = true;
            }
            if info.PointerShapeBufferSize > 0 {
                let mut data = vec![0u8; info.PointerShapeBufferSize as usize];
                let mut needed = 0u32;
                let mut shape = DXGI_OUTDUPL_POINTER_SHAPE_INFO::default();
                if unsafe { self.duplication.GetFramePointerShape(data.len() as u32, data.as_mut_ptr().cast(), &mut needed, &mut shape) }.is_ok() {
                    let kind = match shape.Type {
                        1 => Some(CursorKind::Monochrome),
                        2 => Some(CursorKind::Color),
                        4 => Some(CursorKind::MaskedColor),
                        _ => None,
                    };
                    pointer.shape = kind.map(|kind| CursorShape {
                        kind,
                        width: shape.Width as usize,
                        height: if kind == CursorKind::Monochrome { shape.Height as usize / 2 } else { shape.Height as usize },
                        pitch: shape.Pitch as usize,
                        data,
                    });
                    pointer.hotspot = (shape.HotSpot.x, shape.HotSpot.y);
                    frame.pointer = true;
                }
            }
            if info.LastPresentTime == 0 {
                return Ok(frame);
            }
            let Some(resource) = resource else { return Ok(frame) };
            let texture: ID3D11Texture2D = resource.cast()?;
            let mut desc = D3D11_TEXTURE2D_DESC::default();
            unsafe { texture.GetDesc(&mut desc) };
            if (desc.Width as usize) < width || (desc.Height as usize) < height {
                // 해상도가 바뀌었다 — 흐름을 끝내고 태블릿이 다시 요청하게 한다.
                return Err(windows::core::Error::from(DXGI_ERROR_ACCESS_LOST));
            }
            if self.staging.is_none() {
                desc.Usage = D3D11_USAGE_STAGING;
                desc.BindFlags = 0;
                desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ.0 as u32;
                desc.MiscFlags = 0;
                desc.MipLevels = 1;
                desc.ArraySize = 1;
                desc.SampleDesc.Count = 1;
                desc.SampleDesc.Quality = 0;
                let mut staging = None;
                unsafe { self.device.CreateTexture2D(&desc, None, Some(&mut staging))? };
                self.staging = staging;
            }
            let Some(staging) = self.staging.as_ref() else { return Ok(frame) };
            unsafe {
                self.context.CopyResource(staging, &texture);
                let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
                self.context.Map(staging, 0, D3D11_MAP_READ, 0, Some(&mut mapped))?;
                let pitch = mapped.RowPitch as usize;
                let source = std::slice::from_raw_parts(mapped.pData as *const u8, pitch * (height - 1) + width * 4);
                for y in 0..height {
                    desktop[y * width * 4..(y + 1) * width * 4].copy_from_slice(&source[y * pitch..y * pitch + width * 4]);
                }
                self.context.Unmap(staging, 0);
            }
            frame.image = true;
            Ok(frame)
        }
    }

    // ── 인코딩 ──────────────────────────────────────────────────────────────

    struct Encoder {
        transform: IMFTransform,
        codec: Option<ICodecAPI>,
        width: usize,
        height: usize,
        fps: u32,
        provides_samples: bool,
        output_size: u32,
        /// SPS·PPS(Annex-B) — 키프레임에 들어 있지 않으면 앞에 붙인다.
        parameter_sets: Vec<u8>,
        index: u64,
    }

    fn pack(high: u32, low: u32) -> u64 {
        ((high as u64) << 32) | low as u64
    }

    impl Encoder {
        fn new(width: u32, height: u32, fps: u32) -> windows::core::Result<Encoder> {
            unsafe {
                let transform: IMFTransform = CoCreateInstance(&CLSID_MSH264EncoderMFT, None, CLSCTX_INPROC_SERVER)?;
                let codec = transform.cast::<ICodecAPI>().ok();
                let set = |key: &GUID, value: VARIANT| {
                    if let Some(c) = codec.as_ref() {
                        if let Err(e) = c.SetValue(key, &value) {
                            log::debug!("[display] encoder option not set: {e}");
                        }
                    }
                };
                let bitrate = stream::bitrate_for(width, height, fps);
                let output: IMFMediaType = MFCreateMediaType()?;
                output.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)?;
                output.SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_H264)?;
                output.SetUINT32(&MF_MT_AVG_BITRATE, bitrate)?;
                output.SetUINT32(&MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive.0 as u32)?;
                output.SetUINT64(&MF_MT_FRAME_SIZE, pack(width, height))?;
                output.SetUINT64(&MF_MT_FRAME_RATE, pack(fps, 1))?;
                output.SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, pack(1, 1))?;
                output.SetUINT32(&MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_Main.0 as u32)?;
                // 지연을 낮춘다(프레임 하나가 들어가면 하나가 나온다 — B 프레임 없음). 형식을 정하기 전에 켠다.
                set(&CODECAPI_AVLowLatencyMode, VARIANT::from(true));
                transform.SetOutputType(0, &output, 0)?;
                let input: IMFMediaType = MFCreateMediaType()?;
                input.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)?;
                input.SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_NV12)?;
                input.SetUINT32(&MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive.0 as u32)?;
                input.SetUINT64(&MF_MT_FRAME_SIZE, pack(width, height))?;
                input.SetUINT64(&MF_MT_FRAME_RATE, pack(fps, 1))?;
                input.SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, pack(1, 1))?;
                transform.SetInputType(0, &input, 0)?;
                set(&CODECAPI_AVEncCommonMeanBitRate, VARIANT::from(bitrate));
                // 키프레임은 태블릿이 달라고 할 때와 10초마다.
                set(&CODECAPI_AVEncMPVGOPSize, VARIANT::from(fps * 10));
                let info = transform.GetOutputStreamInfo(0)?;
                let provides_samples = info.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES.0 as u32 != 0;
                let parameter_sets = transform
                    .GetOutputCurrentType(0)
                    .ok()
                    .and_then(|t| {
                        let size = t.GetBlobSize(&MF_MT_MPEG_SEQUENCE_HEADER).ok()? as usize;
                        let mut blob = vec![0u8; size];
                        t.GetBlob(&MF_MT_MPEG_SEQUENCE_HEADER, &mut blob, None).ok()?;
                        Some(blob)
                    })
                    .unwrap_or_default();
                transform.ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0)?;
                transform.ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0)?;
                Ok(Encoder { transform, codec, width: width as usize, height: height as usize, fps, provides_samples, output_size: info.cbSize.max(width * height), parameter_sets, index: 0 })
            }
        }

        fn force_keyframe(&self) {
            if let Some(c) = self.codec.as_ref() {
                let _ = unsafe { c.SetValue(&CODECAPI_AVEncVideoForceKeyFrame, &VARIANT::from(1u32)) };
            }
        }

        /// BGRA 한 장을 넣고, 나온 것(키프레임 여부, Annex-B)을 돌려준다.
        fn encode(&mut self, bgra: &[u8]) -> windows::core::Result<Vec<(bool, Vec<u8>)>> {
            let size = self.width * self.height * 3 / 2;
            unsafe {
                let buffer = MFCreateMemoryBuffer(size as u32)?;
                let mut data = std::ptr::null_mut();
                buffer.Lock(&mut data, None, None)?;
                stream::bgra_to_nv12(bgra, self.width * 4, self.width, self.height, std::slice::from_raw_parts_mut(data, size));
                buffer.Unlock()?;
                buffer.SetCurrentLength(size as u32)?;
                let sample: IMFSample = MFCreateSample()?;
                sample.AddBuffer(&buffer)?;
                let duration = 10_000_000 / self.fps as i64;
                sample.SetSampleTime(self.index as i64 * duration)?;
                sample.SetSampleDuration(duration)?;
                self.index += 1;
                self.transform.ProcessInput(0, &sample, 0)?;
            }
            let mut out = Vec::new();
            loop {
                let sample = if self.provides_samples {
                    None
                } else {
                    unsafe {
                        let sample: IMFSample = MFCreateSample()?;
                        sample.AddBuffer(&MFCreateMemoryBuffer(self.output_size)?)?;
                        Some(sample)
                    }
                };
                let mut buffers = [MFT_OUTPUT_DATA_BUFFER { dwStreamID: 0, pSample: ManuallyDrop::new(sample), dwStatus: 0, pEvents: ManuallyDrop::new(None) }];
                let mut status = 0u32;
                let result = unsafe { self.transform.ProcessOutput(0, &mut buffers, &mut status) };
                let produced = unsafe {
                    ManuallyDrop::drop(&mut buffers[0].pEvents);
                    ManuallyDrop::take(&mut buffers[0].pSample)
                };
                match result {
                    Ok(()) => {}
                    Err(e) if e.code() == MF_E_TRANSFORM_NEED_MORE_INPUT => break,
                    Err(e) if e.code() == MF_E_TRANSFORM_STREAM_CHANGE => {
                        // 출력 형식을 다시 받아 들인다(드물다).
                        unsafe {
                            let next = self.transform.GetOutputAvailableType(0, 0)?;
                            self.transform.SetOutputType(0, &next, 0)?;
                        }
                        continue;
                    }
                    Err(e) => return Err(e),
                }
                let Some(sample) = produced else { break };
                unsafe {
                    let keyframe = sample.GetUINT32(&MFSampleExtension_CleanPoint).unwrap_or(0) != 0;
                    let buffer = sample.ConvertToContiguousBuffer()?;
                    let (mut data, mut length) = (std::ptr::null_mut(), 0u32);
                    buffer.Lock(&mut data, None, Some(&mut length))?;
                    let bytes = std::slice::from_raw_parts(data, length as usize).to_vec();
                    buffer.Unlock()?;
                    out.push((keyframe, bytes));
                }
            }
            Ok(out)
        }
    }

    // ── 입력 ────────────────────────────────────────────────────────────────

    fn desktop() -> Desktop {
        unsafe { Desktop { left: GetSystemMetrics(SM_XVIRTUALSCREEN), top: GetSystemMetrics(SM_YVIRTUALSCREEN), width: GetSystemMetrics(SM_CXVIRTUALSCREEN), height: GetSystemMetrics(SM_CYVIRTUALSCREEN) } }
    }

    fn inject(steps: &[MouseStep]) {
        let inputs: Vec<INPUT> = steps
            .iter()
            .map(|step| {
                let (dx, dy, data, flags) = match *step {
                    MouseStep::Move(x, y) => (x, y, 0, MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK),
                    MouseStep::LeftDown => (0, 0, 0, MOUSEEVENTF_LEFTDOWN),
                    MouseStep::LeftUp => (0, 0, 0, MOUSEEVENTF_LEFTUP),
                    MouseStep::RightDown => (0, 0, 0, MOUSEEVENTF_RIGHTDOWN),
                    MouseStep::RightUp => (0, 0, 0, MOUSEEVENTF_RIGHTUP),
                    MouseStep::Wheel(amount) => (0, 0, amount, MOUSEEVENTF_WHEEL),
                    MouseStep::HorizontalWheel(amount) => (0, 0, amount, MOUSEEVENTF_HWHEEL),
                };
                INPUT { r#type: INPUT_MOUSE, Anonymous: INPUT_0 { mi: MOUSEINPUT { dx, dy, mouseData: data as u32, dwFlags: flags, time: 0, dwExtraInfo: 0 } } }
            })
            .collect();
        if !inputs.is_empty() {
            unsafe { SendInput(inputs.len() as u32, inputs.as_ptr(), std::mem::size_of::<INPUT>() as i32) };
        }
    }

    // ── 흐름 ────────────────────────────────────────────────────────────────

    struct MediaSession;

    impl MediaSession {
        fn start() -> windows::core::Result<MediaSession> {
            unsafe {
                let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
                MFStartup(MF_VERSION, MFSTARTUP_LITE)?;
            }
            Ok(MediaSession)
        }
    }

    impl Drop for MediaSession {
        fn drop(&mut self) {
            unsafe {
                let _ = MFShutdown();
                CoUninitialize();
            }
        }
    }

    pub fn run(monitor: &Monitor, offer: &DisplayOffer, io: &DisplayIo) -> String {
        let mut held = Held::None;
        let reason = match stream_frames(monitor, offer, io, &mut held) {
            Ok(reason) => reason,
            Err(e) => {
                log::warn!("[display] stream failed: {e}");
                format!("화면을 보내지 못했습니다({:#010x}).", e.code().0)
            }
        };
        // 누른 채 끝나지 않게 한다.
        match held {
            Held::Left => inject(&[MouseStep::LeftUp]),
            Held::Right => inject(&[MouseStep::RightUp]),
            Held::None => {}
        }
        reason
    }

    fn stream_frames(monitor: &Monitor, offer: &DisplayOffer, io: &DisplayIo, held: &mut Held) -> windows::core::Result<String> {
        let _media = MediaSession::start()?;
        let (width, height) = (offer.width as usize, offer.height as usize);
        let mut encoder = Encoder::new(offer.width, offer.height, offer.fps)?;
        let mut capture: Option<Capture> = None;
        let mut lost_since: Option<Instant> = None;
        let mut desktop = vec![0u8; width * height * 4];
        let mut pointer = Pointer::default();
        let mut have_image = false;
        let mut dirty = false;
        // 화면이 멈춘 뒤 같은 장면을 몇 번 더 보내 또렷하게 한다.
        let mut refine = 0u32;
        let mut want_keyframe = true;
        let interval = Duration::from_micros(1_000_000 / offer.fps as u64);
        let started = Instant::now();
        let mut last_encode = Instant::now() - interval;
        let mut last_sent = Instant::now();
        let (mut frames, mut bytes, mut report) = (0u64, 0u64, Instant::now());
        loop {
            if io.stopped() {
                return Ok("stopped".into());
            }
            while let Some(event) = io.poll() {
                match event {
                    DisplayEvent::Keyframe => want_keyframe = true,
                    DisplayEvent::Input(input) => inject(&mouse_steps(&input, monitor, self::desktop(), held)),
                }
            }
            // 잡기를 연다(잠금 화면·권한 창·해상도 변경으로 끊기면 다시 연다).
            if capture.is_none() {
                match Capture::open(&monitor.device) {
                    Ok((opened, now)) => {
                        if (now.width & !1) as usize != width || (now.height & !1) as usize != height {
                            return Ok("PC의 화면 해상도가 바뀌었습니다. 다시 연결해 주세요.".into());
                        }
                        capture = Some(opened);
                        lost_since = None;
                        want_keyframe = true;
                    }
                    Err(e) => {
                        let since = *lost_since.get_or_insert_with(Instant::now);
                        if since.elapsed() > Duration::from_secs(60) {
                            log::warn!("[display] capture not available: {e}");
                            return Ok("PC의 화면을 잡을 수 없습니다(잠금 화면이거나 모니터가 없어졌습니다).".into());
                        }
                        if last_sent.elapsed() >= stream::PING_INTERVAL {
                            io.send(stream::encode(stream::PING, &[]));
                            last_sent = Instant::now();
                        }
                        std::thread::sleep(Duration::from_millis(500));
                        continue;
                    }
                }
            }
            let wait = interval.saturating_sub(last_encode.elapsed()).as_millis().clamp(1, 15) as u32;
            match capture.as_mut().map(|c| c.next(wait, width, height, &mut desktop, &mut pointer)) {
                Some(Ok(frame)) => {
                    if frame.image {
                        have_image = true;
                    }
                    if frame.image || frame.pointer {
                        dirty = true;
                    }
                }
                Some(Err(e)) => {
                    log::info!("[display] capture lost: {e}");
                    capture = None;
                    continue;
                }
                None => continue,
            }
            let due = last_encode.elapsed() >= interval;
            let idle_refine = !dirty && refine > 0 && last_encode.elapsed() >= Duration::from_millis(150);
            if have_image && due && (dirty || want_keyframe || idle_refine) && !io.congested() {
                if !dirty && refine > 0 {
                    refine -= 1;
                } else {
                    refine = 2;
                }
                if want_keyframe {
                    encoder.force_keyframe();
                }
                let saved = match pointer.shape.as_ref().filter(|_| pointer.visible) {
                    Some(shape) => draw_cursor(&mut desktop, width, height, shape, pointer.position.0, pointer.position.1),
                    None => Vec::new(),
                };
                let encoded = encoder.encode(&desktop);
                restore(&mut desktop, &saved);
                let micros = started.elapsed().as_micros() as u64;
                for (keyframe, mut data) in encoded? {
                    let types = stream::h264_nal_types(&data);
                    let keyframe = keyframe || types.contains(&5);
                    let mut has_sets = types.contains(&7);
                    if keyframe && !has_sets && !encoder.parameter_sets.is_empty() {
                        let mut joined = encoder.parameter_sets.clone();
                        joined.append(&mut data);
                        data = joined;
                        has_sets = true;
                    }
                    if keyframe {
                        want_keyframe = false;
                    }
                    bytes += data.len() as u64;
                    if !io.send(stream::encode_video(keyframe, has_sets, micros, &data)) {
                        return Ok("stopped".into());
                    }
                }
                frames += 1;
                dirty = false;
                last_encode = Instant::now();
                last_sent = last_encode;
            } else if last_sent.elapsed() >= stream::PING_INTERVAL {
                if !io.send(stream::encode(stream::PING, &[])) {
                    return Ok("stopped".into());
                }
                last_sent = Instant::now();
            }
            if report.elapsed() >= Duration::from_secs(10) {
                log::info!("[display] {} frames, {} kB in 10 s", frames, bytes / 1000);
                (frames, bytes, report) = (0, 0, Instant::now());
            }
        }
    }
}

#[cfg(not(windows))]
mod imp {
    use super::*;

    pub fn monitors() -> Vec<Monitor> {
        Vec::new()
    }
    pub fn display_devices() -> Vec<String> {
        Vec::new()
    }
    pub fn run(_monitor: &Monitor, _offer: &DisplayOffer, _io: &DisplayIo) -> String {
        "not supported on this platform".into()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use nb_localsend::display::{ACTION_HOVER, ACTION_MOVE};

    fn monitor(device: &str, left: i32, top: i32, width: i32, height: i32, is_virtual: bool) -> Monitor {
        Monitor { device: device.into(), left, top, width, height, is_virtual }
    }

    fn request(codecs: &[&str]) -> DisplayRequest {
        DisplayRequest { width_pixels: 2800, height_pixels: 1752, refresh_rate: 120.0, density_dpi: 266, codecs: codecs.iter().map(|c| c.to_string()).collect(), mode: None }
    }

    #[test]
    fn the_virtual_monitor_is_sent_when_there_is_one_otherwise_the_primary() {
        let primary = monitor("\\\\.\\DISPLAY1", 0, 0, 1920, 1080, false);
        let side = monitor("\\\\.\\DISPLAY2", -1920, 0, 1920, 1080, false);
        let tablet = monitor("\\\\.\\DISPLAY3", 1920, 0, 2800, 1752, true);
        assert_eq!(choose(&[side.clone(), primary.clone()]), Some(&primary));
        assert_eq!(choose(&[side.clone(), primary.clone(), tablet.clone()]), Some(&tablet));
        assert_eq!(choose(&[]), None);
        // 태블릿이 고른 방식(v0.1.4 B2): 복제는 가상 모니터가 있어도 주 모니터, 확장은 가상 모니터만(없으면 이유를 말한다), 없으면 이전처럼.
        let all = [side.clone(), primary.clone(), tablet.clone()];
        assert_eq!(choose_for(&all, Some("mirror")), Ok(&primary));
        assert_eq!(choose_for(&all, Some("extend")), Ok(&tablet));
        assert_eq!(choose_for(&all, None), Ok(&tablet));
        assert!(choose_for(&[side.clone(), primary.clone()], Some("extend")).unwrap_err().contains("virtual monitor"));
        assert_eq!(choose_for(&[side.clone(), primary.clone()], None), Ok(&primary));
        // 가상 모니터가 주 화면 자리(0,0)에 있어도 복제는 실제 모니터를 보낸다.
        let stray = monitor("\\\\.\\DISPLAY6", 0, 0, 1920, 1200, true);
        assert_eq!(choose_for(&[stray.clone(), side.clone()], Some("mirror")), Ok(&side));
        assert!(choose_for(&[], Some("mirror")).is_err());
        assert!(is_virtual_monitor("MONITOR\\MTT1337\\{4d36e96e-e325-11ce-bfc1-08002be10318}\\0003", "Generic Monitor"));
        assert!(is_virtual_monitor("MONITOR\\XYZ0001\\x", "Virtual Display Driver"));
        assert!(!is_virtual_monitor("MONITOR\\DELA0F1\\x", "Dell U2720Q"));

        let mirrored = offer_for(&primary, &request(&["hevc", "h264"])).unwrap();
        assert_eq!((mirrored.width, mirrored.height, mirrored.fps, mirrored.codec.as_str(), mirrored.extended), (1920, 1080, 60, "h264", false));
        // 큰 화면(2800×1752)은 30장, 느린 태블릿 화면은 그보다 빠르게 보내지 않는다.
        let big = offer_for(&tablet, &request(&[])).unwrap();
        assert!(big.extended && big.fps == 30);
        assert_eq!(offer_for(&primary, &DisplayRequest { refresh_rate: 48.0, ..request(&[]) }).unwrap().fps, 30);
        // 홀수 크기는 짝수로 줄인다. H.264를 못 푸는 태블릿·너무 큰 화면은 거절한다.
        assert_eq!(offer_for(&monitor("d", 0, 0, 1367, 769, false), &request(&["h264"])).map(|o| (o.width, o.height)), Ok((1366, 768)));
        assert!(offer_for(&primary, &request(&["hevc"])).is_err());
        assert!(offer_for(&monitor("d", 0, 0, 5120, 2880, false), &request(&["h264"])).is_err());
    }

    #[test]
    fn a_touch_becomes_a_mouse_press_on_the_shared_monitor() {
        // 주 모니터 1920x1080 왼쪽에 2560x1440이 붙어 있다(가상 바탕 화면은 -2560…1920).
        let shared = monitor("d", -2560, 0, 2560, 1440, true);
        let desktop = Desktop { left: -2560, top: 0, width: 4480, height: 1440 };
        let mut held = Held::None;
        let input = |action: u8, x: u16, y: u16, buttons: u8, pointer: u8| DisplayInput { action, tool: 0, pointer, buttons, x, y, pressure: 0, delta_x: 0, delta_y: 0 };
        // 그 모니터의 오른쪽 아래 끝 = 가상 바탕 화면의 x 2559.
        let steps = mouse_steps(&input(ACTION_DOWN, 65535, 65535, 1, 0), &shared, desktop, &mut held);
        let expected_x = ((2559i64 * 65535 + 2239) / 4479) as i32;
        assert_eq!(steps, vec![MouseStep::Move(expected_x, 65535), MouseStep::LeftDown]);
        assert_eq!(held, Held::Left);
        assert_eq!(mouse_steps(&input(ACTION_MOVE, 0, 0, 1, 0), &shared, desktop, &mut held), vec![MouseStep::Move(0, 0)]);
        // 두 번째 손가락은 포인터가 아니다.
        assert_eq!(mouse_steps(&input(ACTION_DOWN, 100, 100, 1, 1), &shared, desktop, &mut held), vec![]);
        assert_eq!(mouse_steps(&input(ACTION_UP, 0, 0, 0, 0), &shared, desktop, &mut held), vec![MouseStep::Move(0, 0), MouseStep::LeftUp]);
        assert_eq!(held, Held::None);
        // 뗀 뒤의 취소는 아무 버튼도 건드리지 않는다. 떠 있는 펜은 움직이기만 한다.
        assert_eq!(mouse_steps(&input(ACTION_CANCEL, 0, 0, 0, 0), &shared, desktop, &mut held).len(), 1);
        assert_eq!(mouse_steps(&input(ACTION_HOVER, 0, 0, 0, 0), &shared, desktop, &mut held).len(), 1);
        // 펜 옆 버튼 = 오른쪽 버튼. 누른 채 다시 누르면 먼저 뗀다.
        assert_eq!(mouse_steps(&input(ACTION_DOWN, 0, 0, 2, 0), &shared, desktop, &mut held)[1..], [MouseStep::RightDown]);
        assert_eq!(mouse_steps(&input(ACTION_DOWN, 0, 0, 1, 0), &shared, desktop, &mut held)[1..], [MouseStep::RightUp, MouseStep::LeftDown]);
        let scroll = DisplayInput { action: ACTION_SCROLL, tool: 2, pointer: 1, buttons: 0, x: 0, y: 0, pressure: 0, delta_x: 10, delta_y: -40 };
        assert_eq!(mouse_steps(&scroll, &shared, desktop, &mut held), vec![MouseStep::Wheel(-120), MouseStep::HorizontalWheel(-30)]);
    }

    #[test]
    fn the_cursor_is_drawn_and_then_taken_back() {
        let (w, h) = (4usize, 3usize);
        let original: Vec<u8> = (0..w * h).flat_map(|i| [i as u8 * 10, 100, 200, 255]).collect();
        let mut frame = original.clone();
        // 2x2 색 커서: 불투명 흰색 · 투명 / 반투명 검정 · 불투명 빨강. 화면 오른쪽 아래에 걸친다(일부는 화면 밖).
        let color = CursorShape { kind: CursorKind::Color, width: 2, height: 2, pitch: 8, data: vec![255, 255, 255, 255, 9, 9, 9, 0, 0, 0, 0, 128, 0, 0, 255, 255] };
        let saved = draw_cursor(&mut frame, w, h, &color, 3, 1);
        assert_eq!(&frame[(w + 3) * 4..(w + 3) * 4 + 4], &[255, 255, 255, 255]);
        let below = (2 * w + 3) * 4;
        assert_eq!(frame[below + 1], 50, "half-transparent black halves the green");
        assert_eq!(saved.len(), 2, "only the two pixels inside the frame changed");
        restore(&mut frame, &saved);
        assert_eq!(frame, original);

        // 단색 커서 1x1: AND=1·XOR=1 → 뒤집기, AND=0·XOR=1 → 흰색, AND=1·XOR=0 → 그대로.
        let mono = |and: u8, xor: u8| CursorShape { kind: CursorKind::Monochrome, width: 1, height: 1, pitch: 1, data: vec![and, xor] };
        let mut px = original.clone();
        draw_cursor(&mut px, w, h, &mono(0x80, 0x80), 0, 0);
        assert_eq!(&px[..4], &[255, 155, 55, 255]);
        let mut px = original.clone();
        draw_cursor(&mut px, w, h, &mono(0x00, 0x80), 1, 0);
        assert_eq!(&px[4..8], &[255, 255, 255, 255]);
        let mut px = original.clone();
        assert!(draw_cursor(&mut px, w, h, &mono(0x80, 0x00), 0, 0).is_empty());

        // 가려 쓰는 색 커서: 알파 0 → 그 색, 아니면 XOR. 잘린 데이터는 건너뛴다(넘겨 읽지 않는다).
        let masked = CursorShape { kind: CursorKind::MaskedColor, width: 2, height: 1, pitch: 8, data: vec![1, 2, 3, 0, 255, 0, 0, 255] };
        let mut px = original.clone();
        draw_cursor(&mut px, w, h, &masked, 0, 0);
        assert_eq!(&px[..8], &[1, 2, 3, 255, !10, 100, 200, 255]);
        let short = CursorShape { kind: CursorKind::Color, width: 2, height: 2, pitch: 8, data: vec![255; 6] };
        let mut px = original.clone();
        assert_eq!(draw_cursor(&mut px, w, h, &short, 0, 0).len(), 1);
    }
}
