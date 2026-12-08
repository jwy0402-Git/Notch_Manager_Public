# v0.1.3 B9 — 기준선 감사 (2026-11-22)

- 브랜치 `feat/quota-latest-cli-windows`, HEAD `1f02138`(v0.1.3_B8 게시본), 작업 트리 깨끗함, `stash@{0}` 1건(건드리지 않음).
- 버전 0.1.3 · Build 8 → 9(`project.pbxproj` 단일 출처). 선반 DB 스키마 v7 → v8.
- B8 산출물 `dist/v0.1.3_B8` 보존. B9 시작 전 자동 시험: Swift Core 822 통과.

## 구성요소 판정

| 구성요소 | 판정 | 근거 |
|---|---|---|
| 폴더 = 레코드 하나(`ArchiveTree`, 보관·되돌리기) | REUSE | B8 그대로 — 자식 레코드를 만들지 않는다 |
| 폴더 안 보기(`ArchiveFolderBrowser`) | REUSE | 읽기 전용 탐색 |
| 메타데이터 추출(`ArchiveMetadataExtractor`) | REUSE | EXIF+Offset > EXIF > QuickTime > 파일명 > 알 수 없음. 수정일은 촬영일로 쓰지 않음 |
| 분류 엔진(`ArchiveSubgroupEngine`) | EXTEND | 입력에 폴더 구조·종류 추가, 방법 3개 추가(받은 폴더·종류·연도) |
| 후보 수집(`ArchiveAutoReviewRunner.subgroupSuggestions`) | REPAIR | 폴더 제외·보관 필수 조건 제거 → `ArchiveCollectionClassifier` |
| 세부 폴더 이동(`ArchiveSubgroupPlanner/Executor`) | REUSE | 물리 방식의 낱개 파일에 그대로 |
| 저널·되돌리기(`ArchiveMover.reassign/undo`) | REUSE | 낱개 파일의 논리 소속 |
| 폴더 안 파일 열거·캐시·논리 소속 | NEW | `ArchiveNested.swift`, 스키마 v8 |
| 분류 계획·적용·되돌리기 | NEW | `ArchiveClassification.swift` |
| 세부 분류 화면 | EXTEND | 머리(집계·범위·분석), 방식 선택, 계획, 되돌리기 |
| Smart Backup | OUT OF SCOPE | 폴더 안 파일의 세부 모음 소속은 백업하지 않음(알려진 한계) |
| Auto-Review(완전 동일·유사 사진)의 폴더 안 파일 | OUT OF SCOPE | 낱개 파일만(알려진 한계) |
| Proximity Navigation · Transfer History | 변경 없음 | — |

## 지시서 §3.3 질문(코드 근거)

| | 답 | 근거(B8 기준) |
|---|---|---|
| A 분류 질의가 파일만? | 예 | `ArchiveAutoReviewRunner.swift:166` `!$0.isDirectory` |
| B 재귀 열거 코드? | 있음(분류용 아님) | `ArchiveTree.walk`, `BackupTreeScanner.scan` |
| C 열거 결과가 분류로? | 아니오 | 입력은 레코드로만 만듦(같은 파일 167행) |
| D 폴더 안 파일이 레코드? | 아니오(열람만) | `ArchiveTree.swift` 머리말, `syncInbox` |
| E 소속이 폴더 단위만? | 예 | `collection_members.file_id` → `file_records` FK |
| F 직접 자식이어야? | 예 | 소속 레코드 + `primary == 이 모음` |
| G DIRECTORY를 조용히 제외? | 러너가 명시적으로 제외 | 165행 주석, `ArchiveSubgroupAvailability.folders` |
| H 촬영일 없으면 제거? | 아니오 | 시간 방법에서만 미분류. 다만 적용률 30% 미만이면 방법이 탈락 |
| I Auto-Review가 최상위만? | 예 | `members(of:)`만 |
| J 숫자와 목록의 범위가 다름? | 같은 함수, 숫자는 저장값 | `refreshSubgroupMethodCount` |
| K 보관 상태가 분류를 막음? | 예 | `lifecycle == .archived`(163행), `physicalFolder == nil`이면 계획 차단 |
| L 제외 사유 기록? | 집계만 | 파일별 사유 없음 → B9에서 `nested_entries.exclusion`에 남김 |
