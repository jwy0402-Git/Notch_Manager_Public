# 보관과 분류의 분리

- 분류 계획(`ArchiveClassificationPlan`)과 보관 계획(`ArchiveCollectionPlan`)은 서로를 보지 않는다.
- "분류 적용" 버튼: `plan.canExecute` = 문제 없음 + 소속을 만들거나 옮길 항목 1개 이상. 보관 계획의 이동 수와 무관.
- "보관" 버튼: 기존 그대로(`plan.moving.count == 0`이면 비활성).
- 이미 보관된 폴더: 다시 분석·분류 가능, 파일 이동 없음, `archive_operations` 변화 없음(폴더 안 파일은 저널을 타지 않는다).
- 폴더를 통째로 옮겨도(보관·되돌리기) 폴더 안 파일의 소속은 폴더 레코드를 따라간다.

시험: `archivedFolderStillClassifies`(보관 계획 이동 0 → 분류 4건 적용, 저널 행 수·디스크 상태 불변, 폴더 이동 뒤 소속 유지), 앱 시험 `analyzeApplyUndo`(분류 전후 보관 계획 동일).
