//! 폴더 트리 전송(v0.1.3 B4) — 계약: `docs/notchbridge/FOLDER_TRANSFER_CONTRACT.md`,
//! 경로 규칙의 정답: `NotchBridge_Shared/contracts/folder_paths.json`(Swift·Kotlin과 같은 벡터).
//!
//! LocalSend `files` 맵은 그대로 두고 prepare-upload의 확장 키 `nbFolder`(가져가기 제안은 `folder`)에 구조를 싣는다.
//! 받는 쪽은 승인 전에 manifest 전체를 검사하고, 확인된 파일을 임시 트리에 모은 뒤 모두 모이면 루트를 한 번에 rename한다.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use serde::{Deserialize, Serialize};
use unicode_normalization::UnicodeNormalization;

use crate::dto::FileDto;
use crate::staging::Writer;
use crate::Error;

pub const MANIFEST_VERSION: u32 = 1;
pub const MAX_COMPONENT_BYTES: usize = 255;
pub const MAX_DEPTH: usize = 64;
pub const MAX_PATH_BYTES: usize = 1024;
pub const MAX_FILES: usize = 10_000;
/// 받는 폴더 안의 임시 트리 접두사 — 이름의 나머지는 받는 쪽이 만든 무작위 id(보낸 쪽 batchId는 경로에 쓰지 않는다).
pub const INCOMING_PREFIX: &str = ".notchbridge-incoming-";
pub const CAPABILITIES_PATH: &str = "/api/notchbridge/v1/capabilities";
/// 가져가기 목록 확인 때 "폴더 manifest를 이해한다"를 알리는 쿼리 값(`?caps=folder1`).
pub const PULL_CAPS: &str = "folder1";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Capabilities {
    #[serde(default)]
    pub protocol: String,
    #[serde(default)]
    pub version: u32,
    #[serde(default)]
    pub folder_manifest: u32,
    #[serde(default)]
    pub empty_directories: bool,
    #[serde(default)]
    pub hash_verification: bool,
    #[serde(default)]
    pub resume: bool,
    #[serde(default)]
    pub atomic_commit: bool,
    /// 텍스트 메시지 계약 버전(v0.1.3 B11). 0·없음 = 미지원.
    #[serde(default)]
    pub text_message: u32,
    #[serde(default)]
    pub max_text_bytes: u64,
    #[serde(default)]
    pub message_ack: bool,
}

impl Capabilities {
    /// 이 엔진(Windows·Rust 시험 기기)의 값.
    pub fn local() -> Self {
        Self { protocol: "notchbridge".into(), version: 1, folder_manifest: MANIFEST_VERSION, empty_directories: true, hash_verification: true, resume: false, atomic_commit: true, text_message: crate::message::PROTOCOL_VERSION, max_text_bytes: crate::message::MAX_TEXT_BYTES as u64, message_ack: true }
    }
    pub fn supports_messages(&self) -> bool {
        self.text_message >= 1
    }
    pub fn supports_folders(&self) -> bool {
        self.folder_manifest >= MANIFEST_VERSION
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum EntryKind {
    File,
    Dir,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderEntry {
    pub id: String,
    #[serde(rename = "type")]
    pub kind: EntryKind,
    pub relative_path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub modified: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sha256: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderManifest {
    pub manifest_version: u32,
    pub batch_id: String,
    pub roots: Vec<String>,
    pub entries: Vec<FolderEntry>,
    pub total_bytes: u64,
}

/// 승인 창·기록에 보이는 폴더 하나의 요약.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderSummary {
    pub name: String,
    pub files: usize,
    pub bytes: u64,
}

fn nfc(s: &str) -> String {
    s.nfc().collect()
}

fn fold(s: &str) -> String {
    s.to_lowercase()
}

fn is_reserved(component: &str) -> bool {
    let stem = component.split('.').next().unwrap_or("").to_ascii_uppercase();
    matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL")
        || ((stem.starts_with("COM") || stem.starts_with("LPT")) && stem.len() == 4 && matches!(stem.as_bytes()[3], b'1'..=b'9'))
}

fn component_error(c: &str) -> Option<&'static str> {
    if c.is_empty() {
        return Some("empty-component");
    }
    if c == "." {
        return Some("dot");
    }
    if c == ".." {
        return Some("dot-dot");
    }
    if c.contains(':') {
        return Some("colon");
    }
    if c.chars().any(|ch| matches!(ch, '<' | '>' | '"' | '|' | '?' | '*')) {
        return Some("forbidden-char");
    }
    if c.chars().any(|ch| (ch as u32) < 0x20 || ch as u32 == 0x7f) {
        return Some("control-char");
    }
    if c.ends_with('.') || c.ends_with(' ') {
        return Some("trailing-dot-or-space");
    }
    if is_reserved(c) {
        return Some("reserved-name");
    }
    if c.len() > MAX_COMPONENT_BYTES {
        return Some("component-too-long");
    }
    None
}

/// 계약 §3의 경로 규칙: NFC로 정규화한 상대 경로를 돌려주거나, 벡터와 같은 거부 이유를 돌려준다.
pub fn normalize_path(raw: &str) -> Result<String, &'static str> {
    if raw.is_empty() {
        return Err("empty");
    }
    let path = nfc(raw);
    if path.starts_with('/') {
        return Err("absolute");
    }
    if path.ends_with('/') {
        return Err("trailing-slash");
    }
    if path.contains('\\') {
        return Err("backslash");
    }
    let components: Vec<&str> = path.split('/').collect();
    if let Some(e) = components.iter().find_map(|c| component_error(c)) {
        return Err(e);
    }
    if components.len() > MAX_DEPTH {
        return Err("too-deep");
    }
    if path.len() > MAX_PATH_BYTES {
        return Err("path-too-long");
    }
    Ok(path)
}

/// 한 manifest 안의 경로 충돌(계약 §3.3). `entries`: (원래 경로, 파일인가). 경로는 이미 규칙을 통과했다고 본다.
pub fn check_collisions(entries: &[(&str, bool)]) -> Result<(), &'static str> {
    let mut exact: HashMap<String, &str> = HashMap::new();
    let mut folded: HashSet<String> = HashSet::new();
    for (raw, _) in entries {
        let n = nfc(raw);
        if let Some(prev) = exact.get(&n) {
            return Err(if prev != raw { "nfc-duplicate" } else { "duplicate" });
        }
        if !folded.insert(fold(&n)) {
            return Err("case-insensitive-duplicate");
        }
        exact.insert(n, raw);
    }
    let files: HashSet<String> = entries.iter().filter(|(_, f)| *f).map(|(raw, _)| fold(&nfc(raw))).collect();
    for (raw, _) in entries {
        let n = fold(&nfc(raw));
        let parts: Vec<&str> = n.split('/').collect();
        for end in 1..parts.len() {
            if files.contains(&parts[..end].join("/")) {
                return Err("file-is-parent");
            }
        }
    }
    let mut roots: HashMap<String, String> = HashMap::new();
    for (raw, _) in entries {
        let n = nfc(raw);
        let root = n.split('/').next().unwrap_or("").to_string();
        match roots.get(&fold(&root)) {
            Some(prev) if *prev != root => return Err("root-case-duplicate"),
            _ => {
                roots.insert(fold(&root), root);
            }
        }
    }
    Ok(())
}

/// 검사를 통과한 manifest — 경로는 모두 NFC.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ValidFolder {
    pub roots: Vec<String>,
    /// 파일 id → 상대 경로(루트 포함).
    pub files: BTreeMap<String, String>,
    pub dirs: Vec<String>,
    pub summaries: Vec<FolderSummary>,
}

impl ValidFolder {
    pub fn holds(&self, file_id: &str) -> bool {
        self.files.contains_key(file_id)
    }
}

/// 받는 쪽 검사(계약 §2): 하나라도 어기면 이유를 돌려주고 전체를 거절한다.
pub fn validate(manifest: &FolderManifest, files: &BTreeMap<String, FileDto>) -> Result<ValidFolder, String> {
    if manifest.manifest_version != MANIFEST_VERSION {
        return Err(format!("unsupported manifestVersion {}", manifest.manifest_version));
    }
    if manifest.roots.is_empty() || manifest.entries.is_empty() {
        return Err("empty manifest".into());
    }
    let mut roots = vec![];
    for r in &manifest.roots {
        let n = normalize_path(r).map_err(|e| format!("root: {e}"))?;
        if n.contains('/') {
            return Err("root: not a single name".into());
        }
        if roots.iter().any(|x: &String| fold(x) == fold(&n)) {
            return Err("root-case-duplicate".into());
        }
        roots.push(n);
    }
    let file_count = manifest.entries.iter().filter(|e| e.kind == EntryKind::File).count();
    if file_count > MAX_FILES {
        return Err("too many files".into());
    }
    let mut ids = HashSet::new();
    let mut out_files = BTreeMap::new();
    let mut dirs = vec![];
    let mut used_roots = HashSet::new();
    let mut sizes: HashMap<String, (usize, u64)> = HashMap::new();
    let mut total = 0u64;
    for e in &manifest.entries {
        if e.id.is_empty() || !ids.insert(e.id.as_str()) {
            return Err(format!("duplicate entry id {}", e.id));
        }
        let path = normalize_path(&e.relative_path).map_err(|why| format!("{why}: {}", e.relative_path))?;
        let mut parts = path.split('/');
        let root = parts.next().unwrap_or("").to_string();
        if !roots.contains(&root) {
            return Err(format!("path outside roots: {path}"));
        }
        used_roots.insert(root.clone());
        match e.kind {
            EntryKind::File => {
                let Some(dto) = files.get(&e.id) else { return Err(format!("unknown file id {}", e.id)) };
                if !path.contains('/') {
                    return Err(format!("file at root level: {path}"));
                }
                let size = dto.size.max(0) as u64;
                if e.size != Some(size) {
                    return Err(format!("size mismatch for {}", e.id));
                }
                let lower = |s: &Option<String>| s.as_ref().map(|x| x.to_ascii_lowercase());
                if e.sha256.is_some() && lower(&e.sha256) != lower(&dto.sha256) {
                    return Err(format!("sha256 mismatch for {}", e.id));
                }
                if path.rsplit('/').next() != Some(nfc(&dto.file_name).as_str()) {
                    return Err(format!("fileName differs from path for {}", e.id));
                }
                total += size;
                let s = sizes.entry(root).or_default();
                s.0 += 1;
                s.1 += size;
                out_files.insert(e.id.clone(), path);
            }
            EntryKind::Dir => {
                if files.contains_key(&e.id) {
                    return Err(format!("dir entry uses a file id {}", e.id));
                }
                dirs.push(path);
            }
        }
    }
    if total != manifest.total_bytes {
        return Err("totalBytes mismatch".into());
    }
    if roots.iter().any(|r| !used_roots.contains(r)) {
        return Err("unused root".into());
    }
    let pairs: Vec<(&str, bool)> = manifest.entries.iter().map(|e| (e.relative_path.as_str(), e.kind == EntryKind::File)).collect();
    check_collisions(&pairs).map_err(str::to_string)?;
    let summaries = roots
        .iter()
        .map(|r| {
            let (files, bytes) = sizes.get(r).copied().unwrap_or_default();
            FolderSummary { name: r.clone(), files, bytes }
        })
        .collect();
    Ok(ValidFolder { roots, files: out_files, dirs, summaries })
}

/// 확인된 파일을 임시 트리에 모으고, 모두 모이면 루트를 받는 폴더로 한 번에 옮긴다(계약 §4).
pub struct Assembly {
    receive_root: PathBuf,
    temp: PathBuf,
    folder: ValidFolder,
    committed: Mutex<bool>,
}

impl Assembly {
    pub fn new(receive_root: &Path, local_id: &str, folder: ValidFolder) -> Self {
        let id: String = local_id.chars().filter(|c| c.is_ascii_alphanumeric() || *c == '-').take(64).collect();
        let temp = receive_root.join(format!("{INCOMING_PREFIX}{id}"));
        Self { receive_root: receive_root.to_path_buf(), temp, folder, committed: Mutex::new(false) }
    }

    pub fn folder(&self) -> &ValidFolder {
        &self.folder
    }

    pub fn holds(&self, file_id: &str) -> bool {
        self.folder.holds(file_id)
    }

    /// 크기·SHA-256 확인을 마친 파일을 임시 트리의 제자리로 옮긴다.
    pub fn place(&self, writer: Writer, file_id: &str) -> Result<PathBuf, Error> {
        let rel = self.folder.files.get(file_id).ok_or(Error::Local("PROTOCOL_INCOMPATIBLE"))?;
        let dest = rel.split('/').fold(self.temp.clone(), |p, c| p.join(c));
        writer.move_to(&dest)
    }

    /// 빈 폴더를 만들고 각 루트를 겹치지 않는 이름으로 옮긴다. 돌려주는 값: 루트 이름 → 최종 위치.
    pub fn commit(&self) -> Result<BTreeMap<String, PathBuf>, Error> {
        let mut done = self.committed.lock().unwrap();
        for d in &self.folder.dirs {
            fs::create_dir_all(d.split('/').fold(self.temp.clone(), |p, c| p.join(c)))?;
        }
        let mut taken: HashSet<String> = fs::read_dir(&self.receive_root)?.flatten().map(|e| fold(&nfc(&e.file_name().to_string_lossy()))).collect();
        let mut placed: BTreeMap<String, PathBuf> = BTreeMap::new();
        for root in &self.folder.roots {
            let from = self.temp.join(root);
            fs::create_dir_all(&from)?;
            let mut moved = None;
            for n in 0..10_000u32 {
                let name = if n == 0 { root.clone() } else { format!("{root} ({n})") };
                if taken.contains(&fold(&name)) {
                    continue;
                }
                let to = self.receive_root.join(&name);
                match rename_retrying(&from, &to) {
                    Ok(()) => {
                        taken.insert(fold(&name));
                        moved = Some(to);
                        break;
                    }
                    Err(_) if to.exists() => continue,
                    Err(e) => {
                        self.rollback(&placed);
                        return Err(e.into());
                    }
                }
            }
            let Some(to) = moved else {
                self.rollback(&placed);
                return Err(Error::Io(std::io::Error::other("no free folder name")));
            };
            placed.insert(root.clone(), to);
        }
        *done = true;
        let _ = fs::remove_dir_all(&self.temp);
        Ok(placed)
    }

    fn rollback(&self, placed: &BTreeMap<String, PathBuf>) {
        for (root, to) in placed {
            let _ = fs::rename(to, self.temp.join(root));
        }
    }

    /// 실패·취소: 임시 트리를 지운다(최종 폴더는 만들지 않는다). 확정한 뒤에는 아무것도 하지 않는다.
    pub fn discard(&self) {
        if !*self.committed.lock().unwrap() {
            let _ = fs::remove_dir_all(&self.temp);
        }
    }

    /// 확정 뒤 한 파일의 최종 위치.
    pub fn final_path(placed: &BTreeMap<String, PathBuf>, rel: &str) -> Option<PathBuf> {
        let mut parts = rel.split('/');
        let root = placed.get(parts.next()?)?;
        Some(parts.fold(root.clone(), |p, c| p.join(c)))
    }
}

/// 폴더 rename — 방금 쓴 파일을 백신·색인 프로그램이 잠깐 쥐고 있으면 Windows에서 일시적으로 실패한다. 약 1.5초 동안 다시 시도한다.
fn rename_retrying(from: &Path, to: &Path) -> std::io::Result<()> {
    let mut last = None;
    for attempt in 0..6 {
        if attempt > 0 {
            std::thread::sleep(std::time::Duration::from_millis(250));
        }
        match fs::rename(from, to) {
            Ok(()) => return Ok(()),
            Err(e) if to.exists() || e.kind() == std::io::ErrorKind::NotFound => return Err(e),
            Err(e) => last = Some(e),
        }
    }
    Err(last.unwrap_or_else(|| std::io::Error::other("rename failed")))
}

/// 이전 실행에서 남은 임시 트리를 지운다(시작 때만 — 이 접두사의 폴더만).
pub fn cleanup_leftovers(receive_root: &Path) {
    if let Ok(entries) = fs::read_dir(receive_root) {
        for e in entries.flatten() {
            if e.file_name().to_string_lossy().starts_with(INCOMING_PREFIX) && e.path().is_dir() {
                let _ = fs::remove_dir_all(e.path());
            }
        }
    }
}

/// 보내는 쪽: 폴더를 펼친 결과.
#[derive(Debug, Default)]
pub struct Expanded {
    /// (원본 경로, 폴더 안이면 루트를 포함한 상대 경로).
    pub files: Vec<(PathBuf, Option<String>)>,
    /// 비어 있는 폴더(루트 포함 상대 경로).
    pub dirs: Vec<String>,
    /// 건너뛴 항목 수(링크·Junction·읽을 수 없는 폴더·특수 파일).
    pub skipped: u32,
}

/// 고른 항목을 펼친다. 링크·Junction·규칙에 어긋나는 이름은 따라가지 않고 센다. 고른 폴더 이름 자체가 어긋나면 거부.
pub fn expand(paths: Vec<PathBuf>) -> Result<Expanded, Error> {
    let mut out = Expanded::default();
    for p in paths {
        let meta = fs::symlink_metadata(&p).map_err(|_| Error::Local("FILE_NOT_FOUND"))?;
        if meta.file_type().is_symlink() {
            out.skipped += 1;
        } else if meta.is_file() {
            out.files.push((p, None));
        } else if meta.is_dir() {
            let root = p.file_name().map(|n| nfc(&n.to_string_lossy())).unwrap_or_else(|| "folder".into());
            normalize_path(&root).map_err(|_| Error::Local("FOLDER_PATH_INVALID"))?;
            walk(&p, &root, &mut out)?;
        } else {
            out.skipped += 1;
        }
        if out.files.len() > MAX_FILES {
            return Err(Error::Local("TOO_MANY_FILES"));
        }
    }
    let mut pairs: Vec<(&str, bool)> = out.files.iter().filter_map(|(_, r)| r.as_deref().map(|r| (r, true))).collect();
    pairs.extend(out.dirs.iter().map(|d| (d.as_str(), false)));
    for (rel, _) in &pairs {
        normalize_path(rel).map_err(|_| Error::Local("FOLDER_PATH_INVALID"))?;
    }
    check_collisions(&pairs).map_err(|_| Error::Local("FOLDER_PATH_INVALID"))?;
    Ok(out)
}

fn walk(dir: &Path, rel: &str, out: &mut Expanded) -> Result<(), Error> {
    let Ok(read) = fs::read_dir(dir) else {
        out.skipped += 1;
        return Ok(());
    };
    let mut children = vec![];
    for e in read {
        match e {
            Ok(e) => children.push(e.path()),
            Err(_) => out.skipped += 1,
        }
    }
    children.sort();
    if children.is_empty() {
        out.dirs.push(rel.to_string());
        return Ok(());
    }
    for c in children {
        let Ok(meta) = fs::symlink_metadata(&c) else {
            out.skipped += 1;
            continue;
        };
        let name = c.file_name().map(|n| nfc(&n.to_string_lossy())).unwrap_or_default();
        if name == ".DS_Store" {
            continue; // Finder 메타데이터 — 사용자 데이터가 아니라 보내지 않는다(건너뜀 수에도 넣지 않음, 계약 §3.4)
        }
        let child_rel = format!("{rel}/{name}");
        // 다른 기기에서 쓸 수 없는 이름(예약 이름·금지 문자·너무 긴 경로)은 건너뛰고 센다 — Android 보내는 쪽과 같은 규칙.
        if normalize_path(&child_rel).is_err() {
            out.skipped += 1;
            continue;
        }
        if meta.file_type().is_symlink() {
            out.skipped += 1;
        } else if meta.is_dir() {
            walk(&c, &child_rel, out)?;
        } else if meta.is_file() {
            out.files.push((c, Some(child_rel)));
            if out.files.len() > MAX_FILES {
                return Err(Error::Local("TOO_MANY_FILES"));
            }
        } else {
            out.skipped += 1;
        }
    }
    Ok(())
}

/// manifest에 실을 보내는 파일 하나.
pub struct ManifestFile {
    pub id: String,
    pub relative_path: String,
    pub size: u64,
    pub sha256: Option<String>,
    pub modified_ns: Option<u64>,
}

/// 보내는 쪽: 기록의 파일·빈 폴더로 manifest를 만든다.
pub fn build_manifest(batch_id: &str, files: &[ManifestFile], dirs: &[String], empty_dirs: bool) -> FolderManifest {
    let mut roots: Vec<String> = vec![];
    let mut entries = vec![];
    let mut total = 0u64;
    fn note_root(rel: &str, roots: &mut Vec<String>) {
        let r = rel.split('/').next().unwrap_or("").to_string();
        if !roots.contains(&r) {
            roots.push(r);
        }
    }
    for f in files {
        let (id, rel, size, sha) = (&f.id, &f.relative_path, &f.size, &f.sha256);
        note_root(rel, &mut roots);
        total += size;
        let modified = f.modified_ns.and_then(|ns| time::OffsetDateTime::from_unix_timestamp_nanos(ns as i128).ok()).map(|t| format!("{:04}-{:02}-{:02}T{:02}:{:02}:{:02}Z", t.year(), u8::from(t.month()), t.day(), t.hour(), t.minute(), t.second()));
        entries.push(FolderEntry { id: id.clone(), kind: EntryKind::File, relative_path: rel.clone(), size: Some(*size), modified, sha256: sha.clone() });
    }
    if empty_dirs {
        for (i, d) in dirs.iter().enumerate() {
            note_root(d, &mut roots);
            entries.push(FolderEntry { id: format!("d{i}"), kind: EntryKind::Dir, relative_path: d.clone(), size: None, modified: None, sha256: None });
        }
    }
    FolderManifest { manifest_version: MANIFEST_VERSION, batch_id: batch_id.to_string(), roots, entries, total_bytes: total }
}

/// 요약(보내는 쪽 기록 표시용): 상대 경로들에서 루트별 파일 수·크기.
pub fn summarize<'a>(files: impl Iterator<Item = (&'a str, u64)>) -> Vec<FolderSummary> {
    let mut out: Vec<FolderSummary> = vec![];
    for (rel, size) in files {
        let root = rel.split('/').next().unwrap_or("");
        match out.iter_mut().find(|s| s.name == root) {
            Some(s) => {
                s.files += 1;
                s.bytes += size;
            }
            None => out.push(FolderSummary { name: root.to_string(), files: 1, bytes: size }),
        }
    }
    out
}
