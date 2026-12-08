# 시험 보고 (v0.1.3 B11, 2026-11-23)

모든 결과는 이 Mac에서 돌린 자동 시험이다. **실제 기기 사이의 시험은 하나도 하지 않았다.**

## 자동 시험

| 묶음 | 명령 | 결과 |
|---|---|---|
| Rust(엔진·Windows Agent·원격·중계) | `NOTCHBRIDGE_DISCOVERY=off cargo test --workspace --no-fail-fast` | 183 통과 / 0 실패(Swift 하네스 포함). 이전의 간헐 실패 `full_stack.rs:239`는 이번 실행에서 통과 — 앞선 실행들에서는 실패했다(기존 문제, 고치지 않음) |
| Rust lint | `cargo clippy --workspace --all-targets -- -D warnings` | 통과 |
| Windows 대상 컴파일·lint | `cargo clippy -p notchbridge-windows --target x86_64-pc-windows-gnu --bins -- -D warnings` | 통과(알림·작업 표시줄·레지스트리·어댑터 조회 코드 포함) |
| Swift Core | `xcodebuild test … -scheme Notch_ManagementCore` | 847 / 133 묶음 통과(B11 신규 7) |
| Swift App | `xcodebuild test … -scheme Notch_Management`(임시 서명, 기존 키체인 시험 1개 건너뜀) | 649 / 93 묶음 통과(B11 신규 4) |
| 컴파일러 경고 기준선 | `scripts/ci-warning-gate.sh` | 통과(23건 = 기준선) |
| Android 단위(Rust 피어 포함) | `NB_RUST_PEER=… ./gradlew testDebugUnitTest` | 118개 중 116 통과, 2 건너뜀(2GB 파일 선택 시험·에뮬레이터 하네스), 실패 0 |
| Python(릴리스 도구) | `python3 -m unittest discover -s Notch_Management/scripts/tests` | 99 통과 |

## Gate 판정

| Gate | 판정 | 근거 |
|---|---|---|
| A Windows 감사 추적 | PARTIAL | 항목별 원인·코드·시험은 채움. Before/After **화면**은 없음(After 스크린샷 없음) |
| B Android 감사 추적 | PARTIAL | A-01~A-10 분류·수리. Galaxy 화면 확인 없음 |
| C 텍스트 메시지 | PARTIAL | 엔진 사이: Rust↔Rust, Swift↔Swift, Rust↔Swift(밀기·가져가기), Kotlin↔Rust(밀기·가져가기) — 공통 벡터 15종 바이트 일치. Kotlin↔Swift 직접 조합과 **실제 기기 6방향은 NOT TESTED**. 클립보드·검색·알림은 규칙만 |
| D USB | **BLOCKED / NOT TESTED** | 기기 미연결. 경로 분류 규칙만 PASS |
| E Windows GUI | PARTIAL | 화면 시험 27 PASS. Iris Xe·변수 없는 실행·창 복구·알림·작업 표시줄·DPI·IME·내레이터 실기 NOT TESTED |
| F Android GUI | **NOT TESTED** | 컴파일·단위만 |
| G 데이터 무결성 | PARTIAL | 메시지 바이트·해시·중복·재시도 PASS(자동). 파일·폴더는 기존 시험 그대로 PASS. 실기 없음 |
| H 회귀 | PASS(자동) | 기존 시험 전부 통과. 설치 업그레이드(APK·Windows 설치 파일)는 NOT TESTED |

## 시나리오

| # | 내용 | 판정 |
|---|---|---|
| 1 | Windows 감사 보고서 → Mac, 전체 복사 후 비교 | NOT TESTED(실기). 같은 성질(CRLF·탭·공백·유니코드 보존)은 벡터로 PASS |
| 2 | Mac → Windows(창 닫힘) → 알림 → 클릭 | NOT TESTED |
| 3 | Android 글 공유 → NotchBridge | NOT TESTED(규칙 시험만) |
| 4 | Android 기기 화면 | NOT TESTED |
| 5 | Android 백그라운드 수신 | NOT TESTED |
| 6 | Windows 통합 활동 | PASS(자동 화면 시험) · 실기 NOT TESTED |
| 7 | Windows 창 종료 복구 | PASS(규칙) · 실기 NOT TESTED |
| 8~11 | USB 전용·분리 | NOT TESTED |
| 12 | 플랫폼 간 같은 뜻 | 문서·코드 대조(`SCULPTED_GLASS_CROSS_PLATFORM.md`) · 화면 NOT TESTED |
