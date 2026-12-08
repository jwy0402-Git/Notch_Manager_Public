//! 송신 큐 — 한 번에 한 건. 원본은 읽기만 한다(COPY). 폴더는 안의 파일들로 펼치되 바로 가기·심볼릭 링크·
//! Junction은 따라가지 않는다(순환·권한 밖 경로 방지, 건너뛴 수는 기록에 남긴다).
//! v0.1.3 B4: 상대가 폴더 manifest를 지원하면(기능 협상) 구조를 유지해 보내고, 아니면 파일만 펼쳐 보내며 기록에 그렇게 남긴다.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use sha2::{Digest, Sha256};

use crate::dto::{FileDto, PrepareUploadRequest};
use crate::service::{Endpoint, Inner};
use crate::transfer::{Direction, Record, State, TransferFile};
use crate::Error;

pub(crate) fn enqueue(inner: &Arc<Inner>, paths: Vec<PathBuf>, fingerprint: &str) -> Result<String, Error> {
    let device = inner.trust.get(fingerprint).ok_or(Error::Local("DEVICE_NOT_FOUND"))?;
    let expanded = crate::folder::expand(paths)?;
    let mut items = expanded.files;
    items.sort_by(|a, b| a.0.cmp(&b.0));
    let files = items
        .into_iter()
        .map(|(path, relative)| {
            let size = std::fs::metadata(&path).map(|m| m.len()).unwrap_or(0);
            let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| "file".into());
            let mime = mime_guess::from_path(&path).first_or_octet_stream().essence_str().to_string();
            let mut file = TransferFile::new(name, size, None, Some(path.to_string_lossy().into_owned()), mime);
            if let Some(rel) = relative {
                // 받는 쪽 확인 규칙: fileName = 상대 경로의 마지막 구성 요소(NFC).
                file.file_name = rel.rsplit('/').next().unwrap_or(&rel).to_string();
                file.relative_path = Some(rel);
            }
            file
        })
        .collect::<Vec<_>>();
    if files.is_empty() {
        return Err(Error::Local("FILE_NOT_FOUND"));
    }
    let mut record = Record::new(Direction::Outgoing, &device.fingerprint, &device.alias, files);
    record.folder_dirs = expanded.dirs;
    record.skipped_entries = expanded.skipped;
    record.transition(State::Queued, None);
    let id = record.id.clone();
    inner.history.upsert(record);
    inner.state.lock().unwrap().send_queue.push_back(id.clone());
    inner.publish();
    pump(inner);
    Ok(id)
}

pub(crate) fn cancel(inner: &Arc<Inner>, id: &str) {
    let (queued, active) = {
        let mut st = inner.state.lock().unwrap();
        let before = st.send_queue.len();
        st.send_queue.retain(|x| x != id);
        let queued = st.send_queue.len() != before;
        let active = if st.active.as_ref().is_some_and(|a| a.id == id) { st.active.take() } else { None };
        (queued, active)
    };
    if queued {
        inner.update(id, |r| {
            r.transition(State::Cancelled, None);
        });
    }
    if let Some(a) = active {
        a.task.abort();
        inner.update(id, |r| {
            r.transition(State::Cancelled, None);
        });
        if let Some(ep) = a.endpoint {
            // 상대의 승인 창·세션을 닫게 알린다.
            let client = inner.client.clone();
            let pin = inner.history.get(id).map(|r| r.peer_fingerprint).unwrap_or_default();
            let session = a.session.clone();
            tokio::spawn(async move { client.cancel(&ep.host, ep.port, &pin, session.as_deref()).await });
        }
        pump(inner);
    }
    inner.publish();
}

pub(crate) fn retry(inner: &Arc<Inner>, id: &str) {
    let ok = inner.history.get(id).is_some_and(|r| r.direction == Direction::Outgoing && r.state == State::Failed);
    if !ok {
        return;
    }
    inner.update(id, |r| {
        r.transition(State::Queued, None);
    });
    inner.state.lock().unwrap().send_queue.push_back(id.to_string());
    inner.publish();
    pump(inner);
}

fn pump(inner: &Arc<Inner>) {
    let mut st = inner.state.lock().unwrap();
    if st.active.is_some() {
        return;
    }
    let Some(id) = st.send_queue.pop_front() else { return };
    let worker = inner.clone();
    let task_id = id.clone();
    let task = tokio::spawn(async move {
        run(&worker, &task_id).await;
        let finished = {
            let mut st = worker.state.lock().unwrap();
            if st.active.as_ref().is_some_and(|a| a.id == task_id) {
                st.active = None;
                true
            } else {
                false
            }
        };
        if finished {
            pump(&worker);
        }
    });
    st.active = Some(crate::service::ActiveSend { id, task, session: None, endpoint: None });
}

pub(crate) fn candidates(inner: &Arc<Inner>, fingerprint: &str) -> Vec<Endpoint> {
    let (door, usb, lan, resolver, gateways) = {
        let st = inner.state.lock().unwrap();
        // USB 직접 연결(케이블만)이 서 있으면 그 문이 가장 먼저다(v0.1.4 B1).
        let door = st.usb_doors.get(&fingerprint.to_ascii_uppercase()).map(|port| Endpoint { host: "127.0.0.1".into(), port: *port, route: "usb".into() });
        // 케이블(Thunderbolt·USB4·테더링)로 닿는 주소가 있으면 그 길이 먼저다(v0.1.3 B12).
        let usb = st
            .usb_seen
            .get(&fingerprint.to_ascii_uppercase())
            .filter(|(_, _, at)| at.elapsed() < Duration::from_secs(300))
            .map(|(host, port, _)| Endpoint { host: host.clone(), port: *port, route: "local".into() });
        let lan = st
            .discovered
            .get(&fingerprint.to_ascii_uppercase())
            .filter(|(d, at)| at.elapsed() < Duration::from_secs(300) && !d.address.is_empty() && d.port > 0)
            .map(|(d, _)| Endpoint { host: d.address.clone(), port: d.port, route: "local".into() });
        (door, usb, lan, st.resolver.clone(), st.gateways.clone())
    };
    let mut list: Vec<Endpoint> = door.into_iter().chain(usb).chain(lan).collect();
    if let Some(resolve) = resolver {
        list.extend(resolve(fingerprint));
    }
    let trusted = inner.trust.get(fingerprint);
    if let Some(t) = trusted.as_ref()
        && let (Some(a), Some(p)) = (t.last_address.clone(), t.last_port) {
            list.push(Endpoint { host: a, port: p, route: "local".into() });
        }
    // Galaxy 핫스팟: PC의 기본 게이트웨이가 Galaxy다(주소가 바뀌어도). 신뢰한 Android에만, 고정 지문으로만 확인한다 — 망을 훑지 않는다.
    if let (Some(t), Some(provider)) = (trusted.as_ref(), gateways)
        && t.is_trusted() && t.platform.as_deref() == Some("android") {
            let port = t.last_port.unwrap_or(crate::dto::DEFAULT_PORT);
            list.extend(provider().into_iter().filter(|ip| crate::server::is_private_lan(*ip)).map(|ip| Endpoint { host: ip.to_string(), port, route: "local".into() }));
        }
    let mut seen = std::collections::HashSet::new();
    list.retain(|e| seen.insert((e.host.clone(), e.port)));
    // 같은 네트워크 후보가 실제로 어느 길인지(USB 테더링·USB4면 "usb") 적는다 — 기록에 남는다(v0.1.3 B11).
    for e in list.iter_mut().filter(|e| e.route == "local") {
        e.route = inner.lan_route(&e.host);
    }
    order_cable_first(&mut list);
    list
}

/// 케이블로 닿는 주소(USB 테더링·USB4)를 앞에 둔다 — 같은 기기에 Wi-Fi와 케이블이 함께 있으면 케이블로 간다(v0.1.4 B1).
/// 나머지 순서는 그대로다.
pub(crate) fn order_cable_first(list: &mut [Endpoint]) {
    list.sort_by_key(|e| e.route != "usb");
}

/// 원격 후보의 경로 라벨은 링크가 생긴 뒤에야 확정된다(첫 probe가 링크를 연다) — 같은 주소로 다시 묻는다.
fn refresh_route(inner: &Arc<Inner>, fingerprint: &str, ep: &Endpoint) -> String {
    if crate::service::is_lan_route(&ep.route) {
        return ep.route.clone();
    }
    candidates(inner, fingerprint).into_iter().find(|c| c.host == ep.host && c.port == ep.port).map(|c| c.route).unwrap_or_else(|| ep.route.clone())
}

pub(crate) fn sha256_file(path: &Path) -> Result<String, Error> {
    use std::io::Read;
    let mut file = std::fs::File::open(path).map_err(|_| Error::Local("FILE_NOT_FOUND"))?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; 1 << 20];
    loop {
        let n = file.read(&mut buf).map_err(|_| Error::Local("FILE_ACCESS_REVOKED"))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex::encode(hasher.finalize()))
}

fn code_of(e: &Error) -> String {
    match e {
        Error::Local(c) => c.to_string(),
        Error::Rejected { code, .. } => code.to_string(),
        Error::Tls(m) if m.contains("fingerprint") => "TLS_VERIFICATION_FAILED".into(),
        Error::Tls(_) => "TLS_VERIFICATION_FAILED".into(),
        Error::Network(c) if c.chars().all(|ch| ch.is_ascii_uppercase() || ch == '_') => c.clone(),
        Error::Protocol(_) => "PROTOCOL_INCOMPATIBLE".into(),
        _ => "TRANSFER_INTERRUPTED".into(),
    }
}

async fn run(inner: &Arc<Inner>, id: &str) {
    let fail = |code: &str| {
        inner.update(id, |r| {
            r.transition(State::Failed, Some(code));
        });
        inner.publish();
    };
    let Some(record) = inner.history.get(id) else { return };
    inner.update(id, |r| {
        r.transition(State::WaitingForDevice, None);
    });
    inner.publish();
    if !inner.trust.is_trusted(&record.peer_fingerprint) {
        return fail("TLS_VERIFICATION_FAILED"); // 신뢰하지 않은(또는 해제한) 기기로는 보내지 않는다
    }
    let Some(register) = inner.local_register() else { return fail("DEVICE_NOT_FOUND") };
    // 다시 보내기면 이전 시도의 수신 확인을 지운다(이번 세션에서 200을 받은 파일만 확인으로 남긴다).
    inner.update(id, |r| r.files.iter_mut().for_each(|f| f.acknowledged = false));
    // 원본 확인 · 신원(크기·수정 시각·파일 식별자) · SHA-256(원본은 읽기만 한다)
    let mut dtos = std::collections::BTreeMap::new();
    let mut paths = vec![];
    for (i, f) in record.files.iter().enumerate() {
        let Some(path) = f.path.clone().map(PathBuf::from) else { return fail("FILE_NOT_FOUND") };
        let measured = tokio::task::spawn_blocking({
            let p = path.clone();
            move || -> Result<(crate::source::SourceIdentity, String), Error> {
                let before = crate::source::identity(&p).map_err(|_| Error::Local("FILE_NOT_FOUND"))?;
                let hash = sha256_file(&p)?;
                // 해시하는 동안 바뀐 원본은 보내지 않는다(받는 쪽 SHA-256 확인도 실패한다).
                if crate::source::identity(&p).ok().as_ref() != Some(&before) {
                    return Err(Error::Local("FILE_CHANGED"));
                }
                Ok((before, hash))
            }
        })
        .await;
        let (source, hash) = match measured {
            Ok(Ok(v)) => v,
            Ok(Err(e)) => return fail(&code_of(&e)),
            Err(_) => return fail("TRANSFER_INTERRUPTED"),
        };
        let fid = format!("f{i}");
        inner.update(id, |r| {
            let file = &mut r.files[i];
            file.sha256 = Some(hash.clone());
            file.size = source.size;
            file.modified_ns = source.modified_ns;
            file.file_id = source.file_id.clone();
        });
        dtos.insert(fid.clone(), FileDto { id: fid, file_name: f.file_name.clone(), size: source.size as i64, file_type: f.mime_type.clone(), sha256: Some(hash), preview: None, metadata: None });
        paths.push(path);
    }
    let Some(record) = inner.history.get(id) else { return };
    // 경로 선택: 처음 응답한 후보
    let pin = record.peer_fingerprint.clone();
    let mut chosen = None;
    for ep in candidates(inner, &pin) {
        let timeout = if crate::service::is_lan_route(&ep.route) { Duration::from_secs(3) } else { Duration::from_secs(45) };
        if inner.client.probe(&ep.host, ep.port, &pin, timeout).await.is_ok() {
            chosen = Some(ep);
            break;
        }
    }
    let Some(mut ep) = chosen else { return fail("DEVICE_OFFLINE") };
    ep.route = refresh_route(inner, &pin, &ep);
    {
        let mut st = inner.state.lock().unwrap();
        if let Some(a) = st.active.as_mut().filter(|a| a.id == id) {
            a.endpoint = Some(ep.clone());
        }
    }
    inner.update(id, |r| {
        r.route = Some(ep.route.clone());
        r.transition(State::WaitingForApproval, None);
    });
    inner.publish();
    // 폴더 구조: 상대가 manifest를 지원할 때만 싣는다. 모르면 파일만 펼쳐 보내고 기록에 남긴다(구조를 지킨 것처럼 보이지 않게).
    let nb_folder = if record.files.iter().any(|f| f.relative_path.is_some()) {
        let caps = inner.client.capabilities(&ep.host, ep.port, &pin, Duration::from_secs(if crate::service::is_lan_route(&ep.route) { 5 } else { 30 })).await;
        match caps.filter(|c| c.supports_folders()) {
            Some(caps) => {
                let entries: Vec<_> = record
                    .files
                    .iter()
                    .enumerate()
                    .filter_map(|(i, f)| {
                        f.relative_path.clone().map(|relative_path| crate::folder::ManifestFile { id: format!("f{i}"), relative_path, size: f.size, sha256: f.sha256.clone(), modified_ns: f.modified_ns })
                    })
                    .collect();
                inner.update(id, |r| r.folder_flattened = false);
                Some(crate::folder::build_manifest(id, &entries, &record.folder_dirs, caps.empty_directories))
            }
            None => {
                inner.update(id, |r| r.folder_flattened = true);
                None
            }
        }
    } else {
        None
    };
    // 폴더를 실어 보내면 받는 쪽은 마지막 업로드 때 폴더 전체를 확정한 뒤 답한다 — 그 업로드만 전체 기준으로 기다린다.
    let commit_wait = nb_folder.as_ref().map(|m| crate::client::folder_commit_timeout(m.total_bytes, m.entries.len()));
    let request = PrepareUploadRequest { info: register, files: dtos, nb_folder };
    let accepted = match inner.client.prepare_upload(&ep.host, ep.port, &pin, &request).await {
        Ok(Some(a)) => a,
        Ok(None) => {
            inner.update(id, |r| {
                r.transition(State::Transferring, None);
                r.transition(State::Verifying, None);
                r.transition(State::Completed, None);
            });
            return inner.publish();
        }
        Err(e) => return fail(&code_of(&e)),
    };
    {
        let mut st = inner.state.lock().unwrap();
        if let Some(a) = st.active.as_mut().filter(|a| a.id == id) {
            a.session = Some(accepted.session_id.clone());
        }
    }
    inner.update(id, |r| {
        r.transition(State::Transferring, None);
    });
    inner.publish();
    let mut completed: u64 = 0;
    let last_upload = (0..paths.len()).rev().find(|i| accepted.files.contains_key(&format!("f{i}")));
    // 폴더를 실어 보냈으면 폴더 파일의 200은 "임시 트리에 확인됨"일 뿐 — 마지막 업로드(폴더 확정)까지 성공해야 수신 확인으로 남긴다.
    let mut deferred_acks: Vec<usize> = vec![];
    for (i, path) in paths.iter().enumerate() {
        let fid = format!("f{i}");
        let Some(token) = accepted.files.get(&fid) else { continue };
        let wait = if Some(i) == last_upload { commit_wait } else { None };
        let progress = Arc::new(AtomicU64::new(0));
        let ticker = {
            let (inner, id, progress) = (inner.clone(), id.to_string(), progress.clone());
            tokio::spawn(async move {
                let start = Instant::now();
                loop {
                    tokio::time::sleep(Duration::from_millis(150)).await;
                    let sent = completed + progress.load(Ordering::Relaxed);
                    inner.set_progress(&id, sent);
                    if start.elapsed() > Duration::from_secs(86_400) {
                        break;
                    }
                }
            })
        };
        let result = inner.client.upload_with_timeout(&ep.host, ep.port, &pin, &accepted.session_id, &fid, token, path, progress, wait).await;
        ticker.abort();
        if let Err(e) = result {
            inner.settle_progress(id);
            return fail(&code_of(&e));
        }
        // 이 파일은 받는 쪽이 200으로 확인했다(NotchBridge 수신기는 크기·SHA-256 확인 뒤 200).
        if commit_wait.is_some() && record.files[i].relative_path.is_some() {
            deferred_acks.push(i);
        } else {
            inner.update(id, |r| r.files[i].acknowledged = true);
        }
        completed += record.files[i].size;
        inner.set_progress(id, completed);
    }
    inner.update(id, |r| deferred_acks.iter().for_each(|&i| r.files[i].acknowledged = true));
    let route = refresh_route(inner, &pin, &ep);
    inner.settle_progress(id);
    inner.update(id, |r| {
        r.route = Some(route);
        r.transition(State::Verifying, None); // 수신기가 SHA-256 확인 후 200을 줬다
        r.transition(State::Completed, None);
    });
    inner.publish();
}

#[cfg(test)]
mod order_tests {
    #[test]
    fn cable_addresses_are_tried_before_wifi_ones() {
        let ep = |host: &str, route: &str| super::Endpoint { host: host.into(), port: 53317, route: route.into() };
        let mut list = vec![ep("192.168.43.1", "local"), ep("10.0.0.5", "local"), ep("192.168.42.129", "usb"), ep("127.0.0.1", "remote-direct")];
        super::order_cable_first(&mut list);
        assert_eq!(list.iter().map(|e| e.host.as_str()).collect::<Vec<_>>(), ["192.168.42.129", "192.168.43.1", "10.0.0.5", "127.0.0.1"]);
    }
}
