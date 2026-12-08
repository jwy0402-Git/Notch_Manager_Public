# v0.1.2_B3 — Semantic Collection · Manual Grouping · Archive Review Repair

증거 구분: **자동**(CI) · **실제 파일**(Core 소스로 만든 도구, 생성 JPEG, 이 Mac 내장 APFS) · **실사용 DB 사본**(작업 전 백업 사본, 읽기 전용 확인) ·
**GUI**(QA 번들 0.1.2 / 3, 별도 데이터·Bridge 꺼짐, 실제 마우스 이벤트 + AX) · **실기**(이번 차수 없음).

## 1. 감사 (Stage 0)

| 항목 | 확인 결과 |
|---|---|
| Git | `feat/quota-latest-cli-windows` · `e7b7749` + 미커밋 작업 · stash 1개 그대로 · 백업 `~/Desktop/NotchManager_v012B3_Start_20261103_103658`(patch · untracked tar · 실사용 DB `.backup` · 설정 plist · 신뢰 기기 · dist 매니페스트 · SHA256SUMS) |
| 버전 | 시작 0.1.2 / 2(8개 구성) → 0.1.2 / 3. `NotchManager_v0.1.2_B3.zip` 없음(충돌 없음). `NotchBridge_v0.1.2_B3.apk`는 Android versionCode 3(B2와 함께 게시)이며 macOS 패키지와 별개 |
| 수신 → 분석 | 엔진이 `FileTray/<yyyy-MM-dd>/`에 확정 → `FileTrayStore.follow(bridge)` 재스캔 → `SmartArchiveController.inboxDidChange` → `ArchiveStore.syncInbox` → 분석(동시 2, `ArchiveMetadataExtractor`) |
| 분류 | `ArchiveClassifier.propose` — 중복 → 규칙 → 세션 → 시간·장소(40분·400m) → 연속 파일명 → 형식(연/월 템플릿, 대안) |
| 승인 · 이동 | `ArchiveReviewSheet` 승인 → `ArchiveMover`(저널, 같은/다른 볼륨, SHA-256 검증, 복구, Undo, 덮어쓰기 없음) — 재사용 |
| Finder | 결과 배너·상세의 "Finder에서 보기"만 있었고, 보관 위치·모음 폴더 열기는 없었다 |
| 보관 위치 | 설정 `archive.root`(기본 `~/Documents/Personal Archive`), 비샌드박스 앱(`app-sandbox` false) — 보안 범위 Bookmark 만료는 해당 없음, 파일 위치는 일반 Bookmark로 추적 |
| 보호 목록의 "Compact Tools Widget" | v0.1.0_B2에서 사용자 결정으로 삭제된 위젯 — 다시 만들지 않았다 |

## 2. Travel Atlas 벤치마크 (Stage 1, 읽기 전용 · 원본 수정 없음)

`/path/to/Travel Atlas` — TypeScript(Electron + Node 서버, `node:sqlite`). Swift는 `native/atlas-media/main.swift`(ImageIO/AVFoundation 프로브)뿐.

| 대상 | 발견 | 판단 |
|---|---|---|
| Context Binding | 미디어 → 여행·일정·순간·장소가 모두 단일 열(1:1), 조인 테이블 없음. 파일 ID = 내용 해시 | 다대다 모음에 맞지 않음 — 모델·패턴만 참고(3) |
| Manual Override | `manual_override` JSON + `classification_mode`, `userDecided()`로 재분석 건너뛰기, 순위(manual > confirmed > auto), 전파는 미리보기 후 사용자 선택 | **패턴 채택**: 소속 출처 순위(user > rule > legacy), 사용자 지정 파일은 자동 제안 제외, 규칙은 제안만(승인 후 소속) |
| 관찰된 결함 | 일정 교체 때 연결만 지우고 수동 지정이 남아 사라진 대상을 가리킴 · 일부 쓰기가 주 경로를 우회 | 모음 삭제 = 소속·제외·규칙 대상을 한 트랜잭션으로 · 소속 쓰기는 `ArchiveStore` 모음 API 하나(단일 작성 경로) |
| Persistent Classification | 규칙·태그·인물 테이블 없음(메뉴는 비활성 자리) | 해당 없음(4) — 규칙→모음 제안은 NotchManager 쪽에서 새로 구현 |
| 썸네일 · 작업 큐 | 512px 디스크 캐시·`loading="lazy"`, 작업 1개·중단은 실패 처리(재개 없음) | 참고만 — NotchManager는 Quick Look 썸네일 + 지연 격자, 이동 저널로 재시작 복구 |

## 3. 모음 구현 (Stage 2~4, 9)

- **개념 분리**: 모음(사용자 의미 분류) ≠ 하위 묶음(이번 차수: 나누기로 표현) ≠ 규칙(추천) ≠ 보관 경로(`archive_folder`, 처음 보관 때 고정 — 이름을 바꿔도 같은 폴더).
- **스키마 v3** (`ArchiveSchema.applyV3`, 다시 실행해도 안전):
  `collections(id, name, name_key, note, cover_file_id, archive_folder, date_subfolders, origin, legacy_key, created_at, updated_at)` ·
  `collection_members(collection_id, file_id, source, reason, created_at)` — 다대다, 출처 `user|rule|legacy` ·
  `collection_exclusions(collection_id, file_id, created_at)` — 사용자가 뺀 파일(규칙이 다시 제안하지 않음) · `archive_rules.target_collection_id`.
  이름 비교는 Swift에서 NFC + 소문자(`name_key`, SQLite NOCASE는 ASCII만). 폴더는 APFS(대소문자 무시)에 맞춰 같은 키로 충돌 검사.
- **API**(`ArchiveCollections.swift`): 만들기 · 이름 바꾸기(ID·소속·폴더 유지) · 추가(직접 지정은 규칙·이전 연결을 올리고 제외를 해제) · 빼기(제외 기록) ·
  합치기(합집합, 강한 출처, 규칙 대상 이전) · 나누기(새 모음 + 원래 모음 제외) · 삭제(파일 그대로) · 요약(SQL 집계) · 이전 보관 폴더 연결(한 번).
- **우선순위**: ① 사용자 직접 지정(자동 제안에서 제외) ② 저장된 규칙(대상 모음이 있으면 "모음에 추가" 제안 — 승인 후 소속, 이동 없음, 충돌은 우선순위 + 후보) ③ 신뢰할 수 있는 메타데이터(세션) ④ 추론(시간·장소 묶음, 연속 파일명) ⑤ 형식·연/월(대안).
- **이전 보관 데이터**: v3 이전에 보관한 파일은 실제 폴더별 "이전 보관" 모음(출처 legacy)으로 한 번만 연결 — 파일은 옮기지 않는다. 사용자가 지운 연결은 다시 만들지 않는다.
- **트랜잭션 겹침**: `ArchiveDatabase.transaction`이 이미 트랜잭션 안이면 SAVEPOINT로 겹친다(나누기처럼 API가 API를 부르는 경우).
- **지시서 모델과의 대응**: Collection = `collections` · CollectionItem = `collection_members`(+ `collection_exclusions`) · ArchiveRule = `archive_rules`(+ `target_collection_id`) ·
  ArchiveJob = 기존 이동 저널의 배치(`archive_operations.batch_id`, 종류 archive/undo/relocate/relocateUndo) — 새 작업 표를 만들지 않았다.
  모음 설명(`note`)·대표 파일(`cover_file_id`)은 스키마에만 있고 편집 UI는 없다(목록의 대표 썸네일은 가장 이른 파일 — 촬영일, 없으면 받은 시각).

## 4. 보관 검토 · 계획 · 실행 (Stage 5~8)

- **UI**: File Tray 안의 [수신함 | 모음 | 기록](새 상위 탭 아님). 모음 목록(대표 썸네일, 개수·기간·위치 유무, 보관 전/보관됨, 출처), 모음 상세 시트(이름 편집 — 저장할 때만 확정·입력 중 보관 막음,
  격자/목록 미리보기 — 크기·촬영·받은 시각·위치 유무·보낸 기기·소속 출처·상태, 모두 선택·Shift 범위, 빼기·나누기·합치기·삭제), 수신함 선택 바 "모음에 추가"(새 모음/기존 모음, 이름 검증·폴더 이름 미리보기),
  제안 검토 화면(분류 방식 표시, "모음으로 만들기" — 제안 제목 미리 채움, "기존 모음에 추가", 규칙→모음 제안 승인), 규칙 편집기(결과: 폴더 정리 제안 또는 모음 추가 제안), 파일 상세(소속 모음), 트레이 행(소속 모음 표시).
- **보관 방식**: Mode A(기본) `보관 위치/<모음 폴더>/` — 날짜·장소가 달라도 한 폴더. Mode B(선택) `…/<모음 폴더>/<yyyy>/<MM>`. 사용자가 만든 모음은 기본 꺼짐, 저장된 정책은 그대로.
- **계획(Dry Run, `ArchiveCollectionPlanner`)**: 파일을 바꾸지 않고 파일별 원본·대상·상태를 낸다 — 이동 · 이름 충돌(이동기와 같은 "이름 (1)" 규칙, 계획 안의 같은 이름도 피함) ·
  중복(대상 폴더에 같은 내용) · 이미 이 모음 폴더 · 보관됨(그대로) · 다른 모음 폴더(빼앗지 않음) · 원본 없음/작업 중(확인 필요) · 폴더. 막는 문제: 보관 위치 없음, 다른 모음이 같은 폴더.
- **승인 · 실행**: "보관하기 — n개 이동"이 승인이다. 계획의 요청만 기존 저널 이동기에 넘긴다(임시 복사 → SHA-256 검증 → 확정 → DB → 원본 정리, 재시작 복구, Undo, 덮어쓰기 없음). 결과 배너: 되돌리기, **실패한 파일만 다시 시도**.
- **이미 보관된 파일(사용자 결정 반영)**: 기본은 그대로 둔다. 계획에서 "이미 보관된 파일도 모음 폴더로 옮기기"를 켜고 승인한 경우만 **재배치**(`ArchiveOperationKind.relocate`) —
  실패·중단은 이전 보관 위치·보관 상태로 정리, Undo(`relocateUndo`)는 이전 보관 폴더로 돌아가고 보관 상태 유지. 이동기는 이제 원본의 현재 파일 이름으로 대상 이름을 정한다(계획 예측과 일치).
- **복사 방식**: 기존 정책(이동)을 유지 — 복사 보관은 이번 차수에 넣지 않았다.

## 5. Finder (Stage 7)

`ArchiveFinder`(순수 함수) → 컨트롤러가 연다: 보관 위치 열기(`NSWorkspace.open`), 모음 폴더 열기(정해진 폴더에 보관 파일이 모두 있으면 그 폴더, 폴더가 하나면 그 폴더, 여럿이면 파일을 선택해 표시),
파일 표시(`activateFileViewerSelecting`). 보관 전 모음 · 보관 위치 없음(삭제·외장 분리) · 기록된 파일 없음은 **다른 폴더를 열지 않고** 문구로 알리고 위치 재지정을 안내한다.

## 6. 데이터 · 마이그레이션 (`qa/v0.1.2_B3/migration-dry-run.txt`)

실사용 DB 백업 사본(SHA-256 `ed6c0fa3…`, 점검 전후 동일): v2 → v3, `archive.sqlite.v2-backup` 생성, 파일 63·전송 63·작업 46·규칙 0 보존, 이전 보관 연결 2개 모음
(`사진 2026 2026-09` 43장 · `사진 2026 2026-11` 3장, 출처 legacy), 경로 변경 0, 재실행 0. 가상의 "주말 소풍"(46장 전체) 계획: 재배치 끔 → 이동 0·그대로 46 / 켬 → 46장 모두 `주말 소풍` 폴더, 원본 누락 0.

## 7. 성능 (`qa/v0.1.2_B3/collection-scale.txt`, 생성 JPEG — 9·10·11월, 장소 5곳, 세션 84개)

| 파일 수 | 모음 만들기 | 구성 읽기 | 계획 | 실제 이동 | Undo | 메모리 |
|---|---|---|---|---|---|---|
| 100 | 0.001초 | 0.000초 | 0.001초 | 0.08초 | 0.08초 | 7 MB |
| 1,000 | 0.004초 | 0.004초 | 0.012초 | 0.84초 | 0.81초 | 23 MB |
| 3,000 | 0.013초 | 0.014초 | 0.043초 | 2.48초 | 2.61초 | 31 MB |

모두 실패 0, 폴더 하나에 전부, Undo 전부. 미리보기 격자는 `LazyVGrid` + Quick Look 썸네일(보이는 칸만, 기존 캐시) — 원본을 메모리에 올리지 않는다. 분석은 기존대로 동시 2(제한), 취소·재시도·진행 저장은 기존 분석/저널 경로.
선택 상태는 화면 상태라 백그라운드 분석·목록 갱신이 지우지 않는다(트레이 ID = 경로 해시, 상세 시트 = 모음 ID 고정).

## 8. 테스트

- 자동: Core 612(B2 592 → +20, 모두 `SmartArchiveCollectionTests`의 신규 테스트; 보관 기간 테스트는 버전 기대값만 `currentVersion`으로 갱신), 앱 583(B2 579 → +4), 릴리스 49, Android 단위, 커버리지 31.23%, 경고 23 = 23. 앱 빌드 중 발견·수리: 본문 타입 검사 시간 초과(본문 분리), 신규 경고 1건(MainActor 메서드 참조 → 클로저).
- 실제 파일 — 재배치 중단 지점 복구(`qa/v0.1.2_B3/relocate-fault.txt`, 도구 `tools/qarelocate-main.swift`, 게시 후 현재 Core 소스로 빌드): 이전 연/월 폴더에 보관된 파일을 모음 폴더로 재배치하는 도중 6개 지점에서 "앱 종료"를 흉내 내고 재시작 복구 →
  같은 볼륨(실제 중단 3/6) · 디스크 이미지(실제 중단 5/6) 모두 **복구 정합 6/6, Undo 정합 6/6**(확정된 재배치는 이전 보관 폴더로 복귀·ARCHIVED, 되돌려진 재배치는 Undo 대상 없음·파일 그대로).
  판정: 파일 한 곳·ARCHIVED·archivePath 일치·SHA 보존·진행 중 작업 없음·`.part` 없음. **불일치 0건.** 재배치 회차는 `archiveOne`이 중단 오류를 정리 없이 그대로 던지는 실제 경로라 강제 종료 흉내에 해당한다.
  Undo 회차(같은 볼륨 2/6 · 디스크 이미지 4/6 오류 발생, 정합 6/6, 두 번째 Undo 후 정합 6/6 — 덮어쓰기·사본 없음)는 **Undo 중 오류 정리 + 재Undo 안전** 확인이다.
  `undo()`는 오류를 받으면 rollBack을 먼저 실행하므로 Undo 도중 강제 종료 복구는 이 도구로 흉내 내지 못했다(다음 차수: `undo()`도 중단 오류를 그대로 던지게 해야 시험 가능).
- 신규 Core 테스트 범위: 만들기·이름·빈/중복 이름(NFC·대소문자) · 다대다 · 빼기=제외 · 출처 우선순위 · 삭제 정책 · 합치기·나누기 · 규칙 충돌 · 날짜 하위 폴더 · 경로 정리·폴더 충돌 ·
  이름 충돌·중복·계획 안 같은 이름 · 보관된 파일(그대로/재배치/다른 모음) · 실제 파일 보관·재배치·Undo · 재배치 중단 복구 · 현재 이름 재배치 · Finder 대상 · 권한 실패 · v2→v3 재실행 · 이전 보관 연결(한 번) · 3,000개 규모.
- 정정: 테스트 이름의 "반쯤 된 DB도 복구"는 `applyV3`를 **직접** 부를 때만 성립한다. `migrate`는 user_version이 이미 3이면 바로 돌아가므로, 표 없이 버전만 3인 DB는 일반 경로로 고쳐지지 않는다.
  `applyV3`와 버전 기록은 한 트랜잭션이라 이 코드의 중단으로는 그런 상태가 생기지 않으며, 작업 중간 빌드가 설치된 경우에만 해당한다 — 다음 차수 후속.
- GUI(QA 번들, 2026-11-03 11:00~11:09, 수리 확인 11:15~11:16) — 시나리오 결과는 9절.

## 9. GUI 시나리오 (QA 번들, `qa/v0.1.2_B3/screens/`)

| 시나리오 | 결과 | 확인 |
|---|---|---|
| A 날짜가 다른 세 파일 → 한 모음 | PASS | Shift-클릭 범위로 9/4·10/15·11/2 선택(s02) → "모음에 추가" → "주말 소풍" 3개, 연/월 끔 |
| B 장소가 다른 파일 | PASS | 서울·제주·위치 없음 → "위치 있음 2/3", 한 모음 |
| C 세션이 다른 파일 | PASS | 서로 다른 수신 세션 3개 + 합치기로 이전 보관 3장 추가(6개) |
| D 이름 바꾸기 | PASS | 이전 보관 모음 → "가을 소풍", ID `5783B6CB…`·구성 3 유지(s08) |
| E 미리보기 · 구성 | PASS | 격자 썸네일·촬영 시각, 개수 = DB 소속(s05) |
| F 경로 미리보기 | PASS | 연/월 켜면 "…/주말 소풍/2026/09 외 2개 폴더", 끄면 원래대로(s06) |
| G Finder | PASS | 모음 폴더 열기 → `주말 소풍` 창, 보관 위치 열기 → `archive` 창, 파일 표시 → 해당 폴더(시험 창만 닫음) |
| H 충돌 · 중복 · 중단 | PASS(충돌) | 미리 있던 `IMG_002.jpg`는 그대로, 새 파일은 `IMG_002 (1).jpg`(계획 = 결과, s05·s07). 중단 복구는 GUI가 아니라 Core 실제 파일 테스트 + `qarelocate`(8절) |
| 재배치 · Undo | PASS | 이전 보관 3장 → 모음 폴더(`relocate` 3), 되돌리기 → 이전 폴더·보관 상태 유지(`relocateUndo` 3) |
| 제안 → 모음 · 사용자 우선 | PASS | 검토 카드 "분류 방식", "모음으로 만들기"(제목 미리 채움, s12) → 24장 모음 → 자동 제안 7건·35개 → 5건·8개, 행에 모음 표시(AX로 확인 — 스크린샷 s13은 관계없는 시스템 충돌 대화상자가 패널을 가려 증거에서 제외) |
| 재시작 유지 | PASS | QA 앱 재실행 후 모음 2개 유지, 이전 보관 연결 재실행 안 함(s14) |
| GUI에서 찾은 결함 | 수리 · 재확인 | ① 상세를 열면 이름 칸이 비어 보관이 막힘 → 수리, 이름 채워짐(s15b) ② 보관 때 바뀐 이름이 원래 이름으로 보임 → 실제 이름(s15), 이동기도 현재 이름 사용 |
| GUI 규모(1,000~3,000장) | CONDITIONAL | GUI는 3~6장으로만 조작. 규모는 Core 도구로만 측정(7절). 알려진 비용: 상세 시트가 다시 읽을 때 선택을 `selection.filter { loaded.contains … }`로 거르는 O(선택 × 구성) — 3,000장 전체 선택이면 약 900만 번 비교(주 스레드) |
| 작은 패널 크기 · 키보드 Focus · VoiceOver | NOT TESTED | |
| I 기존 전송 회귀 | 자동만 | 엔진 무변경(13절 해시), NotchBridge 테스트 통과. 실기 재시험 안 함 — 새 실기 PASS를 주장하지 않는다(B2 실기 결과는 참고) |

GUI 시나리오 A~H·재배치·제안·재시작은 **수리 전 QA 번들**에서 실행했다. 수리 후 다시 만든 번들에서는 상세 시트(이름 채움 s15b, 현재 파일 이름 s15)만 다시 확인했다.
이동기가 현재 파일 이름으로 대상 이름을 정하도록 바꾼 부분은 Core 테스트(`renamedOnDiskKeepsCurrentName`)로만 확인했다. 시험 중 사용자의 Finder "다운로드" 창이 한 번 닫혀 바로 다시 열었고, 이후 시험 창만 이름(NFC 비교)으로 닫았다.
실제 앱은 11:00~11:09, 11:15~11:16에 QA 번들을 띄우려고 멈췄다가 다시 실행했다.
10:57~11:17 사이 Homebrew Python 3.12가 종료 처리 중 SIGSEGV로 7번 충돌했다(보고서 `~/Library/Logs/DiagnosticReports/Python-2026-11-03-*.ips`, 책임 프로세스 `orca-terminal-host`, 부모 zsh/bash). 출처는 확정하지 못했다 — 릴리스 스크립트는 `python3`(3.14)를 쓰고 게시·검증은 성공했다. 같은 유형이 11-02에도 3건 있다. s13에 찍힌 충돌 대화상자가 이것이다.

## 10. 한계 · 후속

- 이미지 유사도 제안 없음(dHash 미구현) · 복사 방식 보관 없음 · 수신함 필터 선택 없음(필터 UI 없음).
- 수신함 "모두"는 하나 이상 고른 뒤 나타나는 선택 바에만 있다(Cmd+A 없음). 모음 상세 시트에는 "모두 선택"이 있다.
- 보관 작업(대량 이동)의 진행률 표시·취소는 없다 — 3,000장 이동 약 2.5초(내장 APFS), 느린 외장 볼륨에서는 더 길 수 있다. 중단은 저널 복구로 정리된다.
- 모음에 넣었지만 아직 보관하지 않은 파일은 정리 제안에서는 빠지지만 보관 기간 알림("정리 권장/필요")에는 계속 잡힌다(`ArchiveRetention.summarize`가 수신함 파일 전체를 셈).
- 합치기는 확인 없이 바로 실행된다(파일은 옮기지 않고 되돌리기는 나누기로만 가능).
- 재배치 뒤 비게 된 이전 연/월 폴더는 남는다(삭제하지 않음 — 의도된 보수적 동작이지만 정리 안내 없음).
- Undo 도중 앱이 종료되면 복구가 Undo를 끝내지만 원래 작업의 `undone_by`는 비어 남는다. 이후 "되돌리기"는 덮어쓰지 않고 "이전 위치에 파일 있음"으로 거부된다(B1 이동기부터의 동작, 정합성 문제 아님).
- 보관 기록 초기화(Mode B)가 이제 모음·소속·제외도 지운다. 초기화 확인의 영향 건수에는 모음 수가 표시되지 않는다.
- Undo 도중 강제 종료 복구는 시험하지 못했다 — `undo()`가 중단 오류를 받아 먼저 정리하므로 흉내 낼 수 없다(코드 변경 필요, 다음 차수).
- `--mac-only` 게시의 새 매니페스트에는 dist에 남아 있는 APK 항목이 없다(B2 매니페스트는 `dist/old`에 보존). `--verify`는 APK를 보지 않으므로 별도 검증했다.
- 실제 앱은 11:39에 B3로 설치했고, 첫 실행의 v3 마이그레이션·이전 보관 연결 결과가 사본 점검과 같았다(11절). GUI로 설치본을 조작해 확인하지는 않았다.

## 11. 릴리스

| 항목 | 값 |
|---|---|
| 명령 | `env -u JAVA_HOME zsh Notch_Management/make_app.sh --mac-only` (Android 소스 변경 없음 — versionCode 4를 같은 소스로 다시 만들지 않음) |
| 빌드 시각 | 2026-11-03T02:18:37Z (11:18 KST) |
| Git | `e7b7749` + 미커밋 작업 · `source_snapshot_sha256` `15165fd67cb41c6d65e1d2d98f215f7b8a521cbc2285f6fea894a3c268604518` = 게시 뒤 다시 계산한 값 |
| macOS | `dist/NotchManager_v0.1.2_B3.zip` · SHA-256 `67acb1779f7272290845faa4da9ea29f7a1db2954946b0dcd5e389966c6eee4c` · 206,725,552 B · 0.1.2 / 3 · `NTS.Notch-Management` · Apple Development 서명 · `codesign --deep --strict` OK · CDHash `3ff05a5c8850fa6dea56d87ae4f60704e2fd095d` · 키·DB 파일 0 |
| Android(현재 산출물, 변경 없음) | `dist/NotchBridge_v0.1.2_B3.apk` · SHA-256 `d364d106…`(B2 게시 기록과 일치) · v2 서명 · 인증서 `F8DC7C1C…DCCB` = 고정값. 새 매니페스트(`--mac-only`)에는 android 항목이 없어 `--verify`가 APK를 보지 않으므로 별도로 검증했다 |
| 이전 산출물 | `dist/old/NotchManager_v0.1.2_B2.zip`(`8fb029b4…` 일치) + `NotchManager_v0.1.2_B2.release.json` · 그 밖의 이전 산출물 그대로 |
| 게시 후 검증 | `--verify` PASS — `JAVA_HOME` 없음·있음 모두. 게시 뒤 증거(`qarelocate`·`relocate-fault.txt`·보고서 보정, s13 제외)를 더한 뒤 다시 실행해도 PASS(ZIP SHA-256 = 매니페스트) |
| 설치 | 2026-11-03 11:39 사용자 요청으로 설치 — 게시 ZIP의 앱 그대로(CDHash `3ff05a5c…`)를 `Notch_Management/Notch Manager.app`에 교체, 이전 B2 앱은 `_backups/Notch Manager.20261103-113858.app`. 설치 전 실사용 DB 백업 `~/Desktop/NotchManager_v012B3_PreInstall_20261103_113812`(무결성 ok, SHA-256 `20ebc050…`). 첫 실행: v2 → v3, `archive.sqlite.v2-backup` 생성(v2), 파일 63·전송 63·작업 46·규칙 0 보존, 파일별 경로·상태 스냅샷 설치 전 = 후 = v2-backup(`ca64ba99…`), 이전 보관 모음 2개(43·3, legacy), 보관 파일 디스크 누락 0, 무결성 ok, Bridge 수신 대기 53317, 충돌 보고 없음 |
| Git | 커밋·푸시·태그 없음, stash 그대로 |

## 12. 판정 · Gate

**종합: CONDITIONAL** — 기능·데이터 보존·게시는 통과했다. 실기 재시험, GUI 대량 조작, 접근성은 확인하지 않았다.

| Gate | 결과 | 근거 |
|---|---|---|
| A 의미 모음(서로 다른 월·장소·세션 → 한 모음, 다대다, 이름 바꿔도 ID·폴더 유지) | PASS | Core 테스트 · GUI A~D · 실사용 DB 사본 |
| B 보관 검토(미리보기·이름 편집·분류 방식·경로 미리보기·사용자 우선) | PASS | GUI E·F·제안 → 모음 |
| C 무결성(계획 = 결과, 덮어쓰기 없음, 중단 복구, Undo, 재배치) | PASS | 강제 종료 복구: Core 실제 파일 테스트 + `qarelocate` 재배치 회차 불일치 0건(같은 볼륨·디스크 이미지) · Undo 중 오류 정리·재Undo 안전 · GUI H·재배치. Undo 도중 강제 종료는 미시험 |
| D Finder(보관 위치·모음 폴더·파일 표시, 대상 없으면 다른 폴더 열지 않음) | PASS | GUI G · 앱 테스트 `finderWithoutTarget` |
| E 회귀 | 자동만 | CI 전체 통과 · 보호 파일 해시 동일(13절) · 실기 재시험 없음 |
| F 릴리스 | PASS(mac-only) | 11절 · `--verify` PASS · B2 산출물 보존 |
| 규모 1,000~3,000 | CONDITIONAL | Core 실측 통과(7절) · GUI는 3~6장만(9절) |

## 13. 변경 범위 증명

B3 시작 백업(`e7b7749` + `tracked.patch` + `untracked.tar.gz`)을 scratch에 다시 풀어 현재 트리와 파일 단위로 비교했다(실제 repo는 건드리지 않음).

- **추가 9개**: Core `ArchiveCollections.swift` · `ArchiveCollectionPlanner.swift` · 앱 `SmartArchiveController+Collections.swift` · `CollectionViews.swift` · `CollectionDetailSheet.swift` ·
  테스트 `SmartArchiveCollectionTests.swift` · `SmartTransferB3AppTests.swift` · 이 보고서 · `dist/old/NotchManager_v0.1.2_B2.release.json`. 그 밖에 `qa/v0.1.2_B3/`(도구·기록·스크린샷).
- **변경**: Core `ArchiveClassifier` · `ArchiveDatabase` · `ArchiveMover` · `ArchiveRetention` · `ArchiveRules` · `ArchiveSchema` · 앱 `SmartArchiveController` · `FileTrayView` · `ArchiveFileDetailSheet` ·
  `ArchiveReviewSheet` · `ArchiveRulesSheet` · `HistoryManagementSheet` · `TransferHistoryPanel` · `TrayHeaderViews` · 테스트 `SmartArchiveInboxAgingTests` · `project.pbxproj`(버전 3) · `RELEASES.md` · `dist/release.json`·`dist/reports/*`(게시 산출물).
- **삭제 0개**(비교 대상은 Git이 추적하거나 무시하지 않는 파일 — 무시되는 ZIP·APK 등 릴리스 산출물의 이동·보존은 11절에서 따로 확인했다. B2 ZIP은 `dist/old`로 이동).
- **보호 대상 — 시작 시점과 해시 동일**: NotchBridge 엔진(Core·앱·Bridge 뷰 13개) · Proximity(3개) · Glass(`Design/` 2개) · Android 소스(41개) · 인증서 고정값 · NotchBridge 테스트(3개). Dust는 HEAD 대비 변경 0·미추적 0.
- **사용자 데이터**: 실사용 DB(`~/Library/Application Support/NotchIsland/SmartArchive`)는 user_version 2 그대로, `v2-backup` 없음(`v1-backup`만). 시작 백업 사본 SHA-256 `ed6c0fa3…` 변함없음. 실행 중인 설치본 `Notch_Management/Notch Manager.app`은 0.1.2 / 2. QA는 모두 별도 데이터(scratch)에서 했다.
