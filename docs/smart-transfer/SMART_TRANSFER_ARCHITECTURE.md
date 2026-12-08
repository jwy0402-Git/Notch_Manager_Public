# Smart Transfer Shelf & Intelligent File Archive — 구조와 계약 (v0.1.2_B1)

기존 File Tray의 확장이다. 새 상위 탭·새 트레이를 만들지 않았고 NotchBridge 전송 엔진은 바꾸지 않았다.
이 문서는 TRANSFER_HISTORY_SCHEMA / INTELLIGENT_ARCHIVE_RULES / ARCHIVE_SAFETY_AND_RECOVERY / FILE_LOCATION_TRACKING /
HISTORY_RESET_POLICY를 한 곳에 묶었다(지시서 §19 — 문서 수보다 감사 가능성).

## 1. 구성

```
File Tray (기존 탭)
├── 머리 줄: [수신함 n | 기록] + (수신함) Galaxy로 보내기 주 버튼 / (기록) 검색
├── 수신함: 결과 배너(Undo) · 보관 기간 알림(Snooze) · 정리 제안 줄 · 기존 파일 목록(썸네일·우클릭 메뉴)
├── 기록: 필터(전체·보냄·받음·정리됨·실패) · 기간 · 날짜 묶음 · 상세(전체 경로)
└── 시트: 정리 검토·승인 / 규칙 / 기록 관리·초기화 / 파일 상세 / 트레이 설정

App   SmartArchiveController (MainActor 어댑터, NotchWindowController 소유 — 탭과 무관하게 동작)
      ← FileTrayStore.onScanned/onRemoved/follow(bridge)   ← NotchBridgeController.snapshot
Core  Notch_ManagementCore/SmartArchive/
      ArchiveDatabase(SQLite3, WAL) · ArchiveSchema(user_version) · ArchiveStore(+History, +Rules, +Retention)
      ArchiveMetadataExtractor · ArchiveFilenameHint · ArchiveClassifier · ArchiveRules/Template
      ArchiveMover(저널·복구·Undo) · ArchiveLocator/Volumes/Paths/Hashing · ArchiveHistoryPeriods
```

- DB: `~/Library/Application Support/NotchIsland/SmartArchive/archive.sqlite`(0600, 폴더 0700). QA 번들은 `NOTCH_QA_DATA_ROOT` 아래.
  단위·UI 테스트 모드는 메모리 DB — 사용자 DB를 열지 않는다(`SmartArchiveController.defaultDatabaseURL`).
- 파일 내용은 저장하지 않는다(경로·메타데이터·해시만). 같은 수신 파일을 복사해 두지 않는다.
- 외부 클라우드 AI 없음. 분류는 메타데이터·규칙 기반.

## 2. 데이터 (스키마 v1)

| 테이블 | 내용 |
|---|---|
| `file_records` | 고정 ID(UUID) · 파일명 · 현재/처음/마지막/아카이브 경로 · 크기 · SHA-256 · quick hash · 출처(받음·드롭) · 보낸 기기 · 세션 · 수신 시각 · lifecycle · 위치 상태 · Bookmark · 볼륨 UUID · 메타데이터(촬영 시각·출처·오프셋·GPS·파일 생성/수정·크기·길이) · 분석 상태 |
| `transfer_sessions` / `transfer_items` | 방향 · 상대 기기 · 시작/완료 · 파일 수 · 바이트 · 결과 / 원래 이름·크기·MIME·확장자·전송 시각·보낼 때/받았을 때 경로 스냅샷·상태·오류·SHA-256 |
| `transfer_tombstones` | 사용자가 지운 이력 항목 — 엔진의 최근 기록에서 다시 만들지 않는다 |
| `history_fts` | FTS5 trigram — 파일명·경로(전송 당시·현재·아카이브)·기기·카테고리·태그·방향. NFC로 정규화 |
| `archive_operations` | 이동 저널(아래 4) |
| `archive_rules` · `classification_decisions` | 사용자 규칙 · 숨긴 제안 |
| `settings` | 아카이브 위치 · Snooze · 레거시 이전 표시 |

**마이그레이션**: `user_version` 0 → 1을 트랜잭션 하나로. 이전 엔진 기록(`transfer-history.json`, 최대 200건)은 한 번만 옮기고
`migration.legacyTransferHistory.v1 = "<옮김>/<전체>"`로 건수를 남긴다(진행 중이던 전송은 건너뜀). 수신함은 스캔마다 "추가만" 동기화 —
파일을 옮기거나 지우지 않는다. 기존 JSON은 그대로 둔다(엔진이 계속 쓴다).

**경로 키**: `ArchivePaths.canonical` = 부모 폴더의 실제 경로(링크·/private 해석) + 파일명. `standardizedFileURL`은 파일이 있을 때만 /private를 떼어
지운 직후의 같은 파일이 다른 키가 됐다(앱 테스트에서 재현·수리). 한글 경로는 파일 URL이 NFD로 주므로 조회는 NFC·NFD를 모두 보고,
검색 본문·검색어는 NFC로 맞춘다.

**Lifecycle**: RECEIVED·REGISTERED·ANALYZING·CLASSIFICATION_PROPOSED·USER_APPROVED(수신함) → MOVING·VERIFYING → ARCHIVED.
트레이에서 사라짐 = LEFT_TRAY(삭제로 단정하지 않음), ✕·비우기 = REMOVED, 저장 폴더 변경 = OUTSIDE_INBOX, 실패 = FAILED.

## 3. 분석 · 분류 · 규칙

- 등록(스캔 즉시)과 분석(백그라운드, 동시 2개, `.utility`)을 분리했다. 미리보기·분석 실패가 목록 표시를 막지 않는다.
- 해시: 전송 기록의 SHA-256을 그대로 쓴다(다시 해시하지 않음). 드롭한 파일은 256MB 이하만 전체 해시, 그보다 크면 quick hash —
  2.6GB MKV를 첫 실행에 읽지 않는다. 다른 볼륨 이동 때는 전체 해시로 검증한다.
- 분석 결과 저장은 분석 열만 고치는 한 문장이다(레코드 전체를 다시 쓰면 그 사이의 ✕·이동 상태를 덮어쓴다 — 앱 테스트에서 재현·수리).
- 제안 순서: 완전 중복(SHA-256) → 사용자 규칙(우선순위) → 같은 수신 세션 → 같은 시간대(장소) → 연속 파일명 → 형식별(검토 필요).
  근거 문장과 신뢰 구간(높음·중간·낮음·검토 필요)만 보이고 확률 수치는 쓰지 않는다. 숨긴 제안은 같은 파일 묶음으로 다시 나오지 않는다.
- 규칙 조건(AND): 형식 · 파일명(* 와일드카드) · 촬영일(없으면 수신일) 기간 · 보낸 기기 · 수신 세션 · 태그 · GPS 반경.
  템플릿 토큰 `{root} {category} {yyyy} {MM} {dd} {yyyy-MM} {yyyy-MM-dd} {device} {type}`. 값의 `/`·`..`는 지워 템플릿 밖으로 나가지 않는다.
  충돌하면 우선순위가 이기고 나머지는 후보로 보인다. GPS가 없다고 특정 카테고리로 단정하지 않는다.
- 기본 아카이브 위치 `~/Documents/Personal Archive`(검토 화면에서 바꿈). 기본 템플릿 `{root}/{category}/{yyyy}/{yyyy-MM}`.

## 4. 안전한 이동 (저널 · 복구 · Undo)

DB와 파일 시스템은 하나의 원자적 트랜잭션이 아니다 — 단계마다 저널을 먼저 남긴다.

```
같은 볼륨: planned → moving(rename) → finalized → committed
다른 볼륨: planned → [용량 확인] → copying(.notchmanager-archive-<id>.part) → copied → [SHA-256 대조] → verified
           → finalized(rename) → [DB 위치 갱신] → sourceRemoved → committed
```

- 목적지를 덮어쓰지 않는다(이름이 겹치면 " (1)"). 목적지 무결성 확인 전에는 원본을 지우지 않는다.
- 재시작 `recover()`: planned·copying·copied → 원본 유지, 임시 파일 삭제, 수신함 복귀 / moving(목적지만 있음)·verified(임시 파일 해시 일치)·
  finalized·sourceRemoved → 끝까지 진행. 판단이 서지 않으면 아무것도 지우지 않고 실패로 남긴다.
- DB 갱신 실패 후에도 저널이 finalized로 남아 복구가 위치를 갱신한다.
- Undo: 원래 경로로 되돌린다. 원래 자리에 다른 파일이 있으면 덮어쓰지 않고 그 항목만 실패로 알린다.
- 중복: 기본 "기존 유지"(옮기지도 지우지도 않음), "둘 다 보관", "나중에 검토". 자동 삭제 없음.
- 사용자 승인(검토 화면의 "승인 — n개 이동") 없이는 이동하지 않는다.

## 5. 파일 위치 추적

- 아카이브 확정 때 Bookmark(보안 범위 없음 — 비샌드박스) · 볼륨 UUID · 확인 시각을 남긴다.
- 확인: Bookmark를 `.withoutMounting`으로 풀어 바깥 이름 변경·이동을 따라간다(LOCATION_UPDATED) → 볼륨이 연결되지 않았으면 STORAGE_OFFLINE
  (삭제로 보지 않음) → 경로가 있으면 VERIFIED → 아니면 FILE_MISSING(Bookmark가 있었음) / LOCATION_UNKNOWN.
- 기록 상세: 열기 · Finder에서 보기 · 경로 복사 · 위치 다시 확인 · 다시 연결(사용자가 파일 지정) · 아카이브 이력 · 메타데이터.

## 6. 이력 삭제 · 초기화

| 동작 | 지우는 것 | 남기는 것 |
|---|---|---|
| 선택 · 기간 · 보냄 · 받음 · 전체 (Mode A) | 전송 세션·항목·검색 색인(+tombstone) | 실제 파일, 파일 레코드, 아카이브 정보, 규칙, 수신함, 위치 추적 |
| 관리 정보 전체 초기화 (Mode B) | Mode A + 분류 결정 + 규칙 + 이동 저널 + 수신함 밖 파일 레코드(아카이브 색인) + 분석 캐시 + Snooze | 실제 파일(수신함·아카이브), 수신함 파일 목록, 저장 폴더·아카이브 위치 설정 |

- 지우기 전에 영향 건수(항목·세션)를 보이고 한 번 더 확인한다.
- 전송이 진행 중이거나 아카이브 이동 중이면 거부한다.
- 이력을 지워도 수신함에 파일이 남아 있으면 보관 기간 알림은 남는다(알림은 파일 레코드 기준).

## 7. 보관 기간 알림

아카이브하지 않은 수신함 파일의 수신 시각 기준: 0~6일 보통 · 7~13일 정리 권장 · 14~29일 정리 필요 · 30일 이상 장기 미정리.
수신함 위 한 줄(파일 수·용량·가장 오래된 일수 → 정리하기 / 나중에). Snooze(1일·7일)는 그 사이 더 높은 단계가 되면 풀린다.
macOS 알림 센터는 쓰지 않았다(새 권한 요청이 생기므로 사용자 확인이 필요).

## 8. Galaxy로 보내기 (사용자 요청)

머리 줄 오른쪽 고정 위치의 주 버튼(높이 30pt, 강조색, 기기 이름·선택 개수·온라인 점). 신뢰한 기기가 여럿이면 옆 ▾ 메뉴.
선택이 없으면 흐리게 두고 안내한다. 전송은 이 명시적 동작으로만 시작한다(드롭만으로는 보내지 않음 — 기존 규칙). 선택 바의 작은 "보내기" 글자 버튼은 없앴다.
