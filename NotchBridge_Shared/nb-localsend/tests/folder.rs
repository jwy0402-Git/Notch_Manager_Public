//! 폴더 트리 전송(v0.1.3 B4) — 계약 `docs/notchbridge/FOLDER_TRANSFER_CONTRACT.md`.
//! - 경로 규칙: Swift·Kotlin과 같은 벡터 파일(`NotchBridge_Shared/contracts/folder_paths.json`)을 그대로 확인한다.
//! - manifest 검사: 하나라도 어기면 전체 거절.
//! - Rust ↔ Rust 루프백: 구조 유지·한글·빈 폴더·겹치는 루트 "(1)"·낱개 파일, 중간 실패 시 최종 폴더도 임시 트리도 남지 않음,
//!   폴더 기능이 없는 상대(이전 버전·LocalSend)에게는 파일만 펼쳐 보내고 기록에 남김.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicU64;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use bytes::Bytes;
use hyper::Method;
use nb_localsend::dto::{FileDto, Info, PrepareUploadRequest, Register};
use nb_localsend::folder::{self, EntryKind, FolderEntry, FolderManifest};
use nb_localsend::identity::Identity;
use nb_localsend::server::{Peer, Reply, RequestHandler, UploadSink};
use nb_localsend::service::{Decision, Device, Event, Service, ServiceConfig};
use nb_localsend::transfer::{Record, State};
use sha2::{Digest, Sha256};
use tokio::sync::mpsc::UnboundedReceiver;

fn vectors() -> serde_json::Value {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../contracts/folder_paths.json");
    serde_json::from_str(&std::fs::read_to_string(path).expect("shared vectors")).unwrap()
}

#[test]
fn shared_path_vectors() {
    let v = vectors();
    for case in v["valid"].as_array().unwrap() {
        let (input, want) = (case[0].as_str().unwrap(), case[1].as_str().unwrap());
        assert_eq!(folder::normalize_path(input).as_deref(), Ok(want), "valid {input:?}");
    }
    for case in v["invalid"].as_array().unwrap() {
        let (input, why) = (case[0].as_str().unwrap(), case[1].as_str().unwrap());
        assert_eq!(folder::normalize_path(input), Err(why), "invalid {input:?}");
    }
    for case in v["collisions"].as_array().unwrap() {
        let paths: Vec<&str> = case["paths"].as_array().unwrap().iter().map(|p| p.as_str().unwrap()).collect();
        let entries: Vec<(&str, bool)> = paths.iter().map(|p| (*p, true)).collect();
        let got = folder::check_collisions(&entries);
        if case["ok"].as_bool().unwrap() {
            assert_eq!(got, Ok(()), "{paths:?}");
        } else {
            assert_eq!(got, Err(case["reason"].as_str().unwrap()), "{paths:?}");
        }
    }
    let limits = &v["limits"];
    assert_eq!(limits["maxComponentUtf8Bytes"], folder::MAX_COMPONENT_BYTES);
    assert_eq!(limits["maxDepth"], folder::MAX_DEPTH);
    assert_eq!(limits["maxPathUtf8Bytes"], folder::MAX_PATH_BYTES);
    assert_eq!(limits["maxFiles"], folder::MAX_FILES);
}

fn dto(id: &str, name: &str, size: i64, sha: &str) -> FileDto {
    FileDto { id: id.into(), file_name: name.into(), size, file_type: "text/plain".into(), sha256: Some(sha.into()), preview: None, metadata: None }
}

fn file_entry(id: &str, path: &str, size: u64, sha: &str) -> FolderEntry {
    FolderEntry { id: id.into(), kind: EntryKind::File, relative_path: path.into(), size: Some(size), modified: None, sha256: Some(sha.into()) }
}

#[test]
fn manifest_validation_rejects_the_whole_batch() {
    let a = "a".repeat(64);
    let b = "b".repeat(64);
    let files: BTreeMap<String, FileDto> = [("f0".to_string(), dto("f0", "README.md", 3, &a)), ("f1".to_string(), dto("f1", "x.txt", 5, &b))].into();
    let good = FolderManifest {
        manifest_version: 1,
        batch_id: "B".into(),
        roots: vec!["Pkg".into()],
        entries: vec![
            file_entry("f0", "Pkg/README.md", 3, &a),
            file_entry("f1", "Pkg/src/x.txt", 5, &b),
            FolderEntry { id: "d0".into(), kind: EntryKind::Dir, relative_path: "Pkg/empty".into(), size: None, modified: None, sha256: None },
        ],
        total_bytes: 8,
    };
    let ok = folder::validate(&good, &files).expect("valid");
    assert_eq!(ok.files.get("f1").map(String::as_str), Some("Pkg/src/x.txt"));
    assert_eq!(ok.dirs, vec!["Pkg/empty".to_string()]);
    assert_eq!(ok.summaries[0].files, 2);
    assert_eq!(ok.summaries[0].bytes, 8);

    let bad = |f: &dyn Fn(&mut FolderManifest)| {
        let mut m = good.clone();
        f(&mut m);
        folder::validate(&m, &files).expect_err("must be rejected")
    };
    assert!(bad(&|m| m.manifest_version = 2).contains("manifestVersion"));
    assert!(bad(&|m| m.entries[0].id = "zz".into()).contains("unknown file id"));
    assert!(bad(&|m| m.entries[0].size = Some(4)).contains("size mismatch"));
    assert!(bad(&|m| m.entries[0].sha256 = Some("c".repeat(64))).contains("sha256 mismatch"));
    assert!(bad(&|m| m.entries[2].id = "f1".into()).contains("duplicate entry id"));
    assert!(bad(&|m| m.entries[0].relative_path = "Other/README.md".into()).contains("outside roots"));
    assert!(bad(&|m| m.entries[0].relative_path = "Pkg/../README.md".into()).contains("dot-dot"));
    assert!(bad(&|m| m.entries[0].relative_path = "Pkg/README2.md".into()).contains("fileName"));
    assert!(bad(&|m| m.total_bytes = 9).contains("totalBytes"));
    assert!(bad(&|m| m.roots.push("Unused".into())).contains("unused root"));
    assert!(bad(&|m| m.roots.push("pkg".into())).contains("root-case-duplicate"));
    assert!(bad(&|m| m.entries[2].relative_path = "Pkg/README.md".into()).contains("duplicate"));
    assert!(bad(&|m| m.entries[2].relative_path = "Pkg/README.md/inner".into()).contains("file-is-parent"));
    let mut dir_with_file_id = good.clone();
    dir_with_file_id.entries[2].id = "f9".into();
    let mut with_f9 = files.clone();
    with_f9.insert("f9".into(), dto("f9", "y", 0, &a));
    assert!(folder::validate(&dir_with_file_id, &with_f9).unwrap_err().contains("dir entry uses a file id"));
}

// ---------- 루프백 전송 ----------

fn temp(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("nb-folder-{name}-{:x}", rand::random::<u64>()));
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

async fn service(dir: &Path, alias: &str) -> (Service, UnboundedReceiver<Event>) {
    let (tx, rx) = tokio::sync::mpsc::unbounded_channel();
    let config = ServiceConfig {
        alias: alias.into(),
        device_model: "Test".into(),
        data_dir: dir.join("data"),
        receive_root: dir.join("recv"),
        ports: vec![0],
        bind: "127.0.0.1".parse().unwrap(),
        discovery: false,
        approval_timeout: Duration::from_secs(20),
    };
    let name = format!("NotchBridge {alias}");
    let identity = tokio::task::spawn_blocking(move || Identity::generate(&name)).await.unwrap().unwrap();
    (Service::start(config, identity, tx).await.unwrap(), rx)
}

fn device(fingerprint: String, port: u16) -> Device {
    Device { fingerprint, alias: "peer".into(), device_model: None, device_type: None, address: "127.0.0.1".into(), port, last_seen_secs_ago: None, trusted: true, revoked: false }
}

async fn pair() -> (PathBuf, Service, UnboundedReceiver<Event>, Service, UnboundedReceiver<Event>) {
    let root = temp("pair");
    let (sender, srx) = service(&root.join("send"), "Sender").await;
    let (receiver, rrx) = service(&root.join("recv"), "Receiver").await;
    sender.trust(&device(receiver.local_fingerprint(), receiver.port().unwrap()), Some("windows"));
    receiver.trust(&device(sender.local_fingerprint(), sender.port().unwrap()), Some("macos"));
    (root, sender, srx, receiver, rrx)
}

async fn incoming(rx: &mut UnboundedReceiver<Event>) -> nb_localsend::service::IncomingRequest {
    tokio::time::timeout(Duration::from_secs(20), async {
        loop {
            if let Some(Event::Incoming(r)) = rx.recv().await {
                return r;
            }
        }
    })
    .await
    .expect("approval prompt")
}

async fn finished(rx: &mut UnboundedReceiver<Event>, id: Option<&str>) -> Record {
    tokio::time::timeout(Duration::from_secs(30), async {
        loop {
            if let Some(Event::Updated(s)) = rx.recv().await
                && let Some(r) = s.transfers.iter().find(|r| id.is_none_or(|id| r.id == id) && matches!(r.state, State::Completed | State::Failed | State::Cancelled))
            {
                return r.clone();
            }
        }
    })
    .await
    .expect("finished")
}

fn write(path: &Path, bytes: &[u8]) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, bytes).unwrap();
}

fn leftovers(recv: &Path) -> Vec<String> {
    std::fs::read_dir(recv)
        .map(|d| d.flatten().map(|e| e.file_name().to_string_lossy().into_owned()).filter(|n| n.starts_with(folder::INCOMING_PREFIX)).collect())
        .unwrap_or_default()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn folder_push_keeps_structure_and_never_overwrites() {
    let (root, sender, mut srx, receiver, mut rrx) = pair().await;
    let pkg = root.join("src/Project_Package");
    write(&pkg.join("README.md"), b"readme");
    write(&pkg.join("src/utils/parser.ts"), &vec![1u8; 200_000]);
    write(&pkg.join("자료/한글 파일.txt"), "안녕".as_bytes());
    std::fs::create_dir_all(pkg.join("docs/empty")).unwrap();
    let loose = root.join("src/loose.txt");
    write(&loose, b"loose");
    let recv = root.join("recv/recv");
    write(&recv.join("Project_Package/old.txt"), b"existing"); // 같은 이름의 폴더가 이미 있다 → "(1)"

    let id = sender.send(vec![pkg.clone(), loose], &receiver.local_fingerprint()).unwrap();
    let req = incoming(&mut rrx).await;
    assert_eq!(req.folders.len(), 1);
    assert_eq!((req.folders[0].name.as_str(), req.folders[0].files, req.folders[0].bytes), ("Project_Package", 3, 6 + 200_000 + "안녕".len() as u64));
    receiver.resolve_incoming(&req.id, Decision::Accept);
    let sent = finished(&mut srx, Some(&id)).await;
    assert_eq!(sent.state, State::Completed, "{:?}", sent.error);
    assert!(!sent.folder_flattened);
    assert_eq!(sent.folder_dirs, vec!["Project_Package/docs/empty".to_string()]);
    let got = finished(&mut rrx, Some(&req.id)).await;
    assert_eq!(got.state, State::Completed);

    let fresh = recv.join("Project_Package (1)");
    assert_eq!(std::fs::read(fresh.join("README.md")).unwrap(), b"readme");
    assert_eq!(std::fs::read(fresh.join("src/utils/parser.ts")).unwrap().len(), 200_000);
    assert_eq!(std::fs::read(fresh.join("자료/한글 파일.txt")).unwrap(), "안녕".as_bytes());
    assert!(fresh.join("docs/empty").is_dir(), "empty directory kept");
    assert_eq!(std::fs::read(recv.join("Project_Package/old.txt")).unwrap(), b"existing", "existing folder untouched");
    assert_eq!(std::fs::read(recv.join("loose.txt")).unwrap(), b"loose", "loose file stays flat");
    assert!(leftovers(&recv).is_empty(), "temp tree removed");
    let parser = got.files.iter().find(|f| f.relative_path.as_deref() == Some("Project_Package/src/utils/parser.ts")).expect("relative path recorded");
    assert_eq!(parser.path.as_deref().map(PathBuf::from), Some(fresh.join("src/utils/parser.ts")), "record points at the final location");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn failure_midway_leaves_no_final_folder_and_no_temp_tree() {
    let (root, sender, _srx, receiver, mut rrx) = pair().await;
    let good = root.join("good.bin");
    let wrong = root.join("wrong.bin");
    write(&good, b"good-bytes");
    write(&wrong, b"tampered!!"); // 선언한 SHA-256과 다른 내용
    let sha = |b: &[u8]| hex::encode(Sha256::digest(b));
    let (sa, sb) = (sha(b"good-bytes"), sha(b"other-data"));
    let files: BTreeMap<String, FileDto> = [("f0".to_string(), dto("f0", "a.bin", 10, &sa)), ("f1".to_string(), dto("f1", "b.bin", 10, &sb))].into();
    let manifest = FolderManifest { manifest_version: 1, batch_id: "X".into(), roots: vec!["Root".into()], entries: vec![file_entry("f0", "Root/a.bin", 10, &sa), file_entry("f1", "Root/sub/b.bin", 10, &sb)], total_bytes: 20 };
    let request = PrepareUploadRequest {
        info: Register { alias: "Sender".into(), version: "2.1".into(), device_model: None, device_type: None, fingerprint: sender.local_fingerprint(), port: sender.port().unwrap(), protocol: "https".into(), download: None },
        files,
        nb_folder: Some(manifest),
    };
    let client = sender.client();
    let (port, pin) = (receiver.port().unwrap(), receiver.local_fingerprint());
    let prepare = tokio::spawn({
        let client = client.clone();
        let pin = pin.clone();
        async move { client.prepare_upload("127.0.0.1", port, &pin, &request).await }
    });
    let req = incoming(&mut rrx).await;
    receiver.resolve_incoming(&req.id, Decision::Accept);
    let accepted = prepare.await.unwrap().unwrap().expect("session");
    let p = Arc::new(AtomicU64::new(0));
    client.upload("127.0.0.1", port, &pin, &accepted.session_id, "f0", &accepted.files["f0"], &good, p.clone()).await.expect("first file verified");
    let recv = root.join("recv/recv");
    assert!(!recv.join("Root").exists(), "nothing visible before every file is verified");
    assert_eq!(leftovers(&recv).len(), 1, "first verified file waits in the temp tree");
    let second = client.upload("127.0.0.1", port, &pin, &accepted.session_id, "f1", &accepted.files["f1"], &wrong, p).await;
    assert!(second.is_err(), "checksum mismatch must fail");
    assert_eq!(finished(&mut rrx, Some(&req.id)).await.state, State::Failed);
    assert!(!recv.join("Root").exists(), "no partial folder");
    assert!(leftovers(&recv).is_empty(), "temp tree removed");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn invalid_manifest_is_rejected_before_any_prompt() {
    let (_root, sender, _srx, receiver, mut rrx) = pair().await;
    let sa = "a".repeat(64);
    let files: BTreeMap<String, FileDto> = [("f0".to_string(), dto("f0", "x.txt", 1, &sa))].into();
    let manifest = FolderManifest { manifest_version: 1, batch_id: "X".into(), roots: vec!["R".into()], entries: vec![file_entry("f0", "R/../x.txt", 1, &sa)], total_bytes: 1 };
    let request = PrepareUploadRequest {
        info: Register { alias: "Sender".into(), version: "2.1".into(), device_model: None, device_type: None, fingerprint: sender.local_fingerprint(), port: 1, protocol: "https".into(), download: None },
        files,
        nb_folder: Some(manifest),
    };
    let r = sender.client().prepare_upload("127.0.0.1", receiver.port().unwrap(), &receiver.local_fingerprint(), &request).await;
    assert!(matches!(r, Err(nb_localsend::Error::Rejected { status: 400, .. })), "{r:?}");
    let prompt = tokio::time::timeout(Duration::from_millis(500), async {
        loop {
            if let Some(Event::Incoming(_)) = rrx.recv().await {
                return;
            }
        }
    })
    .await;
    assert!(prompt.is_err(), "no approval prompt for an invalid manifest");
    assert!(receiver.snapshot().pending.is_none());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn capabilities_endpoint_answers() {
    let (_root, sender, _srx, receiver, _rrx) = pair().await;
    let caps = sender.client().capabilities("127.0.0.1", receiver.port().unwrap(), &receiver.local_fingerprint(), Duration::from_secs(5)).await.expect("caps");
    assert_eq!(caps, folder::Capabilities::local());
    assert!(caps.supports_folders() && caps.empty_directories && caps.atomic_commit);
}

/// 폴더 기능이 없는 상대(이전 NotchBridge·LocalSend): `/capabilities`가 404 → manifest 없이 펼쳐 보내고 기록에 남긴다.
struct OldPeer {
    fingerprint: String,
    saw_manifest: Mutex<Option<bool>>,
    names: Mutex<Vec<String>>,
}

#[async_trait::async_trait]
impl RequestHandler for OldPeer {
    async fn handle(&self, method: &Method, route: &str, _q: &[(String, String)], body: Bytes, _peer: &Peer) -> Reply {
        match (method.as_str(), route) {
            ("GET", "/info") | ("POST", "/register") => {
                Reply::json(&Info { alias: "Old".into(), version: "2.1".into(), device_model: None, device_type: None, fingerprint: self.fingerprint.clone(), download: None })
            }
            ("POST", "/prepare-upload") => {
                let v: serde_json::Value = serde_json::from_slice(&body).unwrap();
                *self.saw_manifest.lock().unwrap() = Some(v.get("nbFolder").is_some());
                *self.names.lock().unwrap() = v["files"].as_object().unwrap().values().map(|f| f["fileName"].as_str().unwrap().to_string()).collect();
                Reply::status(204, "")
            }
            _ => Reply::status(404, ""),
        }
    }
    fn open_upload(&self, _q: &[(String, String)], _len: Option<u64>, _peer: &Peer) -> Result<Box<dyn UploadSink>, Reply> {
        Err(Reply::status(404, ""))
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn peer_without_folder_support_gets_flattened_files_and_record_says_so() {
    let root = temp("old");
    let (sender, mut srx) = service(&root.join("send"), "Sender").await;
    let identity = tokio::task::spawn_blocking(|| Identity::generate("Old peer")).await.unwrap().unwrap();
    let peer = Arc::new(OldPeer { fingerprint: identity.fingerprint.clone(), saw_manifest: Mutex::new(None), names: Mutex::new(vec![]) });
    let handle = nb_localsend::server::start(&identity, "127.0.0.1".parse().unwrap(), &[0], peer.clone()).await.unwrap();
    sender.trust(&device(identity.fingerprint.clone(), handle.port), Some("macos"));
    let dir = root.join("Docs");
    write(&dir.join("a.txt"), b"a");
    write(&dir.join("sub/b.txt"), b"b");
    let id = sender.send(vec![dir], &identity.fingerprint).unwrap();
    let r = finished(&mut srx, Some(&id)).await;
    assert_eq!(r.state, State::Completed);
    assert!(r.folder_flattened, "record says the structure was not kept");
    assert_eq!(*peer.saw_manifest.lock().unwrap(), Some(false), "no nbFolder for a peer without the capability");
    let mut names = peer.names.lock().unwrap().clone();
    names.sort();
    assert_eq!(names, vec!["a.txt".to_string(), "b.txt".to_string()], "plain file names only");
    handle.stop();
}

#[test]
fn sender_counts_skipped_links_and_refuses_invalid_names() {
    let root = temp("expand");
    let dir = root.join("Pack");
    write(&dir.join("ok.txt"), b"1");
    write(&dir.join(".DS_Store"), b"finder"); // Finder 메타데이터: 보내지 않고 건너뜀 수에도 넣지 않는다
    #[cfg(unix)]
    std::os::unix::fs::symlink(root.join("outside"), dir.join("link")).unwrap();
    let e = folder::expand(vec![dir.clone()]).unwrap();
    assert_eq!(e.files.len(), 1);
    assert_eq!(e.files[0].1.as_deref(), Some("Pack/ok.txt"));
    #[cfg(unix)]
    assert_eq!(e.skipped, 1, "symlink skipped and counted, never followed");
    #[cfg(unix)]
    {
        // Mac·Linux에서는 만들 수 있지만 Windows에서 받을 수 없는 이름 → 건너뛰고 센다(나머지는 보낸다)
        write(&dir.join("bad:name.txt"), b"x");
        let e = folder::expand(vec![dir]).unwrap();
        assert_eq!(e.files.len(), 1);
        assert_eq!(e.skipped, 2, "link + invalid name");
        // 고른 폴더 이름 자체가 규칙에 어긋나면 보내기 전에 거부
        let bad_root = root.join("CON");
        write(&bad_root.join("x.txt"), b"x");
        assert!(matches!(folder::expand(vec![bad_root]), Err(nb_localsend::Error::Local("FOLDER_PATH_INVALID"))));
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn sender_vanishing_between_files_times_out_and_removes_the_temp_tree() {
    let (root, sender, _srx, receiver, mut rrx) = pair().await;
    receiver.set_folder_idle_timeout(Duration::from_millis(400));
    let good = root.join("good.bin");
    write(&good, b"good-bytes");
    let sha = |b: &[u8]| hex::encode(Sha256::digest(b));
    let sa = sha(b"good-bytes");
    let files: BTreeMap<String, FileDto> = [("f0".to_string(), dto("f0", "a.bin", 10, &sa)), ("f1".to_string(), dto("f1", "b.bin", 10, &sa))].into();
    let manifest = FolderManifest { manifest_version: 1, batch_id: "X".into(), roots: vec!["Gone".into()], entries: vec![file_entry("f0", "Gone/a.bin", 10, &sa), file_entry("f1", "Gone/b.bin", 10, &sa)], total_bytes: 20 };
    let request = PrepareUploadRequest {
        info: Register { alias: "Sender".into(), version: "2.1".into(), device_model: None, device_type: None, fingerprint: sender.local_fingerprint(), port: 1, protocol: "https".into(), download: None },
        files,
        nb_folder: Some(manifest),
    };
    let client = sender.client();
    let (port, pin) = (receiver.port().unwrap(), receiver.local_fingerprint());
    let prepare = tokio::spawn({
        let client = client.clone();
        let pin = pin.clone();
        async move { client.prepare_upload("127.0.0.1", port, &pin, &request).await }
    });
    let req = incoming(&mut rrx).await;
    receiver.resolve_incoming(&req.id, Decision::Accept);
    let accepted = prepare.await.unwrap().unwrap().expect("session");
    client.upload("127.0.0.1", port, &pin, &accepted.session_id, "f0", &accepted.files["f0"], &good, Arc::new(AtomicU64::new(0))).await.unwrap();
    let recv = root.join("recv/recv");
    assert_eq!(leftovers(&recv).len(), 1);
    // 보내는 쪽이 사라진다(두 번째 파일은 오지 않는다)
    let r = finished(&mut rrx, Some(&req.id)).await;
    assert_eq!((r.state, r.error.as_deref()), (State::Failed, Some("TRANSFER_INTERRUPTED")));
    assert!(leftovers(&recv).is_empty(), "temp tree removed after the idle limit");
    assert!(!recv.join("Gone").exists());
    assert!(receiver.snapshot().pending.is_none());
}

/// 폴더를 지원하는 받는 쪽인데 마지막 업로드(폴더 확정)가 실패한다 — 앞 파일의 200은 수신 확인으로 남지 않는다(원본 정리 근거 아님).
struct CommitFailsPeer {
    fingerprint: String,
    uploads: Mutex<u32>,
}

struct CountingSink(Option<u16>);

impl UploadSink for CountingSink {
    fn write(&mut self, _data: &[u8]) -> Result<(), nb_localsend::Error> {
        Ok(())
    }
    fn finish(self: Box<Self>) -> Reply {
        Reply::status(self.0.unwrap_or(200), "")
    }
    fn abort(self: Box<Self>) {}
}

#[async_trait::async_trait]
impl RequestHandler for CommitFailsPeer {
    async fn handle(&self, method: &Method, route: &str, _q: &[(String, String)], body: Bytes, _peer: &Peer) -> Reply {
        match (method.as_str(), route) {
            ("GET", "/info") | ("POST", "/register") => {
                Reply::json(&Info { alias: "B4".into(), version: "2.1".into(), device_model: None, device_type: None, fingerprint: self.fingerprint.clone(), download: None })
            }
            ("GET", nb_localsend::server::CAPABILITIES_ROUTE) => Reply::json(&folder::Capabilities::local()),
            ("POST", "/prepare-upload") => {
                let v: serde_json::Value = serde_json::from_slice(&body).unwrap();
                assert!(v.get("nbFolder").is_some());
                let files = v["files"].as_object().unwrap().keys().map(|k| (k.clone(), format!("t-{k}"))).collect();
                Reply::json(&nb_localsend::dto::PrepareUploadResponse { session_id: "S".into(), files })
            }
            _ => Reply::status(404, ""),
        }
    }
    fn open_upload(&self, _q: &[(String, String)], _len: Option<u64>, _peer: &Peer) -> Result<Box<dyn UploadSink>, Reply> {
        let mut n = self.uploads.lock().unwrap();
        *n += 1;
        Ok(Box::new(CountingSink(if *n >= 2 { Some(500) } else { None })))
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn folder_files_are_acknowledged_only_after_the_folder_commits() {
    let root = temp("ack");
    let (sender, mut srx) = service(&root.join("send"), "Sender").await;
    let identity = tokio::task::spawn_blocking(|| Identity::generate("B4 peer")).await.unwrap().unwrap();
    let peer = Arc::new(CommitFailsPeer { fingerprint: identity.fingerprint.clone(), uploads: Mutex::new(0) });
    let handle = nb_localsend::server::start(&identity, "127.0.0.1".parse().unwrap(), &[0], peer.clone()).await.unwrap();
    sender.trust(&device(identity.fingerprint.clone(), handle.port), Some("macos"));
    let dir = root.join("Pack");
    write(&dir.join("a.txt"), b"a");
    write(&dir.join("b.txt"), b"b");
    let id = sender.send(vec![dir], &identity.fingerprint).unwrap();
    let r = finished(&mut srx, Some(&id)).await;
    assert_eq!(r.state, State::Failed);
    assert_eq!(*peer.uploads.lock().unwrap(), 2, "first upload got 200, the committing one 500");
    assert!(r.files.iter().all(|f| !f.acknowledged), "no folder file counts as received: {:?}", r.files.iter().map(|f| f.acknowledged).collect::<Vec<_>>());
    let targets: Vec<_> = (0..r.files.len()).map(|i| nb_localsend::cleanup::CleanupTarget { record_id: id.clone(), file_index: i }).collect();
    assert!(sender.cleanup_preview(&targets).iter().all(|c| c.verdict != nb_localsend::cleanup::Verdict::Eligible), "never eligible for trash");
    handle.stop();
}
