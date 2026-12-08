//! 창 화면의 머리 없는(headless) 시험(v0.1.3 B8) — egui 문맥만으로 모든 화면을 그려 본다. Agent·다리를 띄우지 않는다.
//! 확인: 어느 너비·테마에서도 죽지 않는다, 연결 상태 문장은 한 프레임에 한 번, 글자가 옆으로 잘리지 않는다,
//! 그리는 것만으로 명령을 보내지 않는다, 엔진이 완료라고 하기 전에는 완료로 보이지 않는다.

use std::sync::{mpsc, Arc};

use eframe::egui::{self, epaint};
use notchbridge_windows::core::{ConnectionState, PairingView, PeerView};
use notchbridge_windows::dashboard::NavItem;
use notchbridge_windows::enroll::EnrollView;
use notchbridge_windows::ipc::Command;
use notchbridge_windows::view::{IncomingView, LanDeviceView, LocalView, TargetView, TransferFileView, TransferView, UiState};
use tokio::sync::mpsc::{unbounded_channel, UnboundedReceiver};

use super::bridge::{Tag, ToUi};
use super::window::{Confirm, Notice, Page, SettingsForm, WindowApp};

/// 가장 좁은 값은 창의 최소 너비(560)다.
const WIDTHS: [f32; 4] = [560.0, 640.0, 900.0, 1200.0];
const NARROW: f32 = 560.0;
const PAGES: [Page; 6] = [Page::HOME, Page::ACTIVITY, Page::DEVICES, Page::SETTINGS, Page::Send, Page::ReleaseNotes];

#[derive(Debug, Clone, Copy, PartialEq)]
enum Look {
    Light,
    Dark,
    HighContrast,
}

struct Harness {
    app: WindowApp,
    ctx: egui::Context,
    to_ui: mpsc::Sender<ToUi>,
    commands: UnboundedReceiver<(Tag, Command)>,
}

fn harness(page: Page, look: Look) -> Harness {
    let (outbox, commands) = unbounded_channel();
    let (to_ui, inbox) = mpsc::channel();
    let mut app = WindowApp::with_channels(outbox, inbox, std::env::temp_dir().join("notchbridge-ui-test-not-created"), page, vec![], false);
    app.connected = true;
    app.forced_high_contrast = Some(look == Look::HighContrast);
    let ctx = egui::Context::default();
    super::fonts::install(&ctx);
    ctx.set_theme(if look == Look::Dark { egui::Theme::Dark } else { egui::Theme::Light });
    Harness { app, ctx, to_ui, commands }
}

impl Harness {
    /// 두 프레임을 그리고(첫 프레임은 크기를 잡는다) 마지막 프레임의 출력을 돌려준다.
    fn render(&mut self, width: f32, height: f32) -> egui::FullOutput {
        let mut out = None;
        for _ in 0..2 {
            let input = egui::RawInput { screen_rect: Some(egui::Rect::from_min_size(egui::Pos2::ZERO, egui::vec2(width, height))), ..Default::default() };
            self.app.sync_theme(&self.ctx);
            let app = &mut self.app;
            out = Some(run(&self.ctx, input, |ui| app.draw(ui)));
        }
        out.unwrap()
    }
}

/// 한 프레임. 글꼴 텍스처는 올릴 곳이 없으므로 버린다(egui는 처리하지 않은 텍스처 변경을 그냥 버리면 죽는다).
fn run(ctx: &egui::Context, input: egui::RawInput, add: impl FnMut(&mut egui::Ui)) -> egui::FullOutput {
    let mut out = ctx.run_ui(input, add);
    out.textures_delta.clear();
    out
}

fn peer(fp: &str, alias: &str, platform: &str, state: ConnectionState, path: &str) -> PeerView {
    PeerView { fingerprint: fp.into(), alias: alias.into(), platform: Some(platform.into()), state, path: path.into(), remote_enrolled: platform == "macos", detail: Some("마지막 연결 3분 전 · 192.168.0.12".into()), workspace: platform == "android", workspace_requested: false, display_active: false }
}

fn transfer(id: &str, outgoing: bool, state: &str, error: Option<&str>) -> TransferView {
    let path = format!(r"C:\Users\someone\Documents\아주 긴 프로젝트 폴더 이름\하위 폴더\더 깊은 폴더\{id}-보고서-최종-진짜최종-수정본.pdf");
    TransferView {
        id: format!("{id}-0123456789abcdef"),
        outgoing,
        peer_alias: "지호의 MacBook Pro 16".into(),
        file_count: 3,
        names: vec![format!("{id}-보고서-최종-진짜최종-수정본.pdf"), "b.txt".into(), "c.txt".into()],
        total_bytes: 3 << 20,
        done_bytes: if state == "TRANSFERRING" { 1 << 20 } else { 3 << 20 },
        state: state.into(),
        error: error.map(str::to_string),
        route: Some("remote-relay".into()),
        updated_at: 1_700_000_000,
        first_path: Some(path.clone()),
        files: (0..3)
            .map(|i| TransferFileView {
                name: format!("file-{i}.pdf"),
                size: 1 << 20,
                path: Some(path.clone()),
                sha256: Some("ab".repeat(32)),
                acknowledged: i != 2,
                cleanup: (i == 1).then(|| "TRASHED".to_string()),
                cleanup_error: (i == 2).then(|| "UNSUPPORTED:network".to_string()),
                relative_path: None,
            })
            .collect(),
        folder_flattened: id == "s-done",
        skipped_entries: if id == "s-done" { 2 } else { 0 },
        trash_selectable: if outgoing && state == "COMPLETED" { 2 } else { 0 },
        trashed: if outgoing && state == "COMPLETED" { 1 } else { 0 },
        ..Default::default()
    }
}

/// 화면의 모든 구역이 채워지는 상태: 개인용 설치(등록됐지만 연결 없음), 다른 기기, 보이는 기기, 받기 요청, 모든 엔진 상태의 전송.
fn busy_state() -> UiState {
    let states: [(&str, Option<&str>); 10] = [
        ("READY", None),
        ("QUEUED", None),
        ("WAITING_FOR_DEVICE", None),
        ("WAITING_FOR_APPROVAL", None),
        ("TRANSFERRING", None),
        ("VERIFYING", None),
        ("COMPLETED", None),
        ("FAILED", Some("CHECKSUM_MISMATCH")),
        ("FAILED", Some("TRANSFER_INTERRUPTED")),
        ("CANCELLED", None),
    ];
    let mut transfers = vec![];
    for (i, (state, error)) in states.iter().enumerate() {
        transfers.push(transfer(&format!("s{i}"), true, state, *error));
        transfers.push(transfer(&format!("r{i}"), false, state, *error));
    }
    transfers.push(transfer("s-done", true, "COMPLETED", None));
    UiState {
        local: LocalView { alias: "회사-데스크톱-PC-WIN11".into(), fingerprint: "0123456789ABCDEF".repeat(4), short_code: "0123-4567".into(), port: 53317, receive_dir: r"C:\Users\someone\Downloads\NotchBridge".into() },
        signal: "offline".into(),
        signal_detail: Some("connection refused".into()),
        remote_configured: true,
        peers: vec![
            peer("aa11", "지호의 MacBook Pro 16", "macos", ConnectionState::TrustedOffline, "Offline"),
            peer("BB22", "Galaxy S25 Ultra", "android", ConnectionState::Connected, "Local Direct"),
            peer("CC33", "오래된 노트북", "windows", ConnectionState::Unpaired, "Offline"),
        ],
        lan_devices: vec![
            LanDeviceView { fingerprint: "DD44".into(), short_code: "DD44-0000".into(), alias: "거실 태블릿 Galaxy Tab S10 Ultra".into(), model: None, address: "192.168.100.123".into(), trusted: false, revoked: true },
            LanDeviceView { fingerprint: "BB22".into(), short_code: "BB22-0000".into(), alias: "Galaxy S25 Ultra".into(), model: None, address: "192.168.0.7".into(), trusted: true, revoked: false },
        ],
        transfers,
        pending: Some(IncomingView {
            id: "p1".into(),
            sender_alias: "처음 보는 아주 긴 이름의 기기".into(),
            sender_short_code: "EE55-1111".into(),
            trusted: false,
            via_remote: false,
            file_count: 4,
            names: vec!["사진-2026-11-19-가족여행-원본.heic".into(), "b.png".into()],
            total_bytes: 9 << 20,
            folders: vec![],
        }),
        pairing: PairingView::Idle,
        target: Some(TargetView { alias: "지호의 MacBook Pro 16".into(), fingerprint: "AA11".into(), short_code: "AA11-2222".into() }),
        enrollment: EnrollView::Enrolled { alias: "지호의 MacBook Pro 16".into() },
        provisioning_conflict: Some("다른 사람의 Mac mini".into()),
        messages: vec![
            message("m-in", false, "RECEIVED", None),
            message("m-out", true, "RECEIVED_AND_PERSISTED", None),
            message("m-lost", true, "UNKNOWN_DELIVERY", Some("NO_ACK")),
            message("m-wait", true, "QUEUED", None),
            message("m-fail", true, "FAILED", Some("MESSAGE_UNSUPPORTED")),
        ],
    }
}

fn message(id: &str, outgoing: bool, state: &str, error: Option<&str>) -> nb_localsend::message::MessageSummary {
    nb_localsend::message::MessageSummary {
        id: id.into(),
        outgoing,
        peer_fingerprint: "BB22".into(),
        peer_alias: "Galaxy S25 Ultra".into(),
        title: None,
        preview: format!("{id} NotchBridge for Windows — UI/UX 종합 감사 보고서 첫 줄이 아주 길게 이어지는 경우"),
        bytes: 22_872,
        lines: 364,
        state: state.into(),
        error: error.map(str::to_string),
        route: Some("local".into()),
        at: 1_700_000_100_000,
    }
}

fn fill(app: &mut WindowApp, state: UiState) {
    app.history_selected = state.transfers.iter().map(|t| t.id.clone()).collect();
    app.message_selected = state.messages.iter().map(|m| m.id.clone()).collect();
    app.expanded = state.transfers.iter().map(|t| t.id.clone()).collect();
    app.open_messages = state.messages.iter().map(|m| m.id.clone()).collect();
    app.bodies.insert("m-in".into(), "첫 줄\n\t들여쓴 둘째 줄\n\n넷째 줄 — 원문 그대로 ".into());
    app.draft = "보낼 글\n\t탭으로 시작하는 줄\n".into();
    app.tz_offset = 9 * 3600;
    app.state = Arc::new(state);
    app.files = vec![r"C:\Users\someone\Documents\아주 긴 프로젝트 폴더 이름\하위 폴더\더 깊은 폴더\분기 보고서 최종 수정본 v12 (검토 의견 반영).pptx".into(), r"D:\a.txt".into()];
    let settings = notchbridge_windows::store::Settings { alias: "회사-데스크톱-PC-WIN11".into(), ..Default::default() };
    app.form = Some(SettingsForm { settings, server_url: "wss://relay.example.invalid/v1/signal".into(), cert_pin: "AB".repeat(8), // 입력 칸은 긴 값을 칸 안에서 스크롤한다 — 그건 잘림이 아니라서 짧게 둔다
        access_key: String::new(), access_key_set: true, autostart: true });
    app.form_saved = Some("읽어 온 값과 다르다 — 저장 띠가 보인다".into());
    app.selftest = Some("PASS  identity\nPASS  listener 53317\nFAIL  remote: connection refused\n".into());
    app.restart_needed = true;
    app.cleanup_busy = true;
    app.notice = Some(Notice { text: "설정을 저장했습니다. 일부 설정은 Agent를 다시 시작해야 반영됩니다.".into(), error: false, at: std::time::Instant::now() });
}

fn walk<'a>(shape: &'a epaint::Shape, clip: egui::Rect, out: &mut Vec<(&'a epaint::TextShape, egui::Rect)>) {
    match shape {
        epaint::Shape::Vec(list) => list.iter().for_each(|s| walk(s, clip, out)),
        epaint::Shape::Text(text) => out.push((text, clip)),
        _ => {}
    }
}

fn texts(output: &egui::FullOutput) -> Vec<(&epaint::TextShape, egui::Rect)> {
    let mut out = vec![];
    for clipped in &output.shapes {
        walk(&clipped.shape, clipped.clip_rect, &mut out);
    }
    out
}

fn strings(output: &egui::FullOutput) -> Vec<String> {
    texts(output).iter().map(|(t, _)| t.galley.text().to_string()).collect()
}

fn count(output: &egui::FullOutput, needle: &str) -> usize {
    strings(output).iter().filter(|s| s.contains(needle)).count()
}

/// 화면 안에 있는데 옆으로 잘린 글자(세로로 잘리는 것은 스크롤이라 정상).
fn clipped_sideways(output: &egui::FullOutput, width: f32) -> Vec<String> {
    texts(output)
        .iter()
        .filter(|(t, clip)| {
            let rect = epaint::Shape::Text((*t).clone()).visual_bounding_rect();
            let visible = rect.intersects(*clip);
            visible && (rect.right() > clip.right().min(width) + 1.5 || rect.left() < clip.left() - 1.5)
        })
        .map(|(t, clip)| format!("{:?} (x {:.0}..{:.0}, clip ..{:.0})", t.galley.text(), t.pos.x, t.pos.x + t.galley.size().x, clip.right()))
        .collect()
}

#[test]
fn every_page_renders_at_every_width_and_theme_with_one_connection_summary() {
    for look in [Look::Light, Look::Dark, Look::HighContrast] {
        for page in PAGES {
            let mut h = harness(page, look);
            fill(&mut h.app, busy_state());
            // 높이 660은 실제 창, 9000은 스크롤 아래까지 한 번에 보려는 것(옆으로 잘리는 글자 확인).
            for (width, height) in WIDTHS.into_iter().flat_map(|w| [(w, 660.0), (w, 9000.0)]) {
                let out = h.render(width, height);
                let what = format!("{page:?} · {look:?} · {width}x{height}");
                assert_eq!(h.app.summaries.get(), 1, "{what}: connection summary built once per frame");
                assert_eq!(count(&out, "MacBook Pro 16에 연결할 수 없습니다."), 1, "{what}: summary sentence drawn once");
                assert_eq!(count(&out, "준비가 되었습니다"), 0, "{what}: no contradicting 'ready' text");
                let clipped = clipped_sideways(&out, width);
                assert!(clipped.is_empty(), "{what}: text clipped sideways: {clipped:#?}");
                assert_eq!(h.app.tokens.high_contrast, look == Look::HighContrast, "{what}");
                assert_eq!(h.app.tokens.dark, look != Look::Light, "{what}");
            }
            assert!(h.commands.try_recv().is_err(), "{page:?}: drawing must not send commands");
        }
    }
}

#[test]
fn empty_and_disconnected_states_render_too() {
    for page in PAGES {
        let mut h = harness(page, Look::Light);
        h.app.connected = false;
        for width in [NARROW, 900.0] {
            let out = h.render(width, 460.0);
            assert_eq!(h.app.summaries.get(), 1);
            assert_eq!(count(&out, "Agent 연결 중…"), 1, "{page:?} at {width}");
            let clipped = clipped_sideways(&out, width);
            assert!(clipped.is_empty(), "{page:?} at {width}: {clipped:#?}");
        }
    }
    // Agent가 없다: 상태 줄 대신 안내 화면.
    let mut h = harness(Page::HOME, Look::Dark);
    h.app.gone = true;
    let out = h.render(NARROW, 460.0);
    assert_eq!(h.app.summaries.get(), 0);
    assert_eq!(count(&out, "Agent가 실행 중이 아닙니다"), 1);
}

#[test]
fn pairing_enrollment_and_confirm_variants_render_narrow() {
    let pairings = [
        PairingView::Idle,
        PairingView::ShowCode { code: "37-1234-5678".into(), expires_in: 300 },
        PairingView::Waiting,
        PairingView::Verify { peer_alias: "지호의 MacBook Pro 16".into(), peer_platform: "macos".into(), peer_short_code: "AA11-2222".into(), sas: "12-34-56".into() },
        PairingView::Done { peer_alias: "지호의 MacBook Pro 16".into() },
        PairingView::Failed { reason: "the other device rejected the request after a long wait".into() },
    ];
    for pairing in pairings {
        let mut h = harness(Page::DEVICES, Look::Light);
        let mut state = busy_state();
        state.target = None; // 일반 설치: Mac 등록 구역이 보인다
        state.enrollment = EnrollView::NotProvisioned;
        state.pairing = pairing.clone();
        fill(&mut h.app, state);
        let clipped = clipped_sideways(&h.render(NARROW, 460.0), NARROW);
        assert!(clipped.is_empty(), "{pairing:?}: {clipped:#?}");
    }
    let enrollments = [EnrollView::Searching { attempt: 2 }, EnrollView::AwaitingMac { sas: "12-34-56".into(), via: "lan".into() }, EnrollView::Failed { issue: notchbridge_windows::enroll::Issue::Expired, retrying: false }];
    for enrollment in enrollments {
        let mut h = harness(Page::HOME, Look::HighContrast);
        let mut state = busy_state();
        state.enrollment = enrollment.clone();
        state.peers.remove(0);
        fill(&mut h.app, state);
        let out = h.render(NARROW, 460.0);
        assert_eq!(h.app.summaries.get(), 1);
        let clipped = clipped_sideways(&out, NARROW);
        assert!(clipped.is_empty(), "{enrollment:?}: {clipped:#?}");
    }
    let candidate = |verdict| nb_localsend::cleanup::Candidate {
        target: nb_localsend::cleanup::CleanupTarget { record_id: "s6".into(), file_index: 0 },
        file_name: "분기 보고서 최종 수정본 v12 (검토 의견 반영).pptx".into(),
        peer_alias: "지호의 MacBook Pro 16".into(),
        size: 1 << 20,
        verdict,
    };
    let confirms = [
        Confirm::Revoke { fingerprint: "AA".into(), alias: "지호의 MacBook Pro 16".into() },
        Confirm::TrustLan { fingerprint: "DD".into(), alias: "거실 태블릿".into(), short_code: "DD44-0000".into() },
        Confirm::RemoveHistory { ids: vec!["a".into(), "b".into()], messages: vec![], label: "Mac · a.txt 외 1건".into(), outgoing: true },
        Confirm::RemoveHistory { ids: vec!["a".into()], messages: vec!["m".into()], label: "Mac · a.txt 외 1건".into(), outgoing: false },
        Confirm::Cleanup { candidates: vec![candidate(nb_localsend::cleanup::Verdict::Eligible), candidate(nb_localsend::cleanup::Verdict::SourceChanged)] },
    ];
    for confirm in confirms {
        let mut h = harness(Page::ACTIVITY, Look::Dark);
        fill(&mut h.app, busy_state());
        h.app.confirm = Some(confirm);
        let clipped = clipped_sideways(&h.render(NARROW, 460.0), NARROW);
        assert!(clipped.is_empty(), "{clipped:#?}");
        assert!(h.app.confirm.is_some(), "the confirmation stays until answered");
        assert!(h.commands.try_recv().is_err());
    }
}

/// 바이트가 다 갔어도(확인 중) 완료로 보이지 않는다. 끝나지 않은 기록은 고를 수 없다.
#[test]
fn activity_never_shows_completed_before_the_engine_does() {
    let mut h = harness(Page::ACTIVITY, Look::Light);
    let state = UiState { transfers: vec![transfer("v", true, "VERIFYING", None), transfer("lost", false, "FAILED", Some("TRANSFER_INTERRUPTED"))], ..Default::default() };
    h.app.state = Arc::new(state);
    h.app.history_selected = ["lost-0123456789abcdef".to_string(), "v-0123456789abcdef".to_string()].into();
    let all = strings(&h.render(900.0, 900.0));
    assert!(all.iter().any(|s| s == "확인 중"), "{all:?}");
    assert!(all.iter().any(|s| s == "99%"), "progress is capped below 100% while verifying: {all:?}");
    assert!(!all.iter().any(|s| s == "100%" || s == "완료" || s.starts_with("전송 완료")), "{all:?}");
    assert!(all.iter().any(|s| s.contains("받는 쪽 확인을 기다리는 중")), "bytes done is not the same as verified: {all:?}");
    // 끊긴 전송은 '중단됨'으로 보이고, 원래 상태(FAILED) 기준으로 고를 수 있다.
    assert!(all.iter().any(|s| s == "중단됨"), "{all:?}");
    assert_eq!(h.app.history_selected.len(), 1, "an unfinished record cannot stay selected");
    assert!(h.app.history_selected.contains("lost-0123456789abcdef"));
}

/// 감사 2.1·3.1·4.1·4.4·5.3: 파일·폴더·텍스트가 한 목록에 있고, 방향이 문장에 들어가며, 지우기 이름이 하나다.
#[test]
fn activity_is_one_list_for_files_folders_and_text_with_direction_sentences() {
    let mut h = harness(Page::ACTIVITY, Look::Dark);
    let mut folder = transfer("folder", false, "COMPLETED", None);
    folder.file_count = 2;
    folder.folders = vec![nb_localsend::folder::FolderSummary { name: "Windows_NotchBridge".into(), files: 2, bytes: 3 << 20 }];
    folder.saved_root = Some(r"C:\없는 드라이브 경로\NotchBridge\Windows_NotchBridge (1)".into());
    let state = UiState { transfers: vec![transfer("out", true, "COMPLETED", None), folder, transfer("bad", true, "FAILED", Some("CHECKSUM_MISMATCH"))], messages: vec![message("m-in", false, "RECEIVED", None), message("m-wait", true, "QUEUED", None)], ..Default::default() };
    h.app.state = Arc::new(state);
    let all = strings(&h.render(900.0, 4000.0));
    for needed in ["지호의 MacBook Pro 16(으)로 보냄", "지호의 MacBook Pro 16에서 받음", "지호의 MacBook Pro 16(으)로 보내지 못함", "Galaxy S25 Ultra에서 받음", "Galaxy S25 Ultra(으)로 보내는 중", "Windows_NotchBridge", "폴더", "텍스트", "상대가 가져가기를 기다림", "진행 중 · 대기"] {
        assert!(all.iter().any(|s| s == needed), "{needed}: {all:?}");
    }
    // 폴더는 폴더 경로를 보인다(첫 파일 경로가 아니다) — 그 위치에 없으면 그렇게 말하고, 지워졌다고 단정하지 않는다.
    assert!(all.iter().any(|s| s.ends_with("Windows_NotchBridge (1)")), "{all:?}");
    assert!(all.iter().any(|s| s.contains("기록한 위치에 없음") || s.contains("드라이브가 연결되어 있지 않음")), "{all:?}");
    assert!(!all.iter().any(|s| s.contains("삭제됨")), "{all:?}");
    // 실제 시각과 상대 시각이 함께 보인다.
    assert!(all.iter().any(|s| s.starts_with("2023-11-1") && s.contains("전)")), "{all:?}");
    // 경로는 색 칩이 아닌 글자 칩이고, 전송 방식("PC가 가져감")·내부 값(COMPLETED)은 목록에 없다.
    assert!(all.iter().any(|s| s == "원격 · 암호화 중계") && !all.iter().any(|s| s.contains("가져감") || s.contains("COMPLETED")), "{all:?}");
    // 지우기 이름은 하나뿐이다.
    assert!(!all.iter().any(|s| s.contains("기록 삭제") || s.contains("목록에서 제거") || s.contains("수신 기록 삭제")), "{all:?}");
    // 필터: 텍스트만 → 파일 기록은 사라진다.
    h.app.activity_kind = notchbridge_windows::activity::KindFilter::Text;
    let texts = strings(&h.render(900.0, 4000.0));
    assert!(texts.iter().any(|s| s == "텍스트") && !texts.iter().any(|s| s == "Windows_NotchBridge"), "{texts:?}");
    h.app.activity_query = "아무것도 없는 검색어".into();
    assert!(strings(&h.render(900.0, 900.0)).iter().any(|s| s == "조건에 맞는 활동이 없습니다."));
    assert!(h.commands.try_recv().is_err(), "drawing and filtering send nothing");
}

/// 감사 3.2: 어느 화면에서나 진행 요약이 보이고, 활동 메뉴에 건수가 붙는다. 재지 않은 속도·남은 시간은 보이지 않는다.
#[test]
fn global_progress_is_visible_on_every_page_without_invented_numbers() {
    for page in [Page::HOME, Page::DEVICES, Page::SETTINGS, Page::Send] {
        let mut h = harness(page, Look::Light);
        let state = UiState { transfers: vec![transfer("up", true, "TRANSFERRING", None), transfer("down", false, "TRANSFERRING", None), transfer("ask", true, "WAITING_FOR_APPROVAL", None)], ..Default::default() };
        h.app.state = Arc::new(state);
        let all = strings(&h.render(900.0, 660.0));
        assert!(all.iter().any(|s| s == "1건 보내는 중 · 1건 받는 중 · 대기 1건"), "{page:?}: {all:?}");
        assert!(all.iter().any(|s| s == "33%"), "{page:?}: {all:?}");
        assert!(!all.iter().any(|s| s.contains("/s") || s.contains("남음")), "{page:?}: no speed or ETA before it is measured: {all:?}");
        assert!(all.iter().any(|s| s == "3"), "{page:?}: the activity badge counts what is running: {all:?}");
    }
    // 실제로 잰 뒤에는 보인다.
    let mut h = harness(Page::ACTIVITY, Look::Light);
    h.app.state = Arc::new(UiState { transfers: vec![transfer("up", true, "TRANSFERRING", None)], ..Default::default() });
    for (bytes, at) in [(0u64, 0.0), (1 << 19, 1.0), (1 << 20, 2.0)] {
        h.app.speed.observe("up-0123456789abcdef", bytes, at);
    }
    let all = strings(&h.render(900.0, 660.0));
    assert!(all.iter().any(|s| s.contains("512.0 KB/s") && (s.contains("남음") || s.contains("곧 끝남"))), "{all:?}");
}

/// 텍스트 보내기: 본문을 다듬지 않고 그대로 보낸다(Ctrl+Enter). 상한을 넘으면 보내지 않고 이유를 말한다.
#[test]
fn text_composer_sends_the_draft_untouched_and_refuses_oversize() {
    let mut h = harness(Page::Send, Look::Light);
    fill(&mut h.app, busy_state());
    h.app.send_mode = super::window::SendMode::Text;
    h.app.target = Some("BB22".into());
    let draft = "  앞 공백\n\t탭\r\n\n끝 공백  \n\n".to_string();
    h.app.draft = draft.clone();
    let out = h.render(900.0, 2000.0);
    assert!(strings(&out).iter().any(|s| s == "텍스트 보내기 (Ctrl+Enter)"));
    assert!(h.commands.try_recv().is_err(), "drawing must not send");
    let mut input = egui::RawInput { screen_rect: Some(egui::Rect::from_min_size(egui::Pos2::ZERO, egui::vec2(900.0, 2000.0))), ..Default::default() };
    input.events.push(egui::Event::Key { key: egui::Key::Enter, physical_key: None, pressed: true, repeat: false, modifiers: egui::Modifiers::COMMAND });
    let app = &mut h.app;
    let _ = run(&h.ctx, input, |ui| app.draw(ui));
    match h.commands.try_recv() {
        Ok((Tag::SendText, Command::SendText { fingerprint, text, title })) => {
            assert_eq!((fingerprint.as_str(), title), ("BB22", None));
            assert_eq!(text.as_bytes(), draft.as_bytes(), "the draft is sent byte for byte");
        }
        other => panic!("expected SendText, got {other:?}"),
    }
    // 상한 초과: 보내지 않고, 자르지 않는다고 말한다.
    h.app.draft = "가".repeat(nb_localsend::message::MAX_TEXT_BYTES / 3 + 1);
    let mut input = egui::RawInput { screen_rect: Some(egui::Rect::from_min_size(egui::Pos2::ZERO, egui::vec2(900.0, 2000.0))), ..Default::default() };
    input.events.push(egui::Event::Key { key: egui::Key::Enter, physical_key: None, pressed: true, repeat: false, modifiers: egui::Modifiers::COMMAND });
    let app = &mut h.app;
    let out = run(&h.ctx, input, |ui| app.draw(ui));
    assert!(h.commands.try_recv().is_err(), "an oversize draft is not sent");
    assert!(strings(&out).iter().any(|s| s.contains("1 MB를 넘어 보낼 수 없습니다")));
    assert_eq!(h.app.draft.len(), (nb_localsend::message::MAX_TEXT_BYTES / 3 + 1) * 3, "the draft is not truncated");
}

thread_local! {
    static COPIED: std::cell::RefCell<Vec<String>> = const { std::cell::RefCell::new(vec![]) };
}

fn fake_clipboard(text: &str) -> Result<(), String> {
    COPIED.with(|c| c.borrow_mut().push(text.to_string()));
    Ok(())
}

fn broken_clipboard(_: &str) -> Result<(), String> {
    Err("클립보드를 열 수 없습니다".into())
}

/// v0.1.3 B13 실기 수리: "전체 복사"는 사용자가 누를 때만, 원문 그대로 클립보드에 쓴다.
/// 쓰지 못하면 "복사했습니다"라고 하지 않는다. 시험은 가짜 클립보드만 쓴다(사용자 클립보드를 건드리지 않는다).
#[test]
fn copy_all_writes_the_exact_body_only_on_request_and_never_claims_a_failed_copy() {
    let mut h = harness(Page::ACTIVITY, Look::Light);
    h.app.clipboard = fake_clipboard;
    let body = "첫 줄\r\n\t들여쓴 줄  \n\n끝".to_string();
    h.to_ui.send(ToUi::Reply(Tag::MessageCopy, Ok(serde_json::json!({ "id": "m1", "body": body })))).unwrap();
    let app = &mut h.app;
    let _ = run(&h.ctx, egui::RawInput::default(), |ui| app.pump(ui.ctx()));
    let _ = h.render(900.0, 660.0);
    assert!(COPIED.with(|c| c.borrow().is_empty()), "drawing alone never touches the clipboard");
    h.app.flush_copy();
    assert_eq!(COPIED.with(|c| c.borrow().clone()), vec![body.clone()], "the body is copied byte for byte");
    let notice = h.app.notice.as_ref().unwrap();
    assert!(!notice.error && notice.text.contains("클립보드에 복사했습니다"), "{}", notice.text);
    h.app.flush_copy();
    assert_eq!(COPIED.with(|c| c.borrow().len()), 1, "one press, one copy");

    h.app.clipboard = broken_clipboard;
    h.app.copy_text = Some(body);
    h.app.flush_copy();
    let notice = h.app.notice.as_ref().unwrap();
    assert!(notice.error && notice.text.contains("복사하지 못했습니다") && !notice.text.contains("복사했습니다"), "{}", notice.text);
}

/// 받은 글의 오른쪽 클릭 "고른 부분 복사": egui 커서는 글자 단위다 — 한글·이모지가 섞여도 바이트가 아니라 글자로 자른다.
#[test]
fn a_selection_is_cut_by_characters_not_bytes() {
    use super::clipboard::slice_chars;
    assert_eq!(slice_chars("가나다abc", 1, 4), "나다a");
    assert_eq!(slice_chars("a😀b", 1, 2), "😀");
    assert_eq!(slice_chars("짧음", 1, 99), "음");
    assert_eq!(slice_chars("짧음", 5, 9), "");
}

/// v0.1.3 B13 실기 수리: 트레이 "텍스트 보내기…"로 창을 새로 띄우면(`--window text`) 텍스트 칸이 열린다(이전에는 파일·폴더).
#[test]
fn the_tray_text_entry_opens_the_text_composer_on_a_cold_start() {
    use super::window::SendMode;
    assert_eq!(SendMode::for_page("text"), SendMode::Text);
    assert_eq!(SendMode::for_page("send"), SendMode::Files);
    assert_eq!(SendMode::for_page("activity"), SendMode::Files);
}

/// v0.1.3 B13 수리: 활동 화면에서 바로 텍스트를 보낸다(Android 활동 › 텍스트와 같다). 신뢰한 기기가 있어야 누를 수 있다.
#[test]
fn the_activity_page_offers_text_send() {
    let mut h = harness(Page::ACTIVITY, Look::Light);
    fill(&mut h.app, busy_state());
    let all = strings(&h.render(900.0, 1200.0));
    assert!(all.iter().any(|s| s == "텍스트 보내기…"), "{all:?}");
    assert!(h.commands.try_recv().is_err(), "drawing must not send");
}

/// v0.1.3 B13: 텍스트를 받거나 상대가 저장하면 창 가장자리가 빛난다 — 처음 받은 목록(기존 기록)으로는 빛나지 않는다.
#[test]
fn text_events_light_the_window_edge_but_old_records_do_not() {
    use nb_localsend::message::MessageSummary;
    let msg = |id: &str, outgoing: bool, state: &str| MessageSummary {
        id: id.into(), outgoing, peer_fingerprint: "AA".into(), peer_alias: "MacBook Pro".into(), title: None,
        preview: String::new(), bytes: 1, lines: 1, state: state.into(), error: None, route: None, at: 0,
    };
    let mut h = harness(Page::HOME, Look::Light);
    let send = |h: &mut Harness, messages: Vec<MessageSummary>| {
        h.to_ui.send(ToUi::State(Box::new(UiState { messages, ..Default::default() }))).unwrap();
        let app = &mut h.app;
        let _ = run(&h.ctx, egui::RawInput::default(), |ui| app.pump(ui.ctx()));
    };
    send(&mut h, vec![msg("old", false, "RECEIVED")]);
    assert!(h.app.edge_glow.is_none(), "existing records at startup do not glow");
    send(&mut h, vec![msg("old", false, "RECEIVED"), msg("new", false, "RECEIVED")]);
    assert_eq!(h.app.edge_glow.map(|g| g.0), Some(super::glow::GlowKind::Received));
    let _ = h.render(900.0, 660.0);
    h.app.edge_glow = None;
    send(&mut h, vec![msg("out", true, "SENDING")]);
    send(&mut h, vec![msg("out", true, "RECEIVED_AND_PERSISTED")]);
    assert_eq!(h.app.edge_glow.map(|g| g.0), Some(super::glow::GlowKind::Sent));
    assert!(h.commands.try_recv().is_err(), "the glow never sends commands");
}

/// v0.1.3 B13 진단: Ctrl+Shift+D로 창 좌표 진단을 켜고 끈다(기본은 꺼짐). 켜면 egui 판정 결과를 그리고, 패널 영역은 늘 모은다.
#[test]
fn window_diagnostics_toggle_with_ctrl_shift_d_and_are_off_by_default() {
    let mut h = harness(Page::HOME, Look::Light);
    fill(&mut h.app, busy_state());
    let size = egui::vec2(900.0, 660.0);
    let frame = |h: &mut Harness, events: Vec<egui::Event>| {
        let input = egui::RawInput { screen_rect: Some(egui::Rect::from_min_size(egui::Pos2::ZERO, size)), events, ..Default::default() };
        let app = &mut h.app;
        let _ = run(&h.ctx, input, |ui| {
            app.diag.begin(ui.ctx());
            app.draw(ui);
            app.diag.end(ui.ctx());
        });
    };
    frame(&mut h, vec![]);
    assert!(!h.app.diag.enabled, "off by default");
    assert!(h.app.diag.panels.top.is_some() && h.app.diag.panels.central.is_some(), "panel rects are collected for the log");
    let press = egui::Event::Key { key: egui::Key::D, physical_key: None, pressed: true, repeat: false, modifiers: egui::Modifiers::CTRL | egui::Modifiers::SHIFT };
    frame(&mut h, vec![press.clone()]);
    assert!(h.app.diag.enabled);
    // 켜진 채로 누르는 것도 멈추지 않고 기록한다(판정 결과를 읽는 잠금이 겹치지 않는다).
    frame(&mut h, vec![
        egui::Event::PointerMoved(egui::pos2(300.0, 200.0)),
        egui::Event::PointerButton { pos: egui::pos2(300.0, 200.0), button: egui::PointerButton::Primary, pressed: true, modifiers: Default::default() },
    ]);
    frame(&mut h, vec![press]);
    assert!(!h.app.diag.enabled);
    assert!(h.commands.try_recv().is_err(), "diagnostics never send commands");
}

/// v0.1.3 B13 개선: 기기 화면에 "연결 파일 열기…", 끌어 놓은 .nbconnect는 보내지 않고 연다.
#[test]
fn the_devices_page_opens_connection_files_and_drops_are_recognised() {
    let mut h = harness(Page::DEVICES, Look::Light);
    fill(&mut h.app, busy_state());
    let all = strings(&h.render(900.0, 2400.0));
    assert!(all.iter().any(|s| s == "연결 파일 열기…"), "{all:?}");
    assert!(h.commands.try_recv().is_err(), "drawing must not send");
    assert!(super::window::is_connection_file(r"C:\Users\me\Downloads\MacBook 연결.nbconnect"));
    assert!(super::window::is_connection_file("a.NBCONNECT"));
    assert!(!super::window::is_connection_file("보고서.json"));
    h.app.import_connection_file("C:/x.nbconnect".into());
    assert!(matches!(h.commands.try_recv(), Ok((Tag::ImportConnection, Command::ImportConnectionFile { path })) if path == "C:/x.nbconnect"));
}

/// v0.1.3 B13 2차 수리: 가져가기 확인이 케이블로 닿으면 기기 경로가 "케이블"로 보인다(같은 네트워크와 구분).
#[test]
fn a_cable_contact_is_labelled_as_cable() {
    assert_eq!(super::labels::path("Cable Direct"), "케이블(Thunderbolt·USB4)");
    assert_eq!(super::labels::path("Cable Checking"), "케이블 감지 · 확인 중", "케이블만 꽂힌 상태는 연결로 보이지 않는다");
    assert_eq!(super::labels::path("Local Direct"), "같은 네트워크");
}

/// 받기를 꺼 둔 Android의 거절(403)을 "신뢰하지 않음"으로만 단정하지 않는다(v0.1.3 B13 수리).
#[test]
fn a_refusal_names_both_possible_causes() {
    let text = super::labels::message_error("UNTRUSTED_DEVICE");
    assert!(text.contains("받기") && text.contains("신뢰"), "{text}");
}

/// 감사 5.1: 창 크기 한계 — 배율이 높아도 화면 표면이 그래픽 장치의 한계를 넘지 않는다.
#[test]
fn window_size_is_clamped_below_the_surface_limit() {
    use super::window::{clamped_size, max_window_side, MAX_SURFACE_PIXELS, MAX_WINDOW, MIN_WINDOW};
    for scale in [1.0, 1.25, 1.5, 2.0, 3.0] {
        assert!(max_window_side(scale) * scale <= MAX_SURFACE_PIXELS + 0.5, "{scale}");
        assert!(max_window_side(scale) >= MIN_WINDOW[0], "{scale}");
    }
    assert_eq!(max_window_side(1.0), MAX_WINDOW);
    assert_eq!(clamped_size(egui::vec2(900.0, 660.0), 1.5), None);
    // 감사에서 창을 죽인 크기(높이 32,711 물리 픽셀 = 150%에서 논리 21,807).
    let fixed = clamped_size(egui::vec2(700.0 / 1.5, 32_711.0 / 1.5), 1.5).unwrap();
    assert!(fixed.y * 1.5 <= MAX_SURFACE_PIXELS + 0.5 && (fixed.x - 700.0 / 1.5).abs() < 0.01, "{fixed:?}");
}

#[test]
fn page_names_from_the_agent_keep_working_and_quit_closes_the_window() {
    assert_eq!(Page::from_name("devices"), Page::HOME);
    assert_eq!(Page::from_name("dashboard"), Page::HOME);
    assert_eq!(Page::from_name("send"), Page::SEND);
    assert_eq!(Page::from_name("text"), Page::SEND);
    assert_eq!(Page::from_name("history"), Page::ACTIVITY);
    assert_eq!(Page::from_name("settings"), Page::SETTINGS);
    assert_eq!(Page::from_name("release-notes"), Page::ReleaseNotes);
    assert_eq!(Page::from_name("received"), Page::ACTIVITY);
    assert_eq!(Page::from_name("transfers"), Page::ACTIVITY);
    assert_eq!(Page::from_name("trusted-devices"), Page::DEVICES);
    assert_eq!(Page::from_name("quit"), Page::HOME, "'quit' is handled before page lookup");

    // 알림에서 왔다: 그 메시지를 펼치고 본문을 청한다. 필터는 푼다.
    let mut h = harness(Page::HOME, Look::Light);
    h.app.activity_query = "예전 검색어".into();
    h.to_ui.send(ToUi::Focus { page: "activity:m:abc-123".into(), files: vec![] }).unwrap();
    let app = &mut h.app;
    let _ = run(&h.ctx, egui::RawInput::default(), |ui| app.pump(ui.ctx()));
    assert_eq!(h.app.page, Page::ACTIVITY);
    assert!(h.app.open_messages.contains("abc-123") && h.app.activity_query.is_empty() && h.app.highlight.as_deref() == Some("abc-123"));
    assert!(matches!(h.commands.try_recv(), Ok((Tag::MessageView, Command::MessageBody { id })) if id == "abc-123"));

    let mut h = harness(Page::HOME, Look::Light);
    h.to_ui.send(ToUi::Focus { page: "send".into(), files: vec!["C:/a.txt".into()] }).unwrap();
    h.to_ui.send(ToUi::Focus { page: "settings".into(), files: vec![] }).unwrap();
    let app = &mut h.app;
    let _ = run(&h.ctx, egui::RawInput::default(), |ui| app.pump(ui.ctx()));
    assert_eq!((h.app.page, h.app.files.len()), (Page::SETTINGS, 1));
    assert!(matches!(h.commands.try_recv(), Ok((Tag::SettingsGet, Command::SettingsGet))), "opening settings asks the Agent for them");

    h.to_ui.send(ToUi::Focus { page: "quit".into(), files: vec![] }).unwrap();
    let app = &mut h.app;
    let out = run(&h.ctx, egui::RawInput::default(), |ui| app.pump(ui.ctx()));
    let closing = out.viewport_output.values().any(|v| v.commands.iter().any(|c| matches!(c, egui::ViewportCommand::Close)));
    assert!(closing, "a 'quit' focus closes the window");
    assert_eq!(h.app.page, Page::SETTINGS, "'quit' does not navigate");
    // 창은 구독(Subscribe)을 다리가 한 번 보낸다 — 화면 코드는 보내지 않는다.
    assert!(h.commands.try_recv().is_err());
}

/// 감사 2.1·5.3·5.4·5.5: 메뉴는 5개(v0.1.3 B13 수리로 "보내기" 복귀), 이름은 창 크기와 상관없이 같고, 좁은 창에서는 아이콘만 남는다(글자가 음절로 꺾이지 않는다).
#[test]
fn sidebar_has_five_items_and_keeps_only_icons_when_narrow() {
    let mut h = harness(Page::HOME, Look::Light);
    fill(&mut h.app, busy_state());
    let narrow = strings(&h.render(NARROW, 460.0));
    let wide = strings(&h.render(900.0, 660.0));
    assert_eq!(NavItem::ALL.len(), 5);
    assert_eq!(Page::of(NavItem::Send), Page::Send, "the sidebar 'send' opens the send page");
    assert_eq!(Page::of(NavItem::Activity), Page::ACTIVITY);
    for item in NavItem::ALL {
        assert!(wide.iter().any(|s| s == item.label()), "{item:?}: {wide:?}");
    }
    // 좁으면 메뉴 이름을 그리지 않는다 — "활/동"처럼 한 음절씩 꺾인 조각도 없다.
    for piece in ["보내기", "활동", "기기", "보", "활", "동", "설", "정"] {
        assert!(!narrow.iter().any(|s| s == piece), "{piece:?} must not be drawn in the collapsed sidebar: {narrow:?}");
    }
    assert!(narrow.iter().any(|s| s.starts_with('B') || s == "dev"), "short build label: {narrow:?}");
    // 예전의 일곱 메뉴 이름은 메뉴에 없다.
    for old in ["대시보드", "받은 파일", "전송", "기록"] {
        assert!(!wide.iter().any(|s| s == old), "{old}: {wide:?}");
    }
}

/// 화면 글자는 한글·영문과 내장 글꼴에 있는 기호만 쓴다 — 그림 문자나 화살표가 네모로 보이지 않게
/// (내장 글꼴에는 그림 문자가 없고, Windows 한글 글꼴의 기호 범위는 여기서 확인할 수 없다).
#[test]
fn rendered_text_uses_only_hangul_and_glyphs_in_the_bundled_fonts() {
    let bundled = egui::Context::default();
    let _ = run(&bundled, egui::RawInput::default(), |_| {});
    let body = egui::FontId::proportional(14.0);
    let hangul = |c: char| matches!(c as u32, 0xAC00..=0xD7A3 | 0x3130..=0x318F | 0x1100..=0x11FF);
    // 릴리스 노트 본문은 저장소 RELEASES.md 그대로라 여기서 보지 않는다.
    for page in PAGES.into_iter().filter(|p| *p != Page::ReleaseNotes) {
        let mut h = harness(page, Look::Light);
        fill(&mut h.app, busy_state());
        for line in strings(&h.render(900.0, 2000.0)) {
            for c in line.chars().filter(|c| !c.is_whitespace() && !hangul(*c)) {
                assert!(bundled.fonts_mut(|f| f.has_glyph(&body, c)), "{page:?}: {c:?} (U+{:X}) in {line:?} is not in the bundled fonts", c as u32);
            }
        }
    }
}

/// v0.1.3 B10 — 탐색기 "보내기"로 온 파일: 보내기 화면이 받는 기기를 묻고, 기기마다 "…(으)로 보내기"가 있다. 그리는 것만으로는 보내지 않는다.
#[test]
fn send_page_asks_for_the_device_when_files_arrive() {
    let mut h = harness(Page::HOME, Look::Light);
    fill(&mut h.app, busy_state());
    h.app.files.clear();
    h.app.draft.clear();
    let out = h.render(900.0, 9000.0);
    assert_eq!(count(&out, "어느 기기로 보낼까요?"), 0);

    h.to_ui.send(ToUi::Focus { page: "send".into(), files: vec!["C:/a.txt".into(), "C:/사진".into()] }).unwrap();
    let app = &mut h.app;
    let _ = run(&h.ctx, egui::RawInput::default(), |ui| app.pump(ui.ctx()));
    assert_eq!((h.app.page, h.app.files.len()), (Page::SEND, 2));
    for width in WIDTHS {
        let out = h.render(width, 9000.0);
        assert_eq!(count(&out, "어느 기기로 보낼까요?"), 1, "{width}");
        assert!(count(&out, "(으)로 보내기") >= 1, "{width}: each device has its own send button");
        let clipped = clipped_sideways(&out, width);
        assert!(clipped.is_empty(), "{width}: text clipped sideways: {clipped:#?}");
    }
    assert!(h.commands.try_recv().is_err(), "asking must not send anything by itself");

    h.app.files.clear();
    let out = h.render(900.0, 9000.0);
    assert_eq!(count(&out, "(으)로 보내기"), 0, "no per-device send button without files");
}
