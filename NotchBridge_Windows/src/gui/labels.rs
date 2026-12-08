//! 화면 문구(한국어) — 상태 이름을 사람이 읽는 말로.

use notchbridge_windows::core::ConnectionState;

pub fn connection(state: ConnectionState) -> &'static str {
    match state {
        ConnectionState::Unpaired => "신뢰 해제됨",
        ConnectionState::Pairing => "등록 중",
        ConnectionState::TrustedOffline => "오프라인",
        ConnectionState::Discovering => "찾는 중",
        ConnectionState::Connecting => "연결 중",
        ConnectionState::Connected => "연결됨",
        ConnectionState::Transferring => "전송 중",
        ConnectionState::Reconnecting => "다시 연결 중",
        ConnectionState::Error => "오류",
        ConnectionState::PolicyBlocked => "정책으로 차단됨",
    }
}

pub fn path(path: &str) -> &'static str {
    match path {
        "Cable Direct" => "케이블(Thunderbolt·USB4)",
        "Cable Checking" => "케이블 감지 · 확인 중",
        "Local Direct" => "같은 네트워크",
        "Remote Direct" => "원격 · P2P 직접",
        "Encrypted Relay" => "원격 · 암호화 중계",
        "Remote" => "원격",
        _ => "연결 없음",
    }
}

pub fn error(code: &str) -> &'static str {
    match code {
        "DEVICE_OFFLINE" | "DEVICE_NOT_FOUND" => "상대 기기가 응답하지 않습니다",
        "CONNECTION_REJECTED" => "상대가 거절했거나 신뢰가 해제됐습니다",
        "TLS_VERIFICATION_FAILED" => "기기 인증서가 등록된 지문과 다릅니다(다시 등록)",
        "CHECKSUM_MISMATCH" => "받은 파일이 원본과 다릅니다(SHA-256)",
        "STORAGE_INSUFFICIENT" => "받는 쪽 저장 공간이 부족합니다",
        "FILE_NOT_FOUND" | "FILE_ACCESS_REVOKED" => "원본 파일을 읽을 수 없습니다",
        "PROTOCOL_INCOMPATIBLE" => "상대 앱 버전이 맞지 않습니다",
        "NETWORK_UNREACHABLE" => "네트워크에 연결되어 있지 않습니다",
        "TRANSFER_CANCELLED" => "취소했습니다",
        "FILE_CHANGED" => "보내는 동안 원본이 바뀌었습니다",
        "TOO_MANY_FILES" => "파일이 너무 많습니다(최대 10,000개)",
        "FOLDER_PATH_INVALID" => "폴더 안에 다른 기기에서 쓸 수 없는 이름이 있습니다(예약 이름·금지 문자·너무 긴 경로)",
        "SOURCE_MISSING" => "원본이 없습니다(옮겨졌거나 지워짐)",
        _ => "전송이 중간에 끊겼습니다",
    }
}

/// IPC 오류 문자열 — 오류 코드(대문자·밑줄)면 한국어 설명, 아니면 그대로.
pub fn error_text(e: &str) -> String {
    if !e.is_empty() && e.chars().all(|c| c.is_ascii_uppercase() || c == '_') {
        error(e).to_string()
    } else {
        e.to_string()
    }
}

pub fn route(route: &str) -> &'static str {
    match route {
        "local" => "같은 네트워크",
        "remote-direct" => "원격 · P2P 직접",
        "remote-relay" => "원격 · 암호화 중계",
        "remote" => "원격",
        // "PC가 가져감"(전송 방식)은 진단 정보에서만 보인다(감사 2.9) — 목록의 경로 칩은 경로의 종류만 말한다.
        "local-pull" => "같은 네트워크",
        "remote-pull" | "remote-direct-pull" | "remote-relay-pull" => "원격",
        "usb" | "usb-pull" => "USB",
        _ => "",
    }
}


/// 원본 정리 사전 판정(확인 창).
pub fn verdict(v: nb_localsend::cleanup::Verdict) -> &'static str {
    use nb_localsend::cleanup::Verdict::*;
    match v {
        Eligible => "휴지통 이동 가능",
        AlreadyTrashed => "이미 휴지통으로 옮김",
        SourceMissing => "원본 없음(옮겨졌거나 지워짐)",
        SourceChanged => "보낸 뒤 원본이 바뀜",
        NotAcknowledged => "전송 완료 확인 불가",
        PermissionDenied => "권한 부족",
        Unsupported => "이 위치는 휴지통을 쓸 수 없음(네트워크·이동식 드라이브 등) — 원본 유지",
        InUse => "같은 파일을 보내는 중이거나 정리 중",
        NotEligible => "보낸 완료 기록이 아님",
    }
}

/// 원본 정리 상태(기록 화면).
pub fn cleanup_state(state: &str) -> &'static str {
    match state {
        "TRASHED" => "원본 휴지통 이동됨",
        "TRASHING" => "휴지통으로 옮기는 중",
        "SOURCE_CHANGED" => "원본이 바뀌어 그대로 둠",
        "SOURCE_MISSING" => "원본 위치 확인 안 됨",
        "PERMISSION_DENIED" => "권한 부족으로 그대로 둠",
        "UNSUPPORTED" => "휴지통을 쓸 수 없는 위치 — 원본 유지",
        "FAILED" => "휴지통 이동 실패 — 원본 유지",
        _ => "",
    }
}

/// 정리 오류 코드(기록 상세).
pub fn cleanup_error(code: &str) -> String {
    let (head, tail) = code.split_once(':').unwrap_or((code, ""));
    let base = match head {
        "CHECKSUM_CHANGED" => "내용이 보낸 때와 다릅니다(SHA-256)",
        "SOURCE_UNREADABLE" => "원본을 읽을 수 없습니다",
        "FILE_IN_USE" => "다른 프로그램이 파일을 쓰는 중입니다",
        "PERMISSION_DENIED" => "권한이 없습니다",
        "SOURCE_MISSING" => "원본이 없습니다",
        "STILL_PRESENT" => "휴지통 이동을 확인하지 못했습니다",
        "INTERRUPTED" => "정리 도중 앱이 종료됐습니다",
        "UNSUPPORTED" => match tail {
            "network" => "네트워크 위치라 휴지통이 없습니다",
            "removable" => "이동식 드라이브라 휴지통이 없습니다",
            "not-recyclable" => "휴지통에 넣을 수 없는 파일입니다(휴지통보다 큼 등)",
            "no-recycle-bin" => "이 드라이브에 휴지통이 없습니다",
            _ => "휴지통을 쓸 수 없습니다",
        },
        _ => "휴지통 이동에 실패했습니다",
    };
    base.to_string()
}

/// 정리 결과 한 줄.
pub fn cleanup_outcome(o: &nb_localsend::cleanup::Outcome) -> String {
    match &o.error {
        Some(e) => cleanup_error(e),
        None => verdict(o.verdict).to_string(),
    }
}

/// IP로 추가 실패.
pub fn add_device_error(e: &str) -> String {
    match e {
        "invalid_address" => "주소와 포트를 확인하세요.".into(),
        "self_address" => "이 PC 자신의 주소입니다.".into(),
        _ if e.contains("DEVICE_OFFLINE") || e.contains("NETWORK_UNREACHABLE") || e.contains("network") => {
            "그 주소에서 NotchBridge를 찾지 못했습니다 — 같은 네트워크인지, Galaxy에서 받기가 켜져 있는지 확인하세요.".into()
        }
        _ => format!("기기를 찾지 못했습니다: {e}"),
    }
}

/// 텍스트 보내기 실패(v0.1.3 B11) — 원인과 다음에 할 일.
pub fn message_error(code: &str) -> String {
    match code {
        "MESSAGE_EMPTY" => "보낼 내용이 없습니다.".into(),
        "MESSAGE_TOO_LARGE" => "텍스트가 1 MB를 넘습니다 — 자르지 않고 보내려면 파일로 저장해 '파일·폴더'로 보내세요.".into(),
        // Android는 받기를 꺼 두면 같은 거절(403)을 돌려준다 — 이유를 하나로 단정하지 않는다(v0.1.3 B13 수리).
        "UNTRUSTED_DEVICE" => "상대가 받기를 꺼 두었거나, 이 PC를 신뢰하지 않습니다 — 상대 기기에서 받기를 켜고, 그래도 안 되면 '기기'에서 다시 신뢰하세요.".into(),
        "MESSAGE_UNSUPPORTED" => "상대 기기의 NotchBridge가 텍스트를 지원하지 않습니다 — 상대 앱을 업데이트하세요.".into(),
        "DEVICE_OFFLINE" => "상대 기기에 닿지 않습니다 — 켜져 있고 같은 네트워크인지 확인한 뒤 다시 보내세요.".into(),
        "CHECKSUM_MISMATCH" => "전송 중 내용이 달라졌습니다 — 다시 보내세요.".into(),
        "RECEIVER_STORAGE" => "받는 쪽이 저장하지 못했습니다(저장 공간 등).".into(),
        "NO_ACK" => "보냈지만 상대의 확인을 받지 못했습니다 — 도착했는지 알 수 없습니다. 다시 보내도 중복되지 않습니다.".into(),
        "INTERRUPTED" => "보내는 중에 앱이 끝났습니다 — 도착했는지 알 수 없습니다. 다시 보내도 중복되지 않습니다.".into(),
        other => format!("보내지 못했습니다: {}", error_text(other)),
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn error_text_maps_codes_only() {
        assert_eq!(super::error_text("CHECKSUM_MISMATCH"), "받은 파일이 원본과 다릅니다(SHA-256)");
        assert_eq!(super::error_text("device not found"), "device not found");
    }
}
