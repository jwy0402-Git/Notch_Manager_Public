//! 기록 화면 — 전송 기록, 보낸 원본 정리(휴지통), 기록만 지우기, 탐색기에서 보기·경로 복사·자세히(v0.1.3 B3, 지시서 §4.3·§4.4).
//! 원본 정리와 기록 지우기는 다른 버튼·다른 확인 창이다. 받은 쪽(상대 기기) 파일은 어느 쪽도 건드리지 않는다.
//! v0.1.3 B5: 보낸 기록·받은 기록 탭, 기록마다 선택·"모두 선택" — 보낸 기록은 원본 휴지통·목록에서 제거, 받은 기록은 수신 기록 삭제(기록만).
//! v0.1.3 B8: 기록 화면은 끝난 기록만 보인다(진행 중은 '전송'). 전송 한 줄(`transfer_row`)은 대시보드·전송 화면도 같이 쓴다.
//! 표시 상태는 `DisplayState`로, 선택·다시 보내기·정리 조건은 계속 원래 `state` 문자열로 판단한다.

use eframe::egui::{self, RichText};
use nb_localsend::cleanup::{Candidate, Outcome, Verdict};
use notchbridge_windows::display_state::DisplayState;
use notchbridge_windows::ipc::Command;
use notchbridge_windows::view::{human_bytes, TransferFileView, TransferView};

use super::bridge::Tag;
use super::labels;
use super::theme::{Glass, Tokens};
use super::widgets;
use super::window::WindowApp;

/// 보낸 완료 기록의 파일 중 아직 휴지통으로 옮기지 않은 것(선택할 수 있는 것).
pub(super) fn selectable(t: &TransferView, f: &TransferFileView) -> bool {
    t.outgoing && t.state == "COMPLETED" && f.path.is_some() && f.cleanup.as_deref() != Some("TRASHED")
}

impl WindowApp {
    /// 원본 정리 결과. 닫았으면 true.
    pub(super) fn results_box(&mut self, ui: &mut egui::Ui, tk: &Tokens, results: &[Outcome]) -> bool {
        let moved = results.iter().filter(|o| o.state == nb_localsend::transfer::CleanupState::Trashed).count();
        let mut closed = false;
        widgets::card(ui, tk, Glass::Functional, |ui| {
            ui.horizontal_wrapped(|ui| {
                ui.label(RichText::new(format!("원본 정리 결과: {moved}개 휴지통으로 이동 · {}개 그대로", results.len() - moved)).strong());
                closed = widgets::action(ui, "닫기").clicked();
            });
            for o in results {
                let ok = o.state == nb_localsend::transfer::CleanupState::Trashed;
                let text = if ok { "휴지통으로 이동함".to_string() } else { format!("그대로 둠 — {}", labels::cleanup_outcome(o)) };
                ui.label(RichText::new(format!("· {} — {text}", o.file_name)).color(if ok { tk.status.completed } else { tk.status.pending }));
            }
        });
        closed
    }

    /// 파일별 상세와 진단 정보(기록 id · 엔진 상태 · 전송 방식 · SHA-256)는 "자세히" 안에만 보인다(감사 2.9).
    pub(super) fn details(&mut self, ui: &mut egui::Ui, tk: &Tokens, t: &TransferView) {
        ui.separator();
        widgets::meta(ui, tk, format!("진단 정보 — 기록 {} · 엔진 상태 {} · 전송 방식 {}", &t.id[..t.id.len().min(8)], DisplayState::from_view(t).contract_name(), t.route.as_deref().unwrap_or("-")));
        if t.file_count > t.files.len() {
            widgets::meta(ui, tk, format!("파일 {}개 중 앞 {}개만 보입니다 — 기록을 선택하면 원본 휴지통·목록 제거는 전체 파일에 적용됩니다.", t.file_count, t.files.len()));
        }
        for (i, f) in t.files.iter().enumerate() {
            ui.horizontal_wrapped(|ui| {
                if selectable(t, f) {
                    let key = (t.id.clone(), i);
                    let mut on = self.cleanup_selected.contains(&key);
                    if ui.checkbox(&mut on, "").on_hover_text("원본 정리 대상으로 선택").changed() {
                        if on {
                            self.cleanup_selected.insert(key);
                        } else {
                            self.cleanup_selected.remove(&key);
                        }
                    }
                }
                ui.label(format!("{} · {}", f.name, human_bytes(f.size)));
                if let Some(state) = f.cleanup.as_deref() {
                    let color = if state == "TRASHED" { tk.status.completed } else { tk.status.pending };
                    ui.label(RichText::new(labels::cleanup_state(state)).color(color));
                }
            });
            if let Some(path) = &f.path {
                let label = if t.outgoing { "원본" } else { "저장 위치" };
                ui.add(egui::Label::new(RichText::new(format!("{label}: {path}")).small().color(tk.text.tertiary)).truncate());
            }
            ui.horizontal_wrapped(|ui| {
                if let Some(path) = &f.path {
                    if f.cleanup.as_deref() != Some("TRASHED") && widgets::action(ui, "탐색기에서 보기").clicked() {
                        self.request(Tag::Plain, Command::Reveal { record_id: t.id.clone(), file_index: i });
                    }
                    if widgets::action(ui, "경로 복사").clicked() {
                        ui.ctx().copy_text(path.clone());
                        self.notify("경로를 복사했습니다.", false);
                    }
                }
            });
            if t.outgoing {
                let evidence = match (f.acknowledged, f.sha256.as_deref()) {
                    (true, Some(sha)) => format!("받는 쪽 확인 · SHA-256 {}…", &sha[..sha.len().min(12)]),
                    (false, _) if t.state == "COMPLETED" => "받는 쪽 확인 없음(이전 기록이거나 받는 쪽이 건너뜀) — 원본 정리 불가".into(),
                    _ => String::new(),
                };
                if !evidence.is_empty() {
                    widgets::meta(ui, tk, evidence);
                }
                if let Some(e) = &f.cleanup_error {
                    ui.label(RichText::new(format!("정리 오류: {}", labels::cleanup_error(e))).small().color(tk.status.pending));
                }
            }
        }
    }

    /// 확인 창(원본 정리): 실제 이동 대상 수·용량과 그대로 둘 항목의 이유를 보인다.
    pub(super) fn cleanup_confirm(&mut self, ui: &mut egui::Ui, tk: &Tokens, candidates: &[Candidate]) -> bool {
        let eligible: Vec<&Candidate> = candidates.iter().filter(|c| c.verdict == Verdict::Eligible).collect();
        let bytes: u64 = eligible.iter().map(|c| c.size).sum();
        let mut done = false;
        widgets::card(ui, tk, Glass::Overlay, |ui| {
            ui.label(RichText::new(format!("보낸 원본 {}개({})를 Windows 휴지통으로 옮깁니다.", eligible.len(), human_bytes(bytes))).strong());
            ui.label("휴지통에서 되돌릴 수 있습니다. 받은 기기의 파일과 전송 기록은 그대로 남습니다.");
            // 모두 선택이면 수천 개일 수 있다 — 이유별로 묶어 개수와 몇 개의 이름만 보인다.
            let mut groups: Vec<(Verdict, Vec<&Candidate>)> = vec![];
            for c in candidates.iter().filter(|c| c.verdict != Verdict::Eligible) {
                match groups.iter_mut().find(|(v, _)| *v == c.verdict) {
                    Some((_, list)) => list.push(c),
                    None => groups.push((c.verdict, vec![c])),
                }
            }
            if !groups.is_empty() {
                let total: usize = groups.iter().map(|(_, l)| l.len()).sum();
                ui.label(RichText::new(format!("그대로 둘 항목 {total}개:")).color(tk.status.pending));
                for (verdict, list) in &groups {
                    let names: Vec<&str> = list.iter().take(3).map(|c| c.file_name.as_str()).collect();
                    let more = if list.len() > 3 { format!(" 외 {}개", list.len() - 3) } else { String::new() };
                    ui.label(format!("· {} — {}개 ({}{more})", labels::verdict(*verdict), list.len(), names.join(", ")));
                }
            }
            ui.horizontal_wrapped(|ui| {
                if !eligible.is_empty() && ui.add(widgets::destructive(tk, format!("휴지통으로 이동 ({}개)", eligible.len()))).clicked() {
                    let targets = eligible.iter().map(|c| c.target.clone()).collect();
                    self.cleanup_busy = true;
                    self.request(Tag::CleanupExecute, Command::CleanupExecute { targets });
                    done = true;
                }
                if ui.button("취소").clicked() {
                    done = true;
                }
            });
        });
        done
    }
}

