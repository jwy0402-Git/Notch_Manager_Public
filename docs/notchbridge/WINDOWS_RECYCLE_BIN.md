# Windows 휴지통 이동 — v0.1.3 Build 3

지시서 §4. 공통 규칙은 `POST_TRANSFER_CLEANUP.md`.

## 1. 구현(`NotchBridge_Windows/src/trash.rs`)

Windows Agent는 Rust이므로 Shell COM을 `windows` 0.62 crate로 직접 쓴다(의존성 트리에 이미 있던 버전).

영구 삭제로 바뀌지 않게 세 겹으로 막는다.

1. **사전 확인** `support()` — 파일을 바꾸지 않는다.
   - UNC(`\\server\share`, `\\?\UNC\…`, `//server/share`)·상대 경로 → 미지원
   - `GetVolumePathNameW` → `GetDriveTypeW`: `DRIVE_FIXED`만(외장 HDD 포함). `DRIVE_REMOTE`(네트워크)·`DRIVE_REMOVABLE`(USB 메모리 — 휴지통 없음)·그 밖 → 미지원
   - `SHQueryRecycleBinW(볼륨 루트)`가 실패하면 → 미지원(휴지통 없는 볼륨)
2. **실행** `IFileOperation` + `FOF_NO_UI | FOF_ALLOWUNDO | FOFX_RECYCLEONDELETE | FOFX_EARLYFAILURE`, 항목별 진행 sink:
   - `PreDeleteItem`에 `TSF_DELETE_RECYCLE_IF_POSSIBLE`이 없으면(휴지통보다 큰 파일 등 영구 삭제될 항목) `E_ABORT`로 멈춘다.
3. **사후 확인** `PostDeleteItem`의 결과가 성공이고 휴지통 쪽 새 항목(`psiNewlyCreated`)이 있을 때만 성공. 성공이라는데 새 항목이 없으면 `not-in-recycle-bin` 실패로 보고한다.
   엔진은 성공 뒤에도 원래 경로에 파일이 남아 있으면 `STILL_PRESENT` 실패로 기록한다.

COM은 작업마다 전용 스레드에서 STA로 연다(tokio 블로킹 스레드는 이미 다른 COM 모드일 수 있다 — `RPC_E_CHANGED_MODE`). Agent 프로세스에서 실행한다(창 프로세스는 IPC로 요청만).

오류 대응: 파일 없음 → `SOURCE_MISSING`, 접근 거부 → `PERMISSION_DENIED`, 공유·잠금 위반 → `FILE_IN_USE`(원본 그대로), 그 밖 HRESULT → `FAILED:0x…`.
여러 개를 고르면 항목마다 따로 실행·기록한다(일부가 실패해도 나머지는 계속).

## 2. 화면(`src/gui/history.rs`)

- 기록 › 자세히: 파일마다 선택 체크박스(보낸 완료 기록이고 아직 옮기지 않은 원본), "탐색기에서 보기"(기록에 남은 경로만 — `explorer.exe /select,`), "경로 복사", 받는 쪽 확인·SHA-256 앞 12자, 정리 상태·오류
- 선택 막대: "보낸 원본 N개 선택 · 크기" → "원본 휴지통으로…" → 확인 창(실제로 옮길 수·용량, 그대로 둘 항목과 이유) → 결과 상자(항목별)
- 기록 행: "전송 완료 · 원본 휴지통 이동됨"(일부면 "원본 k/n개"), "기록 삭제…"(파일은 그대로라는 확인 창)

## 3. 실제 Windows 검증(GitHub Actions `windows-latest`, `ci.yml` 수동 실행 `windows=true`)

| 시험 | 결과 |
|---|---|
| 고정 디스크(%TEMP%) 파일 → 휴지통, 원래 위치에서 사라짐, 그 드라이브의 휴지통 항목 수 증가 | PASS |
| 여러 파일 차례로, 이미 없는 파일 → `Missing` | PASS |
| 같은 파일을 `\\localhost\C$\…` 경로로 → 미지원, 원본 그대로 | PASS |
| 공유 없이 연 파일(잠김) → 실패, 원본 그대로 | PASS |
| 읽기 전용 파일 → **휴지통으로 이동함**(Explorer와 같은 동작, "성공인데 남음/실패인데 사라짐" 없음) | 동작 기록 |
| 정리 엔진 시험 6건(시험용 백엔드) | PASS |

실행 기록: run 43758265391(2026-11-16), 그 뒤 최신 커밋 재실행은 `BUILD3_TEST_REPORT.md`.

## 4. 확인하지 못한 것

- 사용자 PC(회사 PC — Symantec 관리)에서 창으로 실제 조작 [UNVERIFIED]
- 외장 디스크(USB HDD = 고정 디스크)·FAT32·BitLocker 볼륨, 휴지통 크기 제한을 넘는 큰 파일(sink가 멈추게 설계, 실기 미확인)
- 사용자 정책으로 휴지통을 끈 볼륨(`SHQueryRecycleBinW` 결과에 따름)
