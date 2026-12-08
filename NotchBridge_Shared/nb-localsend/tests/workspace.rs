//! Connected Workspace(v0.1.4 B1) — Control Deck의 문지기(PC 쪽). Mac(Swift)·Android(Kotlin)와 같은 계약 파일로 맞춘다:
//! `NotchBridge_Shared/contracts/deck.json`. 실제 실행(앱 열기·단축키)은 플랫폼 코드가 맡는다 — 여기서는 가짜 실행자로 확인한다.

use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use nb_localsend::identity::Identity;
use nb_localsend::service::{Service, ServiceConfig};
use nb_localsend::trust::TrustedDevice;
use nb_localsend::workspace::{self, Chord, DeckAction, DeckApp, DeckCatalog, DeckCommand, DeckHost, DeckRunResult, DeckStats, HostReply, HostRequest, MediaKey, SystemAction, WorkspaceStatus};

fn contract() -> serde_json::Value {
    serde_json::from_str(include_str!("../../contracts/deck.json")).unwrap()
}

#[test]
fn chords_and_actions_follow_the_shared_contract() {
    let c = contract();
    assert_eq!(c["paths"]["catalog"], workspace::DECK_PATH);
    assert_eq!(c["paths"]["stats"], workspace::DECK_STATS_PATH);
    assert_eq!(c["paths"]["run"], workspace::DECK_RUN_PATH);
    assert_eq!(c["paths"]["icon"], workspace::DECK_ICON_PREFIX);
    assert_eq!(c["host"]["next"], workspace::HOST_NEXT_PATH);
    assert_eq!(c["host"]["reply"], workspace::HOST_REPLY_PATH);
    let names = |list: &serde_json::Value| list.as_array().unwrap().iter().map(|v| v.as_str().unwrap().to_string()).collect::<Vec<_>>();
    assert_eq!(names(&c["media"]), MediaKey::ALL.iter().map(|(n, _)| n.to_string()).collect::<Vec<_>>());
    assert_eq!(names(&c["system"]), SystemAction::ALL.iter().map(|(n, _)| n.to_string()).collect::<Vec<_>>());
    for chord in c["chords"].as_array().unwrap() {
        let canonical = chord["canonical"].as_str().unwrap();
        assert_eq!(Chord::parse(chord["input"].as_str().unwrap()).map(|c| c.canonical()).as_deref(), Some(canonical), "{chord}");
        assert_eq!(Chord::parse(canonical).map(|c| c.canonical()).as_deref(), Some(canonical));
    }
    for bad in c["invalidChords"].as_array().unwrap() {
        assert_eq!(Chord::parse(bad.as_str().unwrap()), None, "{bad}");
    }
    for item in c["actions"].as_array().unwrap() {
        let action: DeckAction = serde_json::from_value(item["json"].clone()).unwrap();
        assert_eq!(DeckCommand::parse(&action).is_some(), item["valid"].as_bool().unwrap(), "{item}");
    }
    // 주소는 그대로 운영체제에 넘어간다 — 따옴표·공백이 든 것은 받지 않는다.
    for bad in ["https://a.com/\" & calc", "https://a.com/ b", "https://", "ftp://a.com", "https:///x"] {
        assert_eq!(DeckCommand::parse(&DeckAction { kind: "url".into(), target: bad.into() }), None, "{bad}");
    }
    assert_eq!(DeckCommand::parse(&DeckAction { kind: "app".into(), target: "..\\..\\cmd".into() }), None);
}

#[derive(Default)]
struct FakeDeck {
    keys: Mutex<bool>,
    ran: Mutex<Vec<DeckCommand>>,
}

impl DeckHost for FakeDeck {
    fn apps(&self) -> Vec<DeckApp> {
        vec![DeckApp { id: "a1b2".into(), name: "메모장".into(), running: None }, DeckApp { id: "c3d4".into(), name: "Excel".into(), running: Some(true) }]
    }
    fn keys_available(&self) -> bool {
        *self.keys.lock().unwrap()
    }
    fn stats(&self) -> DeckStats {
        DeckStats { cpu: Some(0.5), memory_total: Some(16), front_app: Some("Excel".into()), ..Default::default() }
    }
    fn icon(&self, app_id: &str) -> Option<Vec<u8>> {
        (app_id == "a1b2").then(|| vec![0x89, 0x50])
    }
    fn run(&self, command: &DeckCommand, _from: &str) -> DeckRunResult {
        self.ran.lock().unwrap().push(command.clone());
        DeckRunResult::ok()
    }
}

async fn pc() -> (Service, PathBuf) {
    let dir = std::env::temp_dir().join(format!("nb-workspace-{:x}", rand::random::<u64>()));
    let (tx, _rx) = tokio::sync::mpsc::unbounded_channel();
    let config = ServiceConfig {
        alias: "회사 PC".into(),
        device_model: "Windows PC".into(),
        data_dir: dir.join("data"),
        receive_root: dir.join("recv"),
        ports: vec![0],
        bind: "127.0.0.1".parse().unwrap(),
        discovery: false,
        approval_timeout: Duration::from_secs(5),
    };
    let identity = tokio::task::spawn_blocking(|| Identity::generate("NotchBridge PC")).await.unwrap().unwrap();
    (Service::start(config, identity, tx).await.unwrap(), dir)
}

fn tablet(fp: &str) -> TrustedDevice {
    TrustedDevice {
        fingerprint: fp.into(),
        alias: "Galaxy Tab".into(),
        device_model: None,
        platform: Some("android".into()),
        last_address: None,
        last_port: None,
        trusted_at: 1,
        last_seen: None,
        remote_enrolled: false,
        revoked_at: None,
        workspace: false,
    }
}

fn ask(service: &Service, fp: &str, method: &str, path: &str, body: Option<&str>) -> HostReply {
    service.workspace_handle(fp, &HostRequest { id: "r1".into(), method: method.into(), path: path.into(), body: body.map(str::to_string) })
}

#[tokio::test]
async fn the_deck_needs_the_workspace_grant_and_runs_only_the_five_kinds() {
    let (service, dir) = pc().await;
    let tab = "AB".repeat(32);
    let stranger = "CD".repeat(32);
    let deck = Arc::new(FakeDeck::default());
    *deck.keys.lock().unwrap() = true;
    service.workspace().set_deck_host(Some(deck.clone()));
    let run = |json: &str| ask(&service, &tab, "POST", workspace::DECK_RUN_PATH, Some(json));

    // 신뢰하지 않은 기기는 아무것도 못 한다.
    assert_eq!(ask(&service, &stranger, "GET", workspace::PATH, None).status, 403);
    service.trust_store().trust(tablet(&tab));

    // 신뢰만으로는 상태 조회와 허용 요청만 된다.
    let status: WorkspaceStatus = serde_json::from_str(ask(&service, &tab, "GET", workspace::PATH, None).body.as_deref().unwrap()).unwrap();
    assert!(!status.granted && !status.pending && status.deck && !status.display && status.platform == "windows" && status.host_alias == "회사 PC");
    assert_eq!(ask(&service, &tab, "GET", workspace::DECK_PATH, None).status, 403);
    assert_eq!(run(r#"{"kind":"media","target":"mute"}"#).status, 403);
    let asked: WorkspaceStatus = serde_json::from_str(ask(&service, &tab, "POST", workspace::ACCESS_PATH, Some("{}")).body.as_deref().unwrap()).unwrap();
    assert!(asked.pending && !asked.granted);
    assert_eq!(service.workspace().pending(), vec![tab.clone()]);
    assert!(deck.ran.lock().unwrap().is_empty());

    // 사용자가 이 PC에서 허용을 켠다.
    service.set_workspace_access(&tab, true);
    assert!(service.workspace().pending().is_empty());
    let catalog: DeckCatalog = serde_json::from_str(ask(&service, &tab, "GET", &format!("{}?x=1", workspace::DECK_PATH), None).body.as_deref().unwrap()).unwrap();
    assert_eq!(catalog.apps.iter().map(|a| a.id.as_str()).collect::<Vec<_>>(), ["a1b2", "c3d4"]);
    assert!(catalog.keys && catalog.platform == "windows" && catalog.media.len() == 6 && catalog.system.len() == 2);
    let stats = ask(&service, &tab, "GET", workspace::DECK_STATS_PATH, None).body.unwrap();
    assert!(stats.contains("\"cpu\":0.5") && stats.contains("\"frontApp\":\"Excel\"") && !stats.contains("battery"), "{stats}");

    assert_eq!(run(r#"{"kind":"app","target":"a1b2"}"#).body.as_deref(), Some(r#"{"ok":true}"#));
    assert_eq!(run(r#"{"kind":"app","target":"zzzz"}"#).status, 404);
    assert_eq!(run(r#"{"kind":"shell","target":"del /s /q C:\\"}"#).status, 400);
    assert_eq!(run(r#"{"kind":"url","target":"file:///C:/Windows/System32/calc.exe"}"#).status, 400);
    assert_eq!(run("not json").status, 400);
    assert_eq!(run(r#"{"kind":"keys","target":"win+d"}"#).status, 200);
    assert_eq!(
        *deck.ran.lock().unwrap(),
        vec![DeckCommand::App("a1b2".into()), DeckCommand::Keys(Chord { meta: true, key: "d".into(), ..Default::default() })]
    );
    *deck.keys.lock().unwrap() = false;
    let denied: DeckRunResult = serde_json::from_str(run(r#"{"kind":"keys","target":"ctrl+c"}"#).body.as_deref().unwrap()).unwrap();
    assert!(!denied.ok && denied.message.is_some() && deck.ran.lock().unwrap().len() == 2);

    let icon = ask(&service, &tab, "GET", &format!("{}a1b2", workspace::DECK_ICON_PREFIX), None);
    assert_eq!((icon.status, icon.content_type.as_deref(), icon.body_hex.as_deref()), (200, Some("image/png"), Some("8950")));
    assert_eq!(ask(&service, &tab, "GET", &format!("{}c3d4", workspace::DECK_ICON_PREFIX), None).status, 404);
    assert_eq!(ask(&service, &tab, "GET", &format!("{}..%2F..%2Fx", workspace::DECK_ICON_PREFIX), None).status, 404);

    // 다시 등록해도(주소 갱신) 허용은 남고, 해제하면 함께 꺼지며 다시 신뢰해도 꺼진 채다.
    service.trust_store().trust(tablet(&tab));
    assert!(service.trust_store().allows_workspace(&tab));
    service.revoke(&tab);
    assert_eq!(run(r#"{"kind":"media","target":"mute"}"#).status, 403);
    service.trust_store().trust(tablet(&tab));
    assert!(!service.trust_store().allows_workspace(&tab));
    assert_eq!(ask(&service, &tab, "GET", workspace::DECK_PATH, None).status, 403);

    service.stop();
    let _ = std::fs::remove_dir_all(dir);
}
