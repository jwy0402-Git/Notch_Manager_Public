//! 설정 화면 — Agent의 설정을 읽어 고치고 저장한다. 접근 키는 다시 보여 주지 않는다(입력하면 바꾼다).

use eframe::egui::{self, RichText};
use notchbridge_windows::dashboard;
use notchbridge_windows::ipc::Command;

use super::bridge::Tag;
use super::shell::View;
use super::theme::Glass;
use super::widgets;
use super::window::WindowApp;

/// 입력 칸 최대 너비.
const FIELD: f32 = 340.0;

impl WindowApp {
    pub(super) fn settings_page(&mut self, ui: &mut egui::Ui, v: &View) {
        let t = &v.t;
        widgets::title(ui, t, "설정");
        if self.restart_needed {
            widgets::card(ui, t, Glass::Active, |ui| {
                ui.label("바꾼 설정 일부(이름·원격 서버)는 Agent를 다시 시작해야 반영됩니다.");
                if ui.button("지금 다시 시작").clicked() {
                    self.restart_needed = false;
                    self.request(Tag::Plain, Command::Restart);
                }
            });
        }
        match self.form.as_mut() {
            None => {
                widgets::busy(ui, "설정을 읽는 중…");
            }
            Some(form) => {
                // 이름표를 입력 칸 위에 쌓는다 — 좁은 창에서도 넘치지 않는다.
                widgets::card(ui, t, Glass::Functional, |ui| {
                    widgets::section(ui, t, "이 PC");
                    widgets::meta(ui, t, "이 PC 이름");
                    let width = widgets::field_width(ui, FIELD);
                    ui.add(egui::TextEdit::singleline(&mut form.settings.alias).desired_width(width));
                    widgets::meta(ui, t, "받는 폴더");
                    let current = form.settings.receive_dir.as_ref().map(|p| p.display().to_string()).unwrap_or_else(|| "기본값(다운로드\\NotchBridge)".into());
                    ui.label(current);
                    ui.horizontal_wrapped(|ui| {
                        if ui.button("바꾸기…").clicked()
                            && let Some(dir) = rfd::FileDialog::new().set_title("받은 파일을 둘 폴더").pick_folder()
                        {
                            form.settings.receive_dir = Some(dir);
                        }
                        if form.settings.receive_dir.is_some() && ui.button("기본값").clicked() {
                            form.settings.receive_dir = None;
                        }
                    });
                    ui.checkbox(&mut form.settings.auto_accept_trusted, "신뢰한 기기에서 온 파일은 묻지 않고 받기");
                    ui.checkbox(&mut form.autostart, "Windows에 로그인할 때 트레이에서 시작");
                    ui.checkbox(&mut form.settings.notifications, "Windows 알림 — 받기 완료·실패, 텍스트 도착, 받기 요청").on_hover_text("창을 닫아 둔 동안 일어난 일을 알립니다. 텍스트의 내용은 알림에 보이지 않습니다.");
                });
                widgets::card(ui, t, Glass::Functional, |ui| {
                    widgets::section(ui, t, "원격 연결");
                    ui.checkbox(&mut form.settings.remote_enabled, "다른 네트워크의 기기와도 연결(원격 서버 사용)");
                    // 켜져 있는데 주소가 없으면 동작하지 않는다 — 그 자리에서 알린다(감사 5.6).
                    if form.settings.remote_enabled && form.server_url.trim().is_empty() {
                        widgets::level_mark(ui, t, notchbridge_windows::activity::Level::Action, "서버 주소가 필요합니다 — 주소가 없으면 원격 연결은 동작하지 않습니다(같은 네트워크는 그대로 됩니다).");
                    }
                    let width = widgets::field_width(ui, FIELD);
                    widgets::meta(ui, t, "원격 서버 주소");
                    ui.add(egui::TextEdit::singleline(&mut form.server_url).hint_text(widgets::hint(t, "예: wss://서버/v1/signal")).desired_width(width));
                    widgets::meta(ui, t, "서버 접근 키");
                    ui.add(egui::TextEdit::singleline(&mut form.access_key).password(true).hint_text(widgets::hint(t, if form.access_key_set { "설정됨 — 바꿀 때만 입력" } else { "서버 운영자가 준 키" })).desired_width(width));
                    // 대부분의 사용자에게 필요 없는 항목은 접어 둔다.
                    egui::CollapsingHeader::new("고급").id_salt("settings-advanced").show(ui, |ui| {
                        widgets::meta(ui, t, "서버 인증서 SHA-256");
                        ui.add(egui::TextEdit::singleline(&mut form.cert_pin).hint_text(widgets::hint(t, "자체 서명 인증서일 때만(선택)")).desired_width(width));
                        ui.checkbox(&mut form.settings.force_relay, "원격은 중계(TURN)만 사용 — 문제 확인용");
                    });
                });
                widgets::meta(ui, t, "바꾼 내용이 있으면 창 아래에 '저장 · 되돌리기'가 나타납니다.");
            }
        }
        self.diagnostics(ui, v);
    }

    /// 설정 양식의 내용(견주기용) — 읽어 온 때와 다르면 바뀐 것이다.
    pub(super) fn form_key(form: &super::window::SettingsForm) -> String {
        format!("{}|{:?}|{}|{}|{}|{}|{}|{}|{}|{}", form.settings.alias, form.settings.receive_dir, form.settings.auto_accept_trusted, form.autostart, form.settings.notifications,
            form.settings.remote_enabled, form.server_url, form.cert_pin, form.access_key, form.settings.force_relay)
    }

    /// 저장하지 않은 변경이 있는가(감사 5.6).
    pub(super) fn settings_dirty(&self) -> bool {
        match (&self.form, &self.form_saved) {
            (Some(form), Some(saved)) => &Self::form_key(form) != saved,
            _ => false,
        }
    }

    pub(super) fn revert_settings(&mut self) {
        self.form = None;
        self.form_saved = None;
        self.request(Tag::SettingsGet, Command::SettingsGet);
    }

    pub(super) fn save_settings(&mut self) {
        let Some(form) = self.form.as_ref() else { return };
        let mut settings = form.settings.clone();
        let trimmed = |s: &str| Some(s.trim().to_string()).filter(|s| !s.is_empty());
        settings.server_url = trimmed(&form.server_url);
        settings.server_cert_sha256 = trimmed(&form.cert_pin).map(|s| s.replace(':', "").to_ascii_uppercase());
        settings.alias = settings.alias.trim().to_string();
        if settings.alias.is_empty() {
            self.notify("이 PC 이름을 비울 수 없습니다.", true);
            return;
        }
        if let Some(url) = &settings.server_url
            && let Err(e) = nb_remote::signal::validate_url(url)
        {
            self.notify(format!("서버 주소가 올바르지 않습니다: {e}"), true);
            return;
        }
        let access_key = trimmed(&form.access_key);
        settings.auto_start = form.autostart;
        let autostart = Some(form.autostart);
        self.request(Tag::SettingsSet, Command::SettingsSet { settings: Box::new(settings), access_key, autostart });
    }

    /// 확장 모니터(v0.1.4 B1) — 가상 디스플레이 드라이버의 선택 설치. 없어도 PC 화면을 그대로 비출 수 있다.
    fn extended_monitor(&mut self, ui: &mut egui::Ui, v: &View) {
        let t = &v.t;
        self.vdd.refresh();
        widgets::card(ui, t, Glass::Functional, |ui| {
            widgets::section(ui, t, "태블릿을 확장 모니터로");
            widgets::meta(ui, t, "태블릿의 NotchBridge › 작업 공간에서 이 PC의 화면을 받아 봅니다. 가상 모니터가 있으면 그 모니터를(확장), 없으면 주 모니터를 그대로 보냅니다.");
            ui.label(notchbridge_windows::vdd::state_label(self.vdd.state, self.vdd.monitor));
            widgets::meta(ui, t, format!("Windows가 보는 모니터: {}", self.vdd.monitors));
            let busy = self.vdd.busy();
            ui.horizontal_wrapped(|ui| {
                if !self.vdd.installed {
                    let bundled = notchbridge_windows::vdd::bundled_dir().is_some();
                    if ui.add_enabled(bundled && !busy, widgets::primary(t, "확장 모니터 드라이버 설치…")).clicked() {
                        self.vdd.start("install");
                    }
                    if !bundled {
                        widgets::meta(ui, t, "설치 파일에 드라이버가 들어 있지 않습니다.");
                    }
                } else {
                    if ui.add_enabled(!busy, egui::Button::new("드라이버 제거…")).clicked() {
                        self.vdd.start("remove");
                    }
                    // 가상 모니터가 안 보일 때: 들어 있는 드라이버로 바꿔 설치한다(앱을 업데이트하면 드라이버 판이 바뀔 수 있다).
                    if !self.vdd.monitor && ui.add_enabled(!busy, widgets::primary(t, "드라이버 다시 설치…")).on_hover_text("지금 드라이버를 지우고 이 앱에 들어 있는 판으로 다시 설치합니다.").clicked() {
                        self.vdd.start("reinstall");
                    }
                    // 가상 모니터가 안 보일 때만: 드라이버 기록을 켜고 장치를 다시 시작해 원인을 vdd.log에 모은다.
                    if !self.vdd.monitor && ui.add_enabled(!busy, egui::Button::new("드라이버 진단…")).on_hover_text("관리자 권한으로 드라이버를 다시 시작하고, 상태와 드라이버 기록을 로그 폴더의 vdd.log에 모읍니다.").clicked() {
                        self.vdd.start("diagnose");
                    }
                }
                if busy {
                    ui.spinner();
                    widgets::meta(ui, t, "Windows의 관리자 권한·게시자 확인 창에 답해 주세요.");
                }
            });
            if let Some(result) = self.vdd.result() {
                ui.label(result);
            }
            widgets::meta(ui, t, "드라이버는 NotchBridge가 만든 것이 아닙니다: Virtual Display Driver(MIT, 게시자 SignPath Foundation). 설치는 관리자 권한이 필요하고 Windows가 게시자를 한 번 묻습니다. 설치하면 태블릿을 쓰지 않을 때도 모니터가 하나 더 있는 것으로 보입니다 — 쓰지 않으면 제거하거나 Windows 설정 › 디스플레이에서 끌 수 있습니다. 해상도는 Windows 설정에서 고릅니다(기본 1920×1200, 높을수록 PC가 바빠집니다).");
        });
    }

    /// 문제 해결과 진단 정보(포트·전체 지문·데이터 폴더) — 가장 낮은 강조로, 설정 화면 맨 아래에만 둔다.
    fn diagnostics(&mut self, ui: &mut egui::Ui, v: &View) {
        self.extended_monitor(ui, v);
        let (local, t) = (&v.state.local, &v.t);
        widgets::card(ui, t, Glass::Functional, |ui| {
            widgets::section(ui, t, "문제 해결");
            ui.horizontal_wrapped(|ui| {
                if ui.button("자가 진단").clicked() {
                    self.run_selftest();
                }
                if ui.button("로그 폴더 열기").clicked() {
                    notchbridge_windows::platform::open_folder(&self.dir.join("logs"));
                }
            });
            // v0.1.3 B13 진단: 버튼 위치와 누르는 자리가 어긋나 보일 때(간헐 — 원인 조사 중).
            widgets::meta(ui, t, "버튼 위에서는 반응이 없고 그 아래에서 반응하면: 그 상태에서 Ctrl+Shift+D(진단 표시 켜기·끄기)를 누르고, 분홍 십자가 실제 커서와 겹치는지 보고, 로그 폴더의 window.log를 보내 주세요.");
            if let Some(text) = &self.selftest {
                ui.add(egui::TextEdit::multiline(&mut text.as_str()).desired_width(f32::INFINITY).font(egui::TextStyle::Monospace));
            }
        });
        widgets::card(ui, t, Glass::Subtle, |ui| {
            widgets::section(ui, t, "진단 정보");
            let receiver = dashboard::receiver_state(v.state, self.connected);
            let port = match receiver {
                dashboard::ReceiverState::Listening { port } => port.to_string(),
                _ => "열리지 않음".into(),
            };
            widgets::meta(ui, t, format!("NotchBridge {} · {} · 수신 포트 {port}", notchbridge_windows::version_label(), receiver.label()));
            if !local.fingerprint.is_empty() {
                widgets::meta(ui, t, format!("이 PC 인증서 지문(SHA-256) · 짧은 지문 {}", local.short_code));
                ui.label(RichText::new(grouped(&local.fingerprint)).small().monospace().color(t.text.secondary));
                if widgets::action(ui, "지문 복사").clicked() {
                    ui.ctx().copy_text(local.fingerprint.clone());
                    self.notify("지문을 복사했습니다.", false);
                }
            }
            widgets::meta(ui, t, format!("데이터 폴더: {}", self.dir.display()));
        });
        // 종료는 다른 버튼과 떨어뜨려 맨 아래에 둔다(잘못 누르지 않게 — 감사 5.6).
        ui.add_space(t.spacing.lg);
        widgets::card(ui, t, Glass::Subtle, |ui| {
            widgets::section(ui, t, "NotchBridge 끝내기");
            widgets::meta(ui, t, "트레이 Agent를 끝냅니다 — 다시 실행할 때까지 파일·텍스트를 받지 않습니다. 창만 닫으려면 창의 닫기 버튼을 쓰세요.");
            if ui.add(widgets::destructive(t, "NotchBridge 종료")).clicked() {
                self.request(Tag::Plain, Command::Quit);
            }
        });
    }
}

/// 긴 지문을 네 글자씩 띄어 쓴다(좁은 창에서 줄이 바뀌고, 눈으로 비교하기 쉽다).
fn grouped(fingerprint: &str) -> String {
    fingerprint.as_bytes().chunks(4).map(|c| String::from_utf8_lossy(c).into_owned()).collect::<Vec<_>>().join(" ")
}

#[cfg(test)]
mod tests {
    #[test]
    fn fingerprint_is_grouped_by_four() {
        assert_eq!(super::grouped("AABBCCDDEE"), "AABB CCDD EE");
        assert_eq!(super::grouped(""), "");
    }
}

/// 확장 모니터 드라이버의 상태와 진행 중인 설치·제거(v0.1.4 B1). 권한 창을 기다리는 동안 화면이 멈추지 않게 따로 돈다.
pub struct VddPanel {
    pub installed: bool,
    pub monitor: bool,
    pub state: notchbridge_windows::vdd::DeviceState,
    /// 모니터 목록 한 줄(진단용).
    pub monitors: String,
    /// 꽂혀 있지만 케이블로 이어지지 않은 Galaxy에 보일 안내(기기 화면).
    pub cable_hint: Option<&'static str>,
    checked: Option<std::time::Instant>,
    running: Option<std::sync::mpsc::Receiver<(String, i32)>>,
    last: Option<String>,
}

/// USB 직접 연결(케이블만, v0.1.4 B1)의 상태와 설정 실행.
#[derive(Default)]
pub struct UsbPanel {
    pub devices: Vec<notchbridge_windows::usb::Attached>,
    checked: Option<std::time::Instant>,
    running: Option<std::sync::mpsc::Receiver<(&'static str, i32)>>,
    last: Option<String>,
}

impl UsbPanel {
    pub fn refresh(&mut self) {
        if let Some(rx) = &self.running {
            match rx.try_recv() {
                Ok((action, code)) => {
                    self.last = Some(notchbridge_windows::usb::describe(action, code));
                    self.running = None;
                    self.checked = None;
                }
                Err(std::sync::mpsc::TryRecvError::Disconnected) => self.running = None,
                Err(std::sync::mpsc::TryRecvError::Empty) => {}
            }
        }
        if self.checked.is_none_or(|at| at.elapsed() >= std::time::Duration::from_secs(2)) {
            self.checked = Some(std::time::Instant::now());
            let devices = notchbridge_windows::usb::attached();
            if devices != self.devices {
                log::info!("[usb] attached: {devices:?}");
            }
            self.devices = devices;
        }
    }

    pub fn busy(&self) -> bool {
        self.running.is_some()
    }

    pub fn result(&self) -> Option<&str> {
        self.last.as_deref()
    }

    pub fn start(&mut self, action: &'static str) {
        let (tx, rx) = std::sync::mpsc::channel();
        self.running = Some(rx);
        self.last = None;
        std::thread::spawn(move || {
            let _ = tx.send((action, notchbridge_windows::vdd::run_elevated_command(&format!("usb {action}"))));
        });
    }
}

impl SettingsUsb for WindowApp {}

/// 기기 화면에 두는 "USB 직접 연결" 카드.
pub(super) trait SettingsUsb {
    fn usb_card(app: &mut WindowApp, ui: &mut egui::Ui, v: &View) {
        let t = &v.t;
        app.usb.refresh();
        let (status, needs_setup) = notchbridge_windows::usb::status_label(&app.usb.devices);
        let bound = app.usb.devices.iter().any(|d| d.bound());
        widgets::card(ui, t, Glass::Functional, |ui| {
            widgets::section(ui, t, "USB 직접 연결(케이블만)");
            widgets::meta(ui, t, format!("이 프로그램을 만든 시각 {} — 설치한 파일의 이름 끝과 같아야 합니다.", notchbridge_windows::BUILD_STAMP));
            ui.label(status);
            let busy = app.usb.busy();
            ui.horizontal_wrapped(|ui| {
                if needs_setup && ui.add_enabled(!busy, widgets::primary(t, "USB 직접 연결 설정…")).clicked() {
                    app.usb.start("bind");
                }
                if bound && ui.add_enabled(!busy, egui::Button::new("설정 되돌리기…")).on_hover_text("이 Galaxy에 붙인 WinUSB 드라이버를 떼어, 탐색기에서 Galaxy 파일이 다시 보이게 합니다.").clicked() {
                    app.usb.start("unbind");
                }
                if busy {
                    ui.spinner();
                    widgets::meta(ui, t, "Windows의 관리자 권한 창에 답해 주세요. Galaxy 화면은 잠금을 풀어 두세요.");
                }
            });
            if let Some(result) = app.usb.result() {
                ui.label(result);
            }
            widgets::meta(ui, t, "테더링·Wi-Fi 없이 케이블만으로 화면과 파일을 주고받습니다. 처음 한 번, 이 Galaxy에 Windows에 들어 있는 Microsoft WinUSB 드라이버를 붙입니다(새 드라이버 파일·인증서를 설치하지 않습니다). 붙어 있는 동안 이 PC의 탐색기에서 그 Galaxy의 파일 보기는 되지 않습니다 — \"설정 되돌리기\"로 원래대로 돌립니다.");
        });
    }
}

impl Default for VddPanel {
    fn default() -> Self {
        Self { installed: false, monitor: false, state: notchbridge_windows::vdd::DeviceState::Missing, monitors: String::new(), cable_hint: None, checked: None, running: None, last: None }
    }
}

impl VddPanel {
    /// 상태를 가끔(3초마다) 다시 읽는다 — 장치·모니터 목록을 프레임마다 훑지 않는다.
    pub fn refresh(&mut self) {
        if let Some(rx) = &self.running {
            match rx.try_recv() {
                Ok((action, code)) => {
                    self.last = Some(notchbridge_windows::vdd::describe(&action, code));
                    self.running = None;
                    self.checked = None;
                }
                Err(std::sync::mpsc::TryRecvError::Disconnected) => self.running = None,
                Err(std::sync::mpsc::TryRecvError::Empty) => {}
            }
        }
        if self.checked.is_none_or(|at| at.elapsed() >= std::time::Duration::from_secs(3)) {
            self.checked = Some(std::time::Instant::now());
            let state = notchbridge_windows::vdd::state();
            let monitors = notchbridge_windows::display::PlatformDisplay::monitors();
            let line = monitors.iter().map(|m| format!("{} {}×{}{}", m.device.trim_start_matches("\\\\.\\"), m.width, m.height, if m.is_virtual { "(가상)" } else { "" })).collect::<Vec<_>>().join(" · ");
            if state != self.state || line != self.monitors {
                // 바뀔 때만 기록한다(로그 폴더의 window.log) — 가상 모니터가 왜 안 보이는지 가려낸다.
                log::info!("[vdd] driver {state:?} · monitors {line}");
            }
            self.installed = state != notchbridge_windows::vdd::DeviceState::Missing;
            self.monitor = monitors.iter().any(|m| m.is_virtual);
            self.state = state;
            self.monitors = line;
            let hint = notchbridge_windows::platform::cable_hint(notchbridge_windows::platform::galaxy_usb_attached(), !notchbridge_windows::platform::usb_link_addresses().is_empty());
            if hint.is_some() != self.cable_hint.is_some() {
                log::info!("[usb] galaxy plugged in without a cable network: {}\n{}", hint.is_some(), notchbridge_windows::platform::adapter_summary().join("\n"));
            }
            self.cable_hint = hint;
        }
    }

    pub fn busy(&self) -> bool {
        self.running.is_some()
    }

    pub fn result(&self) -> Option<&str> {
        self.last.as_deref()
    }

    pub fn start(&mut self, action: &'static str) {
        let (tx, rx) = std::sync::mpsc::channel();
        self.running = Some(rx);
        self.last = None;
        std::thread::spawn(move || {
            let _ = tx.send((action.to_string(), notchbridge_windows::vdd::run_elevated(action)));
        });
    }
}
