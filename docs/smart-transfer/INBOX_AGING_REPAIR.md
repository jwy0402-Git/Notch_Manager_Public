# v0.1.2_B2 수신함 보관 기간 수리

## 1. 결함

B1은 보관 기간을 `FileTrayItem.addedAt`(= 파일 **생성일**)로 셌다. Finder 이동·날짜 보존 복사는 생성일을 그대로 둔다(실측, APFS):

| 동작 | 생성일 | addedToDirectoryDate |
|---|---|---|
| 2020년 파일을 트레이 폴더로 이동 | 2020-01-02 그대로 | 이동한 시각 |
| 같은 폴더 안 이름 변경 | 그대로 | 그대로 |
| 날짜 보존 복사(`cp -p`, Finder 복사) | 그대로 | 복사한 시각 |
| 밖으로 나갔다 돌아옴(아카이브 → Undo) | 그대로 | 돌아온 시각 |

실사용 데이터에도 증상이 있었다: 오늘 Finder로 넣은 PNG(생성일 10-14)가 B1 기준 19일 → "정리 필요"(사본 점검, `qa/v0.1.2_B2/migration-dry-run.txt`).
Galaxy 수신 파일은 엔진이 생성일을 바꾸지 않아 생성일 ≈ 수신 시각이라 증상이 드러나지 않았다.

## 2. 시각 구분

| 의미 | 저장 위치 |
|---|---|
| CaptureDate | `capture_date`(EXIF·영상) |
| FileCreationDate / FileModificationDate | `fs_created` / `fs_modified` |
| TransferReceivedAt | `transfer_items.transferred_at`(받음) |
| **AddedToInbox(보관 기간 기준)** | **`inbox_entered_at` + `inbox_entered_source`(v2 신설)** |
| ArchivedAt | `archive_operations.updated_at`(committed) |
| LastVerifiedAt | `last_verified` |

`received_at`(B1)은 이력·분류의 "파일 날짜" 대체값으로 남기고 보관 기간에는 쓰지 않는다.

## 3. 규칙 (`ArchiveModels.swift` `ArchiveInboxEntry`, `ArchiveStore.swift`, `ArchiveSchema.swift` v2, `ArchiveRetention.swift`)

- 근거 우선순위: 전송 수신 시각(`transfer`) > 폴더에 들어온 시각(`directoryAdded`) > 날짜 폴더 이름 0시(`folderDate`, 하루 단위) >
  처음 본 시각(`observed`, 새 등록) / 확인 불가(`unknown`, 이전 데이터 — 값은 이 버전이 처음 확인한 시각이며 화면에 "확인 안 됨"으로 표시).
- **생성일은 어떤 경우에도 쓰지 않는다.** 미래 시각(5분 넘게 앞섬)은 근거로 쓰지 않는다.
- 등록할 때 한 번만 기록 — 재스캔·재시작·Undo로 바뀌지 않는다(Undo는 같은 레코드를 되살린다).
- 같은 내용을 새 세션으로 다시 받으면 새 파일·새 레코드·새 유입 시각(수명 주기 분리).
- 단계: 0~6일 보통, 7~13 권장, 14~29 필요, 30+ 장기. "일수"는 달력 기준(`Calendar.dateComponents(.day)`, 같은 시각 기준 — 서머타임 주는 167시간도 7일).
  유입 시각이 아직 없으면 0일(거짓 경보 방지). 알림은 삭제로 이어지지 않는다.
- 마이그레이션 v1 → v2: 트랜잭션 하나로 열 추가 + 전송 수신 기록이 있는 파일 채움. 나머지는 앱이 파일 시스템 근거로 채움(`backfillInboxEntries`, 수신함 레코드만).
  파일 DB는 올리기 전에 같은 폴더에 `archive.sqlite.v1-backup`(VACUUM INTO, 0600)을 한 번 남긴다(실패해도 마이그레이션은 트랜잭션이라 안전, 로그만).
- 화면: 상세 "수신함에 들어온 시각 · 근거"(생성일과 분리).

## 4. 검증

| 사례 | 증거 | 결과 |
|---|---|---|
| Finder에서 옮긴 2020년 파일 | Core `newRegistrationUsesDirectoryAdded`·`creationDateIsIgnored`, 앱 `movedOldFileIsNotLongTerm`(실제 이동) | 보통, 근거 directoryAdded |
| 폴더 시각 없음 | Core `registrationFallbacks` | 날짜 폴더 → 처음 본 시각 |
| 재스캔·재시작·되돌아온 파일 | Core `entryIsWrittenOnce`(파일 DB 다시 열기) | 처음 값 유지 |
| 아카이브 후 Undo | Core `undoKeepsOriginalEntry`(실제 파일 이동) · **GUI**(QA, 24장 승인 → 되돌리기) | 원래 유입 시각 유지(DB: 10-18 16:45, 되돌린 시각 아님) |
| 같은 내용 재수신 | Core `reReceivedContentHasOwnLifecycle` | 별도 레코드·별도 시각 |
| Galaxy에서 방금 받은 과거 사진 | 수신 파일은 전송 수신 시각 기준(Core·마이그레이션) | 보통 |
| 경계 0·6·7·13·14·29·30일, 1분 전 | Core `tierBoundaries`(Asia/Seoul) | 기대 단계 |
| 서머타임 | Core `daylightSavingBoundary`(America/New_York 3월) | 7일 = 권장 |
| 알림 | **GUI**(QA): 전송 기준 15일 → "정리 필요 · 24개", Finder로 넣은 2020년 파일은 알림 대상 아님 | PASS |

## 5. 남은 한계

- 트레이 목록 정렬은 여전히 생성일 기준이다(오래된 파일을 넣으면 목록 아래에 놓임) — 보관 기간과 무관, 후속 개선 후보.
- B1 시절 아카이브했다가 B2에서 되돌린 파일은 다음 동기화 때 폴더 시각(되돌린 시각)으로 채워진다(근거 표시는 directoryAdded).
