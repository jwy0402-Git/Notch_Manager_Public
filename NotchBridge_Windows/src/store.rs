//! 설정과 보호 저장소.
//!
//! - `settings.json`: 평문 설정(비밀 없음).
//! - `identity.bin`: TLS 신원(인증서·개인키) — 플랫폼 보호(Windows DPAPI).
//! - `remote-keys.bin`: 원격 페어링 키(지문 → K)와 서버 접근 키 — 플랫폼 보호.
//!
//! 어떤 비밀도 로그에 쓰지 않는다.

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

use base64::Engine;
use nb_localsend::identity::Identity;
use nb_remote::crypto::PairKey;
use nb_remote::provision::{EnrollSecret, Provisioning, Remote, Target};
use serde::{Deserialize, Serialize};

use crate::platform;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub alias: String,
    pub receive_dir: Option<PathBuf>,
    pub auto_start: bool,
    /// 신뢰한 Mac에서 온 전송을 묻지 않고 받는다(기본 꺼짐 — 매번 묻기).
    pub auto_accept_trusted: bool,
    /// 원격(다른 네트워크) 연결 사용. 꺼져 있으면 서버에 접속하지 않는다.
    pub remote_enabled: bool,
    pub server_url: Option<String>,
    pub server_cert_sha256: Option<String>,
    /// 진단용: TURN 중계만.
    pub force_relay: bool,
    /// 개인용 설치: 사전 설정된 대상 Mac(공개 정보). 있으면 단일 대상 모드 — 이 Mac과만 주고받는다.
    pub target: Option<Target>,
    /// 다른 Mac용 사전 설정이 들어와 적용하지 않은 경우 그 Mac 이름(기존 대상을 조용히 바꾸지 않는다).
    pub provisioning_conflict: Option<String>,
    /// Windows 알림(받기 완료·실패, 텍스트 도착, 승인 요청) — 기본 켜짐(v0.1.3 B11). 이전 설정 파일에는 없다.
    #[serde(default = "yes")]
    pub notifications: bool,
}

fn yes() -> bool {
    true
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            alias: default_alias(),
            receive_dir: None,
            auto_start: false,
            auto_accept_trusted: false,
            remote_enabled: true,
            server_url: None,
            server_cert_sha256: None,
            force_relay: false,
            target: None,
            provisioning_conflict: None,
            notifications: true,
        }
    }
}

fn default_alias() -> String {
    std::env::var("COMPUTERNAME").or_else(|_| std::env::var("HOSTNAME")).unwrap_or_else(|_| "Windows PC".into())
}

pub struct Store {
    dir: PathBuf,
}

#[derive(Serialize, Deserialize)]
struct IdentityFile {
    certificate: String,
    private_key: String,
}

#[derive(Serialize, Deserialize, Default)]
struct Vault {
    keys: BTreeMap<String, String>,
    #[serde(default)]
    server_access_key: Option<String>,
    /// 사전 설정 등록 비밀(등록이 끝나면 지운다).
    #[serde(default)]
    enroll: Option<EnrollVault>,
}

#[derive(Serialize, Deserialize, Clone)]
struct EnrollVault {
    id: String,
    secret: String,
    created_at: u64,
    expires_at: u64,
    config_version: u32,
}

/// 설치 프로그램이 데이터 폴더에 내려놓는 사전 설정 파일(평문 — 읽자마자 보호 저장소로 옮기고 지운다).
pub const PROVISIONING_FILE: &str = "provisioning.json";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProvisionLoad {
    /// 파일 없음.
    None,
    /// 대상·등록 비밀을 저장했다.
    Applied,
    /// 이미 다른 Mac이 대상이다 — 적용하지 않고 파일을 지웠다.
    Conflict { incoming_alias: String },
    /// 형식이 틀렸다 — 적용하지 않고 지웠다(비밀이 들어 있을 수 있어 남기지 않는다).
    Invalid(String),
}

fn b64() -> base64::engine::GeneralPurpose {
    base64::engine::general_purpose::STANDARD
}

fn write_private(path: &Path, data: &[u8]) -> std::io::Result<()> {
    let tmp = path.with_extension("tmp");
    fs::write(&tmp, data)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&tmp, fs::Permissions::from_mode(0o600))?;
    }
    fs::rename(tmp, path)
}

/// 같은 데이터 폴더를 쓰는 Agent는 하나만 — 둘이 뜨면 서버 room 연결을 서로 빼앗고(나중 연결이 대신함),
/// 신뢰 목록을 각자 메모리에서 통째로 다시 써 해제가 되살아날 수 있다. 잠금은 프로세스가 끝나면 OS가 푼다.
pub struct InstanceLock {
    _file: std::fs::File,
}

#[derive(Debug)]
pub enum LockError {
    AlreadyRunning,
    Io(std::io::Error),
}

impl std::fmt::Display for LockError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            LockError::AlreadyRunning => f.write_str("NotchBridge Agent가 이미 실행 중입니다(같은 데이터 폴더)"),
            LockError::Io(e) => write!(f, "잠금 파일: {e}"),
        }
    }
}

impl Store {
    /// 실행 중인 Agent의 잠금. 이미 다른 프로세스가 쥐고 있으면 `AlreadyRunning`.
    pub fn lock_instance(&self) -> Result<InstanceLock, LockError> {
        let file = fs::OpenOptions::new().create(true).truncate(false).write(true).open(self.dir.join("agent.lock")).map_err(LockError::Io)?;
        match file.try_lock() {
            Ok(()) => Ok(InstanceLock { _file: file }),
            Err(fs::TryLockError::WouldBlock) => Err(LockError::AlreadyRunning),
            Err(fs::TryLockError::Error(e)) => Err(LockError::Io(e)),
        }
    }

    /// 실행 중인 Agent가 있는지(잠금을 잠깐 잡아 보고 바로 놓는다).
    pub fn agent_running(&self) -> bool {
        matches!(self.lock_instance(), Err(LockError::AlreadyRunning))
    }

    /// 신원이 이미 있으면 그 지문(만들지 않는다 — 읽기 전용 명령용).
    pub fn existing_fingerprint(&self) -> Option<String> {
        let sealed = fs::read(self.dir.join("identity.bin")).ok()?;
        let file: IdentityFile = serde_json::from_slice(&platform::unprotect(&sealed).ok()?).ok()?;
        Some(nb_localsend::identity::fingerprint(&b64().decode(file.certificate).ok()?))
    }

    pub fn open(dir: PathBuf) -> std::io::Result<Self> {
        fs::create_dir_all(&dir)?;
        Ok(Self { dir })
    }

    pub fn dir(&self) -> &Path {
        &self.dir
    }

    pub fn settings(&self) -> Settings {
        fs::read(self.dir.join("settings.json")).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default()
    }

    pub fn save_settings(&self, s: &Settings) -> std::io::Result<()> {
        write_private(&self.dir.join("settings.json"), &serde_json::to_vec_pretty(s)?)
    }

    /// 신원을 읽거나 처음이면 만든다. 읽을 수 없는 파일은 지우지 않고 옆에 보존한 뒤 새로 만든다.
    pub fn identity(&self, alias: &str) -> anyhow::Result<Identity> {
        let path = self.dir.join("identity.bin");
        if let Ok(sealed) = fs::read(&path) {
            let parsed = platform::unprotect(&sealed).ok().and_then(|plain| serde_json::from_slice::<IdentityFile>(&plain).ok()).and_then(|f| {
                Some(Identity::from_parts(b64().decode(f.certificate).ok()?, b64().decode(f.private_key).ok()?))
            });
            if let Some(identity) = parsed {
                return Ok(identity);
            }
            let keep = path.with_extension(format!("unusable-{}", nb_localsend::transfer::now_secs()));
            let _ = fs::rename(&path, keep);
        }
        let identity = Identity::generate(&format!("NotchBridge {alias}"))?;
        let file = IdentityFile { certificate: b64().encode(&identity.certificate_der), private_key: b64().encode(&identity.private_key_der) };
        write_private(&path, &platform::protect(&serde_json::to_vec(&file)?)?)?;
        Ok(identity)
    }

    fn vault(&self) -> Vault {
        fs::read(self.dir.join("remote-keys.bin"))
            .ok()
            .and_then(|s| platform::unprotect(&s).ok())
            .and_then(|p| serde_json::from_slice(&p).ok())
            .unwrap_or_default()
    }

    fn save_vault(&self, v: &Vault) -> std::io::Result<()> {
        write_private(&self.dir.join("remote-keys.bin"), &platform::protect(&serde_json::to_vec(v)?)?)
    }

    pub fn pair_keys(&self) -> BTreeMap<String, PairKey> {
        self.vault().keys.into_iter().filter_map(|(fp, k)| Some((fp, PairKey::from_base64(&k).ok()?))).collect()
    }

    pub fn set_pair_key(&self, fingerprint: &str, key: Option<&PairKey>) -> std::io::Result<()> {
        let mut v = self.vault();
        match key {
            Some(k) => v.keys.insert(fingerprint.to_ascii_uppercase(), k.to_base64()),
            None => v.keys.remove(&fingerprint.to_ascii_uppercase()),
        };
        self.save_vault(&v)
    }

    /// 설치 프로그램이 둔 사전 설정을 적용한다(Agent 시작 때 한 번).
    pub fn load_provisioning(&self) -> ProvisionLoad {
        let path = self.dir.join(PROVISIONING_FILE);
        let Ok(text) = fs::read_to_string(&path) else { return ProvisionLoad::None };
        let parsed = Provisioning::parse(&text);
        let outcome = match parsed {
            Err(e) => ProvisionLoad::Invalid(e.to_string()),
            Ok(p) => {
                let mut settings = self.settings();
                match &settings.target {
                    Some(t) if t.fingerprint != p.target.fingerprint => {
                        settings.provisioning_conflict = Some(p.target.alias.clone());
                        let _ = self.save_settings(&settings);
                        ProvisionLoad::Conflict { incoming_alias: p.target.alias.clone() }
                    }
                    _ => {
                        settings.target = Some(p.target.clone());
                        settings.provisioning_conflict = None;
                        if let (Some(r), None) = (&p.remote, &settings.server_url) {
                            settings.server_url = Some(r.url.clone());
                            settings.server_cert_sha256 = r.cert_sha256.clone();
                            settings.remote_enabled = true;
                        }
                        let mut v = self.vault();
                        v.enroll = Some(EnrollVault {
                            id: p.enrollment_id.clone(),
                            secret: p.secret.to_base64(),
                            created_at: p.created_at,
                            expires_at: p.expires_at,
                            config_version: p.config_version,
                        });
                        match self.save_vault(&v).and_then(|_| self.save_settings(&settings)) {
                            Ok(()) => ProvisionLoad::Applied,
                            // 보호 저장소에 못 썼으면 평문 파일을 지우지 않는다(다음 실행 때 다시 시도).
                            Err(e) => return ProvisionLoad::Invalid(format!("store: {e}")),
                        }
                    }
                }
            }
        };
        let _ = fs::remove_file(&path);
        outcome
    }

    /// Mac이 만든 연결 파일(v0.1.3 B13 — 이전 "개인용 설치"의 사전 설정과 같은 내용)을 받아 둔다.
    /// 검사(형식·사용 기한·다른 Mac 대상)를 통과하면 설치 프로그램이 두던 자리에 그대로 두고 대상 이름을 돌려준다 —
    /// Agent를 다시 시작하면 `load_provisioning`이 보호 저장소로 옮기고 평문을 지운 뒤 등록을 시작한다.
    pub fn stage_connection_file(&self, text: &str, now: u64) -> Result<String, String> {
        let p = Provisioning::parse(text).map_err(|_| "NotchBridge 연결 파일이 아닙니다 — Mac의 '연결 파일 만들기…'로 만든 파일을 고르세요.".to_string())?;
        if p.expires_at <= now {
            return Err("연결 파일의 사용 기한(72시간)이 지났습니다 — Mac에서 새로 만드세요.".into());
        }
        if let Some(t) = self.settings().target
            && !t.fingerprint.eq_ignore_ascii_case(&p.target.fingerprint)
        {
            return Err(format!("이 PC는 이미 다른 Mac({})에 연결돼 있습니다 — 그 Mac의 연결 파일만 쓸 수 있습니다.", t.alias));
        }
        fs::create_dir_all(&self.dir).map_err(|e| format!("저장하지 못했습니다: {e}"))?;
        fs::write(self.dir.join(PROVISIONING_FILE), text).map_err(|e| format!("저장하지 못했습니다: {e}"))?;
        Ok(p.target.alias.clone())
    }

    /// 아직 끝나지 않은 사전 설정 등록(대상 + 보호 저장소의 비밀).
    pub fn pending_enrollment(&self) -> Option<Provisioning> {
        let settings = self.settings();
        let target = settings.target?;
        let e = self.vault().enroll?;
        Some(Provisioning {
            config_version: e.config_version,
            created_at: e.created_at,
            expires_at: e.expires_at,
            target,
            remote: settings.server_url.map(|url| Remote { url, cert_sha256: settings.server_cert_sha256 }),
            enrollment_id: e.id,
            secret: EnrollSecret::from_base64(&e.secret).ok()?,
        })
    }

    /// 등록이 끝났거나 더 쓸 수 없는 비밀을 지운다.
    pub fn clear_enrollment(&self) -> std::io::Result<()> {
        let mut v = self.vault();
        if v.enroll.take().is_some() {
            self.save_vault(&v)?;
        }
        Ok(())
    }

    pub fn server_access_key(&self) -> Option<String> {
        self.vault().server_access_key
    }

    pub fn set_server_access_key(&self, key: Option<String>) -> std::io::Result<()> {
        let mut v = self.vault();
        v.server_access_key = key.filter(|k| !k.is_empty());
        self.save_vault(&v)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn identity_persists_and_keys_round_trip() {
        let dir = std::env::temp_dir().join(format!("nbw-store-{:x}", rand::random::<u64>()));
        let store = Store::open(dir.clone()).unwrap();
        let a = store.identity("PC").unwrap();
        let b = store.identity("PC").unwrap();
        assert_eq!(a.fingerprint, b.fingerprint, "same identity on restart");
        let k = PairKey::random();
        store.set_pair_key(&"ab".repeat(32), Some(&k)).unwrap();
        assert_eq!(store.pair_keys().get(&"AB".repeat(32)), Some(&k));
        store.set_pair_key(&"ab".repeat(32), None).unwrap();
        assert!(store.pair_keys().is_empty());
        let mut s = store.settings();
        s.auto_accept_trusted = true;
        store.save_settings(&s).unwrap();
        assert!(store.settings().auto_accept_trusted);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn provisioning_is_applied_once_and_plaintext_removed() {
        let dir = std::env::temp_dir().join(format!("nbw-prov-{:x}", rand::random::<u64>()));
        let store = Store::open(dir.clone()).unwrap();
        let target = Target { device_id: "A".repeat(64), alias: "MacBook Pro".into(), fingerprint: "A".repeat(64), port: 53317, lan_hosts: vec![], protocol: 1 };
        let remote = Remote { url: "wss://relay.example:8443".into(), cert_sha256: Some("b".repeat(64)) };
        let p = Provisioning::issue(target.clone(), Some(remote), 1_000, 3600).unwrap();
        std::fs::write(dir.join(PROVISIONING_FILE), p.to_json()).unwrap();
        assert_eq!(store.load_provisioning(), ProvisionLoad::Applied);
        assert!(!dir.join(PROVISIONING_FILE).exists(), "plaintext secret removed");
        let raw: Vec<u8> = std::fs::read_dir(&dir).unwrap().flat_map(|e| std::fs::read(e.unwrap().path()).unwrap_or_default()).collect();
        let secret = p.secret.to_base64();
        assert!(!raw.windows(secret.len()).any(|w| w == secret.as_bytes()) || cfg!(not(windows)), "secret not stored in plaintext on Windows (DPAPI)");
        let settings = store.settings();
        assert_eq!(settings.target.as_ref().unwrap().fingerprint, target.fingerprint);
        assert_eq!(settings.server_url.as_deref(), Some("wss://relay.example:8443"));
        let pending = store.pending_enrollment().unwrap();
        assert_eq!(pending.enrollment_id, p.enrollment_id);
        assert_eq!(pending.secret, p.secret);
        assert_eq!(store.load_provisioning(), ProvisionLoad::None, "applied once");
        // 다른 Mac용 사전 설정은 기존 대상을 바꾸지 않는다
        let other = Target { fingerprint: "C".repeat(64), alias: "Other Mac".into(), ..target };
        let q = Provisioning::issue(other, None, 1_000, 3600).unwrap();
        std::fs::write(dir.join(PROVISIONING_FILE), q.to_json()).unwrap();
        assert_eq!(store.load_provisioning(), ProvisionLoad::Conflict { incoming_alias: "Other Mac".into() });
        assert_eq!(store.settings().target.unwrap().fingerprint, "A".repeat(64));
        assert_eq!(store.pending_enrollment().unwrap().enrollment_id, p.enrollment_id, "existing enrollment kept");
        assert!(!dir.join(PROVISIONING_FILE).exists());
        store.clear_enrollment().unwrap();
        assert!(store.pending_enrollment().is_none());
        std::fs::write(dir.join(PROVISIONING_FILE), "{not json").unwrap();
        assert!(matches!(store.load_provisioning(), ProvisionLoad::Invalid(_)));
        assert!(!dir.join(PROVISIONING_FILE).exists());
        let _ = std::fs::remove_dir_all(dir);
    }

    /// v0.1.3 B13 개선: Mac의 연결 파일을 열면 검사 뒤 설치 프로그램과 같은 자리에 두고, 다시 시작하면 같은 방식으로 등록한다.
    #[test]
    fn a_connection_file_is_checked_then_applied_like_the_installer_did() {
        let dir = std::env::temp_dir().join(format!("nbw-connect-{:x}", rand::random::<u64>()));
        let store = Store::open(dir.clone()).unwrap();
        let target = Target { device_id: "A".repeat(64), alias: "MacBook Pro".into(), fingerprint: "A".repeat(64), port: 53317, lan_hosts: vec![], protocol: 1 };
        let p = Provisioning::issue(target.clone(), None, 1_000, 3600).unwrap();
        assert!(store.stage_connection_file("{\"hello\": 1}", 2_000).unwrap_err().contains("연결 파일이 아닙니다"));
        assert!(store.stage_connection_file(&p.to_json(), 1_000 + 3600).unwrap_err().contains("사용 기한"));
        assert!(!dir.join(PROVISIONING_FILE).exists(), "rejected files are not staged");
        assert_eq!(store.stage_connection_file(&p.to_json(), 2_000).unwrap(), "MacBook Pro");
        assert_eq!(store.load_provisioning(), ProvisionLoad::Applied, "the restarted Agent applies it like an installer-provided file");
        assert_eq!(store.pending_enrollment().unwrap().enrollment_id, p.enrollment_id);
        // 이미 다른 Mac이 대상인 PC는 그 Mac의 파일만 받는다.
        let other = Provisioning::issue(Target { fingerprint: "C".repeat(64), alias: "Other Mac".into(), ..target.clone() }, None, 1_000, 3600).unwrap();
        assert!(store.stage_connection_file(&other.to_json(), 2_000).unwrap_err().contains("MacBook Pro"));
        // 같은 Mac의 새 파일은 받는다(다시 등록).
        let again = Provisioning::issue(target, None, 1_500, 3600).unwrap();
        assert!(store.stage_connection_file(&again.to_json(), 2_000).is_ok());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn only_one_agent_per_data_folder() {
        let dir = std::env::temp_dir().join(format!("nbw-lock-{:x}", rand::random::<u64>()));
        let store = Store::open(dir.clone()).unwrap();
        let held = store.lock_instance().unwrap();
        assert!(matches!(store.lock_instance(), Err(LockError::AlreadyRunning)));
        assert!(store.agent_running());
        drop(held);
        assert!(!store.agent_running());
        assert!(store.lock_instance().is_ok());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn unreadable_identity_is_preserved_not_deleted() {
        let dir = std::env::temp_dir().join(format!("nbw-store-{:x}", rand::random::<u64>()));
        let store = Store::open(dir.clone()).unwrap();
        std::fs::write(dir.join("identity.bin"), b"garbage").unwrap();
        store.identity("PC").unwrap();
        assert!(std::fs::read_dir(&dir).unwrap().any(|e| e.unwrap().file_name().to_string_lossy().contains("unusable")));
        let _ = std::fs::remove_dir_all(dir);
    }
}
