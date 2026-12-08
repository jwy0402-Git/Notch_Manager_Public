# 재귀 분석 (ArchiveNestedScanner · ArchiveNestedAnalyzer)

- 읽기 전용(readdir·lstat·메타데이터 헤더). 파일을 옮기거나 쓰지 않는다.
- 한 폴더씩 깊이 우선으로 열고 결과는 (상대 경로, 크기, 수정 시각)만 모은다. 상한 200,000 항목 · 깊이 256(`ArchiveTree`와 같음).
- 링크는 따라가지 않는다 → 루트 밖으로 나가지 않고 순환도 없다. 숨김 파일(`.`으로 시작)·패키지(`isPackage`)·특수 파일은 열지 않고 사유와 함께 `nested_entries.exclusion`에 남긴다. `.DS_Store`는 무시.
- 이름은 NFC로 정규화해 저장한다(Finder NFD).
- 증분: 크기·수정 시각이 캐시와 같으면 다시 읽지 않는다. 보고: 그대로·새 파일·바뀜·사라짐·제외. `full`이면 전부 다시.
- 범위: 모음 전체 · 고른 폴더(`folderIDs`) · 실패한 폴더만(`failedOnly`) · 바뀐 파일만(기본) · 전부 다시(`full`). "미분류만"은 후보 수집의 기본 동작이다(이미 분류된 항목은 후보에서 빠짐).
- 중단: 파일마다 확인. 중단하면 읽은 만큼 저장하고 상태 PARTIAL — 다시 분석하면 이어서 읽는다.
- 폴더 없음: 상태만 SOURCE_MISSING으로 바꾸고 이전 분석 결과·소속은 지우지 않는다. 다른 경로를 임의로 잇지 않는다.
- 메인 스레드 밖(`Task.detached`)에서 돌고 진행률은 10개마다 화면에 알린다.

## 집계(서로 따로 센다)
`topLevelItems` · `rootFolders` · `nestedFolders` · `physicalFiles` · `nestedFiles` · `eligible` · `alreadyClassified` · `excluded` · `scanErrors` · `missingDate` · `duplicateGroups`/`duplicateCopies` · `unscannedFolders` · `missingFolders` · `missingFiles` · `orphanedMembers`.
합성 사례: 최상위 23 · 폴더 2 · 실제 파일 142 · 폴더 안 121 · 후보 142 · 날짜 없음 5 · 같은 내용 1묶음.
