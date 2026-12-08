//! 운영체제 클립보드에 글을 쓴다(v0.1.3 B13 실기 수리).
//!
//! 실기에서 "전체 복사"를 누르면 "복사했습니다"라는 문구만 뜨고 클립보드는 비어 있었다.
//! 원인은 eframe의 `clipboard` 기능이 꺼져 있던 것이었다. 그래서 egui가 앱 안의 버퍼에만 썼다.
//! 이제 사용자가 누른 복사는 운영체제 클립보드에 쓰고, 다시 읽어 같은지 확인한 뒤에만 성공이라고 말한다.
//! 자동으로 클립보드를 쓰거나 동기화하지 않는다. 사용자가 누를 때만 부른다.

/// 클립보드에 `text`를 그대로 쓴다. 쓰지 못했거나 다시 읽은 내용이 다르면 이유를 돌려준다.
pub fn copy(text: &str) -> Result<(), String> {
    let mut clipboard = arboard::Clipboard::new().map_err(|e| e.to_string())?;
    clipboard.set_text(text.to_owned()).map_err(|e| e.to_string())?;
    match clipboard.get_text() {
        Ok(back) if back == text => Ok(()),
        Ok(_) => Err("다시 읽은 클립보드 내용이 다릅니다".into()),
        Err(e) => Err(e.to_string()),
    }
}

/// 글자 단위 범위(egui 커서)를 잘라 낸다. 범위가 글 밖이면 끝에서 멈춘다.
pub fn slice_chars(text: &str, start: usize, end: usize) -> String {
    text.chars().skip(start).take(end.saturating_sub(start)).collect()
}
