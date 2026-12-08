# v0.1.2_B3 동일 빌드 수리 — Collection Reorganization · Physical Archive Relocation · Release Notes

증거 구분: **자동**(Core·앱·릴리스·Android·Dust 테스트, 게이트) · **실제 파일**(Core 소스로 만든 도구, 생성 데이터, 내장 APFS + hdiutil 디스크 이미지) ·
**실사용 DB 사본**(작업 시작 백업 사본) · **GUI**(QA 번들 `NTS.Notch-Management.qa`, 합성 데이터, 실제 마우스 이벤트 + AX, 수리 후보 1) · **실기**(없음).

## A. 판정

- **CONDITIONAL** — Version **0.1.2** / Build **3**(변경 없음). 기능·자동·실제 파일·GUI 핵심 시나리오는 통과. 조건: ① 게시하지 않음(같은 식별자의 게시본이 있어
  `publish_release.py`가 거부하며, 덮어쓰기는 금지) — 게시 여부·식별자는 사용자 결정 ② GUI 뒤 고친 5건은 자동 테스트·빌드로만 확인(GUI 재확인 없음)
  ③ 17:14에 이 세션 밖에서 루트 `make_app.sh`가 실행돼 실제 앱이 수리 소스 빌드로 교체되고 실사용 DB가 v4로 올라갔다(K절 — 데이터 무손실 확인, 되돌리기는 사용자 결정).
- 게시 자격: 현재 `dist/`에는 올릴 수 없다(같은 Version·Build의 다른 패키지 = 금지 사항). 후보 산출물은 `dist/` 밖에 보관.

## B. 감사 (Stage 0)

| 항목 | 결과 |
|---|---|
| 시작 상태 | `feat/quota-latest-cli-windows` · `e7b7749` + 미커밋 · stash 1개 그대로 · 소스 스냅샷 `15165fd6…` = 게시 B3와 동일(재계산) |
| 백업 | `~/Desktop/NotchManager_v012B3R_Start_20261103_132910`(tracked.patch · untracked.tar.gz · 실사용 DB `.backup`(v3, integrity ok) · dist 해시 · HEAD · stash 목록) |
| 기존 모음 모델(B3) | `collections`(archive_folder = 처음 보관 때 고정, 이름과 별개) · `collection_members`(다대다, user > rule > legacy) · `collection_exclusions` |
| 데이터 흐름 | 모음 계획(Dry Run) → 저널 이동기(archive/undo/relocate/relocateUndo) — 소속 변경은 이동과 별개 트랜잭션이었다 |
| B3 한계(이번 요구와 충돌) | 이름을 바꿔도 폴더 유지 · 합치기가 확인 없이 원래 모음 삭제 · 다른 모음 폴더 파일은 옮길 수 없음(빼앗지 않음) · 보관된 파일이 있는 모음 삭제/빼기 시 Finder와 어긋남 · 물리 위치 개념 없음 |
| 버전 표시 | 설정 화면 `Version x · Build y`(텍스트), 릴리스 노트 데이터 = `Notch_Management/RELEASES.md` |
| 보호 목록의 "Tools Widget" | v0.1.0_B2에서 사용자 결정으로 삭제 — 다시 만들지 않았다 |

## C. 재분류 구현

| 명령 | 동작 | 위치 |
|---|---|---|
| 다른 모음으로 이동 | 고른 파일을 대상 모음 폴더로 실제 이동 + 대상에 직접 지정 + 원래 모음에서 빼고 제외 기록. 보관 전 파일은 대상 폴더로 보관(B3 보관과 같은 경로). 이미 대상 폴더면 소속만(저널 `reassign`) | 상세 선택 바 |
| 모음에 추가 | 가상 소속만(물리 모음·경로 그대로, 복사 없음) — 문구로 알림 | 상세 선택 바 |
| 새 모음 만들기(나누기) | 승인할 때 새 모음 생성 → 고른 파일만 새 폴더로. 계획만으로는 모음·폴더가 생기지 않음. 하나도 못 옮기면 빈 새 모음을 지움 | 상세 선택 바 |
| 통합 | 여러 원래 모음(추가·제거 가능) → 대상 하나. 겹친 파일은 한 번만 이동·소속 하나. 원래 모음은 남는다(빈 모음 삭제는 별도 명령) | 목록 우클릭·상세 "모음 관리" |
| 전체 파일 이동 | 원래 모음 전체를 다른 모음으로(통합과 같은 실행기) | 목록 우클릭·상세 |
| 이름 바꾸기 | 이 모음에 **실제로 보관된** 파일이 있으면 새 이름 폴더로 옮기는 계획 → 승인. 같은 폴더의 다른 파일(소속 아님·DB에 없음)은 그대로. 보관된 파일이 없으면 이름만 | 상세 이름 칸 |
| 빼기 · 삭제 | 물리 모음 파일은 빼지 않고 이동으로 안내. 실제 보관 파일이 있는 모음은 지우지 않음(파일 삭제 ≠ 모음 삭제), 소속만 있는 모음·빈 모음은 확인 후 삭제 | 상세·목록 |

계획·실행은 Core 하나(`ArchiveReclassifyPlanner` → `ArchiveReclassifyExecutor`)를 화면과 테스트가 함께 쓴다.

## D. 물리 이동 엔진

- **저널(기존 상태 기계 재사용)**: 같은 볼륨 `planned → moving → finalized → committed`, 다른 볼륨 `planned → copying → copied → verified → finalized → source_removed → committed`,
  실패 `failed`/`rolled_back`, **새 `recovery_required`**(자동 판단 불가 — 원본·목적지를 지우지 않고 기록, 복구가 반복하지 않음). 지시서의 PLANNED…COMPLETED는 위 상태에 대응(VALIDATED = 계획·사전 검사, DB_UPDATED = finalized 직후 commitLocation).
- **소속을 같은 트랜잭션에**: 요청에 붙은 변경(`change_json` — 전·후 상태: 소속·제외·물리 모음·모음 이름/폴더)을 위치 갱신과 **같은 DB 트랜잭션**에서 멱등 적용. 복구·Undo도 같은 경로라 Finder 위치와 DB 소속이 갈라지지 않는다.
- **사전 검사(계획)**: 원본 존재 · 일반 파일(심볼릭 링크는 따라가지 않고 거부 — 이동기도 다시 거부) · 크기 · 대상 폴더가 보관 위치 안(경로 탈출 불가) · 다른 모음 폴더와 같음/겹침(이전 보관 폴더 포함, 예: 새 모음 "사진" vs `사진/2026/2026-09`) ·
  쓰기 권한 · 다른 볼륨 복사량 대비 남은 공간 · 이름 충돌(같은 이름·다른 내용 / 같은 이름·같은 내용) · 다른 이름·같은 내용(알림) · 진행 중 작업 · 대상 폴더의 낯선 항목(알림).
- **무결성**: 다른 볼륨은 임시 복사 → SHA-256 대조 → 확정. **원본 제거 직전에 원본 SHA를 다시 계산** — 바뀌었으면 원본을 지우지 않고 둘 다 남긴 뒤 `recovery_required`.
- **복구**: 확정 이후는 끝까지, 그 전은 원본 유지. 원본·목적지가 모두 없으면 추측하지 않고 `recovery_required`(레코드는 시작 상태·파일 없음). 끝난 작업이 남긴 이 앱의 `.part`만 다음 복구가 정리(분리됐다 다시 연결된 볼륨).
- **Undo**: 이동의 전 상태(소속·물리 모음·이름/폴더)까지 되돌린다. Undo 작업은 `undo_of`로 원래 작업을 가리켜, Undo 도중 종료돼도 복구가 끝내고 `undone_by`를 채운다(B3 잔여 해소). `undo()`도 중단 시뮬레이션을 정리 없이 던져 시험 가능.
- **충돌 정책**: 같은 이름·다른 내용 = 둘 다 보관(새 이름 "이름 (1)", 기본) / 건너뜀. 같은 이름·같은 내용 = 건너뜀(기본) / 둘 다 보관. 덮어쓰기는 어떤 경우에도 없음.
  "Link to Existing"·직접 입력 이름은 구현하지 않았다(L절).
- **빈 폴더 정리**: 이번 작업으로 파일이 빠진 보관 위치 안 폴더만, POSIX `rmdir`(비어 있지 않으면 실패 — 파일 삭제 불가), 위로 올라가되 보관 위치 직전까지. `.DS_Store`만 남은 폴더는 지우지 않고 알림.

## E. Finder 정합

| 단계 | 실제 결과(GUI, QA 보관 위치 기준) |
|---|---|
| 이동(A·B·C) | `사진/2026/2026-09/IMG_0902·0903.jpg`(서울·제주 GPS) → `주말 여행/` — 원래 폴더에서 빠짐, SHA 동일, 「모음 폴더 열기」가 Finder로 `Archive/주말 여행/`를 연다(경로 확인 후 그 창만 닫음, 사용자 Finder 창 변화 없음) |
| 통합(D) | `사진/2026/2026-11/` 3장 → `주말 여행/`(총 5). 빈 `2026-11` 폴더만 정리, 원래 모음은 빈 채로 남음 |
| 나누기(E) | `IMG_0904.jpg` → 새 `운동회/`(승인 전 모음·폴더 없음 확인) |
| 충돌(G) | `IMG_0901.jpg` → `가족/IMG_0901 (1).jpg`, 기존 `가족/IMG_0901.jpg` 내용 그대로. "건너뜀" 정책에서는 승인해도 변화 없음 |
| Undo | 이동 기록의 "이 묶음 되돌리기" → `사진/2026/2026-09/IMG_0901.jpg`로 복귀, 소속·물리 모음 복원, `undo_of`/`undone_by` 연결 |
| 이름 바꾸기(F) | 「사진 2026 2026-09 (이전 보관)」 → 「주말 소풍」: 보관 파일 3개 → `주말 소풍/`, DB에 없는 `메모.txt`는 `사진/2026/2026-09/`에 남음(폴더도 남음) |
| 최종 | `qa/v0.1.2_B3R/gui-final-tree.txt` — 앱의 모음별 물리 파일 수와 실제 폴더 내용이 일치 |

## F. 데이터베이스

- **스키마 v4**(`ArchiveSchema.applyV4`, 다시 실행해도 안전): `file_records.primary_collection_id`(REFERENCES collections ON DELETE SET NULL, 인덱스) ·
  `archive_operations.change_json` · `archive_operations.undo_of`. v4 단계는 v3 표를 먼저 다시 만든다 — 표 없이 user_version만 3인 DB도 복구(B3 잔여 해소). 올리기 전 `archive.sqlite.v3-backup`.
- **물리 모음**은 `fileColumns`·전체 행 `update(record)`에 넣지 않았다(오래된 행 사본이 사용자 지정을 덮는 함정 차단) — 전용 UPDATE(재분류 적용)로만 쓴다.
- **가상 소속**은 기존 `collection_members`(다대다). 지시서의 ArchiveItem/Collection/CollectionMembership/ArchiveJob/RelocationJournal/ClassificationOverride =
  `file_records`/`collections`/`collection_members`(+`collection_exclusions`)/`archive_operations.batch_id`/`archive_operations`(+`change_json`)/소속 출처 `user` + 제외 기록.
- **마이그레이션(기존 데이터)**: 이전 보관 파일은 옮기지 않고 그 폴더의 모음을 물리 모음으로 한 번 연결(`migration.primaryCollections.v1`). 실사용 DB **사본** 점검(`qa/v0.1.2_B3R/migration-v4-dry-run.txt`):
  v3 → v4 · integrity ok · v3-backup · 46/46 연결(43 + 3, 모두 디스크에 있음) · 경로·상태 스냅샷 전후 동일 · 두 번째 실행 0.
- **수동 지정 보호**: 이동한 파일은 대상에 `user`, 원래 모음에 제외 기록 → 규칙 제안이 되돌리지 않음. 재분석은 열 단위 갱신이라 물리 모음·경로를 건드리지 않음. 연결·채우기는 표식으로 한 번만.

## G. UI/UX

- 모음 상세: 파일 이름 필터 · "모두 선택/필터 결과 모두 선택"(⌘A) · Shift 범위 · 클릭 토글 · 선택 바 [다른 모음으로 이동 · 모음에 추가 · 새 모음 만들기 · Finder에서 보기 · 모음에서 빼기] ·
  파일별 "이 모음 폴더에 보관 / 가상 소속 — 실제 위치" · 요약 "이 폴더에 보관 n · 다른 위치(가상) m". B3 선택 재필터 O(n²) 제거.
- 모음 목록: 실제 폴더 · 사용자 지정/자동 구분 · 보관 수 · 우클릭 [열기 · 이름 변경 · 전체 파일 이동 · 다른 모음과 통합 · Finder에서 열기 · 모음 삭제] · "이동 기록".
- 재분류 검토: 원래/대상 모음, 선택 수·총 크기·이동 크기, 경로 미리보기(연/월 하위 폴더 선택 시 여러 폴더), 충돌 정책 2종, 빈 폴더 정리, 공간·같은/다른 볼륨·쓰기 권한,
  막는 문제·알림, 파일별 썸네일·포함 체크·원래 경로 → 최종 경로·상태, 지시서 문구의 명시적 확인("…Finder에서도 새로운 보관 위치에 표시됩니다"), 승인 전 변경 없음. 결과: 완료/실패·빈 폴더 정리·되돌리기.
- 이동 기록: 묶음별 시각·종류·바뀐 모음·이전 → 현재 경로·완료/실패/확인 필요/되돌림·Finder·마지막 묶음 되돌리기·"확인 필요·실패만" 필터.

## H. Release Notes

- **진입**: 설정의 `Version 0.1.2 · Build 3`(ⓘ) 버튼 → 시트. **출처**: 저장소 `RELEASES.md`를 앱 번들 Resources로 복사(프로젝트 리소스 단계에 추가 — 모든 빌드에 포함, 번들 사본 = 소스 확인).
- **구조**: 머리말을 분류만 — 상태/게시 → Release Status, 추가 → Added, 변경·개선·제거 → Improved, 수리 → Fixed, 알려진 한계·지원하지 않음 → Known Issues, 나머지 → 세부. 날짜는 상태 문장의 게시 시각만(없으면 "기록 없음").
- **정합성**: 번들 Version·Build와 정확히 같은 항목만 "이 빌드"(없으면 없다고 표시, 가까운 항목으로 대신하지 않음) — Core·앱 테스트로 확인.
- **B3 항목**: 게시본(2026-11-03 11:18, `67acb177…`)과 미게시 수리 후보 항목을 구분 — 머리말 "(동일 빌드 수리 후보 — 게시본에 없음)", 화면에 경고색 배지. 구현·검증한 것만 적었다.

## I. 시험 결과

| 범주 | 결과 |
|---|---|
| 자동 | Core **640** PASS(B3 612 → +28: 재분류·이름·충돌·복구·Undo·마이그레이션·Release Notes) · 앱 **588** PASS(583 → +5) · 릴리스 **50** PASS(49 → +1 동일 빌드 보호) · Android 단위 PASS · Dust **218** PASS · 커버리지 31.75%(하한 위반 0) · 경고 23 = 23 |
| 바뀐 B3 테스트 | `SmartArchiveCollectionMigrationTests.migrationIdempotent`의 버전 기대값 3 → `ArchiveSchema.currentVersion`(v4 추가에 따른 값 변경만, 안전 단언은 그대로). 그 밖의 B3 테스트는 그대로 통과(이름만 바꾸는 API·논리 합치기 API는 남아 있고 화면이 새 흐름을 쓴다) |
| 실제 파일 — 중단·복구 | `qa/v0.1.2_B3R/reclassify-fault.txt`: 같은 볼륨 이동 6/6·Undo 6/6, Undo 중 종료 6/6, 이름 바꾸기 중 종료 6/6 · 디스크 이미지 이동 6/6·Undo 6/6, Undo 중 종료 6/6 · 복사 뒤 볼륨 분리 → 원본 유지 → 재연결 뒤 `.part` 정리 PASS · 16MB 이미지 실제 공간 부족 → 계획 차단·이동기 거부·원본 그대로 PASS · **불일치 0**. (첫 실행은 "Undo 중 종료는 항상 완료"로 잘못 가정해 다른 볼륨 afterCopy 1건을 불일치로 셌다 — 상태는 정합(Undo 되돌림), 기준을 "완료 또는 되돌림 + 재Undo 안전"으로 고쳐 재실행) |
| 자동 — 지시서 16절 목록 | Archived Item Reclassification · Cross-month · Cross-location · Merge · Split · Primary Change · Secondary Preservation · Rename · Filename Conflict · Duplicate · Source Mutation · Permission Failure · Disk Full · Volume Disconnection · Recovery before/after DB · after Source Removal · Undo Conflict · Undo Crash · Manual Override · Legacy Migration(v3→v4, 반쯤 된 v3) · Finder Path · Release Notes Version Matching · Same-Build Artifact Protection — 모두 PASS |
| GUI(후보 1, 17:16~17:36) | K Release Notes PASS · 삭제 보호(실제 보관 파일 있는 모음 = OK만, 소속만 있는 모음 = 삭제·파일 유지) PASS · 보관 파일 빼기 차단 PASS · A·B·C 이동 PASS · J Finder PASS · D 통합 PASS · E 나누기 PASS · G 충돌(둘 다 보관/건너뜀) PASS · Undo(이동 기록) PASS · F 이름 바꾸기 PASS · 모음에 추가(가상) PASS · I 재실행 후 DB 스냅샷 동일 PASS. 사용자 입력 감지로 한 번 멈췄다가 사용자 응답 후 재개 |
| GUI에서 찾아 고친 것(후보 2) | ① 상세 계획 문구 "이름을 바꿔도 같은 폴더"(옛 동작) ② 대상을 고르기 전 "0개 파일을 '대상 모음'으로" 문구 ③ 상세 안의 검토 결과 "대상 모음 열기"가 아무것도 열지 않음 → 열 수 있을 때만 표시 ④ 열린 상세 시트의 대상 모음이 바뀌면 이전 상태(이름·파일 목록)가 남음(AX로 시트 뒤 행을 눌러 재현 — 마우스로는 불가하지만 이름 저장 시 다른 모음에 쓰일 위험) → 모음 ID로 화면 재생성 ⑤ Release Notes 배지의 고정 날짜 → 일반 문구. **GUI 재확인 안 함**(빌드·자동 테스트만) |
| H 충돌 중단(GUI) | GUI로 이동 도중 종료는 재현 불가(이동 ms 단위) — 실제 파일 도구로 검증 |
| L Galaxy 양방향 | **UNVERIFIED** — NotchBridge 코드 무변경(보호 파일 해시는 K절) |

## J. 산출물

| 항목 | 수리 후보 1 (GUI 대상) | 수리 후보 2 (GUI 수리 반영) |
|---|---|---|
| 위치 | `~/Desktop/NotchManager_v012B3_RepairCandidate_1/` | `~/Desktop/NotchManager_v012B3_RepairCandidate_2/` |
| ZIP | `NotchManager_v0.1.2_B3_repair-candidate-1.zip` · SHA-256 `a7753b30ad0b2e65297885c0bbf2128771c08dda684f712e4e84d43d7fdeadf5` | `NotchManager_v0.1.2_B3_repair-candidate-2.zip` · SHA-256 `2ef380f79032686c7b15cdec6be570a68fa943d0ff9dd136f529112cc93e5842` · 207,482,391 B |
| 앱 | 0.1.2 / 3 · `NTS.Notch-Management` · Apple Development · CDHash `4095667cb6d88e4ed7d6b7ab753d49f486b3b807` · `codesign --deep --strict` OK · Dust 포함 · 번들 RELEASES.md = 소스 | 0.1.2 / 3 · 같은 서명 · CDHash `0d0b31c658610ee4b8f531cc80430fbdb4355382` · `codesign --deep --strict` OK · Dust 포함 · 번들 RELEASES.md = 소스 |
| 소스 스냅샷 | `336a6c91…` · built_at 2026-11-03T07:25:54Z | `84c6a6fe…`(빌드 뒤 재계산 동일) · built_at 2026-11-03T08:40:57Z |
| 매니페스트 | `repair-candidate-1.staging-release.json`(스테이징 매니페스트, 게시용 아님) | `repair-candidate-2.staging-release.json` |
| 게시 | **하지 않음.** `dist/`는 작업 전후 해시 동일(`NotchManager_v0.1.2_B3.zip` `67acb177…` 그대로), `make_app.sh --verify` PASS. `make_app.sh --mac-only --stage-only`만 사용 | 같음. 권장 후보 = 2(1은 GUI 증거용으로 보존) |

## K. Git · 보존

- 브랜치 `feat/quota-latest-cli-windows`, HEAD `e7b7749`(변화 없음), stash 1개 그대로, **커밋·푸시·태그 없음**.
- 변경 파일(작업 시작 백업 대비, 삭제 0): 추가 9(Core `ArchiveAssignments`·`ArchiveReclassification`·`ReleaseNotes`, 앱 `SmartArchiveController+Reclassify`·`ReclassifySheet`·`ArchiveMoveHistorySheet`·`ReleaseNotesView`,
  테스트 `SmartArchiveReclassifyTests`·`SmartTransferB3RepairAppTests`) + 이 보고서 + `qa/v0.1.2_B3R/`(도구 4·기록 3·스크린샷 12) ·
  변경 16(Core `ArchiveSchema`·`ArchiveMover`·`ArchiveCollections`·`ArchiveCollectionPlanner`, 앱 `SmartArchiveController`·`+Actions`·`+Collections`·`FileTrayView`·`ShortcutsSettingsView`·`CollectionDetailSheet`·`CollectionViews`·`TransferHistoryPanel`,
  `SmartArchiveCollectionTests`(버전 기대값), `project.pbxproj`(RELEASES.md 리소스 — 버전 설정 변경 없음), `RELEASES.md`, `scripts/tests/test_release_pipeline.py`).
  NotchBridge·Proximity·Glass·Android·Dust 소스 변경 없음.
- **실사용 데이터 · 설치 앱 — 이 세션 밖의 교체(중요)**: 17:13~17:14:49에 루트 `make_app.sh`가 실행됐다(누가 실행했는지 확인 불가 — 이 세션의 명령에는 없음, 같은 Mac에 다른 Claude 세션 4개).
  결과: `Notch_Management/Notch Manager.app`이 당시 작업 트리(스냅샷 `336a6c91…` = 후보 1과 같은 소스)로 빌드돼 교체됐고(CDHash `6b106f8a…`), 게시 B3 앱(`3ff05a5c…`)은
  `_backups/Notch Manager.20261103-171449.app`으로 보존. 새 앱이 17:14:51에 실사용 DB를 v3 → v4로 올리고(`archive.sqlite.v3-backup` 생성) 물리 모음 46개를 연결.
  나는 이를 B3로 알고 17:16:02 정상 종료 → GUI QA 뒤 17:36:07 다시 실행(지금 실행 중인 실제 앱 = 그 빌드). **데이터 확인**: integrity ok · 파일 63/보관 46/작업 46 그대로 ·
  경로·상태 스냅샷 = 작업 시작 백업과 동일 · 보관 파일 누락 0 · 실사용 데이터에 대한 재분류 작업 0 — 사본 점검과 같은 결과. 되돌리기는 하지 않았다(사용자 결정).
- **되돌리는 경로(승인 시, 둘 중 하나)** — 확인 시점(17:4x) 기준 `archive.sqlite.v3-backup`과 실사용 DB는 데이터가 같다:
  파일 63·전송 항목 63·세션 10·작업 46·소속 46·모음 3, 최신 받은 시각 10:31:40·전송 09:50:02·작업 09:50:33·모음 11:46:06, 파일 행 해시(경로·상태·유입 시각·SHA) `cce5e1d9…` 동일.
  - **(가) B3 앱 + v3-backup(권장 복원)**: 실제 앱 정상 종료 → 현재 앱을 옆으로 옮기고 `_backups/Notch Manager.20261103-171449.app`(B3, `3ff05a5c…`)을 `Notch Manager.app`으로 →
    DB를 `archive.sqlite.v3-backup`으로 교체(현재 DB·WAL은 지우지 않고 보관). 위 확인 이후 새 전송·파일이 생겼다면 그만큼은 v3-backup에 없으므로 교체 직전에 같은 비교를 다시 한다.
  - **(나) B3 앱 + 현재 v4 DB**: B3는 v4 DB를 열 수 있지만 물리 모음·`change_json`·`undo_of`를 쓰지 않는다 — B3로 재배치·빼기를 하면 물리 모음 열이 실제 위치와 어긋난다.
    나중에 v4 빌드를 다시 설치하기 **전에** `primary_collection_id`를 NULL로 비우고 설정 `migration.primaryCollections.v1`을 지워 채우기가 다시 돌게 해야 한다. B3는 새 상태 `recovery_required`를 모른다(현재 실사용 DB에는 없음).

## L. 남은 문제

| 우선 | 내용 | 원인 | 영향 | 다음 |
|---|---|---|---|---|
| P1 | 게시 불가(같은 식별자) | 지시서가 Version·Build 고정 + 게시본 보존 | 후보는 `dist/` 밖에만 | 사용자 결정: 그대로 보관 / 새 Build(예: 0.1.2_B4)로 게시 |
| P1 | 실제 앱이 수리 소스 빌드로 바뀜 | 세션 밖 루트 `make_app.sh` 실행 | 실사용 DB v4(데이터 무손실) | 사용자 결정: 유지 / B3 복원(K절 경로) |
| P2 | GUI 뒤 고친 5건은 GUI 재확인 없음 | 사용자 사용 중 — 추가 GUI 세션 생략 | 문구·버튼 표시·시트 상태(낮음) | 다음 GUI 세션에서 확인 |
| P2 | 서로 다른 모음의 파일을 한 화면에서 일부씩 고르기 없음 | 상세가 모음 단위 | 모음별 이동·통합으로 처리 | 다음 차수 |
| P2 | "Link to Existing"·충돌 이름 직접 입력 없음 | 범위 | 자동 "(1)"·건너뜀만 | 다음 차수 |
| P2 | 대량 이동 진행률·취소 없음(B3부터) | 범위 | 느린 외장 볼륨에서 대기 | 다음 차수 |
| P3 | 대소문자만 다른 이름 변경은 폴더 이름 유지 | APFS 대소문자 무시 | 표시 이름과 폴더 대소문자 차이 | 필요 시 2단계 이름 바꾸기 |
| P3 | 이전 보관 연결이 이미 사용자 모음 폴더인 곳도 한 번 더 연결할 수 있음 | 연결은 v3 첫 실행 1회 — 사용자 모음이 먼저 있는 경우(QA 시드에서만 재현) | 실사용 불가(표식 이미 있음) | 기록만 |
| P3 | `.DS_Store`만 남은 폴더는 남김 | 파일 삭제 금지 원칙 | 빈 듯한 폴더 | 의도된 동작 |
