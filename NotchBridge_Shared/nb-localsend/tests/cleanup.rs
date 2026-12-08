//! 송신 원본 정리(v0.1.3 B3) — 같은 Mac의 Rust 엔진 두 개(127.0.0.1)로 실제로 보낸 뒤 정리 엔진의 판정·실행·기록을 확인한다.
//! 휴지통은 시험용 백엔드(정해진 폴더로 옮김)를 쓴다. 실제 Windows 휴지통은 NotchBridge_Windows의 Windows 전용 시험이 맡는다.
//! 시험 파일은 임시 폴더에서 만든 것만 쓴다(사용자 파일 없음).

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use nb_localsend::cleanup::{CleanupTarget, NoTrash, TrashBackend, TrashError, Verdict};
use nb_localsend::identity::Identity;
use nb_localsend::service::{Decision, Device, Event, Service, ServiceConfig};
use nb_localsend::transfer::{CleanupState, Record, State};
use sha2::{Digest, Sha256};
use tokio::sync::mpsc::UnboundedReceiver;

fn temp(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("nb-cleanup-{name}-{:x}", rand::random::<u64>()));
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

fn sha(path: &Path) -> String {
    hex::encode(Sha256::digest(std::fs::read(path).unwrap()))
}

/// 시험용 휴지통: 지원 위치면 `trash_dir`로 옮긴다. 이름에 "no-recycle"이 들어간 경로는 휴지통 없는 위치로 본다.
struct FolderTrash {
    trash_dir: PathBuf,
    calls: Mutex<Vec<PathBuf>>,
}

impl TrashBackend for FolderTrash {
    fn support(&self, path: &Path) -> Result<(), TrashError> {
        if path.to_string_lossy().contains("no-recycle") {
            return Err(TrashError::Unsupported("test-volume".into()));
        }
        Ok(())
    }
    fn trash(&self, path: &Path) -> Result<(), TrashError> {
        self.support(path)?;
        self.calls.lock().unwrap().push(path.to_path_buf());
        let dest = self.trash_dir.join(format!("{:x}-{}", rand::random::<u32>(), path.file_name().unwrap().to_string_lossy()));
        std::fs::rename(path, dest).map_err(|e| TrashError::Failed(e.to_string()))
    }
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

fn device(of: &Service, alias: &str) -> Device {
    Device {
        fingerprint: of.local_fingerprint(),
        alias: alias.into(),
        device_model: None,
        device_type: None,
        address: "127.0.0.1".into(),
        port: of.port().unwrap(),
        last_seen_secs_ago: None,
        trusted: true,
        revoked: false,
    }
}

/// 서로 신뢰한 두 엔진. 받는 쪽은 신뢰한 기기 자동 받기.
async fn pair(name: &str) -> (PathBuf, Service, UnboundedReceiver<Event>, Service, UnboundedReceiver<Event>) {
    let root = temp(name);
    let (sender, sender_rx) = service(&root.join("sender"), "Sender").await;
    let (receiver, receiver_rx) = service(&root.join("receiver"), "Receiver").await;
    sender.trust(&device(&receiver, "Receiver"), Some("windows"));
    receiver.trust(&device(&sender, "Sender"), Some("android"));
    receiver.set_auto_accept_trusted(true);
    (root, sender, sender_rx, receiver, receiver_rx)
}

async fn finished(rx: &mut UnboundedReceiver<Event>, id: &str) -> Record {
    tokio::time::timeout(Duration::from_secs(60), async {
        loop {
            if let Some(Event::Updated(s)) = rx.recv().await
                && let Some(r) = s.transfers.iter().find(|r| r.id == id)
                && matches!(r.state, State::Completed | State::Failed | State::Cancelled)
            {
                return r.clone();
            }
        }
    })
    .await
    .expect("transfer finished")
}

fn payload(path: &Path, len: usize, seed: u8) {
    let data: Vec<u8> = (0..len).map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed)).collect();
    std::fs::write(path, data).unwrap();
}

fn targets(id: &str, n: usize) -> Vec<CleanupTarget> {
    (0..n).map(|i| CleanupTarget { record_id: id.to_string(), file_index: i }).collect()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn completed_send_records_evidence_and_trashes_only_local_originals() {
    let (root, sender, mut sender_rx, _receiver, _rrx) = pair("happy").await;
    let src = root.join("src");
    std::fs::create_dir_all(&src).unwrap();
    let (a, b) = (src.join("보고서.pdf"), src.join("photo.jpg"));
    payload(&a, 300_000, 1);
    payload(&b, 120_000, 2);
    let (sha_a, sha_b) = (sha(&a), sha(&b));
    let id = sender.send(vec![a.clone(), b.clone()], &_receiver.local_fingerprint()).unwrap();
    let record = finished(&mut sender_rx, &id).await;
    assert_eq!(record.state, State::Completed, "{:?}", record.error);
    assert!(record.completed_at.is_some());
    for f in &record.files {
        assert!(f.acknowledged, "200 acknowledged per file");
        assert!(f.modified_ns.is_some() && f.file_id.is_some() && f.sha256.is_some(), "source identity recorded: {f:?}");
    }
    let received: Vec<PathBuf> = std::fs::read_dir(root.join("receiver/recv")).unwrap().flatten().map(|e| e.path()).filter(|p| p.is_file()).collect();
    assert_eq!(received.len(), 2);

    // 휴지통 백엔드가 없으면(기본 NoTrash) 미지원 — 원본 그대로
    let preview = sender.cleanup_preview(&targets(&id, 2));
    assert!(preview.iter().all(|c| c.verdict == Verdict::Unsupported), "{preview:?}");

    let trash = Arc::new(FolderTrash { trash_dir: temp("happy-trash"), calls: Mutex::new(vec![]) });
    sender.set_trash_backend(trash.clone());
    let preview = sender.cleanup_preview(&targets(&id, 2));
    assert!(preview.iter().all(|c| c.verdict == Verdict::Eligible), "{preview:?}");
    assert_eq!(preview.iter().map(|c| c.size).sum::<u64>(), 420_000, "confirmation shows real total size");
    assert!(a.exists() && b.exists(), "preview never touches files");

    let outcomes = sender.cleanup_execute(targets(&id, 2)).await;
    assert!(outcomes.iter().all(|o| o.state == CleanupState::Trashed && o.error.is_none()), "{outcomes:?}");
    assert!(!a.exists() && !b.exists(), "originals moved to trash");
    assert_eq!(trash.calls.lock().unwrap().len(), 2);
    let trashed: Vec<String> = std::fs::read_dir(&trash.trash_dir).unwrap().flatten().map(|e| sha(&e.path())).collect();
    assert!(trashed.contains(&sha_a) && trashed.contains(&sha_b), "trash holds the exact originals (restorable)");

    // 기록은 COMPLETED 그대로, 파일마다 TRASHED·감사 기록
    let snap = sender.snapshot();
    let r = snap.transfers.iter().find(|r| r.id == id).unwrap();
    assert_eq!(r.state, State::Completed);
    for f in &r.files {
        let c = f.cleanup.as_ref().unwrap();
        assert_eq!(c.state, CleanupState::Trashed);
        assert!(c.confirmed && c.completed_at.is_some() && c.operation_id.len() == 16);
    }
    // 받은 쪽 파일은 그대로(원격 삭제 없음)
    for p in &received {
        assert!(p.exists(), "receiver copy untouched");
    }
    assert!(received.iter().map(|p| sha(p)).collect::<Vec<_>>().contains(&sha_a));
    // 두 번째 실행 = 이미 이동됨
    let again = sender.cleanup_execute(targets(&id, 1)).await;
    assert_eq!(again[0].verdict, Verdict::AlreadyTrashed);
    assert_eq!(trash.calls.lock().unwrap().len(), 2, "no second trash call");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn changed_missing_unsupported_and_partial_failure_keep_originals() {
    let (root, sender, mut sender_rx, receiver, _rrx) = pair("edge").await;
    let src = root.join("src");
    let odd = root.join("no-recycle");
    std::fs::create_dir_all(&src).unwrap();
    std::fs::create_dir_all(&odd).unwrap();
    let (changed, missing, ok, unsupported) = (src.join("changed.bin"), src.join("missing.bin"), src.join("ok.bin"), odd.join("share.bin"));
    for (i, p) in [&changed, &missing, &ok, &unsupported].iter().enumerate() {
        payload(p, 50_000 + i * 10, i as u8);
    }
    let id = sender.send(vec![changed.clone(), missing.clone(), ok.clone(), unsupported.clone()], &receiver.local_fingerprint()).unwrap();
    assert_eq!(finished(&mut sender_rx, &id).await.state, State::Completed);
    let trash = Arc::new(FolderTrash { trash_dir: temp("edge-trash"), calls: Mutex::new(vec![]) });
    sender.set_trash_backend(trash.clone());

    // 보낸 뒤 원본 변경(같은 크기, 내용·수정 시각 다름) · 원본 삭제
    std::thread::sleep(Duration::from_millis(20));
    let mut data = std::fs::read(&changed).unwrap();
    data[0] ^= 0xff;
    std::fs::write(&changed, &data).unwrap();
    std::fs::remove_file(&missing).unwrap();

    // 기록 안 파일 순서는 경로 정렬 순서다 — 이름으로 맞춰 본다.
    let by_name = |name: &str| -> usize { sender.snapshot().transfers.iter().find(|r| r.id == id).unwrap().files.iter().position(|f| f.file_name == name).unwrap() };
    let order = ["changed.bin", "missing.bin", "ok.bin", "share.bin"].map(by_name);
    let named: Vec<CleanupTarget> = order.iter().map(|&i| CleanupTarget { record_id: id.clone(), file_index: i }).collect();
    let preview = sender.cleanup_preview(&named);
    let verdicts: Vec<Verdict> = preview.iter().map(|c| c.verdict).collect();
    assert_eq!(verdicts, vec![Verdict::SourceChanged, Verdict::SourceMissing, Verdict::Eligible, Verdict::Unsupported]);

    // 확인한 4개를 모두 실행해도 적격 1개만 옮기고 나머지는 원본 그대로·항목별 기록
    let outcomes = sender.cleanup_execute(named.clone()).await;
    let states: Vec<CleanupState> = outcomes.iter().map(|o| o.state).collect();
    assert_eq!(states, vec![CleanupState::SourceChanged, CleanupState::SourceMissing, CleanupState::Trashed, CleanupState::Unsupported]);
    assert!(changed.exists() && unsupported.exists() && !ok.exists());
    assert_eq!(trash.calls.lock().unwrap().len(), 1, "only the eligible file reached the backend");
    let snap = sender.snapshot();
    let r = snap.transfers.iter().find(|r| r.id == id).unwrap();
    let recorded: Vec<Option<CleanupState>> = order.iter().map(|&i| r.files[i].cleanup.as_ref().map(|c| c.state)).collect();
    assert_eq!(recorded, vec![Some(CleanupState::SourceChanged), Some(CleanupState::SourceMissing), Some(CleanupState::Trashed), Some(CleanupState::Unsupported)]);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn same_size_and_mtime_but_different_content_is_caught_by_checksum() {
    let (root, sender, mut sender_rx, receiver, _rrx) = pair("sum").await;
    let file = root.join("same-meta.bin");
    payload(&file, 80_000, 7);
    let id = sender.send(vec![file.clone()], &receiver.local_fingerprint()).unwrap();
    assert_eq!(finished(&mut sender_rx, &id).await.state, State::Completed);
    // 내용만 바꾸고 수정 시각을 되돌린다(크기·시각·식별자는 같고 SHA-256만 다름).
    let mtime = std::fs::metadata(&file).unwrap().modified().unwrap();
    let mut data = std::fs::read(&file).unwrap();
    data[100] ^= 0x55;
    std::fs::OpenOptions::new().write(true).open(&file).and_then(|mut f| {
        use std::io::Write;
        f.write_all(&data)?;
        f.set_modified(mtime)
    })
    .unwrap();
    let trash = Arc::new(FolderTrash { trash_dir: temp("sum-trash"), calls: Mutex::new(vec![]) });
    sender.set_trash_backend(trash.clone());
    assert_eq!(sender.cleanup_preview(&targets(&id, 1))[0].verdict, Verdict::Eligible, "metadata alone cannot see it");
    let out = sender.cleanup_execute(targets(&id, 1)).await;
    assert_eq!(out[0].state, CleanupState::SourceChanged);
    assert_eq!(out[0].error.as_deref(), Some("CHECKSUM_CHANGED"));
    assert!(file.exists() && trash.calls.lock().unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn history_only_delete_and_restart_persistence() {
    let (root, sender, mut sender_rx, receiver, _rrx) = pair("history").await;
    let (keep, gone) = (root.join("keep.txt"), root.join("gone.txt"));
    payload(&keep, 1000, 3);
    payload(&gone, 2000, 4);
    let first = sender.send(vec![keep.clone()], &receiver.local_fingerprint()).unwrap();
    assert_eq!(finished(&mut sender_rx, &first).await.state, State::Completed);
    let second = sender.send(vec![gone.clone()], &receiver.local_fingerprint()).unwrap();
    assert_eq!(finished(&mut sender_rx, &second).await.state, State::Completed);
    sender.set_trash_backend(Arc::new(FolderTrash { trash_dir: temp("history-trash"), calls: Mutex::new(vec![]) }));
    assert_eq!(sender.cleanup_execute(targets(&second, 1)).await[0].state, CleanupState::Trashed);

    // 기록만 지우기: 파일은 그대로, 받은 쪽도 그대로
    assert_eq!(sender.remove_history(std::slice::from_ref(&first)), vec![first.clone()]);
    assert!(keep.exists(), "history-only delete never touches the original");
    assert!(sender.snapshot().transfers.iter().all(|r| r.id != first));
    assert_eq!(receiver.snapshot().transfers.len(), 2, "receiver history is its own");

    // 다시 시작해도 정리 상태·기록 삭제가 남는다
    let data = root.join("sender/data/transfer-history.json");
    let text = std::fs::read_to_string(&data).unwrap();
    let records: Vec<Record> = serde_json::from_str(&text).unwrap();
    assert!(records.iter().all(|r| r.id != first));
    let r = records.iter().find(|r| r.id == second).unwrap();
    assert_eq!(r.state, State::Completed);
    assert_eq!(r.files[0].cleanup.as_ref().unwrap().state, CleanupState::Trashed);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn same_original_waiting_in_another_send_is_protected() {
    let (root, sender, mut sender_rx, receiver, _rrx) = pair("busy").await;
    let file = root.join("busy.bin");
    payload(&file, 10_000, 9);
    let id = sender.send(vec![file.clone()], &receiver.local_fingerprint()).unwrap();
    assert_eq!(finished(&mut sender_rx, &id).await.state, State::Completed);
    sender.set_trash_backend(Arc::new(FolderTrash { trash_dir: temp("busy-trash"), calls: Mutex::new(vec![]) }));
    // 같은 원본을 다시 보내는데 받는 쪽이 승인하지 않고 기다리는 중
    receiver.set_auto_accept_trusted(false);
    let waiting = sender.send(vec![file.clone()], &receiver.local_fingerprint()).unwrap();
    tokio::time::timeout(Duration::from_secs(20), async {
        loop {
            if receiver.snapshot().pending.is_some() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    })
    .await
    .expect("second send waits for approval");
    assert_eq!(sender.cleanup_preview(&targets(&id, 1))[0].verdict, Verdict::InUse);
    assert_eq!(sender.cleanup_execute(targets(&id, 1)).await[0].verdict, Verdict::InUse);
    assert!(file.exists());
    let pending = receiver.snapshot().pending.unwrap();
    receiver.resolve_incoming(&pending.id, Decision::Reject);
    let second = finished(&mut sender_rx, &waiting).await;
    assert_ne!(second.state, State::Completed);
    // 대기 중 송신이 끝나면 다시 적격
    assert_eq!(sender.cleanup_preview(&targets(&id, 1))[0].verdict, Verdict::Eligible);
    // 거절된(완료되지 않은) 송신은 정리 대상이 아니다
    assert_eq!(sender.cleanup_preview(&targets(&waiting, 1))[0].verdict, Verdict::NotEligible);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn records_without_evidence_and_received_records_are_not_eligible() {
    // 이전 버전 기록(수신 확인·수정 시각 없음)을 그대로 읽어 들인다 — 성공으로 보완하지 않는다.
    let root = temp("legacy");
    let original = root.join("old.txt");
    payload(&original, 500, 5);
    let legacy = serde_json::json!([{
        "id": "0123456789abcdef0123456789abcdef", "direction": "outgoing", "peer_fingerprint": "AB", "peer_alias": "Mac",
        "files": [{"file_name": "old.txt", "size": 500, "sha256": sha(&original), "path": original.to_string_lossy(), "mime_type": "text/plain"}],
        "state": "COMPLETED", "error": null, "retry_count": 0, "bytes_transferred": 500, "route": "local", "created_at": 1, "updated_at": 2
    }]);
    std::fs::create_dir_all(root.join("svc/data")).unwrap();
    std::fs::write(root.join("svc/data/transfer-history.json"), serde_json::to_vec(&legacy).unwrap()).unwrap();
    let (svc, _rx) = service(&root.join("svc"), "Legacy").await;
    svc.set_trash_backend(Arc::new(FolderTrash { trash_dir: temp("legacy-trash"), calls: Mutex::new(vec![]) }));
    let t = targets("0123456789abcdef0123456789abcdef", 1);
    assert_eq!(svc.cleanup_preview(&t)[0].verdict, Verdict::NotAcknowledged);
    assert_eq!(svc.cleanup_execute(t).await[0].verdict, Verdict::NotAcknowledged);
    assert!(original.exists());

    // 받은 기록은 송신 원본이 아니다
    let (root2, sender, mut sender_rx, receiver, mut receiver_rx) = pair("incoming").await;
    let f = root2.join("in.bin");
    payload(&f, 4000, 6);
    let id = sender.send(vec![f], &receiver.local_fingerprint()).unwrap();
    assert_eq!(finished(&mut sender_rx, &id).await.state, State::Completed);
    let incoming = tokio::time::timeout(Duration::from_secs(20), async {
        loop {
            if let Some(Event::Updated(s)) = receiver_rx.recv().await
                && let Some(r) = s.transfers.iter().find(|r| r.state == State::Completed)
            {
                return r.id.clone();
            }
        }
    })
    .await
    .unwrap();
    receiver.set_trash_backend(Arc::new(NoTrash));
    assert_eq!(receiver.cleanup_preview(&targets(&incoming, 1))[0].verdict, Verdict::NotEligible);
}

/// v0.1.3 B5 "모두 선택": 기록 id를 엔진이 파일 대상으로 펼친다 — 보낸 기록만, 이미 휴지통인 파일은 빼고, 파일 단위 선택과 겹치지 않게.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn record_level_selection_expands_to_every_untrashed_sent_file() {
    let (root, sender, mut sender_rx, receiver, mut receiver_rx) = pair("select").await;
    let src = root.join("src");
    std::fs::create_dir_all(&src).unwrap();
    let files: Vec<PathBuf> = (0..3).map(|i| src.join(format!("f{i}.bin"))).collect();
    for (i, f) in files.iter().enumerate() {
        payload(f, 50_000 + i, i as u8);
    }
    let sent = sender.send(files.clone(), &receiver.local_fingerprint()).unwrap();
    assert_eq!(finished(&mut sender_rx, &sent).await.state, State::Completed);
    let _ = &mut receiver_rx;
    let incoming_id = receiver.snapshot().transfers.iter().find(|r| r.direction == nb_localsend::transfer::Direction::Incoming).map(|r| r.id.clone()).expect("receiver has the incoming record");
    let trash = Arc::new(FolderTrash { trash_dir: temp("select-trash"), calls: Mutex::new(vec![]) });
    sender.set_trash_backend(trash.clone());

    // 파일 하나를 먼저 휴지통으로 → 기록 단위로 고르면 나머지 둘만
    sender.cleanup_execute(vec![CleanupTarget { record_id: sent.clone(), file_index: 0 }]).await;
    let expanded = sender.cleanup_targets(&[sent.clone(), "unknown".into()], &[CleanupTarget { record_id: sent.clone(), file_index: 2 }]);
    assert_eq!(expanded.iter().map(|t| t.file_index).collect::<Vec<_>>(), vec![1, 2], "trashed file skipped, duplicate extra merged");
    assert!(sender.cleanup_preview(&expanded).iter().all(|c| c.verdict == Verdict::Eligible));
    // 받은 기록 id는 원본 정리 대상이 아니다(받은 쪽 엔진에서)
    assert!(receiver.cleanup_targets(&[incoming_id], &[]).is_empty(), "received records never expand into trash targets");
}
