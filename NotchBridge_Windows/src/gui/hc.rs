//! 시스템 접근성 설정(v0.1.3 B8) — 고대비와 애니메이션 끔. Windows가 아니면 꺼진 것으로 본다.
//! `NOTCHBRIDGE_HIGH_CONTRAST=1`은 시스템 설정과 관계없이 고대비 토큰을 쓴다(확인용).

/// 고대비 테마가 켜져 있다(SPI_GETHIGHCONTRAST).
pub fn high_contrast() -> bool {
    std::env::var("NOTCHBRIDGE_HIGH_CONTRAST").is_ok_and(|v| v == "1") || imp::high_contrast()
}

/// 시스템이 창 안 애니메이션을 껐다(SPI_GETCLIENTAREAANIMATION = 꺼짐).
pub fn reduce_motion() -> bool {
    imp::reduce_motion()
}

#[cfg(windows)]
mod imp {
    use windows_sys::Win32::UI::Accessibility::{HCF_HIGHCONTRASTON, HIGHCONTRASTW};
    use windows_sys::Win32::UI::WindowsAndMessaging::{SystemParametersInfoW, SPI_GETCLIENTAREAANIMATION, SPI_GETHIGHCONTRAST};

    pub fn high_contrast() -> bool {
        let size = std::mem::size_of::<HIGHCONTRASTW>() as u32;
        let mut info = HIGHCONTRASTW { cbSize: size, dwFlags: 0, lpszDefaultScheme: std::ptr::null_mut() };
        // SAFETY: `info`는 cbSize를 채운 올바른 크기의 구조체이고, 호출 동안 살아 있다.
        let ok = unsafe { SystemParametersInfoW(SPI_GETHIGHCONTRAST, size, (&mut info as *mut HIGHCONTRASTW).cast(), 0) };
        ok != 0 && info.dwFlags & HCF_HIGHCONTRASTON != 0
    }

    pub fn reduce_motion() -> bool {
        let mut enabled: i32 = 1;
        // SAFETY: SPI_GETCLIENTAREAANIMATION은 BOOL 하나를 쓴다.
        let ok = unsafe { SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, (&mut enabled as *mut i32).cast(), 0) };
        ok != 0 && enabled == 0
    }
}

#[cfg(not(windows))]
mod imp {
    pub fn high_contrast() -> bool {
        false
    }

    pub fn reduce_motion() -> bool {
        false
    }
}
