# v0.1.3 Build 8 — 시험 보고 (2026-11-21)

판정: PASS · PARTIAL · FAIL · BLOCKED · NOT TESTED. 하지 않은 시험은 PASS로 적지 않는다.

## 자동 시험

| 묶음 | 결과 |
|---|---|
| Swift Core | 822 / 130 묶음 통과 |
| Swift App | 642 / 90 묶음 통과 |
| Android 단위(JDK 21 — `/opt/homebrew/opt/openjdk@21`) + assembleDebug | 106건, 실패 0, 건너뜀 2 |
| Rust workspace | 139 중 138 통과 + 1 간헐 실패(`full_stack.rs` `remote_direct_both_directions_then_revoke` — B7 이전부터, UI·B8과 무관) · clippy `-D warnings` 통과 · Windows 대상(`x86_64-pc-windows-gnu`) check·clippy 통과 |
| Python(릴리스 도구) | 99 통과 |

## Gate

| Gate | 판정 | 근거 |
|---|---|---|
| A Samsung Share | PARTIAL | 입력 분류·진단 로그·폴더 선택 대체 경로 구현, 분류 표 시험. 에뮬레이터에서 앱 안 폴더 보내기 → 구조·빈 폴더 그대로 도착. **삼성 내 파일의 실제 Intent · 트리 권한 공유 경로 NOT TESTED**(Galaxy 실기 필요) |
| B Android UI | PARTIAL | 에뮬레이터 스크린샷 24장(홈·전송·기록·공유 미리보기 × 밝은·어두운·글자 1.3·2.0배) — 세로 한 글자 줄바꿈 없음. 실기·가로 화면·수신 승인 창 NOT TESTED |
| C Windows UI | PARTIAL | 화면 8 × 너비 4 × 테마 3 머리 없는 렌더 시험(패닉·가로 잘림 없음, 연결 문장 1회), 토큰 대비 4.5:1. **실제 Windows 렌더링·Mica·고대비·트레이만 남은 수신 NOT TESTED** |
| D Folder Navigation | PARTIAL | Core 목록·경로·상태 구분(빈 폴더·권한 없음·원본 없음·위치 접근 불가·링크) 시험 PASS. 더블클릭·메뉴·뒤로 화면 조작 NOT TESTED |
| E Detail Classification | PASS(자동) | 숫자 정의 확인(추천 방법 수), 저장값 갱신, 후보 없음 이유, 폴더 제외. 실제 DB(읽기 전용)로 경위 확인 |
| F Archive Planner | PASS(자동) | 폴더 후보·안의 파일 수·크기·빈 폴더·사유 구분·이름 충돌·폴더 2개 계획·원본 없음 |
| G Checkbox & Commit | PARTIAL | 선택 해제 반영·실행 대상 일치는 컨트롤러 시험 PASS. 화면에서 체크박스 클릭 NOT TESTED |
| H Filesystem Safety | PARTIAL | 같은 볼륨·다른 볼륨 경로·구조 보존·지문 검증·중단 복구·원본 변경·충돌·되돌리기 PASS. 실제 외장 디스크·디스크 가득 참(계획 단계 공간 검사만) NOT TESTED |
| I Data Consistency | PASS(자동) | 소속·물리 모음·최종 경로·다시 계획 시 "이미 이 모음 폴더"·되돌리기 뒤 상태. 이전 기록 재조정은 필요 없음(레코드 정상 — 실제 DB 확인) |
| J Existing Regression | PARTIAL | 자동 시험 전체. 기기 간 실기 재시험 NOT TESTED |
| K Visual QA | PARTIAL | Android 에뮬레이터만. Windows·macOS 화면 NOT TESTED |
| L Resource & Performance | NOT TESTED | 측정하지 않음(성능 향상을 주장하지 않는다) |

## 승인 시나리오(지시서 §21)

1(Android 폴더 → Mac 보관, P0): 구간별 자동 시험은 통과, **실기 전 과정 NOT TESTED**. 2(폴더 2개 보관): 컨트롤러 시험 PASS. 3(빈 세부 분류): PASS(자동). 4·5(Windows): NOT TESTED. 6(되돌리기): PASS(자동).
