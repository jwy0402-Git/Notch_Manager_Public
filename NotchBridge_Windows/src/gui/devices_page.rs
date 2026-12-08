//! 기기(v0.1.3 B8) — 이 PC, 신뢰한 기기, Mac 등록, 같은 네트워크의 기기, IP로 추가(v0.1.3 B3).
//! 기기마다 자기 상태만 보인다. 연결 상태 문장은 창 틀의 상태 줄에 한 번만 있다.

use eframe::egui::{self, Color32, RichText};
use notchbridge_windows::core::{ConnectionState, PairingView, PeerView};
use notchbridge_windows::dashboard;
use notchbridge_windows::ipc::Command;

use super::bridge::Tag;
use super::labels;
use super::shell::View;
use super::theme::Glass;
use super::widgets;
use super::window::{Confirm, Page, WindowApp};

fn is_mac(p: &PeerView) -> bool {
    p.platform.as_deref() == Some("macos") || p.remote_enrolled
}

impl WindowApp {
    pub(super) fn peer_color(&self, v: &View, p: &PeerView) -> Color32 {
        match p.state {
            ConnectionState::Connected => v.t.status.connected,
            ConnectionState::Transferring => v.t.status.transferring,
            ConnectionState::Error | ConnectionState::PolicyBlocked | ConnectionState::Unpaired => v.t.status.failed,
            ConnectionState::Pairing | ConnectionState::Connecting | ConnectionState::Discovering | ConnectionState::Reconnecting => v.t.status.pending,
            ConnectionState::TrustedOffline => v.t.status.ready,
        }
    }

    pub(super) fn devices_page(&mut self, ui: &mut egui::Ui, v: &View) {
        let (state, t) = (v.state, &v.t);
        widgets::title(ui, t, "기기");
        // USB 직접 연결은 맨 위에 둔다(실기 2026-12-08: 아래에 있어 보이지 않았다).
        <WindowApp as super::settings::SettingsUsb>::usb_card(self, ui, v);
        widgets::card(ui, t, Glass::Subtle, |ui| {
            widgets::section(ui, t, "이 PC");
            ui.label(RichText::new(&state.local.alias).strong());
            if !state.local.short_code.is_empty() {
                widgets::meta(ui, t, format!("지문 {} — 다른 기기가 이 PC를 신뢰할 때 화면에 보이는 값과 같아야 합니다.", state.local.short_code));
            }
        });
        let target = state.target.as_ref();
        let is_target = |p: &PeerView| target.is_some_and(|x| x.fingerprint.eq_ignore_ascii_case(&p.fingerprint));
        if let Some(target) = target {
            widgets::section(ui, t, "지정된 Mac");
            match dashboard::provisioned_peer(state) {
                Some(p) => self.peer_card(ui, v, p, true),
                None => widgets::card(ui, t, Glass::Functional, |ui| {
                    ui.label(RichText::new(&target.alias).strong());
                    widgets::meta(ui, t, format!("지문 {} · 아직 등록되지 않았습니다 — 진행 상태는 위 상태 줄과 대시보드에 보입니다.", target.short_code));
                    if ui.button("다시 연결").clicked() {
                        self.request(Tag::Plain, Command::Reconnect);
                    }
                }),
            }
        } else {
            widgets::section(ui, t, "신뢰한 Mac");
            let mut any = false;
            for p in state.peers.iter().filter(|p| is_mac(p)) {
                any = true;
                self.peer_card(ui, v, p, false);
            }
            if !any {
                widgets::meta(ui, t, "아직 없습니다. 아래에서 등록하거나, 같은 네트워크의 기기를 신뢰하세요.");
            }
            self.pairing_card(ui, v);
        }
        // 일반 설치는 위에 Mac을 따로 그렸으므로 여기서는 뺀다. 개인용 설치는 지정 Mac만 뺀다.
        widgets::section(ui, t, "다른 기기(같은 네트워크)");
        let mut any = false;
        for p in state.peers.iter().filter(|p| !is_target(p) && (target.is_some() || !is_mac(p))) {
            any = true;
            self.peer_card(ui, v, p, false);
        }
        if !any {
            widgets::meta(ui, t, "아직 없습니다. 다른 기기(Galaxy 등)의 NotchBridge를 아래에서 신뢰하면 바로 주고받습니다.");
        }
        self.lan_card(ui, v);
        self.add_by_ip_card(ui, v);
        self.connection_file_card(ui, v);
    }

    fn peer_card(&mut self, ui: &mut egui::Ui, v: &View, peer: &PeerView, provisioned: bool) {
        let t = &v.t;
        widgets::card(ui, t, Glass::Functional, |ui| {
            ui.horizontal_wrapped(|ui| {
                ui.label(RichText::new(&peer.alias).strong());
                widgets::chip(ui, self.peer_color(v, peer), labels::connection(peer.state));
                widgets::meta(ui, t, labels::path(&peer.path));
                if peer.remote_enrolled {
                    widgets::meta(ui, t, "원격 등록");
                }
            });
            if let Some(detail) = &peer.detail {
                widgets::meta(ui, t, detail);
            }
            // 케이블은 꽂혀 있는데 이어지지 않은 Galaxy: 아래 "USB 직접 연결" 카드를 가리킨다(꽂힌 것만으로는 통신이 되지 않는다).
            if peer.platform.as_deref() == Some("android") && peer.state == ConnectionState::TrustedOffline && !self.usb.devices.is_empty() {
                ui.label(RichText::new("Galaxy가 USB로 꽂혀 있습니다 — 아래 \"USB 직접 연결(케이블만)\"을 확인해 주세요.").color(t.status.pending));
            }
            // 작업 공간 허용(v0.1.4 B1) — 신뢰와 별개: 켜야 그 기기(태블릿·휴대폰)의 Control Deck이 이 PC의 앱을 열고 단축키를 보낸다.
            if peer.platform.as_deref() == Some("android") && peer.state != ConnectionState::Unpaired {
                ui.horizontal_wrapped(|ui| {
                    let mut allowed = peer.workspace;
                    if ui.checkbox(&mut allowed, "작업 공간 허용").on_hover_text("이 기기가 이 PC의 화면을 받아 보고(터치로 조작), Control Deck으로 앱 열기 · 단축키 · 미디어 키 · 화면 잠금을 실행하고 상태(CPU·메모리 등)를 볼 수 있습니다.").changed() {
                        self.request(Tag::Plain, Command::SetWorkspace { fingerprint: peer.fingerprint.clone(), allowed });
                    }
                    if peer.workspace_requested && !peer.workspace {
                        widgets::chip(ui, t.status.pending, "허용 요청함");
                    }
                    if peer.display_active {
                        widgets::chip(ui, t.status.transferring, "화면 보내는 중");
                        if ui.button("화면 끝내기").clicked() {
                            self.request(Tag::Plain, Command::StopDisplay { fingerprint: peer.fingerprint.clone() });
                        }
                    }
                });
            }
            ui.horizontal_wrapped(|ui| {
                if dashboard::sendable(peer) && ui.add(widgets::primary(t, "파일 보내기…")).clicked() {
                    self.target = Some(peer.fingerprint.clone());
                    self.send_mode = super::window::SendMode::Files;
                    self.go(Page::SEND);
                }
                if provisioned && !dashboard::is_connected(peer) && ui.button("다시 연결").clicked() {
                    self.request(Tag::Plain, Command::Reconnect);
                }
                if dashboard::sendable(peer) && ui.button("텍스트 보내기…").clicked() {
                    self.target = Some(peer.fingerprint.clone());
                    self.send_mode = super::window::SendMode::Text;
                    self.go(Page::SEND);
                }
                // 신뢰 해제는 보내기 옆에 두지 않는다(감사 5.7) — "더 보기" 안에 넣고, 확인 창을 거친다.
                ui.menu_button("더 보기", |ui| {
                    widgets::meta(ui, t, format!("인증서 지문 {}", nb_localsend::identity::short_code(&peer.fingerprint)));
                    if ui.button("지문 전체 복사").clicked() {
                        ui.ctx().copy_text(peer.fingerprint.clone());
                        self.notify("지문을 복사했습니다.", false);
                        ui.close();
                    }
                    if peer.state != ConnectionState::Unpaired && ui.add(widgets::destructive(t, "신뢰 해제…")).clicked() {
                        self.confirm = Some(Confirm::Revoke { fingerprint: peer.fingerprint.clone(), alias: peer.alias.clone() });
                        ui.close();
                    }
                });
            });
        });
    }

    /// 같은 네트워크에서 보이지만 아직 신뢰하지 않은 기기.
    fn lan_card(&mut self, ui: &mut egui::Ui, v: &View) {
        let (state, t) = (v.state, &v.t);
        let target = state.target.as_ref();
        let mut visible = state.lan_devices.iter().filter(|d| !d.trusted && !target.is_some_and(|x| x.fingerprint.eq_ignore_ascii_case(&d.fingerprint))).peekable();
        if visible.peek().is_none() {
            return;
        }
        widgets::card(ui, t, Glass::Functional, |ui| {
            widgets::section(ui, t, "같은 네트워크에서 보이는 기기");
            for d in visible {
                ui.horizontal_wrapped(|ui| {
                    ui.label(RichText::new(&d.alias).strong());
                    widgets::meta(ui, t, format!("{} · 지문 {}", d.address, d.short_code));
                    if d.revoked {
                        ui.label(RichText::new("신뢰 해제됨").color(t.status.failed));
                    }
                    if widgets::action(ui, "신뢰…").clicked() {
                        self.confirm = Some(Confirm::TrustLan { fingerprint: d.fingerprint.clone(), alias: d.alias.clone(), short_code: d.short_code.clone() });
                    }
                });
            }
        });
    }

    /// Mac이 만든 연결 파일로 입력 없이 등록(v0.1.3 B13 — 이전 "개인용 설치"를 설치 파일 없이).
    fn connection_file_card(&mut self, ui: &mut egui::Ui, v: &View) {
        let t = &v.t;
        widgets::card(ui, t, Glass::Functional, |ui| {
            widgets::section(ui, t, "Mac 연결 파일 — 입력 없이 등록");
            if ui.button("연결 파일 열기…").on_hover_text("Mac의 NotchManager › 파일 트레이 › 기기 › '연결 파일 만들기…'로 만든 파일").clicked() {
                self.open_connection_file();
            }
            widgets::meta(ui, t, "Mac에서 만든 .nbconnect 파일을 고르거나 이 창에 끌어 놓으세요. NotchBridge가 다시 시작되고 그 Mac에 등록을 요청합니다 — Mac에서 확인 코드가 같을 때 승인하세요. 파일은 72시간 동안 PC 한 대에만 쓸 수 있습니다.");
        });
    }

    pub(super) fn open_connection_file(&mut self) {
        let picked = rfd::FileDialog::new().set_title("Mac 연결 파일").add_filter("NotchBridge 연결 파일", &["nbconnect", "json"]).pick_file();
        if let Some(path) = picked {
            self.import_connection_file(path.display().to_string());
        }
    }

    pub(super) fn import_connection_file(&mut self, path: String) {
        self.request(Tag::ImportConnection, Command::ImportConnectionFile { path });
    }

    fn add_by_ip_card(&mut self, ui: &mut egui::Ui, v: &View) {
        let t = &v.t;
        widgets::card(ui, t, Glass::Functional, |ui| {
            widgets::section(ui, t, "IP로 추가 — 자동으로 보이지 않을 때(회사 PC·핫스팟)");
            ui.horizontal_wrapped(|ui| {
                let host = widgets::field_width(ui, 200.0);
                ui.add(egui::TextEdit::singleline(&mut self.add_host).hint_text(widgets::hint(t, "기기 IP 예: 192.168.43.1")).desired_width(host));
                ui.add(egui::TextEdit::singleline(&mut self.add_port).desired_width(72.0));
                let port = self.add_port.trim().parse::<u16>().ok();
                if ui.add_enabled(!self.add_host.trim().is_empty() && port.is_some(), egui::Button::new("찾기")).clicked() {
                    self.request(Tag::AddDevice, Command::AddDevice { host: self.add_host.trim().to_string(), port: port.unwrap_or(nb_localsend::dto::DEFAULT_PORT) });
                }
            });
            widgets::meta(ui, t, "상대 기기의 NotchBridge 화면(기기 정보)에 보이는 IP 주소를 넣습니다. 찾으면 그 기기의 실제 인증서 지문을 보여 주고, 확인한 뒤에만 신뢰합니다.");
        });
    }

    fn pairing_card(&mut self, ui: &mut egui::Ui, v: &View) {
        let (state, t) = (v.state, &v.t);
        let level = if matches!(state.pairing, PairingView::Idle) { Glass::Functional } else { Glass::Active };
        widgets::card(ui, t, level, |ui| {
            widgets::section(ui, t, "Mac 등록(다른 네트워크에서도 연결)");
            if !state.remote_configured {
                widgets::note(ui, t, "원격 서버가 설정되지 않았습니다. '설정'에서 서버 주소를 넣으면 등록 코드로 Mac을 등록할 수 있습니다.");
                if ui.button("설정 열기").clicked() {
                    self.go(Page::SETTINGS);
                }
                return;
            }
            match &state.pairing {
                PairingView::Idle => {
                    widgets::note(ui, t, "Mac 파일 트레이 › 기기 › 다른 네트워크에서 '등록 코드 만들기'를 눌러 받은 코드를 아래에 입력하거나, 여기서 코드를 만들어 Mac의 '코드 입력' 칸에 넣습니다.");
                    if ui.button("이 PC에서 코드 만들기").clicked() {
                        self.request(Tag::Plain, Command::PairStart);
                    }
                    ui.horizontal_wrapped(|ui| {
                        let width = widgets::field_width(ui, 240.0);
                        ui.add(egui::TextEdit::singleline(&mut self.join_code).hint_text("Mac에서 받은 코드 (예: 37-1234-5678)").desired_width(width));
                        if ui.add_enabled(self.join_code.trim().len() >= 6, egui::Button::new("코드로 등록")).clicked() {
                            self.request(Tag::Plain, Command::PairJoin { code: self.join_code.trim().to_string() });
                            self.join_code.clear();
                        }
                    });
                }
                PairingView::ShowCode { code, expires_in } => {
                    widgets::note(ui, t, "Mac에서 이 코드를 입력하세요(한 번만 쓸 수 있습니다):");
                    widgets::code(ui, t, code);
                    widgets::meta(ui, t, format!("{}분 안에 입력", expires_in.div_ceil(60).max(1)));
                    self.pair_cancel(ui);
                }
                PairingView::Waiting => {
                    widgets::busy(ui, "상대 기기를 기다리는 중…");
                    self.pair_cancel(ui);
                }
                PairingView::Verify { peer_alias, peer_platform, peer_short_code, sas } => {
                    ui.label(RichText::new(format!("{peer_alias} ({peer_platform}, 지문 {peer_short_code})")).strong());
                    widgets::note(ui, t, "두 화면의 확인 코드가 같을 때만 승인하세요:");
                    widgets::code(ui, t, sas);
                    ui.horizontal_wrapped(|ui| {
                        if ui.add(widgets::primary(t, "같습니다 · 승인")).clicked() {
                            self.request(Tag::Plain, Command::PairDecide { accept: true });
                        }
                        if ui.button("다릅니다 · 거절").clicked() {
                            self.request(Tag::Plain, Command::PairDecide { accept: false });
                        }
                    });
                }
                PairingView::Done { peer_alias } => {
                    widgets::chip(ui, t.status.completed, format!("{peer_alias} 등록 완료 — 이제 다른 네트워크에서도 자동으로 연결됩니다."));
                    if ui.button("확인").clicked() {
                        self.request(Tag::Plain, Command::PairCancel);
                    }
                }
                PairingView::Failed { reason } => {
                    widgets::chip(ui, t.status.failed, format!("등록 실패: {reason}"));
                    if ui.button("다시").clicked() {
                        self.request(Tag::Plain, Command::PairCancel);
                    }
                }
            }
        });
    }

    fn pair_cancel(&mut self, ui: &mut egui::Ui) {
        if ui.button("취소").clicked() {
            self.request(Tag::Plain, Command::PairCancel);
        }
    }
}
