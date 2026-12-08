# v0.1.3 Build 10 — 시험 보고 (2026-11-22)

B10 = B9(게시하지 않음)의 변경 + Finder에서 보내기. B9 부분의 판정은 `docs/release/v0.1.3_B9/TEST_REPORT.md` 그대로다.

| 묶음 | 결과 |
|---|---|
| Swift Core | 840개 / 132 묶음 통과(B10 신규 5) |
| Swift App | 645개 / 92 묶음 통과(B10 신규 2) — 1개 건너뜀(`DeviceAliasTests.aliasRequiresTrust`: 실제 키체인을 쓰는 기존 시험) |
| 컴파일러 경고 기준선 | 통과(23건 = 기준선) |
| Rust(Windows Agent 단위) · clippy | 통과(빌드 번호 10 반영). 전체 workspace는 B9에서 155 통과 + 기존 간헐 실패 1 |
| Python · Android | 다시 돌리지 않음(코드 무변경) |

앱 시험은 임시(ad-hoc) 서명으로 돌렸다(프로젝트 설정 무변경).

| 항목 | 판정 |
|---|---|
| Finder에서 보내기 — 판단·Info.plist·제공자 | PASS(자동) |
| 시스템 서비스 목록 등록 | PASS(`pbs -dump_pboard`, 시험용 빌드) |
| Finder 메뉴 표시 · 실제 전송 · 기기 고르기 창 · 앱 꺼진 상태에서의 호출 | NOT TESTED |
| 릴리스(Clean Build · 서명 · dist) | PASS — `dist/v0.1.3_B10`(e2e2a38), 게시 검증 4항목 통과 |
| Windows 러너 — 창 실행 확인 | PASS(run 44972910366: 창 검사 `Dx12`, 강제 종료 주입 시 OpenGL 재시도 · `0xC0000005` 기록 · 실패 안내) |
| Mac 설치 · 스키마 이전 | PASS — 5f73003d → dc64528d, DB v7 → v8, `v7-backup` 생성, 기록 수 설치 전과 같음, integrity ok |
| 설치본의 서비스 등록 | PASS(`pbs -dump_pboard`의 NSBundlePath = 설치본) |
| Windows 실기(문제가 난 PC) | NOT TESTED |

## 2026-11-23 수정 — 받는 기기를 그 자리에서 묻는다 (같은 Build 10, 다시 게시 전)

| 항목 | 결과 |
|---|---|
| Swift Core | 840개 / 132 묶음 통과(판단 시험 2개를 "항상 묻는다 · 순서"로 교체) |
| Swift App | 645개 / 92 묶음 통과 — 1개 건너뜀(기존 키체인 시험), 임시 서명 |
| 컴파일러 경고 기준선 | 통과(23건) |
| Rust(Windows Agent) | 통과 — 화면 시험 19개(신규 1: 보내기 화면이 기기를 묻고 기기마다 단추) · clippy 통과. `full_stack.rs:239`는 기존 간헐 실패(2회 중 2회 실패, 이번 변경과 무관한 원격 경로) |
| Mac 고르는 창 · Windows 보내기 화면의 실제 조작, 설치 프로그램의 메뉴 이름 교체 | NOT TESTED(게시·설치 전) |
| 다시 게시 · 설치(2026-11-23) | PASS — a0b7958로 `dist/v0.1.3_B10` 다시 게시(검증 4항목 통과, 첫 게시본은 `dist/old/`), Mac dc64528d → 509e729d, DB v8 · 기록 수 그대로 · integrity ok |
| Windows 러너 45050696850 | PASS(시험 · 창 실행 확인) |
| 서비스 등록 | PASS — 설치본만 등록(`pbs`의 NSBundlePath). 빌드 임시 폴더는 자동 해제됨, 앱 백업 사본의 등록은 설치 스크립트에서 해제하도록 수정(Python 99 통과) |

## 2026-11-23 수정 2 — Windows 받기 확인 창이 화면에 보이지 않던 문제 (같은 Build 10, 다시 게시 전)

| 항목 | 결과 |
|---|---|
| Rust(Windows Agent) 화면·판단 시험 | 22개 통과(신규 3: 창 상태 → 조치, 화면 겹침) · clippy 통과(Mac 대상, Windows 대상 `x86_64-pc-windows-gnu` 모두) |
| Windows 러너 45053958240 `--prompt-check` | PASS — 알림 창을 최소화한 뒤 `visible: true, minimized: false, topmost: true, on_screen: true`로 복원 |
| 다시 게시 · Mac 재설치 | PASS — 7c8bd94로 `dist/v0.1.3_B10` 게시(검증 통과), Mac 509e729d → 3ad47831, DB v8 · 기록 수 그대로 |
| 문제의 PC에서 실제 수신 | NOT TESTED |

원인·수정: `WINDOWS_PROMPT_RCA.md`.
