//! 보내기 작업 공간(v0.1.3 B8) — 받는 기기를 카드로 고르고, 파일·폴더를 모아 보낸다. 전송은 기존 엔진(`Command::Send`)이 한다.

use eframe::egui::{self, RichText};
use notchbridge_windows::core::PeerView;
use notchbridge_windows::dashboard;
use notchbridge_windows::ipc::Command;

use super::bridge::Tag;
use super::labels;
use super::shell::View;
use super::theme::Glass;
use super::widgets;
use super::window::{Page, SendMode, WindowApp};
use notchbridge_windows::view::human_bytes;

impl WindowApp {
    /// 보내기(v0.1.3 B11): 파일·폴더 또는 텍스트. 받는 기기는 이 화면에서 고른다.
    pub(super) fn send_page(&mut self, ui: &mut egui::Ui, v: &View) {
        let (state, t) = (v.state, &v.t);
        widgets::title(ui, t, "보내기");
        ui.horizontal_wrapped(|ui| {
            ui.selectable_value(&mut self.send_mode, SendMode::Files, "파일·폴더");
            ui.selectable_value(&mut self.send_mode, SendMode::Text, "텍스트");
        });
        let peers: Vec<&PeerView> = state.peers.iter().filter(|p| dashboard::sendable(p)).collect();
        if peers.is_empty() {
            widgets::card(ui, t, Glass::Functional, |ui| {
                widgets::note(ui, t, "보낼 수 있는 기기가 없습니다 — '기기'에서 먼저 등록하거나 신뢰하세요.");
                if ui.button("기기 관리").clicked() {
                    self.go(Page::DEVICES);
                }
            });
            return;
        }
        // 개인용 설치는 지정 Mac이 기본 대상, 아니면 하나뿐일 때 그 기기.
        let default = dashboard::default_target(state).map(|p| p.fingerprint.as_str());
        if self.target.as_ref().is_none_or(|x| !peers.iter().any(|p| &p.fingerprint == x)) {
            self.target = default.map(str::to_string);
        }
        let asking = match self.send_mode {
            SendMode::Files => !self.files.is_empty(),
            SendMode::Text => !self.draft.is_empty(),
        };
        let mut send_to = None;
        if let [only] = peers.as_slice() {
            // 받는 기기가 하나뿐이면 한 줄로(감사 5.8).
            self.target = Some(only.fingerprint.clone());
            ui.horizontal_wrapped(|ui| {
                widgets::section(ui, t, "받는 기기");
                ui.label(RichText::new(&only.alias).strong());
                widgets::chip(ui, self.peer_color(v, only), labels::connection(only.state));
            });
        } else {
            widgets::section(ui, t, if asking { "어느 기기로 보낼까요?" } else { "받는 기기" });
            for p in &peers {
                let selected = self.target.as_ref() == Some(&p.fingerprint);
                widgets::card(ui, t, if selected { Glass::Active } else { Glass::Functional }, |ui| {
                    ui.horizontal_wrapped(|ui| {
                        if ui.radio(selected, RichText::new(&p.alias).strong()).clicked() {
                            self.target = Some(p.fingerprint.clone());
                        }
                        widgets::chip(ui, self.peer_color(v, p), labels::connection(p.state));
                        widgets::meta(ui, t, if default == Some(p.fingerprint.as_str()) { "기본 대상" } else { labels::path(&p.path) });
                        if asking && widgets::action(ui, format!("{}(으)로 보내기", p.alias)).on_hover_text("이 기기로 바로 보냅니다").clicked() {
                            send_to = Some(p.fingerprint.clone());
                        }
                    });
                });
            }
        }
        match self.send_mode {
            SendMode::Files => self.send_files(ui, v, send_to),
            SendMode::Text => self.send_text(ui, v, send_to),
        }
    }

    /// 텍스트 보내기: 붙여넣거나 써서 보낸다. 본문은 다듬지 않는다(앞뒤 공백·빈 줄·탭·줄바꿈 그대로).
    /// Ctrl+Enter로 보낸다. 한글 조합 입력은 egui의 IME 입력을 그대로 쓴다.
    fn send_text(&mut self, ui: &mut egui::Ui, v: &View, send_to: Option<String>) {
        let t = &v.t;
        let limit = nb_localsend::message::MAX_TEXT_BYTES;
        let bytes = self.draft.len();
        let too_large = bytes > limit;
        widgets::section(ui, t, "보낼 텍스트");
        widgets::card(ui, t, Glass::Functional, |ui| {
            ui.horizontal_wrapped(|ui| {
                if widgets::action(ui, "붙여넣기").on_hover_text("클립보드의 글을 커서 자리에 넣습니다(Ctrl+V와 같음 — 누를 때만 클립보드를 읽습니다)").clicked() {
                    ui.ctx().send_viewport_cmd(egui::ViewportCommand::RequestPaste);
                    ui.memory_mut(|m| m.request_focus(egui::Id::unique("notchbridge-draft")));
                }
                if !self.draft.is_empty() && widgets::action(ui, "지우기").clicked() {
                    self.draft.clear();
                }
            });
            egui::ScrollArea::vertical().id_salt("draft-scroll").max_height(300.0).auto_shrink([false, true]).show(ui, |ui| {
                ui.add(
                    egui::TextEdit::multiline(&mut self.draft)
                        .id(egui::Id::unique("notchbridge-draft"))
                        .font(egui::TextStyle::Monospace)
                        .hint_text("보고서·로그·코드를 붙여넣거나 여기에 씁니다. 줄바꿈·들여쓰기·공백을 그대로 보냅니다.")
                        .desired_width(f32::INFINITY)
                        .desired_rows(8)
                        .lock_focus(true),
                );
            });
            let count = format!("{} / {} · {}줄", human_bytes(bytes as u64), human_bytes(limit as u64), self.draft.lines().count());
            if too_large {
                ui.label(RichText::new(format!("{count} — 1 MB를 넘어 보낼 수 없습니다. 자르지 않고 보내려면 파일로 저장해 '파일·폴더'로 보내세요.")).color(t.status.failed));
            } else {
                widgets::meta(ui, t, count);
            }
        });
        let ready = !self.draft.is_empty() && !too_large && self.target.is_some();
        let shortcut = ui.input_mut(|i| i.consume_key(egui::Modifiers::COMMAND, egui::Key::Enter));
        let clicked = ui.add_enabled(ready, send_button(t, ready, "텍스트 보내기 (Ctrl+Enter)")).clicked();
        let target = send_to.or_else(|| ((clicked || shortcut) && ready).then(|| self.target.clone()).flatten());
        if let Some(fingerprint) = target.filter(|_| !self.draft.is_empty() && !too_large) {
            self.target = Some(fingerprint.clone());
            self.request(Tag::SendText, Command::SendText { fingerprint, text: self.draft.clone(), title: None });
        }
        if self.target.is_none() {
            widgets::meta(ui, t, "받는 기기를 고르세요.");
        }
    }

    fn send_files(&mut self, ui: &mut egui::Ui, v: &View, send_to: Option<String>) {
        let t = &v.t;
        if let Some(fingerprint) = send_to {
            self.target = Some(fingerprint.clone());
            self.request(Tag::Send, Command::Send { fingerprint: Some(fingerprint), paths: self.files.clone() });
        }
        widgets::section(ui, t, format!("보낼 항목 ({})", self.files.len()));
        widgets::card(ui, t, Glass::Functional, |ui| {
            if self.files.is_empty() {
                widgets::drop_zone(ui, t, "파일·폴더를 여기에 끌어다 놓으세요");
            }
            ui.horizontal_wrapped(|ui| {
                if ui.button("파일 추가…").clicked()
                    && let Some(picked) = rfd::FileDialog::new().set_title("보낼 파일").pick_files()
                {
                    self.add_files(picked.into_iter().map(|p| p.display().to_string()));
                }
                if ui.button("폴더 추가…").clicked()
                    && let Some(picked) = rfd::FileDialog::new().set_title("보낼 폴더").pick_folders()
                {
                    self.add_files(picked.into_iter().map(|p| p.display().to_string()));
                }
                if !self.files.is_empty() && ui.button("목록 비우기").clicked() {
                    self.files.clear();
                }
            });
            widgets::meta(ui, t, "원본은 지우지 않습니다(복사). 폴더는 상대가 지원하면 구조를 유지합니다. 탐색기의 오른쪽 클릭 › 보내기 › NotchBridge로 보내기도 이 화면을 엽니다.");
            let mut remove = None;
            for (i, f) in self.files.iter().enumerate() {
                ui.horizontal(|ui| {
                    if widgets::action(ui, "빼기").on_hover_text("보낼 목록에서 뺍니다(파일은 그대로)").clicked() {
                        remove = Some(i);
                    }
                    ui.add(egui::Label::new(f).truncate());
                });
            }
            if let Some(i) = remove {
                self.files.remove(i);
            }
        });
        let ready = !self.files.is_empty() && self.target.is_some();
        if ui.add_enabled(ready, send_button(t, ready, format!("보내기 ({}개)", self.files.len()))).clicked() {
            self.request(Tag::Send, Command::Send { fingerprint: self.target.clone(), paths: self.files.clone() });
        }
        if self.target.is_none() {
            widgets::meta(ui, t, "받는 기기를 고르세요.");
        }
    }
}

/// 보내기 버튼 — 꺼져 있어도 글자를 읽을 수 있어야 한다(감사 5.8: 꺼진 버튼 대비 1.8:1). 꺼진 상태는 채우지 않은 테두리 버튼으로 그린다.
fn send_button<'a>(t: &super::theme::Tokens, enabled: bool, text: impl Into<String>) -> egui::Button<'a> {
    if enabled {
        widgets::primary(t, text)
    } else {
        egui::Button::new(RichText::new(text.into()).color(t.text.secondary)).fill(egui::Color32::TRANSPARENT).stroke(egui::Stroke::new(1.0, t.border.subtle))
    }
}
