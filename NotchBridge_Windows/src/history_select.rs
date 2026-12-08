//! 전송 기록 일괄 선택(v0.1.3 B5) — 창(기록 화면)이 쓰는 순수 규칙. 화면과 분리해 시험한다.
//! 보낸 기록: 원본 휴지통·목록에서 제거, 받은 기록: 수신 기록 삭제(기록만). 진행 중인 기록은 고를 수 없다.

use std::collections::BTreeSet;

use crate::view::TransferView;

/// 끝난 기록(완료·실패·취소)만 고를 수 있다.
pub fn settled(t: &TransferView) -> bool {
    matches!(t.state.as_str(), "COMPLETED" | "FAILED" | "CANCELLED")
}

/// 탭(보낸·받은)의 기록.
pub fn in_tab(transfers: &[TransferView], outgoing: bool) -> impl Iterator<Item = &TransferView> {
    transfers.iter().filter(move |t| t.outgoing == outgoing)
}

/// "모두 선택": 탭의 끝난 기록 전부.
pub fn select_all(transfers: &[TransferView], outgoing: bool) -> BTreeSet<String> {
    in_tab(transfers, outgoing).filter(|t| settled(t)).map(|t| t.id.clone()).collect()
}

/// 탭의 끝난 기록이 모두 골라졌는지(하나도 없으면 false).
pub fn all_selected(transfers: &[TransferView], outgoing: bool, selected: &BTreeSet<String>) -> bool {
    let mut any = false;
    for t in in_tab(transfers, outgoing).filter(|t| settled(t)) {
        any = true;
        if !selected.contains(&t.id) {
            return false;
        }
    }
    any
}

/// 고른 것 중 지금 있는 끝난 기록만 남긴다(지워졌거나 다시 진행 중이 된 기록은 뺀다).
pub fn retain_existing(selected: &mut BTreeSet<String>, transfers: &[TransferView]) {
    selected.retain(|id| transfers.iter().any(|t| &t.id == id && settled(t)));
}

/// 탭에서 고른 기록 id(화면 표시 순서).
pub fn selected_in_tab(transfers: &[TransferView], outgoing: bool, selected: &BTreeSet<String>) -> Vec<String> {
    in_tab(transfers, outgoing).filter(|t| selected.contains(&t.id)).map(|t| t.id.clone()).collect()
}

/// 원본 휴지통으로 보낼 기록: 고른 보낸 완료 기록 중 아직 휴지통이 아닌 원본이 있는 것.
pub fn trash_record_ids(transfers: &[TransferView], selected: &BTreeSet<String>) -> Vec<String> {
    in_tab(transfers, true).filter(|t| selected.contains(&t.id) && t.trash_selectable > 0).map(|t| t.id.clone()).collect()
}

/// 고른 보낸 기록의 원본 휴지통 후보 수·크기(파일 단위 선택은 따로 더한다). 크기는 화면에 실린 파일 기준이 아니라 기록 전체 크기.
pub fn trash_summary(transfers: &[TransferView], selected: &BTreeSet<String>) -> (usize, u64) {
    in_tab(transfers, true).filter(|t| selected.contains(&t.id) && t.trash_selectable > 0).fold((0, 0), |(n, b), t| (n + t.trash_selectable, b + t.total_bytes))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn t(id: &str, outgoing: bool, state: &str, trash_selectable: usize) -> TransferView {
        TransferView { id: id.into(), outgoing, state: state.into(), trash_selectable, total_bytes: 10, file_count: trash_selectable.max(1), ..Default::default() }
    }

    #[test]
    fn select_all_is_per_tab_and_skips_active_records() {
        let list = vec![t("s1", true, "COMPLETED", 2), t("s2", true, "TRANSFERRING", 0), t("s3", true, "FAILED", 0), t("r1", false, "COMPLETED", 0), t("r2", false, "CANCELLED", 0)];
        assert_eq!(select_all(&list, true), ["s1", "s3"].iter().map(|s| s.to_string()).collect());
        assert_eq!(select_all(&list, false), ["r1", "r2"].iter().map(|s| s.to_string()).collect());
        let mut sel = select_all(&list, true);
        assert!(all_selected(&list, true, &sel));
        assert!(!all_selected(&list, false, &sel));
        sel.insert("s2".into()); // 진행 중 기록은 남지 않는다
        sel.insert("gone".into());
        retain_existing(&mut sel, &list);
        assert_eq!(sel.len(), 2);
        assert!(!all_selected(&[], true, &BTreeSet::new()), "empty tab is never 'all selected'");
    }

    #[test]
    fn trash_targets_only_completed_sent_records_with_untrashed_originals() {
        let list = vec![t("s1", true, "COMPLETED", 3), t("s2", true, "COMPLETED", 0), t("s3", true, "FAILED", 0), t("r1", false, "COMPLETED", 0)];
        let sel: BTreeSet<String> = ["s1", "s2", "s3", "r1"].iter().map(|s| s.to_string()).collect();
        assert_eq!(trash_record_ids(&list, &sel), vec!["s1".to_string()]);
        assert_eq!(trash_summary(&list, &sel), (3, 10));
        assert_eq!(selected_in_tab(&list, false, &sel), vec!["r1".to_string()]);
    }
}
