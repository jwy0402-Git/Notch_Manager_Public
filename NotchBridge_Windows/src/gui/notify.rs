//! Windows 알림(v0.1.3 B11, Windows B10 감사 3.3·6.2) — 받기 완료·실패, 받기 승인 요청, 텍스트 도착, 보내기 실패.
//! 창을 닫아 둔 동안 일어난 일을 Windows 알림(토스트)으로 알린다. 알림을 누르면 창의 해당 활동이 열린다
//! (`notchbridge://activity/<종류>/<id>` — 프로토콜 처리기는 `platform::register_notifications`가 사용자 계정에 등록한다).
//!
//! - 텍스트 메시지의 내용은 알림에 싣지 않는다(보낸 기기와 크기만). 잠금 화면·화면 공유에 원문이 보이지 않게.
//! - 알림을 띄우지 못하면(이전 Windows · 알림 꺼짐) `false`를 돌려준다 — 호출한 쪽이 필요한 경우 다른 수단을 쓴다.
//! - Windows가 아니면 아무 일도 하지 않는다.

/// 이 앱의 알림 식별자(AppUserModelID). 레지스트리 등록 이름과 같아야 한다.
pub const APP_ID: &str = "NixusLab.NotchBridge";

/// 알림을 누르면 열 곳.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Target {
    /// 활동 화면의 그 기록("t" = 파일·폴더 전송, "m" = 텍스트).
    Activity { kind: char, id: String },
    Home,
}

impl Target {
    pub fn uri(&self) -> String {
        match self {
            Target::Activity { kind, id } => format!("notchbridge://activity/{kind}/{id}"),
            Target::Home => "notchbridge://home".into(),
        }
    }
}

/// `notchbridge://…` → 창에 넘길 화면 이름("activity:t:<id>" · "home"). 모르는 주소는 홈.
pub fn page_for_uri(uri: &str) -> String {
    let rest = uri.trim().trim_start_matches("notchbridge:").trim_start_matches('/');
    let mut parts = rest.trim_end_matches('/').split('/');
    match (parts.next(), parts.next(), parts.next()) {
        (Some("activity"), Some(kind @ ("t" | "m")), Some(id)) if !id.is_empty() && id.len() <= 64 && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') => format!("activity:{kind}:{id}"),
        (Some("activity"), _, _) => "activity".into(),
        _ => "home".into(),
    }
}

/// XML에 넣을 글자 이스케이프.
pub fn xml_escape(text: &str) -> String {
    text.chars()
        .filter(|c| !c.is_control() || *c == '\n')
        .map(|c| match c {
            '&' => "&amp;".to_string(),
            '<' => "&lt;".to_string(),
            '>' => "&gt;".to_string(),
            '"' => "&quot;".to_string(),
            '\'' => "&apos;".to_string(),
            c => c.to_string(),
        })
        .collect()
}

/// 토스트 XML. 누르면 프로토콜로 앱을 연다.
pub fn toast_xml(title: &str, body: &str, target: &Target) -> String {
    format!(
        r#"<toast activationType="protocol" launch="{}"><visual><binding template="ToastGeneric"><text>{}</text><text>{}</text></binding></visual></toast>"#,
        xml_escape(&target.uri()),
        xml_escape(title),
        xml_escape(body)
    )
}

/// 알림을 띄운다. 띄웠으면 true.
pub fn show(title: &str, body: &str, target: Target) -> bool {
    let shown = imp::show(&toast_xml(title, body, &target));
    if !shown {
        log::info!("notification not shown (unavailable or disabled): {title}");
    }
    shown
}

#[cfg(windows)]
mod imp {
    use windows::core::HSTRING;
    use windows::Data::Xml::Dom::XmlDocument;
    use windows::UI::Notifications::{ToastNotification, ToastNotificationManager};

    pub fn show(xml: &str) -> bool {
        let run = || -> windows::core::Result<()> {
            let document = XmlDocument::new()?;
            document.LoadXml(&HSTRING::from(xml))?;
            let toast = ToastNotification::CreateToastNotification(&document)?;
            ToastNotificationManager::CreateToastNotifierWithId(&HSTRING::from(super::APP_ID))?.Show(&toast)
        };
        match run() {
            Ok(()) => true,
            Err(e) => {
                log::warn!("toast failed: {e}");
                false
            }
        }
    }
}

#[cfg(not(windows))]
mod imp {
    pub fn show(_xml: &str) -> bool {
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn links_round_trip_and_unknown_addresses_open_home() {
        let t = Target::Activity { kind: 'm', id: "0a1b2c3d-0000-4000-8000-000000000001".into() };
        assert_eq!(t.uri(), "notchbridge://activity/m/0a1b2c3d-0000-4000-8000-000000000001");
        assert_eq!(page_for_uri(&t.uri()), "activity:m:0a1b2c3d-0000-4000-8000-000000000001");
        assert_eq!(page_for_uri("notchbridge://activity/t/abc/"), "activity:t:abc");
        assert_eq!(page_for_uri("notchbridge://activity"), "activity");
        assert_eq!(page_for_uri("notchbridge://activity/x/abc"), "activity", "unknown kind");
        assert_eq!(page_for_uri("notchbridge://activity/t/..%2F..%2Fetc"), "activity", "ids are plain");
        assert_eq!(page_for_uri(&Target::Home.uri()), "home");
        assert_eq!(page_for_uri("notchbridge://whatever"), "home");
    }

    #[test]
    fn toast_text_is_escaped_and_never_carries_markup_from_names() {
        let xml = toast_xml("받기 완료", r#"<b>Mac</b> & "보고서".zip"#, &Target::Home);
        assert!(xml.contains("&lt;b&gt;Mac&lt;/b&gt; &amp; &quot;보고서&quot;.zip"));
        assert!(xml.starts_with(r#"<toast activationType="protocol" launch="notchbridge://home">"#));
        assert_eq!(xml.matches("<text>").count(), 2);
        assert_eq!(xml_escape("a\u{0007}b\nc"), "ab\nc");
    }
}
