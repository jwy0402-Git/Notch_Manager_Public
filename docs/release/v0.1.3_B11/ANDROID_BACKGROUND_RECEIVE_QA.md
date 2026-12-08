# Android 백그라운드 수신 (v0.1.3 B11)

| 상황 | 동작(코드) | 실기 |
|---|---|---|
| 앱 화면이 보일 때 | 서버가 받고 화면이 갱신된다 | NOT TESTED(B11) |
| 화면을 닫음·화면 꺼짐 | `ReceiveService`(dataSync 포그라운드 서비스)가 서버를 유지한다. 텍스트는 `MessageController`(앱 전역 객체)가 저장하고 알린다 — Activity가 없어도 된다 | NOT TESTED |
| 받기 요청(파일) | 알림(수락은 신뢰한 기기만, 60초) — B8 그대로 | NOT TESTED(B11) |
| 텍스트 도착 | 승인 없이 저장(신뢰한 기기만) → "텍스트를 받았습니다" 알림(내용 없음) → 누르면 활동 › 텍스트 | NOT TESTED |
| 6시간 제한(Android 15) | 서비스가 멈춘다 — 다시 켜야 한다(설정에 적음) | NOT TESTED |
| Windows가 가져가기를 기다리는 텍스트 | 앱이 살아 있는 동안 10분까지 서버를 켜 둔다. 앱이 죽으면 다음 실행 때 실패로 표시된다(다시 보내면 중복 없음) | NOT TESTED |
| USB 분리 | USB 테더링 인터페이스가 사라지면 연결이 끊긴다 — 파일은 `TRANSFER_INTERRUPTED`, 텍스트는 실패 또는 "도착 확인 안 됨". 부분 파일은 남기지 않는다(기존 규칙) | NOT TESTED |

자동 시험: 서버·메시지 규칙 `MessageTest`(8) · `MessageAppRulesTest`(3) · Rust 상호운용 1 — PASS. 서비스 수명주기 자체의 자동 시험은 없다.
