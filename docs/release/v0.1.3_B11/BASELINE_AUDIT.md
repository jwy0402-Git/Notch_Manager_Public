# 기준선 감사 (v0.1.3 B11, 2026-11-23)

## 저장소 상태(작업 시작 때)

- 브랜치 `feat/quota-latest-cli-windows`, HEAD `ff81d4d`(B10 세 번째 게시·설치 상태 기록), 작업 트리 깨끗함, `stash@{0}` 1건(손대지 않음).
- B10: `dist/v0.1.3_B10` 게시(7c8bd94), Mac 설치본 3ad47831(DB v8). Galaxy에는 B8 APK가 아직 설치되지 않았다(제공된 화면이 Build 6).
- 지시서·Windows 감사 원본: `qa/v0.1.3_B11/DIRECTIVE.md`, `qa/v0.1.3_B11/WINDOWS_UIUX_AUDIT_B10.txt`.

## 실제 구조(코드에서 확인)

| 플랫폼 | UI | 엔진 | 기록 |
|---|---|---|---|
| macOS | SwiftUI(노치 패널 · 파일 트레이) | Swift `Notch_ManagementCore/NotchBridge`(NWListener mTLS 서버, URLSession 클라이언트) | `transfer-history.json`(최근 200) + Smart Archive SQLite |
| Android | Jetpack Compose + Material 3(XML 레이아웃 없음), 하단 탭 3개, ViewModel 없이 `AppGraph` StateFlow | Kotlin `core/`(SSLServerSocket 서버, 소켓 클라이언트), `ReceiveService`(dataSync 포그라운드 서비스) | `history.json` |
| Windows | eframe/egui 0.37(wgpu — Windows는 DX12, 실패 시 OpenGL 재시도), 창 프로세스와 트레이 Agent 프로세스가 분리(IPC) | Rust `nb-localsend`(hyper + rustls) | `transfer-history.json`(최근 200) |

공통: LocalSend v2.2 호환 mTLS(지문 신뢰), 폴더 manifest(B4), 가져가기(B2·B3 — Windows가 Mac·Galaxy에 먼저 접속), 능력 광고 `GET /api/notchbridge/v1/capabilities`.

## 분류

| 영역 | 판정 | 근거 |
|---|---|---|
| 신뢰 기기·TLS 신원·전송 세션·폴더 manifest | REUSE | 바꾸지 않음(텍스트도 같은 신원·같은 신뢰 기록) |
| 능력 광고 | EXTEND | `textMessage` · `maxTextBytes` · `messageAck` 추가(이전 구현은 모르는 키를 무시) |
| 가져가기(Windows 폴링) | EXTEND | 같은 폴링에서 텍스트 대기 목록도 읽는다 |
| 텍스트 메시지 | NEW | 세 엔진 모두 `preview`를 읽고 버렸다 — 확장 경로를 새로 둠(`MESSAGE_PROTOCOL_CONTRACT.md` §1) |
| Windows 탐색·활동·알림·작업 표시줄 | NEW/REPAIR | 감사 항목별: `WINDOWS_B10_AUDIT_TRACEABILITY.md` |
| Windows 창 감시 | EXTEND | B9의 감시에 "쓰던 중 종료 → 다시 열기" 추가 |
| Android 화면 | EXTEND | B8의 Sculpted Glass 구조 위에 탭·텍스트·설정 추가(`ANDROID_UIUX_AUDIT_TRACEABILITY.md`) |
| USB | NEW(부분) / BLOCKED | 경로 분류는 구현, 실기는 기기가 연결되어야 한다(`USB_CAPABILITY_MATRIX.md`) |
| 경로 우선순위 정책(USB 우선 등) · USB Native(AOA) | OUT OF SCOPE(이번 구현 범위 밖 — 사유 기록) | `USB_TRANSPORT_ARCHITECTURE.md` |

## 보존 확인

- 사용자 DB·신뢰 기록·인증서·키체인·이전 dist를 읽거나 바꾸는 코드는 추가하지 않았다. 새 파일은 `messages.json` 하나(플랫폼마다 엔진 데이터 폴더).
- 시험은 임시 폴더와 새로 만든 신원만 쓴다. 감사 원본과 스크린샷은 파일 트레이에서 읽기만 했다(원본은 그대로).
