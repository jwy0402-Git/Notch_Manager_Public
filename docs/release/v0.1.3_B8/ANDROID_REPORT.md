# v0.1.3 B8 — Android (공유 입력 · Sculpted Glass)

- 공유 입력 분류: `send/SharedInput.kt`(SingleFile / MultipleFiles / DirectoryTree / Archive / UnresolvedFolder / Mixed / Unsupported / Empty). 트리 권한이 실제로 있을 때만 폴더를 훑는다 — 구조를 추측하지 않는다.
- 폴더 경로: `send/FolderSendFlow.kt`(홈과 공유 화면이 함께 씀), `FolderScanner`의 시작 문서 지정. 기존 폴더 전송 계약 그대로.
- 진단 로그 한 줄(`NB.Send: share action=… type=… kind=…`, 경로·이름 없음) — Galaxy에서 삼성 내 파일이 무엇을 보내는지 확인하는 수단.
- UI: `ui/theme`(토큰·고정 팔레트), `ui/glass`, `ui/NbApp.kt`(홈·전송·기록), `ui/home`, `ui/transfers`, `ui/history`, `ui/device`. `MainActivity.kt` 637 → 54줄.
- 줄바꿈 원인: 글 옆에 폭 제한 없는 버튼 묶음이 붙어 글 영역이 몇 dp로 줄어듦 → 동작을 글 아래 줄로 옮김(글자 크기는 줄이지 않음).
- 상태 표시: 엔진의 실제 상태만 — COMMITTING은 만들지 않음, 중단은 FAILED + TRANSFER_INTERRUPTED에서 구분.
- 검증: 단위 106건 통과, 에뮬레이터 스크린샷 24장(`qa/v0.1.3_B8/android/`), 폴더 전송 1건(구조·빈 폴더 보존).
- NOT TESTED: 삼성 내 파일 실제 Intent, 트리 권한 공유, 공유 화면의 폴더 선택 조작, 홈 "파일 보내기" 실제 전송, 수신 승인 창, 가로 화면.
