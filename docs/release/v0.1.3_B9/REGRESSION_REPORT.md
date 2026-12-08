# 회귀 (Gate L)

| 영역 | 판정 | 근거 |
|---|---|---|
| File Tray · Folder Navigation · Transfer History | PASS(자동) | 코드 무변경, Core·App 시험 전체 통과 |
| Archive Planner · 보관·되돌리기 | PASS(자동) | 무변경. 분류 전후 보관 계획 동일(앱 시험) |
| 세부 폴더 이동(B8 물리 방식) | PASS(자동) | 기존 `SmartArchiveSubgroupTests` 통과, `physicalModeMovesOnlyLooseFiles` |
| Auto-Review(완전 동일·유사) | PASS(자동) | 무변경. `subgroupMethods` 숫자는 새 후보 기준으로 계산 |
| Smart Backup · 중복 분석 · 복원 | PASS(자동) | 무변경(경고 1건 정리: 닿지 않는 `default`). 백업 시험 전체 통과 |
| Proximity Navigation | 변경 없음 | — |
| NotchBridge Android | NOT TESTED | 코드 무변경 — B8 APK 그대로. 다시 돌리지 않음 |
| NotchBridge Windows(엔진·IPC) | PASS(자동, Mac 호스트) | Rust 155 통과 + 기존 간헐 실패 1(`full_stack.rs:239`, B7부터) |
| NotchBridge Windows(창·트레이 실동작) | NOT TESTED | 러너·실기 미실행 |
| LAN · 원격 실기 | NOT TESTED | 해당 코드 무변경 |

동작이 바뀐 것(의도):
- 세부 분류 후보에 보관하지 않은 낱개 파일과 폴더 안 파일이 든다. "세부 분류안 N" 숫자가 달라질 수 있다.
- "세부 분류" 버튼이 Auto-Review 요약 없이도 보인다.
- 세부 분류의 기본 적용이 "하위 폴더로 이동"에서 "소속만"으로 바뀌었다(이동은 방식에서 고른다).
- `ArchiveSubgroupResult.created`는 지워진 빈 세부 모음을 더 이상 담지 않는다.
