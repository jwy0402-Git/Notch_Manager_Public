# 폴더 안 파일의 데이터 모델 (스키마 v8)

## 원칙
폴더는 여전히 레코드 하나다. 안의 파일은 `file_records`에 넣지 않는다. 넣으면 생기는 문제(코드 근거):
- 보관 계획이 `members(of:)` 전체를 이동 후보로 삼아 폴더 안 파일을 꺼내 옮긴다(`ArchiveCollectionPlanner`).
- 폴더를 통째로 옮기면 자식 `current_path`가 낡는다(`current_path` UNIQUE, 저널 1작업 = 경로 1쌍).
- Smart Backup이 같은 파일을 두 번 싣는다(폴더 walk + 소속 레코드).
- 모음 최상위 항목 수가 부푼다.

## 식별
- 중첩 항목 = (폴더 레코드 ID, NFC 상대 경로). 엔진에는 가상 ID `n|<폴더 ID>|<상대 경로>`로 넘긴다(`ArchiveNestedID`).
- 실제 경로 = 폴더 레코드의 현재 경로 + 상대 경로. 매번 푼다 → 폴더를 통째로 옮겨도 소속이 따라간다.
- 내용 식별 = SHA-256(`nested_entries.sha256`) — 크기가 같은 파일이 있을 때만 계산한다. 이름·크기가 같다고 같은 파일로 보지 않는다.

## 표(추가만 — 기존 표는 바꾸지 않음)
| 표 | 키 | 내용 |
|---|---|---|
| `nested_scans` | folder_file_id | 상태(NOT_SCANNED·SCANNING·SCANNED·PARTIAL·FAILED·SOURCE_MISSING·PERMISSION_REQUIRED) · 파일/폴더 수 · 크기 · 제외 수 · 시각 |
| `nested_entries` | (folder_file_id, relative_path) | 크기 · 수정 시각(ns) · 확장자 · 촬영일 · 근거 · GPS · sha256 · 제외 사유 |
| `nested_members` | (parent_collection_id, folder_file_id, relative_path) | 세부 모음 · 적용 ID. PK가 "상위 모음 안에서 한 파일은 세부 모음 하나"와 재적용 멱등을 보장 |
| `classification_applications` | id | 상위 모음 · 방식 · 방법 · 저널 묶음 ID · 만든 세부 모음 · 개수 · 되돌린 시각 |

`CHANGED_SINCE_SCAN`은 저장하지 않고 읽을 때 판정한다(폴더 수정 시각 > 분석 시각).
모든 표는 `ON DELETE CASCADE`(폴더 레코드·모음을 지우면 함께 사라진다). 지시서의 `FolderReference`·`FolderContentEntry`·`ClassificationAssignment`에 각각 폴더 레코드+`nested_scans`, `nested_entries`, `nested_members`+`collection_members`가 대응한다.

## 논리 전용 세부 모음
`collections.parent_id`가 있고 `archive_folder`가 NULL인 모음(`createLogicalSubgroup`). `cleanupEmptySubgroups`는 `nested_members`가 있는 세부 모음을 지우지 않도록 고쳤다.
