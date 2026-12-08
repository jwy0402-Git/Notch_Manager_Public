# Android 휴지통 지원 — v0.1.3 Build 3

지시서 §5. 공통 규칙은 `POST_TRANSFER_CLEANUP.md`.

## 1. 저장 위치별 지원

| 원본(공유 시트에서 받은 URI) | 판정 시점 | 휴지통 | 처리 |
|---|---|---|---|
| MediaStore **미디어** 항목(사진·동영상·음악, `content://media/…`) | 보낼 때 `MEDIA` | `MediaStore.createTrashRequest` (Android 11+) | 지원 |
| MediaStore에 있는 **문서**(PDF 등 — 내 파일 공유도 `content://media/…`) | 보낼 때 `OTHER`(MIME이 image·video·audio가 아님) | 시스템이 거부(`All requested items must be Media items`, Galaxy 실기) | **미지원** — 원본 유지 |
| 문서 URI(SAF·내 파일 등) 중 `MediaStore.getMediaUri`로 MediaStore 항목이 나오는 것 | 보낼 때 `DOCUMENT_MEDIA` | 같음(MediaStore URI로 요청) | 지원 |
| 그 밖(FileProvider·앱 고유 provider·`getMediaUri` 실패 문서) | `OTHER` | 없음 | **미지원** — "이 파일은 현재 저장 위치에서 안전한 휴지통 이동을 지원하지 않습니다. 원본은 유지되었습니다." |
| Android 10(API 29, minSdk) | — | `createTrashRequest` 없음 | 미지원 |
| NotchBridge 자체 저장소 | — | 앱 휴지통은 만들지 않음(지시서 §5.1) | 해당 없음(보내는 원본이 아님) |

SAF에는 공개 휴지통 API가 없고 `DocumentsContract.deleteDocument`는 영구 삭제라 쓰지 않는다. 삭제 API(delete·deleteDocument)는 어디에도 쓰지 않는다.
원본 종류는 공유 권한이 살아 있는 보낼 때 정한다(`send/SendController.kt` `sourceRefOf`).

## 2. 사전 확인(에뮬레이터 API 36, `qa/v0.1.3_B3/SPIKE_ANDROID_TRASH.md`)

- 앱을 다시 켜 공유 권한이 사라지면 `query(SIZE, DATE_MODIFIED)`는 **0행**(예외 없음), `openFileDescriptor`는 `SecurityException`
- 항목이 없으면 `FileNotFoundException` — 있음/없음은 구분된다
- `createTrashRequest`는 권한 없이도 동작(시스템 창), 허용 → `RESULT_OK`·파일이 `.trashed-<만료>-이름`(약 30일 복원 가능), 거부 → `RESULT_CANCELED`
- **없는 항목도 시스템 창이 뜨고 허용하면 `RESULT_OK`** → 결과 코드만으로 "옮김"이라고 하지 않는다

## 3. 판정과 실행(`core/cleanup/Cleanup.kt`, `cleanup/TrashController.kt`)

1. 기록 확인: 보낸 `COMPLETED`·받는 쪽 확인·SHA-256·`trashUri`·API 30+·같은 원본을 보내는 중 아님
2. 원본 읽기 시도:
   - 읽힘 → 크기·수정 시각(초 단위) 비교 → 다르면 `SOURCE_CHANGED` / 같으면 `ELIGIBLE`, 실행 직전 SHA-256까지 비교
   - `SecurityException` → `CONFIRMATION_REQUIRED` — 자동 확인 불가, 앱 확인 창에 "시스템 창의 미리보기로 확인" 안내
   - `FileNotFoundException` → `SOURCE_MISSING` — 요청하지 않음
3. 앱 확인 창 승인 → 대상 `TRASHING` 표시 → `createTrashRequest`(한 번에 여러 개) → 시스템 창
4. 허용 → `TRASHED`(동일성 근거 `VERIFIED` 또는 `SYSTEM_PREVIEW`), 거부·뒤로 → `NOT_REQUESTED` + `USER_CANCELLED`(원본 그대로)

권한: 읽기 권한(READ_MEDIA_*)을 새로 요청하지 않는다. 시스템 파일 접근 정책을 우회하지 않는다.

## 4. 화면

기록 행: 선택 체크박스(진행 중 아님), 상세(받는 기기·코드·SHA-256·받는 쪽 확인·원본 종류·원본 위치·정리 상태, "원본 위치 열기"),
선택 막대: "N개 선택 · 크기" → "원본 휴지통으로…"(보낸 완료 기록만) / "기록 삭제…"(파일은 그대로) / "선택 해제", 상단 "전체 기록 삭제"(진행 중 제외).
표시: "전송 완료 · 원본 휴지통 이동됨", "휴지통 이동 취소함 · 원본 유지", "원본이 바뀌어 그대로 둠" 등.

## 5. 검증

| 항목 | 결과 | 근거 |
|---|---|---|
| 판정 규칙·기록 삭제·재시작 복구 | PASS [자동] | `CleanupAndOutboxTest` |
| 공유 → 보냄 → 선택 → 확인 창 → 시스템 창 허용 → "원본 휴지통 이동됨"·`.trashed-`·받은 쪽 파일 그대로 | PASS [에뮬레이터] | `screens_emulator/01~07` |
| 앱 강제 종료(권한 만료) 뒤 → 확인 필요 안내 → 시스템 창 거부 → 원본 그대로·"취소함" 기록 | PASS [에뮬레이터] | `08~09` |
| 재시작 뒤 이동됨 상태 유지 | PASS [에뮬레이터] | 강제 종료 후 화면 |
| Galaxy 실기(S25 Ultra · One UI 9 · Android 17): 갤러리·내 파일 공유 URI = MediaStore(`authority=media`, 사진·PDF 모두) | PASS [실기] | logcat `source #… kind=MEDIA authority=media` |
| Galaxy 실기: 사진 휴지통 이동(허용) → "원본 휴지통 이동됨", 파일이 One UI 휴지통 `.trash-storage/…/.trashed-<만료>-이름`(만료 30일), 받은 Mac 파일 그대로 | PASS [실기] | 정리 작업 `d18e86fe`, 사용자 직접 조작 |
| Galaxy 실기: PDF → 시스템이 거부(미디어 항목 아님) — 첫 B3 빌드는 "실패"로 표시(원본 유지), 수정 빌드는 미지원으로 분류·묶음에서 분리 | 수정 후 재확인 | MediaProvider 로그 |
| 동영상·SAF 문서 URI(`getMediaUri`) | NOT TESTED | — |
| SAF 문서 URI(`getMediaUri`) | NOT TESTED(실기) | — |
