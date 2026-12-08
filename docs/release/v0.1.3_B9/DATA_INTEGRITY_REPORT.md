# 데이터 무결성

## 자동 시험으로 확인한 것
- 논리 분류 전후 디스크 상태(경로·크기·수정 시각 전체 목록) 동일 — `reportedScenario`, `archivedFolderStillClassifies`.
- 상위 모음 소속 수 불변(23) — 폴더 안 파일이 최상위 항목으로 복제되지 않는다.
- 되돌리기 뒤 직접 넣은 소속·그 전부터 있던 세부 모음 유지.
- 폴더 없음: 캐시·소속 보존, 같은 이름의 다른 폴더를 잇지 않음 — `missingFolder`.
- 세부 모음 삭제 시 논리 소속만 함께 사라지고 파일은 그대로 — `scopeAndCleanup`.
- v7 → v8: 기존 표 정의 불변, 새 표 4개만 추가, 다시 실행해도 같음 — `migrateV7toV8`.

## 실제 DB 사본 확인(2026-11-22, 읽기 전용 백업 → 임시 사본)
`sqlite3 … .backup`으로 만든 사본에 v8 스크립트를 두 번 적용.
- user_version 7 → 8
- 행 수 불변: file_records 2,499 · collections 60 · collection_members 3,869 · archive_operations 3,917 · collection_reviews 6
- 기존 표 정의 불변, `integrity_check` ok, `foreign_key_check` 0건
- 사본은 확인 뒤 지웠다. 실제 DB·실제 폴더는 열지 않았다(사용자 모음에서 분석을 실행하지 않음).

Swift 마이그레이션 코드(`ArchiveSchema.migrate`) 자체는 합성 v7 DB로 시험했다. 실제 DB에서의 첫 실행은 B9 설치 때 일어나며 그때 `archive.sqlite.v7-backup`이 생긴다.

## Smart Backup과의 관계
백업 매니페스트는 바꾸지 않았다. 폴더 안 파일의 세부 모음 소속은 백업·복원되지 않는다(파일은 폴더와 함께 백업됨). 논리 전용 세부 모음은 백업에서 빈 모음 폴더 노드가 된다(코드 확인 — 실행 시험 없음).
