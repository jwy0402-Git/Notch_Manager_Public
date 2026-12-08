//! 신뢰 기기 — 지문(인증서 SHA-256)으로만 판단한다. 이름·IP로 신뢰하지 않는다.
//!
//! 신뢰를 해제하면 기록을 지우지 않고 `revoked_at`을 남긴다: 같은 지문의 이후 연결은 승인 창 없이 거부되고,
//! 사용자가 다시 등록할 때만 풀린다(지시서 §5.5 — 해제 후 새 연결은 인증 실패, 자동 재연결 차단).

use std::collections::BTreeMap;
use std::fs;
use std::path::PathBuf;
use std::sync::Mutex;

use serde::{Deserialize, Serialize};

use crate::transfer::now_secs;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TrustedDevice {
    pub fingerprint: String,
    pub alias: String,
    #[serde(default)]
    pub device_model: Option<String>,
    /// "macos" | "windows" | "android" | 알 수 없음
    #[serde(default)]
    pub platform: Option<String>,
    #[serde(default)]
    pub last_address: Option<String>,
    #[serde(default)]
    pub last_port: Option<u16>,
    pub trusted_at: u64,
    #[serde(default)]
    pub last_seen: Option<u64>,
    /// 원격(Native Remote Connectivity) 페어링 키가 이 기기 보호 저장소에 있는지.
    #[serde(default)]
    pub remote_enrolled: bool,
    #[serde(default)]
    pub revoked_at: Option<u64>,
    /// 작업 공간 허용(v0.1.4 B1) — 신뢰와 별개로 켠다: Control Deck(앱 열기·단축키)·화면. 해제하면 함께 꺼진다.
    #[serde(default)]
    pub workspace: bool,
}

impl TrustedDevice {
    pub fn is_trusted(&self) -> bool {
        self.revoked_at.is_none()
    }
}

pub struct TrustStore {
    path: PathBuf,
    devices: Mutex<BTreeMap<String, TrustedDevice>>,
}

impl TrustStore {
    pub fn open(path: PathBuf) -> Self {
        let list: Vec<TrustedDevice> = fs::read(&path).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default();
        let devices = list.into_iter().map(|d| (d.fingerprint.to_ascii_uppercase(), d)).collect();
        Self { path, devices: Mutex::new(devices) }
    }

    pub fn all(&self) -> Vec<TrustedDevice> {
        self.devices.lock().unwrap().values().cloned().collect()
    }

    pub fn get(&self, fingerprint: &str) -> Option<TrustedDevice> {
        self.devices.lock().unwrap().get(&fingerprint.to_ascii_uppercase()).cloned()
    }

    pub fn is_trusted(&self, fingerprint: &str) -> bool {
        self.get(fingerprint).is_some_and(|d| d.is_trusted())
    }

    pub fn is_revoked(&self, fingerprint: &str) -> bool {
        self.get(fingerprint).is_some_and(|d| d.revoked_at.is_some())
    }

    /// 신뢰(다시 등록하면 폐기 표시가 풀린다).
    pub fn trust(&self, mut device: TrustedDevice) {
        device.fingerprint = device.fingerprint.to_ascii_uppercase();
        device.revoked_at = None;
        let mut map = self.devices.lock().unwrap();
        // 주소·이름을 새로 적어도(다시 등록) 작업 공간 허용은 남는다. 해제했던 기기는 꺼진 채로 돌아온다.
        device.workspace = device.workspace || map.get(&device.fingerprint).is_some_and(|d| d.is_trusted() && d.workspace);
        map.insert(device.fingerprint.clone(), device);
        drop(map);
        self.save();
    }

    pub fn revoke(&self, fingerprint: &str) {
        if let Some(d) = self.devices.lock().unwrap().get_mut(&fingerprint.to_ascii_uppercase()) {
            d.revoked_at = Some(now_secs());
            d.remote_enrolled = false;
            d.workspace = false;
        }
        self.save();
    }

    /// 마지막 주소·확인 시각만 바꾼다 — IP가 바뀌어도 신뢰는 지문으로 유지된다.
    pub fn seen(&self, fingerprint: &str, address: &str, port: u16) {
        let changed = {
            let mut map = self.devices.lock().unwrap();
            match map.get_mut(&fingerprint.to_ascii_uppercase()) {
                Some(d) if d.is_trusted() => {
                    d.last_address = Some(address.to_string());
                    d.last_port = Some(port);
                    d.last_seen = Some(now_secs());
                    true
                }
                _ => false,
            }
        };
        if changed {
            self.save();
        }
    }

    pub fn allows_workspace(&self, fingerprint: &str) -> bool {
        self.get(fingerprint).is_some_and(|d| d.is_trusted() && d.workspace)
    }

    /// 작업 공간 허용을 켜고 끈다(신뢰한 기기만).
    pub fn set_workspace(&self, fingerprint: &str, allowed: bool) {
        if let Some(d) = self.devices.lock().unwrap().get_mut(&fingerprint.to_ascii_uppercase())
            && d.is_trusted()
        {
            d.workspace = allowed;
        }
        self.save();
    }

    pub fn set_remote_enrolled(&self, fingerprint: &str, enrolled: bool) {
        if let Some(d) = self.devices.lock().unwrap().get_mut(&fingerprint.to_ascii_uppercase()) {
            d.remote_enrolled = enrolled;
        }
        self.save();
    }

    fn save(&self) {
        let list: Vec<TrustedDevice> = self.devices.lock().unwrap().values().cloned().collect();
        if let Some(dir) = self.path.parent() {
            let _ = fs::create_dir_all(dir);
        }
        let tmp = self.path.with_extension("json.tmp");
        if fs::write(&tmp, serde_json::to_vec_pretty(&list).unwrap_or_default()).is_ok() {
            let _ = fs::rename(&tmp, &self.path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn device(fp: &str) -> TrustedDevice {
        TrustedDevice {
            fingerprint: fp.into(),
            alias: "Mac".into(),
            device_model: None,
            platform: Some("macos".into()),
            last_address: None,
            last_port: None,
            trusted_at: 1,
            last_seen: None,
            remote_enrolled: true,
            revoked_at: None,
            workspace: false,
        }
    }

    #[test]
    fn revoke_blocks_until_trusted_again_and_persists() {
        let dir = std::env::temp_dir().join(format!("nb-trust-{}", rand::random::<u64>()));
        let path = dir.join("trusted.json");
        let store = TrustStore::open(path.clone());
        store.trust(device(&"ab".repeat(32)));
        assert!(store.is_trusted(&"AB".repeat(32)));
        store.revoke(&"ab".repeat(32));
        let reopened = TrustStore::open(path);
        assert!(!reopened.is_trusted(&"ab".repeat(32)));
        assert!(reopened.is_revoked(&"ab".repeat(32)));
        assert!(!reopened.get(&"ab".repeat(32)).unwrap().remote_enrolled);
        reopened.trust(device(&"ab".repeat(32)));
        assert!(reopened.is_trusted(&"ab".repeat(32)));
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn old_records_without_new_fields_decode() {
        let json = r#"[{"fingerprint":"AB","alias":"Mac","trusted_at":5}]"#;
        let list: Vec<TrustedDevice> = serde_json::from_str(json).unwrap();
        assert!(list[0].is_trusted() && !list[0].remote_enrolled);
    }
}
