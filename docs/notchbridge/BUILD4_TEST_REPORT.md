# v0.1.3 Build 4 — 시험 보고 (2026-11-16)

범위: 폴더 트리 송수신(구조 유지) — Mac(Swift)·Windows(Rust)·Android(Kotlin). 계약 `FOLDER_TRANSFER_CONTRACT.md`.
지시서의 Windows → Galaxy 수리(원인 = Galaxy 수신 꺼짐, 사용자 확인)와 Windows 백그라운드 수신 개선은 사용자 결정으로 제외(`qa/v0.1.3_B4/DIRECTIVE.md` 머리말).

## 1. 자동 시험

| 묶음 | 결과 | B3 대비 |
|---|---|---|
| Rust 워크스페이스(`cargo test --workspace`) | 110 통과 · 실패 0 | +12 (폴더 10 · Swift 상호운용 폴더 3 · Windows 승인 문구 1, 기존 일부 재배치) |
| `nb-localsend` | 42 통과(단위 15 · 정리 6 · 폴더 10 · 피어 3 · Swift 상호운용 8) | |
| `notchbridge-windows`(Mac에서 실행 가능한 부분) | 28 통과 | |
| clippy(`nb-localsend`·`notchbridge-windows`, 시험 포함) | 경고 0 | |
| Swift Core(`Notch_ManagementCore`) | 726 통과 | +25 (`NotchBridgeFolderCoreTests`) |
| Swift App(`Notch_ManagementTests`) | 624 통과 | |
| Android 단위(`testDebugUnitTest`, `NB_RUST_PEER` 지정) | 89 · 실패 0 · 건너뜀 2(2GB 파일·환경 조건) | +22 (`FolderContractTest` 12 · `FolderTransferTest` 9 · 상호운용 폴더 1) |
| Python 릴리스 스크립트 | 98 통과 | |

### 폴더 시험이 확인하는 것
- 공통 벡터(`NotchBridge_Shared/contracts/folder_paths.json`): 세 엔진이 같은 파일로 valid 7 · invalid 33 · 충돌 5 · 한도를 확인.
- manifest 거부: 버전·없는 파일 id·크기·SHA-256·중복 id·루트 밖·`..`·파일 이름 불일치·totalBytes·쓰지 않은 루트·대소문자 루트·중복·파일이 상위 폴더 — 승인 창 전에 400, 아무것도 받지 않음.
- 받는 쪽: 중첩·한글(NFD로 보내도 NFC로)·빈 폴더(Mac·Windows)·겹치는 루트 `(1)`·낱개 파일 평탄, 중간 SHA 불일치 → 최종 폴더·임시 트리 없음, 보내는 쪽이 파일 사이에서 사라지면 무요청 한도 뒤 임시 트리 삭제(Rust·Swift 120초, Android 60초).
- 보내는 쪽: 링크 건너뜀·셈, 쓸 수 없는 이름 건너뜀·셈, 고른 폴더 이름 자체가 어긋나면 거부, `.DS_Store` 제외, 구조를 모르는 상대(`/capabilities` 404)에게는 펼쳐 보내고 기록에 표시,
  폴더 파일의 수신 확인은 폴더 확정(마지막 업로드 200) 뒤에만 — 확정이 실패하면 원본 정리 대상이 아님(변이 시험으로 시험이 결함을 잡는 것 확인).
- 가져가기: `?caps=folder1`로 확인한 기기에만 제안에 `folder`, 아니면 펼침 + 기록 표시. Windows는 폴더 확정 뒤에 `done`을 보냄.

## 2. 호스트 상호운용(이 Mac, 127.0.0.1, 실제 mTLS·실제 엔진)

| 경로 | 결과 |
|---|---|
| Windows(Rust) → Mac(Swift 하네스) 밀어 넣기 | PASS — 루트 1회 보고, 트리·빈 폴더 일치 |
| Mac → Windows 밀어 넣기 | PASS — 승인 창 폴더 요약, 트리 일치 |
| Mac → Windows 가져가기(들어오는 연결 막힘) | PASS — `local-pull`, 임시 트리 없음 |
| Windows → Galaxy(Kotlin core) 밀어 넣기 | PASS — `Win_Pkg (1)`, 빈 폴더 없음(Android 협상 false) |
| Galaxy → Windows 밀어 넣기 | PASS — 루트 확정·빈 폴더 유지 |
| Galaxy → Windows 가져가기 | PASS |
| Mac ↔ Galaxy 직접 | 직접 시험 없음 — Rust를 거친 두 쌍으로 간접 확인(Mac 받는 쪽이 더 너그럽고 보내는 쪽은 엄격한 규칙에 맞춤) |
| Mac 하네스 규모(하위 에이전트 측정) | 2,002파일 7.6초 · 10,001파일 43초 COMPLETED |

## 3. Android 에뮬레이터(API 36, 실제 MediaProvider)

Rust 엔진(Windows 역할) → 디버그 APK(versionCode 5): `Emu_Pkg/{README.md, sub/깊은/데이터.bin, .gitignore, .git/config, .DS_Store, empty/}`
- 구조·한글 이름: `Download/NotchBridge/Emu_Pkg/sub/깊은/데이터.bin` — PASS, 바이트 SHA-256 일치.
- 같은 폴더 다시 보내기 → `Emu_Pkg (1)` — PASS.
- `.DS_Store` 보내지 않음, 빈 폴더 만들지 않음 — PASS.
- **발견**: MediaStore가 점으로 시작하는 이름 앞에 `_`를 붙인다(`.git` → `_.git`, `.gitignore` → `_.gitignore`). 폴더 전체는 되돌리지 않음. 플랫폼 규칙 — 계약·릴리스 노트에 알려진 한계로 기록.
- 확인하지 못함: 실제 MediaStore에서 반영 중 실패 시 되돌리기(JVM 시험은 파일 복사 대리자), 다른 앱이 만든 같은 이름 폴더.

## 4. 미검증(NOT TESTED)
- Galaxy 실기·회사 PC 실기의 폴더 송수신(사용자 결정: 실기 시험 최소화).
- Windows 실제 GUI("폴더 추가…"·승인 창 문구·기록 줄) — 러너는 엔진·Agent 시험만.
- 5GB·5,000개 같은 큰 폴더를 Galaxy로 보낼 때 마지막 응답 대기 시간(계산식만, 실측 없음).
