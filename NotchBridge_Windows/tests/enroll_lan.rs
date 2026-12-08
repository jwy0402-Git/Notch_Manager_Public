//! 개인용 설치의 자동 등록(같은 LAN) 전체 경로 — 실제 Mac Swift 엔진(하네스) + 실제 Mac helper ↔ Windows Agent 코어.
//!
//! 하네스가 사전 설정을 발급해 Windows 데이터 폴더의 `provisioning.json` 자리에 쓰고, Windows 코어가 시작하면서 그것을 읽어
//! Mac HTTPS `/api/notchbridge/v1/enroll`로 등록한다. Mac 쪽 승인은 하네스가 자동으로 누른다(승인·거부 두 경우).
//! 모두 127.0.0.1 — 실제 Windows OS·방화벽·다른 PC는 증명하지 않는다.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::Arc;
use std::time::Duration;

use nb_localsend::client::Client;
use nb_localsend::dto::{FileDto, PrepareUploadRequest, Register};
use nb_localsend::identity::Identity;
use sha2::Digest;
use notchbridge_windows::core::{Core, CoreEvent, CoreOptions};
use notchbridge_windows::enroll::{EnrollView, Issue};
use notchbridge_windows::store::{ProvisionLoad, Store};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, Lines};
use tokio::process::{Child, ChildStdout, Command as Proc};

const WAIT: Duration = Duration::from_secs(60);

fn harness() -> Option<PathBuf> {
    let p = Path::new(env!("CARGO_MANIFEST_DIR")).join("../target/interop/bridge-interop");
    let ok = p.exists() && helper_path().exists();
    if !ok && std::env::var_os("NB_REQUIRE_HARNESS").is_some() {
        panic!("interop harness or notchbridge-remote missing — run NotchBridge_Shared/interop/run-host-tests.sh");
    }
    ok.then_some(p)
}

fn helper_path() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../target/debug/notchbridge-remote")
}

fn temp(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("nbw-enroll-{name}-{:x}", rand::random::<u64>()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

struct Mac {
    child: Child,
    lines: Lines<BufReader<ChildStdout>>,
    port: u16,
    fingerprint: String,
}

impl Mac {
    async fn start(cli: &Path, work: &Path, provisioning_out: &Path, decision: &str) -> Self {
        let mut child = Proc::new(cli)
            .args(["serve-enroll", work.to_str().unwrap(), helper_path().to_str().unwrap(), provisioning_out.to_str().unwrap(), decision])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .spawn()
            .unwrap();
        let lines = BufReader::new(child.stdout.take().unwrap()).lines();
        let mut mac = Self { child, lines, port: 0, fingerprint: String::new() };
        let ready = mac.line("READY").await;
        mac.port = ready[1].parse().unwrap();
        mac.fingerprint = ready[2].clone();
        mac
    }

    async fn line(&mut self, prefix: &str) -> Vec<String> {
        tokio::time::timeout(WAIT, async {
            loop {
                let l = self.lines.next_line().await.unwrap().expect("harness exited");
                if l.starts_with(prefix) {
                    return l.split(' ').map(str::to_string).collect::<Vec<_>>();
                }
            }
        })
        .await
        .unwrap_or_else(|_| panic!("timeout waiting for {prefix}"))
    }

    async fn quit(mut self) {
        let _ = self.child.stdin.as_mut().unwrap().write_all(b"QUIT\n").await;
        let _ = tokio::time::timeout(Duration::from_secs(5), self.child.wait()).await;
    }
}

async fn enrollment_until(rx: &mut tokio::sync::mpsc::UnboundedReceiver<CoreEvent>, done: impl Fn(&EnrollView) -> bool) -> Vec<EnrollView> {
    let mut seen = vec![];
    tokio::time::timeout(WAIT, async {
        while let Some(e) = rx.recv().await {
            if let CoreEvent::Enrollment(v) = e {
                seen.push(v.clone());
                if done(&v) {
                    return;
                }
            }
        }
    })
    .await
    .unwrap_or_else(|_| panic!("timeout; enrollment views so far: {seen:?}"));
    seen
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn lan_enrollment_mac_approves_then_single_target() {
    let Some(cli) = harness() else { return eprintln!("SKIP: interop harness not built") };
    let (mac_work, win_dir) = (temp("mac"), temp("win"));
    let mut mac = Mac::start(&cli, &mac_work, &win_dir.join("provisioning.json"), "approve").await;

    let store = Arc::new(Store::open(win_dir.clone()).unwrap());
    let (core, mut rx) = Core::start(store.clone(), CoreOptions { bind: "127.0.0.1".parse().unwrap(), ports: vec![0], discovery: false }).await.unwrap();
    assert_eq!(core.provision_load, ProvisionLoad::Applied);
    assert!(!win_dir.join("provisioning.json").exists(), "plaintext provisioning removed after load");
    let views = enrollment_until(&mut rx, |v| matches!(v, EnrollView::Enrolled { .. } | EnrollView::Failed { .. })).await;
    assert!(matches!(views.last(), Some(EnrollView::Enrolled { alias }) if alias == "Mac Interop"), "{views:?}");
    let win_sas = views.iter().find_map(|v| match v { EnrollView::AwaitingMac { sas, via } => { assert_eq!(via, "lan"); Some(sas.replace(' ', "")) } _ => None }).expect("waited for Mac approval");

    let win_fp = core.service.snapshot().local_fingerprint;
    let verify = mac.line("VERIFY").await;
    assert_eq!(verify[1], win_fp, "Mac saw the Windows TLS identity");
    assert_eq!(verify[2], win_sas, "same confirmation code on both screens");
    assert_eq!(verify[3], "lan");
    let enrolled = mac.line("ENROLLED").await;
    assert_eq!(enrolled[1], win_fp);
    assert_eq!(enrolled[3], "false", "first enrollment is not a renewal");
    assert_eq!(enrolled[4], "exportRemoved=true", "Mac deletes the build export after use");
    let key = store.pair_keys().get(&mac.fingerprint).expect("pair key stored").to_base64();
    assert_eq!(enrolled[2], key, "both sides derived the same pairing key");
    assert!(core.service.trust_store().is_trusted(&mac.fingerprint));
    assert!(store.pending_enrollment().is_none(), "enrollment secret cleared");
    assert_eq!(store.settings().target.unwrap().fingerprint, mac.fingerprint);

    // 등록 직후 주소 입력 없이 지정 Mac으로 보낼 수 있어야 한다(탐색 끔 — 등록에 쓴 주소·사전 설정 힌트만으로).
    let trusted = core.service.trust_store().get(&mac.fingerprint).unwrap();
    assert_eq!((trusted.last_address.as_deref(), trusted.last_port), (Some("127.0.0.1"), Some(mac.port)), "the address that worked is remembered");
    let file = win_dir.join("hello.txt");
    std::fs::write(&file, b"zero-config hello from windows").unwrap();
    let want = hex::encode(sha2::Sha256::digest(b"zero-config hello from windows"));
    core.send(vec![file], &mac.fingerprint).unwrap();
    let received = mac.line("RECEIVED").await;
    // 경로에 공백이 있을 수 있다(v0.1.3 B6 받은 파일 폴더 "받은 파일") — 줄 끝까지가 경로.
    let got = hex::encode(sha2::Sha256::digest(std::fs::read(received[1..].join(" ")).unwrap()));
    assert_eq!(got, want, "Windows → Mac right after enrollment, SHA-256 matches");

    // 지정 Mac → Windows: 단일 대상 게이트를 통과해 받는다(시험은 루프백이라 주소를 지정해 보낸다).
    let back = mac_work.join("from-mac.txt");
    std::fs::write(&back, b"hello windows from the paired mac").unwrap();
    let line = format!("SEND 127.0.0.1 {} {} {}\n", core.service.port().unwrap(), win_fp, back.display());
    mac.child.stdin.as_mut().unwrap().write_all(line.as_bytes()).await.unwrap();
    let incoming = tokio::time::timeout(WAIT, async {
        loop {
            if let Some(CoreEvent::Incoming(r)) = rx.recv().await {
                return r;
            }
        }
    })
    .await
    .expect("incoming request from the paired Mac");
    assert!(incoming.trusted && incoming.sender_fingerprint.eq_ignore_ascii_case(&mac.fingerprint));
    core.resolve_incoming(&incoming.id, nb_localsend::service::Decision::Accept);
    assert_eq!(mac.line("RESULT").await[1], "COMPLETED");

    // 단일 대상 모드: 다른 기기는 승인 창 없이 거부된다.
    let other = Client::new(Arc::new(Identity::generate("Other").unwrap()));
    let mut files = BTreeMap::new();
    files.insert("f".into(), FileDto { id: "f".into(), file_name: "a.txt".into(), size: 1, file_type: "text/plain".into(), sha256: None, preview: None, metadata: None });
    let request = PrepareUploadRequest {
        info: Register { alias: "Other".into(), version: "2.1".into(), device_model: None, device_type: None, fingerprint: "x".into(), port: 1, protocol: "https".into(), download: None },
        files,
        nb_folder: None,
    };
    let rejected = other.prepare_upload("127.0.0.1", core.service.port().unwrap(), &win_fp, &request).await;
    assert!(matches!(rejected, Err(nb_localsend::Error::Rejected { status: 403, .. })), "{rejected:?}");
    assert!(core.service.snapshot().pending.is_none(), "no approval prompt for other devices");
    mac.quit().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn lan_enrollment_mac_reject_is_final() {
    let Some(cli) = harness() else { return eprintln!("SKIP: interop harness not built") };
    let (mac_work, win_dir) = (temp("mac-r"), temp("win-r"));
    let mut mac = Mac::start(&cli, &mac_work, &win_dir.join("provisioning.json"), "reject").await;
    let store = Arc::new(Store::open(win_dir.clone()).unwrap());
    let (core, mut rx) = Core::start(store.clone(), CoreOptions { bind: "127.0.0.1".parse().unwrap(), ports: vec![0], discovery: false }).await.unwrap();
    let views = enrollment_until(&mut rx, |v| matches!(v, EnrollView::Enrolled { .. } | EnrollView::Failed { retrying: false, .. })).await;
    assert_eq!(views.last(), Some(&EnrollView::Failed { issue: Issue::Rejected, retrying: false }), "{views:?}");
    mac.line("VERIFY").await;
    assert!(!core.service.trust_store().is_trusted(&mac.fingerprint), "rejected Mac is not trusted");
    assert!(store.pair_keys().is_empty());
    mac.quit().await;
}
