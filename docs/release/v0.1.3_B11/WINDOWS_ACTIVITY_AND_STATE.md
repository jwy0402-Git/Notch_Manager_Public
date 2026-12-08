# Windows 통합 활동과 상태 표시 (v0.1.3 B11, 감사 3.1·3.2·4.1~4.4)

## 모델(`src/activity.rs`)

전송 기록(`TransferView`)과 텍스트 메시지(`MessageSummary`)는 **합치지 않는다**(저장 파일도 따로). 화면용으로만 `ActivityItem`으로 투영한다.

| 필드 | 뜻 |
|---|---|
| kind | 파일 · 폴더 · 텍스트 |
| direction | 보냄 · 받음 — 아이콘(위·아래 화살표) + 방향 색 + 문장 |
| level | 진행 · 행동 필요 · 문제 · 끝남 — 표식 모양과 색, 카드 테두리 |
| route | 같은 네트워크 · 원격 · USB — **상태가 아니다**, 색 없는 칩 |
| progress | 진행 중인 파일·폴더만. 승인 대기에는 막대가 없다 |
| location | 받은 것이 놓인 곳(폴더는 폴더 루트) |

정렬: 행동 필요 → 진행 중 → 끝난 것(최신 순, 날짜 묶음). 필터: 전체·진행 중·보냄·받음·실패 × 모든 종류·파일·폴더·텍스트 × 검색(이름·상대 기기).

## 진행 요약

- 모든 화면 위: "2건 보내는 중 · 1건 받는 중 · 대기 1건" + 전체 진행률.
- 속도·남은 시간은 `SpeedMeter`가 0.5초 이상 간격으로 **두 번 이상 잰 뒤에만** 보인다. 재지 못하면 숫자를 만들지 않는다.
- 바이트가 100% 갔어도 엔진이 완료라고 하기 전에는 99%와 "받는 쪽 확인을 기다리는 중".

## 받은 파일의 위치(감사 2.6·2.8)

`PRESENT` · `MISSING_AT_KNOWN_LOCATION`("기록한 위치에 없음(옮겨졌거나 지워졌을 수 있습니다)") · `VOLUME_UNAVAILABLE` · `PERMISSION_REQUIRED` · `UNKNOWN`.
`MOVED_AND_TRACKED`는 없다 — Windows 쪽은 받은 뒤의 이동을 추적하지 않는다(추적 없이 "옮겨졌다"고 말하지 않는다).

## 시험

`activity.rs` 단위 7개, 화면 시험 `activity_is_one_list_…` · `activity_never_shows_completed_before_the_engine_does` · `global_progress_is_visible_…` — PASS. 실제 진행 중 화면: **NOT TESTED**.
