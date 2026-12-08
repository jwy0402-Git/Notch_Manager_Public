//! LocalSend Protocol v2.2 JSON — 필드 이름은 Mac `BridgeProtocol.swift`·공식 LocalSend 앱과 같다(바꾸면 호환이 깨진다).

use std::collections::BTreeMap;

use serde::{Deserialize, Deserializer, Serialize};

pub const VERSION: &str = "2.2";
pub const DEFAULT_PORT: u16 = 53317;
pub const FALLBACK_PORTS: std::ops::RangeInclusive<u16> = 53318..=53327;
pub const MULTICAST_GROUP: [u8; 4] = [224, 0, 0, 167];
pub const API_PREFIX: &str = "/api/localsend/v2";
pub const APPROVAL_TIMEOUT_SECS: u64 = 60;
pub const PREPARE_UPLOAD_TIMEOUT_SECS: u64 = 70;

pub fn is_compatible(version: &str) -> bool {
    version.split('.').next() == Some("2")
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum DeviceType {
    Mobile,
    Desktop,
    Web,
    Headless,
    Server,
}

/// 신뢰 기록의 플랫폼 표시("macos" | "windows" | "android" | "ios") — LocalSend의 기기 종류·모델 이름에서 짐작한다(신원 판단에는 쓰지 않는다).
pub fn platform_hint(device_type: Option<DeviceType>, model: Option<&str>) -> Option<&'static str> {
    let model = model.unwrap_or_default().to_ascii_lowercase();
    if model.contains("iphone") || model.contains("ipad") {
        return Some("ios");
    }
    match device_type {
        Some(DeviceType::Mobile) => Some("android"),
        _ if model.contains("mac") => Some("macos"),
        _ if model.contains("windows") => Some("windows"),
        _ => None,
    }
}

impl<'de> Deserialize<'de> for DeviceType {
    /// 모르는 값은 공식 구현처럼 desktop으로 본다.
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        let raw = String::deserialize(d)?;
        Ok(match raw.as_str() {
            "mobile" => Self::Mobile,
            "web" => Self::Web,
            "headless" => Self::Headless,
            "server" => Self::Server,
            _ => Self::Desktop,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Announcement {
    pub alias: String,
    pub version: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_type: Option<DeviceType>,
    pub fingerprint: String,
    pub port: u16,
    pub protocol: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub download: Option<bool>,
    pub announce: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Register {
    pub alias: String,
    pub version: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_type: Option<DeviceType>,
    pub fingerprint: String,
    pub port: u16,
    pub protocol: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub download: Option<bool>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Info {
    pub alias: String,
    pub version: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_type: Option<DeviceType>,
    pub fingerprint: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub download: Option<bool>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileMetadata {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub modified: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub accessed: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FileDto {
    pub id: String,
    pub file_name: String,
    pub size: i64,
    pub file_type: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sha256: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub preview: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub metadata: Option<FileMetadata>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PrepareUploadRequest {
    pub info: Register,
    pub files: BTreeMap<String, FileDto>,
    /// NotchBridge 폴더 구조(v0.1.3 B4) — 기능 협상 뒤에만 보낸다. LocalSend 앱은 모르는 키를 무시한다.
    #[serde(rename = "nbFolder", default, skip_serializing_if = "Option::is_none")]
    pub nb_folder: Option<crate::folder::FolderManifest>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PrepareUploadResponse {
    pub session_id: String,
    pub files: BTreeMap<String, String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ErrorBody {
    pub message: String,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mac_json_decodes() {
        // Mac BridgeJSON은 키를 정렬해 보낸다.
        let mac = r#"{"alias":"MacBook Pro","deviceModel":"Mac15,3","deviceType":"desktop","download":false,"fingerprint":"AB","port":53317,"protocol":"https","version":"2.2"}"#;
        let r: Register = serde_json::from_str(mac).unwrap();
        assert_eq!(r.device_type, Some(DeviceType::Desktop));
        let odd: Info = serde_json::from_str(r#"{"alias":"x","version":"2.1","deviceType":"toaster","fingerprint":"f"}"#).unwrap();
        assert_eq!(odd.device_type, Some(DeviceType::Desktop));
        assert!(is_compatible("2.1") && !is_compatible("1.9"));
    }

    #[test]
    fn prepare_upload_shape() {
        let json = r#"{"sessionId":"s","files":{"f0":"t"}}"#;
        let r: PrepareUploadResponse = serde_json::from_str(json).unwrap();
        assert_eq!(r.files["f0"], "t");
        let f = FileDto { id: "f0".into(), file_name: "a.txt".into(), size: 3, file_type: "text/plain".into(), sha256: None, preview: None, metadata: None };
        let s = serde_json::to_string(&f).unwrap();
        assert!(s.contains("\"fileName\"") && s.contains("\"fileType\"") && !s.contains("sha256"), "{s}");
    }
}
