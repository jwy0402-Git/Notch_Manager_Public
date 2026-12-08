//! 대시보드(v0.1.3 B8, 지시서 §7.3) — 기본 대상, 보내기, 수신 상태, 다른 신뢰 기기, 승인 대기·진행 중 전송.
//! 연결 상태 문장은 창 틀의 상태 줄이 그린다 — 여기서 되풀이하지 않는다.

use eframe::egui::{self, RichText};
use notchbridge_windows::dashboard::{self, ReceiverState};
use notchbridge_windows::enroll::EnrollView;
use notchbridge_windows::ipc::Command;

use super::bridge::Tag;
use super::labels;
use super::shell::View;
use super::theme::Glass;
use super::widgets;
use super::window::{Page, WindowApp};

/// 이 너비부터 수신 상태와 다른 기기를 나란히 놓는다.
const TWO_COLUMNS_FROM: f32 = 560.0;
/// 홈에 보일 최근 활동 수.
const RECENT_ON_HOME: usize = 5;

impl WindowApp {
    /// 홈(v0.1.3 B11, 감사 2.1~2.3): 기본 대상과 보내기 세 가지, 받기 상태, 지금 진행 중인 것, 최근 활동.
    pub(super) fn home_page(&mut self, ui: &mut egui::Ui, v: &View) {
        let t = &v.t;
        widgets::title(ui, t, "홈");
        self.target_card(ui, v);
        if ui.available_width() >= TWO_COLUMNS_FROM {
            ui.columns(2, |columns| {
                self.receiver_card(&mut columns[0], v);
                self.other_devices_card(&mut columns[1], v);
            });
        } else {
            self.receiver_card(ui, v);
            self.other_devices_card(ui, v);
        }
        // 진행 중·대기가 있으면 맨 위에, 없으면 최근 끝난 것(감사 2.3 — 아래 절반을 비워 두지 않는다).
        let active: Vec<&notchbridge_windows::activity::ActivityItem> = v.items.iter().filter(|i| i.active).collect();
        if !active.is_empty() {
            widgets::section(ui, t, format!("진행 중 · 대기 ({})", active.len()));
            for item in active {
                self.activity_row(ui, v, item, false);
            }
        }
        let recent: Vec<&notchbridge_windows::activity::ActivityItem> = v.items.iter().filter(|i| !i.active).take(RECENT_ON_HOME).collect();
        widgets::section(ui, t, "최근 활동");
        if recent.is_empty() {
            widgets::meta(ui, t, "아직 주고받은 것이 없습니다.");
        }
        for item in recent {
            self.activity_row(ui, v, item, false);
        }
        if v.items.iter().filter(|i| !i.active).count() > RECENT_ON_HOME && widgets::action(ui, "활동 모두 보기").clicked() {
            self.go(Page::ACTIVITY);
        }
    }

    /// 파일·폴더를 골라 보낼 목록에 넣고 보내기 화면으로 간다(받는 기기는 거기서 확인한다).
    pub(super) fn pick_and_queue(&mut self, folders: bool, target: Option<String>) {
        let picked = if folders { rfd::FileDialog::new().set_title("보낼 폴더").pick_folders() } else { rfd::FileDialog::new().set_title("보낼 파일").pick_files() };
        let Some(picked) = picked else { return };
        self.add_files(picked.into_iter().map(|p| p.display().to_string()));
        if target.is_some() {
            self.target = target;
        }
        self.send_mode = super::window::SendMode::Files;
        self.go(Page::SEND);
    }

    fn target_card(&mut self, ui: &mut egui::Ui, v: &View) {
        let (state, t) = (v.state, &v.t);
        let default = dashboard::default_target(state);
        let any_sendable = state.peers.iter().any(dashboard::sendable);
        let connected = default.filter(|p| dashboard::is_connected(p));
        widgets::card(ui, t, if connected.is_some() { Glass::Active } else { Glass::Functional }, |ui| {
            widgets::section(ui, t, "기본 대상");
            match (&state.target, default) {
                (Some(target), _) => {
                    ui.label(RichText::new(&target.alias).size(18.0).strong());
                    widgets::meta(ui, t, format!("지정된 Mac · 지문 {}", target.short_code));
                }
                (None, Some(p)) => {
                    ui.label(RichText::new(&p.alias).size(18.0).strong());
                }
                (None, None) if any_sendable => widgets::note(ui, t, "신뢰한 기기가 여럿입니다 — 받는 기기는 보낼 때 고릅니다."),
                (None, None) => widgets::note(ui, t, "아직 신뢰한 기기가 없습니다. '기기'에서 Mac을 등록하거나 같은 네트워크의 기기를 신뢰하세요."),
            }
            if let Some(p) = connected {
                // 경로는 상태가 아니다 — 색 없는 칩(감사 2.2·4.1). 연결 상태는 맨 위 상태 줄이 말한다.
                widgets::plain_chip(ui, t, labels::path(&p.path));
            }
            if let EnrollView::AwaitingMac { sas, .. } = &state.enrollment {
                widgets::code(ui, t, sas);
                widgets::note(ui, t, "Mac 화면에 같은 확인 코드가 보이면 Mac의 NotchManager 기기 팝오버에서 승인하세요.");
            }
            let target = default.map(|p| p.fingerprint.clone());
            ui.horizontal_wrapped(|ui| {
                if ui.add_enabled(any_sendable, widgets::primary(t, "파일 보내기…")).clicked() {
                    self.pick_and_queue(false, target.clone());
                }
                if ui.add_enabled(any_sendable, egui::Button::new("폴더 보내기…")).clicked() {
                    self.pick_and_queue(true, target.clone());
                }
                if ui.add_enabled(any_sendable, egui::Button::new("텍스트 보내기…")).on_hover_text("글(보고서·로그·코드)을 원문 그대로 보냅니다").clicked() {
                    if target.is_some() {
                        self.target = target.clone();
                    }
                    self.send_mode = super::window::SendMode::Text;
                    self.go(Page::SEND);
                }
                if state.target.is_some() && connected.is_none() && ui.button("다시 연결").clicked() {
                    self.request(Tag::Plain, Command::Reconnect);
                }
                if !any_sendable && ui.button("기기 관리").clicked() {
                    self.go(Page::DEVICES);
                }
            });
            if let Some(other) = &state.provisioning_conflict {
                ui.label(RichText::new(format!("다른 Mac({other})용 설치 파일은 적용하지 않았습니다 — 지정된 Mac은 그대로입니다.")).color(t.status.pending));
            }
        });
    }

    pub(super) fn receiver_card(&mut self, ui: &mut egui::Ui, v: &View) {
        let t = &v.t;
        let receiver = dashboard::receiver_state(v.state, self.connected);
        widgets::card(ui, t, Glass::Functional, |ui| {
            widgets::section(ui, t, "받기");
            widgets::chip(ui, t.tone(receiver.tone()), receiver.label());
            if receiver == ReceiverState::Off {
                widgets::note(ui, t, "수신 포트를 열지 못했습니다 — '설정'의 자가 진단을 실행해 보세요.");
            }
            if !v.state.local.receive_dir.is_empty() {
                widgets::meta(ui, t, format!("받는 폴더 {}", v.state.local.receive_dir));
            }
            if ui.button("받은 파일 폴더 열기").clicked() {
                self.request(Tag::Plain, Command::OpenReceiveFolder);
            }
        });
    }

    fn other_devices_card(&mut self, ui: &mut egui::Ui, v: &View) {
        let (state, t) = (v.state, &v.t);
        let default = dashboard::default_target(state).map(|p| p.fingerprint.as_str());
        let target = state.target.as_ref().map(|x| x.fingerprint.as_str());
        let is_main = |fp: &str| default.is_some_and(|d| d == fp) || target.is_some_and(|x| x.eq_ignore_ascii_case(fp));
        widgets::card(ui, t, Glass::Functional, |ui| {
            widgets::section(ui, t, "다른 신뢰 기기");
            let mut any = false;
            for p in state.peers.iter().filter(|p| dashboard::sendable(p) && !is_main(&p.fingerprint)) {
                any = true;
                ui.horizontal_wrapped(|ui| {
                    ui.label(RichText::new(&p.alias).strong());
                    widgets::chip(ui, self.peer_color(v, p), labels::connection(p.state));
                    if widgets::action(ui, "보내기").clicked() {
                        self.target = Some(p.fingerprint.clone());
                        self.go(Page::SEND);
                    }
                });
            }
            if !any {
                widgets::meta(ui, t, "없습니다 — 다른 기기는 '기기'에서 신뢰합니다.");
            }
            if ui.button("기기 관리").clicked() {
                self.go(Page::DEVICES);
            }
        });
    }
}
