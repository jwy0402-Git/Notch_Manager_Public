# v0.1.3 B8 — Smart File Shelf 폴더 수명주기: 원인과 수리 (macOS)

지시서 §9–§18. 폴더 탐색·세부 분류·보관 계획·체크박스·실행·되돌리기를 한 문서에 정리한다
(지시서의 FOLDER_NAVIGATION_REPAIR / DETAIL_CLASSIFICATION_RCA / ARCHIVE_PLANNER_REPAIR / CHECKBOX_STATE_REPAIR / FOLDER_ARCHIVE_DATA_INTEGRITY를 합침).

## 1. 원인 (코드와 실제 DB로 확인)

| 증상 | 원인 | 근거 |
|---|---|---|
| 폴더 클릭 시 선택만 됨 | 모음 상세에 여는 동작이 없었다(탭 = 선택 토글뿐, 폴더 분기·탐색 상태 없음) | `CollectionDetailSheet.swift` `tap()` |
| "폴더 — 건너뜀" | 보관 계획기가 폴더 레코드를 일부러 막았다 | `ArchiveCollectionPlanner.swift` `if record.isDirectory { .directory }`(재분류 계획기도 같음) |
| 체크박스 무반응 | 옮길 수 없는 상태(`willMove == false`)면 체크박스를 비활성화 — 위 차단의 결과 | `TrayWorkflowSheet.swift` `.disabled(!entry.status.willMove)` |
| 실행 버튼 비활성 | 옮길 항목이 0개 — 위 차단의 결과 | 같은 파일 `moving.isEmpty` |
| 0개(Zero KB) | 옮길 항목이 없고, 폴더 레코드 크기도 0(수신함이 폴더 크기를 0으로 둠) | `FileTrayStore.makeItem`, `ArchiveStore.newRecord` |
| "세부 분류 3"인데 목록이 빔 | 3은 파일 수가 아니라 **마지막 분석 때 저장한 추천 분류 방법 수**. 세부 모음을 적용한 뒤에도 갱신되지 않았다 | 실제 DB(읽기 전용 조회): 해당 모음 review `APPLIED`, `subgroupMethods: 3`, 보관 파일 21개 중 17개가 이미 세부 모음 5개로 이동, 이 모음 폴더에 남은 후보 4개, 폴더 2개는 보관 전 → 지금 추천 0 |

폴더 2개(`솥밥이`, `솥밥이 출산 (250902, 0909)`)는 DB에 `is_directory=1`, `REGISTERED`, 크기 0, 경로 있음으로 정상 등록돼 있었다 — 레코드 누락이 아니다.

## 2. 설계 결정

- **폴더 = 레코드 하나(원자 단위).** 자식 파일에 레코드를 만들지 않는다. `file_records.current_path` UNIQUE, 저널 "작업 1개 = 경로 1쌍", 스키마 v7을 그대로 지킨다(**DB 변경 없음**).
- 보관·되돌리기는 **폴더를 통째로** 옮긴다(작업 1개). 폴더 안의 파일을 흩는 재분류는 하지 않는다 — 세부 분류 후보에서 폴더를 뺀다.
- 폴더 크기·개수는 DB에 저장하지 않고 계획 시점에 디스크에서 잰다(수신함 재스캔이 크기를 0으로 되돌리는 기존 규칙과 충돌하지 않게).

## 3. 수리 내용

| 영역 | 변경 | 파일 |
|---|---|---|
| 트리 측정·지문 | 파일 수·하위 폴더 수·크기 합, 트리 지문(정렬한 상대 경로 + 파일별 SHA-256), 폴더 이름 충돌 규칙("이름 (n)" — 점이 있어도 확장자로 보지 않음) | `Notch_ManagementCore/SmartArchive/ArchiveTree.swift`(신규) |
| 보관 계획 | 폴더를 이동 대상으로(`.move`/`.rename`), 안의 파일 수·실제 크기, 빈 폴더도 대상. 건너뜀은 실제 사유만: 폴더 안을 읽을 수 없음 / 보관 폴더가 이 폴더 안 / 원본 없음 / 다른 작업 중 | `ArchiveCollectionPlanner.swift`, `ArchiveReclassification.swift` |
| 이동기 | 같은 볼륨: 이름 바꾸기(원자적). 다른 볼륨: 임시 복사 → **트리 지문 검증** → 확정 → 원본이 그 사이 안 바뀌었을 때만 원본 삭제. 대상이 폴더 자신 안이면 거부. 폴더 지문은 레코드 SHA 칸에 남기지 않음 | `ArchiveMover.swift` |
| 체크박스·버튼 | 로직 변경 없음 — 폴더가 `willMove`가 되어 기존 선택(`excluded`, 파일 ID 기준)·활성 조건이 그대로 동작. 비활성 사유 문구 추가(이름 미저장 / 보관 위치 문제 / 다른 작업 중 / 확인 필요 N개 / 모두 보관됨) | `TrayWorkflowSheet.swift`, `CollectionDetailSheet.swift` |
| 폴더 탐색 | 한 번 클릭 = 선택, 두 번 클릭·메뉴 "폴더 열기" = 안으로. 경로 표시(Breadcrumb)·뒤로(⌘[)·하위 폴더·파일 열기·Finder에서 보기. 읽기 전용, 메인 스레드 밖에서 읽음, 폴더 항목 밖·링크로는 들어가지 않음. 상태 구분: 빈 폴더 / 권한 없음 / 원본 없음 / 위치 접근 불가 / 읽기 오류 / 읽는 중 | `ArchiveFolderBrowser.swift`(신규 Core), `Views/SmartTray/CollectionFolderBrowser.swift`(신규) |
| 모음 격자 | 폴더 타일에 "폴더 · 파일 N개 · 크기", 우클릭 메뉴(폴더 열기·Finder에서 보기·상세 보기·선택·보관 계획 보기·다른 모음으로 이동) | `CollectionDetailSheet.swift` |
| 세부 분류 | 버튼을 "세부 분류안 N"으로(방법 수임을 도움말에 명시), 화면을 열 때 저장된 숫자를 지금 값으로 맞춤, 후보가 없으면 이유 표시(보관 전 N개·폴더 N개·이미 세부 모음 N개·다른 모음 N개·근거 부족) | `ArchiveFolderBrowser.swift`(집계), `SubgroupSuggestionSheet.swift`, `CollectionReviewPanel.swift`, `SmartArchiveController+AutoReview.swift` |

## 4. 안전(지시서 §16)

- 덮어쓰지 않음: 대상에 같은 이름 폴더가 있으면 새 이름("이름 (1)") — 기존 폴더는 그대로. 병합은 하지 않는다.
- 다른 볼륨: 복사본 지문이 다르면 확정하지 않고 임시본만 지움(원본 그대로). 확정 뒤 원본이 바뀌어 있으면 원본을 지우지 않고 둘 다 남긴다(확인 필요).
- 일부만 복사된 상태로 원본을 지우는 경로가 없다. 공간 부족이면 복사를 시작하지 않는다(안의 파일 크기 합 기준).
- 링크는 따라가지 않는다. 깊이 256·항목 200,000 상한을 넘거나 읽지 못하는 하위 항목이 있으면 옮기지 않는다(크기·내용을 추측하지 않음).
- 되돌리기: 원래 자리에 다른 것이 생겼으면 덮어쓰지 않고 그 항목만 실패로 알린다.
- 중단 복구: 이름 바꾸기 직후 앱이 꺼져도 다음 시작 때 끝까지 진행(시험).

## 5. 시험

- `SmartArchiveFolderTests`(9) · `SmartArchiveFolderBrowserTests`(2) · `SmartArchiveFolderAppTests`(1, 컨트롤러 경로: 파일 + 폴더 2개 → 체크 해제한 폴더는 남고 고른 것만 이동 → 다시 계획 → 되돌리기).
- 전체: Swift Core 822 · App 642 통과.
- **확인하지 못한 것**: 화면(더블클릭·메뉴·경로 표시·체크박스)의 실기 동작, 실제 다른 볼륨(외장 디스크)으로의 폴더 보관(시험은 "다른 볼륨 경로"를 강제로 타게 한 것), 수만 개 파일 폴더의 체감 속도.

## 6. 남은 한계

- 폴더 안의 파일을 메타데이터로 재분류(§13.3 "Child Files Classified by Metadata")는 하지 않는다 — 폴더는 통째로만 다룬다. 안의 파일을 나누려면 폴더에서 꺼내 선반에 올려야 한다.
- 같은 이름 폴더 병합(§16.4 "User-approved Merge")은 없다 — 기존 보호 + 새 이름만.
- 전송 기록의 폴더 안 파일 항목은 경로가 없어(기존 구조) 보관 뒤 위치를 따라가지 않는다. 폴더 항목 자체의 위치는 갱신된다.
