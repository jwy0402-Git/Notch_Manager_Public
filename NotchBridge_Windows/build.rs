//! Windows 대상 빌드에서만: 실행 파일 리소스(아이콘 · 버전 정보 · 애플리케이션 manifest)를 넣는다.
//! - 아이콘은 트레이와 같은 그림(src/gui/icon.rs)으로 빌드 때 만든다(바이너리 자산을 저장소에 두지 않음).
//! - manifest: asInvoker(관리자 권한 요구 없음) · Per-Monitor V2 DPI · Common Controls v6 · 긴 경로.
//!
//! 다른 대상(macOS 개발 빌드)에서는 아무것도 하지 않는다.

use std::path::Path;

#[allow(dead_code)]
#[path = "src/gui/icon.rs"]
mod icon;

const MANIFEST: &str = r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <assemblyIdentity type="win32" name="NotchManager.NotchBridge" version="{VERSION4}" processorArchitecture="amd64"/>
  <description>NotchBridge for Windows</description>
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3">
    <security><requestedPrivileges><requestedExecutionLevel level="asInvoker" uiAccess="false"/></requestedPrivileges></security>
  </trustInfo>
  <compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1">
    <application><supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"/></application>
  </compatibility>
  <application xmlns="urn:schemas-microsoft-com:asm.v3">
    <windowsSettings>
      <dpiAware xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">true/pm</dpiAware>
      <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>
      <longPathAware xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">true</longPathAware>
    </windowsSettings>
  </application>
  <dependency>
    <dependentAssembly>
      <assemblyIdentity type="win32" name="Microsoft.Windows.Common-Controls" version="6.0.0.0" processorArchitecture="*" publicKeyToken="6595b64144ccf1df" language="*"/>
    </dependentAssembly>
  </dependency>
</assembly>
"#;

/// 32비트 BMP(DIB) 항목들로 된 .ico — 알파 채널을 그대로 쓴다(AND 마스크는 0).
fn ico(sizes: &[u32]) -> Vec<u8> {
    let images: Vec<Vec<u8>> = sizes.iter().map(|&s| dib(s)).collect();
    let mut out = Vec::new();
    out.extend_from_slice(&[0, 0, 1, 0]);
    out.extend_from_slice(&(sizes.len() as u16).to_le_bytes());
    let mut offset = 6 + 16 * sizes.len() as u32;
    for (s, image) in sizes.iter().zip(&images) {
        let dim = if *s >= 256 { 0 } else { *s as u8 };
        out.extend_from_slice(&[dim, dim, 0, 0]);
        out.extend_from_slice(&1u16.to_le_bytes()); // planes
        out.extend_from_slice(&32u16.to_le_bytes()); // bpp
        out.extend_from_slice(&(image.len() as u32).to_le_bytes());
        out.extend_from_slice(&offset.to_le_bytes());
        offset += image.len() as u32;
    }
    for image in images {
        out.extend_from_slice(&image);
    }
    out
}

fn dib(size: u32) -> Vec<u8> {
    let rgba = icon::rgba(size, icon::Tone::Connected);
    let mask_row = size.div_ceil(32) * 4;
    let mut out = Vec::new();
    out.extend_from_slice(&40u32.to_le_bytes());
    out.extend_from_slice(&(size as i32).to_le_bytes());
    out.extend_from_slice(&((size * 2) as i32).to_le_bytes()); // XOR + AND
    out.extend_from_slice(&1u16.to_le_bytes());
    out.extend_from_slice(&32u16.to_le_bytes());
    out.extend_from_slice(&0u32.to_le_bytes()); // BI_RGB
    out.extend_from_slice(&(size * size * 4 + mask_row * size).to_le_bytes());
    out.extend_from_slice(&[0u8; 16]);
    for y in (0..size).rev() {
        for x in 0..size {
            let i = ((y * size + x) * 4) as usize;
            out.extend_from_slice(&[rgba[i + 2], rgba[i + 1], rgba[i], rgba[i + 3]]);
        }
    }
    out.extend(std::iter::repeat_n(0u8, (mask_row * size) as usize));
    out
}

fn rc_path(p: &Path) -> String {
    p.display().to_string().replace('\\', "\\\\")
}

/// 릴리스 빌드 번호: build-windows.sh가 넘기는 NOTCHBRIDGE_BUILD(앱 타깃 CURRENT_PROJECT_VERSION과 같은 값)가 우선,
/// 없으면(개발·시험 빌드) 저장소의 pbxproj에서 읽는다. 둘 다 없으면 0 = 화면에 "개발 빌드".
fn release_build() -> u32 {
    if let Some(b) = std::env::var("NOTCHBRIDGE_BUILD").ok().and_then(|b| b.parse().ok()) {
        return b;
    }
    let pbx = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../Notch_Management/Notch_Management.xcodeproj/project.pbxproj");
    println!("cargo:rerun-if-changed={}", pbx.display());
    std::fs::read_to_string(&pbx)
        .ok()
        .and_then(|s| s.lines().find_map(|l| l.trim().strip_prefix("CURRENT_PROJECT_VERSION = ").map(|v| v.trim_end_matches(';').trim().to_string())))
        .and_then(|v| v.parse().ok())
        .unwrap_or(0)
}

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-changed=src/gui/icon.rs");
    println!("cargo:rerun-if-env-changed=NOTCHBRIDGE_BUILD");
    // 화면·로그 표기용(v0.1.3 B5) — 모든 대상에서 넘긴다(시험도 같은 값을 본다).
    let build = release_build();
    println!("cargo:rustc-env=NOTCHBRIDGE_BUILD={build}");
    // 만든 시각(월일-시분) — 같은 버전·빌드 번호의 시험 후보끼리 화면과 로그에서 가려낸다. 소스가 바뀌면 다시 찍는다.
    println!("cargo:rerun-if-changed=src");
    let stamp = std::process::Command::new("date").arg("+%m%d-%H%M").output().ok().and_then(|o| String::from_utf8(o.stdout).ok()).map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).unwrap_or_else(|| "unknown".into());
    println!("cargo:rustc-env=NOTCHBRIDGE_STAMP={stamp}");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    let out = std::path::PathBuf::from(std::env::var("OUT_DIR").expect("OUT_DIR"));
    let ico_path = out.join("notchbridge.ico");
    let manifest_path = out.join("notchbridge.manifest");
    std::fs::write(&ico_path, ico(&[16, 20, 24, 32, 40, 48, 64, 256])).expect("write ico");
    let version = std::env::var("CARGO_PKG_VERSION").unwrap_or_else(|_| "0.0.0".into());
    // 실행 파일 리소스의 빌드 번호도 같은 값(위 release_build).
    let parts: Vec<&str> = version.split('.').collect();
    let comma = format!("{},{},{},{build}", parts.first().unwrap_or(&"0"), parts.get(1).unwrap_or(&"0"), parts.get(2).unwrap_or(&"0"));
    std::fs::write(&manifest_path, MANIFEST.replace("{VERSION4}", &comma.replace(',', "."))).expect("write manifest");
    let rc = format!(
        r#"#pragma code_page(65001)
1 ICON "{ico}"
1 24 "{manifest}"
1 VERSIONINFO
FILEVERSION {comma}
PRODUCTVERSION {comma}
FILEOS 0x40004
FILETYPE 0x1
BEGIN
  BLOCK "StringFileInfo"
  BEGIN
    BLOCK "041204B0"
    BEGIN
      VALUE "CompanyName", "NotchManager"
      VALUE "FileDescription", "NotchBridge for Windows"
      VALUE "FileVersion", "{version} (Build {build})"
      VALUE "ProductName", "NotchBridge for Windows"
      VALUE "ProductVersion", "{version} (Build {build})"
      VALUE "LegalCopyright", "NotchManager"
    END
  END
  BLOCK "VarFileInfo"
  BEGIN
    VALUE "Translation", 0x0412, 1200
  END
END
"#,
        ico = rc_path(&ico_path),
        manifest = rc_path(&manifest_path),
    );
    let rc_file = out.join("notchbridge.rc");
    std::fs::write(&rc_file, rc).expect("write rc");
    embed_resource::compile(&rc_file, embed_resource::NONE).manifest_required().expect("compile Windows resources");
}
