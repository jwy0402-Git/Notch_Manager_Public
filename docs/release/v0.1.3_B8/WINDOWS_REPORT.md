# NotchBridge Windows — v0.1.3 Build 8 UI 보고

지시서 §4 · §5 · §7 · §8 (Workstream B, Windows). 범위는 `NotchBridge_Windows/**`의 창(UI 프로세스)뿐입니다.
Agent · 엔진 · IPC · 저장 형식 · 트레이 · 설치 프로그램은 바꾸지 않았습니다.

## 구조

- 창 틀(`gui/shell.rs`): 왼쪽 사이드바, 상태 줄 하나, 받기 승인 띠, 본문, 알림 줄.
- 화면 7개 + 릴리스 노트: 대시보드, 보내기, 받은 파일, 전송, 기록, 기기, 설정.
- 순수 규칙(라이브러리, macOS에서 시험): `src/display_state.rs`, `src/dashboard.rs`.
- 디자인 토큰(`gui/theme.rs`): 밝은 서리 유리 · 어두운 스모크 유리 · 고대비. 지시서 §5.3의 이름을 그대로 씁니다.

## 결정

| 항목 | 결정 |
| --- | --- |
| 화면 이름 | `devices`(이전 첫 화면)와 모르는 이름은 대시보드로 갑니다. 새 이름 `dashboard` · `received` · `transfers` · `trusted-devices`. 기존 이름은 그대로 동작합니다. |
| 연결 상태 문장 | `dashboard::connection_summary` 한 곳에서 만들고, 상태 줄에 한 번만 그립니다. "연결할 준비가 되었습니다" 문장은 없앴습니다. |
| 전송 상태 | 엔진 상태 9개를 계약 이름으로 옮깁니다. `INTERRUPTED`는 `FAILED` + `TRANSFER_INTERRUPTED`에서 화면용으로만 끌어냅니다. `COMMITTING`은 쓰지 않습니다(엔진에 없음). 선택 · 다시 보내기 · 정리 조건은 원래 `state` 문자열로 판단합니다. |
| 완료 표시 | 엔진이 완료라고 하기 전에는 진행 막대가 99%를 넘지 않습니다. |
| 받은 파일 | 받은 완료 기록 기준입니다(저장 위치 · 탐색기에서 보기 · 경로 복사 · 기록 삭제 · 받는 폴더 열기). 폴더 탐색기는 아닙니다. |
| 진단 정보 | 포트와 전체 지문만 설정 화면 맨 아래에 둡니다. IP는 `UiState`에 없어 보이지 않습니다. |
| 사이드바 | 창 너비 720 미만이면 두 글자 이름(홈 · 보냄 · 받음 …)으로 줄이고 전체 이름은 풍선 도움말로 보입니다. 그림 기호는 쓰지 않습니다 — 내장 글꼴에 그림 문자와 화살표가 없습니다. |
| 창 배경 | Windows에서만 winit `set_system_backdrop(MainWindow)`를 요청합니다. 본문은 불투명하게 그립니다(스왑체인 투명 없음). 고대비와 OpenGL 대체 렌더러는 완전히 불투명한 토큰만 씁니다. |
| 고대비 | `SPI_GETHIGHCONTRAST`로 2초마다 확인합니다. `NOTCHBRIDGE_HIGH_CONTRAST=1`로 강제할 수 있습니다(확인용). |
| 최소화 | 최소화한 창은 그리지 않습니다(상태는 계속 받습니다). |
| 창 기본 크기 | 580×660 → 900×660. 최소 크기 440×460은 그대로입니다. |

## 검증 (macOS)

- `cargo test -p notchbridge-windows --locked --no-fail-fast`: 61개 통과, 1개 실패.
  실패는 `tests/full_stack.rs`의 `remote_direct_both_directions_then_revoke`로, 이번 변경 전부터 간헐 실패하던 항목입니다(UI와 무관).
- `cargo clippy -p notchbridge-windows --all-targets --locked -- -D warnings`: 통과.
- `cargo check --locked --target x86_64-pc-windows-gnu -p notchbridge-windows`: 통과(같은 대상 clippy도 통과).
- 머리 없는 egui 시험(`gui/ui_tests.rs`): 화면 8개 × 너비 440 · 580 · 900 · 1200 × 밝은 · 어두운 · 고대비.
  죽지 않음, 연결 상태 문장 한 프레임에 한 번, 글자가 옆으로 잘리지 않음, 그리는 것만으로 명령을 보내지 않음.
- 토큰 시험: 글자 · 상태 색이 모든 면에서 WCAG 4.5:1 이상, 고대비 · 불투명 토큰은 알파 255.

## 확인하지 못한 것 (NOT TESTED)

- 실제 Windows 화면 렌더링(글꼴 맑은 고딕 기준 줄바꿈, DPI 배율).
- Mica 배경 효과가 실제로 보이는지. 본문이 불투명하므로 보이더라도 창 틀에 한정됩니다.
- 시스템 고대비 테마에서의 실제 모습, 애니메이션 끔 반영.
- 창을 닫은 뒤 트레이만 남은 상태의 수신, 최소화 중 그리기 중단.
- 설치 파일 빌드(`build-windows.sh`)는 이번에 돌리지 않았습니다.

## 남은 위험

- 화면 배치는 눈으로 본 적이 없습니다. 시험은 넘침과 죽음만 잡습니다.
- 탐색기 "보내기"와 트레이는 여전히 `history`를 엽니다. 기록 화면은 끝난 기록만 보이므로, 진행 중 전송이 있으면 위쪽 띠의 "전송 보기"로 갑니다.
- 전송 시작 · 완료 시각은 `UiState`에 없어 마지막 갱신 시각만 상대 시간으로 보입니다.
