# v0.1.3 Build 3 — 시험 보고 (2026-11-16)

판정: PASS · PARTIAL · FAIL · BLOCKED · NOT TESTED. 실기(Galaxy·사용자 Windows PC)에서 하지 않은 것은 PASS로 적지 않는다.
확인 범위 표시: [자동] 이 Mac 자동 시험 · [호스트] 이 Mac 루프백의 실제 엔진끼리(Kotlin·Rust·Swift) · [러너] GitHub Actions `windows-latest` 실제 Windows · [에뮬레이터] Android 16 AVD(실기 아님).

## 1. 자동 시험 수

| 묶음 | 결과 | 명령 |
|---|---|---|
| Rust 호스트(작업 공간 전체, Swift 하네스·Mac helper 포함) | **98 통과**(정리 6·피어 3·기본 대상 1 신규) | `NotchBridge_Shared/interop/run-host-tests.sh` |
| clippy(호스트·`x86_64-pc-windows-gnu`) | 경고 0 | `cargo clippy … -D warnings` |
| Windows 러너 — 엔진·Windows Agent(판정 대상) | PASS(실제 휴지통 시험 포함) | `ci.yml` 수동 실행 `windows=true` |
| Windows 러너 — 작업 공간 전체(참고) | 알려진 1건 실패: `nb-remote forced_turn_relay_carries_only_ciphertext`(러너 망에서 루프백↔LAN 주소 경로 없음, os error 10049 — 이번 변경 전 기준선과 같음) | 같음 |
| Android JVM | **67**(2건은 환경 변수로 켜는 시험 — 별도 실행 PASS) | `./gradlew testDebugUnitTest` |
| Rust ↔ Kotlin 상호운용 | PASS(6.3초), 2.2GB PASS(15.6초) | `NB_RUST_PEER=… [NB_INTEROP_LARGE_MB=2200] ./gradlew testDebugUnitTest --tests '*RustInteropTest*'` |
| Swift Core / App | **701 / 624** 통과 | `xcodebuild test …` |
| Python 릴리스 도구 | **98** 통과(APK 이름 9 신규) | `python3 -m unittest discover -s scripts/tests` |

## 2. Gate 판정

| Gate | 항목 | 판정 | 근거·비고 |
|---|---|---|---|
| 0 Baseline | B2 기준(e2ad825)·stash 보존·서명 신원 유지 | PASS | `BUILD3_IMPLEMENTATION_AUDIT.md` |
| A Windows Trash | 한 개·여러 개·휴지통 성공·UNC 미지원·잠김·없음 | PASS [러너] | `trash.rs` Windows 시험 |
| | 권한 오류·원본 변경·부분 실패 | PASS [자동·러너] | `tests/cleanup.rs`(시험 백엔드) |
| | 미지원 파일 시스템(실제 네트워크 드라이브·USB 메모리) | PARTIAL | UNC 경로로 확인, 실제 드라이브 종류별 실기 미확인 |
| | 창에서 실제 조작 | NOT TESTED | Windows 실기 대기 |
| B Android Trash | MediaStore 이미지·시스템 승인·사용자 취소·앱 재시작(권한 만료) | PASS [에뮬레이터] | `screens_emulator/01~09` |
| | 판정 규칙(지원 안 함·권한·변경·없음) | PASS [자동] | `CleanupAndOutboxTest` |
| | Galaxy 실기: 갤러리·내 파일 URI = MediaStore, 사진 휴지통 이동·받은 쪽 유지 | PASS [실기] | `ANDROID_TRASH_SUPPORT.md` §5 |
| | Galaxy 실기: PDF(문서) — 시스템 거부 → 미지원 분류로 수정(`8f124cc`, 단위 시험 PASS). 수정 빌드를 Galaxy에 설치했고, 화면 재확인은 사용자 결정으로 생략(Android 시험 종료 2026-11-16) | PARTIAL | 결함 발견·수정 |
| | MediaStore 동영상·SAF 문서 URI | NOT TESTED | — |
| C Cleanup History | 완료 유지·이동됨 표시·기록 보존·받은 쪽 파일 그대로·기록만 삭제·진행 중 보호·재시작 유지 | PASS [자동·러너·에뮬레이터] | Rust `cleanup.rs`, Kotlin, 에뮬레이터 |
| D Android → Windows | 페어링·전송·SHA-256·기록(밀어 넣기·가져가기) | PASS [호스트·에뮬레이터] | `RustInteropTest`, `screens_emulator/02·10` |
| | 발견(멀티캐스트)·파일 열기·실기 | NOT TESTED | 실기 대기 |
| E Windows → Android | 페어링·전송·SHA-256·기록 | PASS [호스트] | `RustInteropTest` |
| | 발견·파일 열기·실기 | NOT TESTED | 실기 대기 |
| F Trust | 첫 페어링(신뢰 필요)·해제·모르는 기기 거절·지문 고정 | PASS [자동·호스트] | `peers.rs`, `RustInteropTest`, B2 지문 불일치 시험 |
| | 별칭 유지·IP 변경 뒤 재연결(실기) | PARTIAL | 지문 기준 저장·주소만 갱신(코드·기존 시험), 실기 미확인 |
| G LAN | 수동 연결(IP로 추가)·핫스팟 게이트웨이 후보 | PASS [자동] | `peers.rs`, Agent IPC |
| | 같은 Wi-Fi·핫스팟·멀티캐스트·방화벽·AP 격리(실기) | NOT TESTED | 실기 대기 |
| H Large & Recovery | 2GB 넘는 파일 양방향·SHA-256 | PASS [호스트] | 2,306,867,200바이트 |
| | 취소·연결 끊김·받는 쪽 재시작·불완전 파일 정리 | PARTIAL | 기존 시험(엔진 staging·.partial 정리·재시작 FAILED 복원) 재통과, B3 경로 실기 미확인 |
| I Regression | Mac↔Android·Mac↔Windows(Swift 하네스)·원격(호스트 relay)·기본 Mac·File Tray·Archive·Classification | PASS [자동·호스트] | Rust 98·Swift 1,325 |
| | Proximity Navigation | PASS [자동] | 코드 변경 없음, App 시험 통과(모션 실기 확인은 하지 않음) |
| | Android 공유 시트 | PASS [에뮬레이터] | 실기 미확인 |
| J GUI | Android 화면(선택·확인·시스템 창·상태·오류 문구) | PASS [에뮬레이터] | 스크린샷 10장 |
| | Windows 창(다른 기기·IP로 추가·받는 기기 선택·기록·원본 정리) | NOT TESTED | Mac에서 창을 띄워 조작하지 않음, Windows 실기 대기 |
| K Build & Release | 통합 클린 빌드·서명·SHA-256·manifest·이전 게시본 보존 | `BUILD3_RELEASE_REPORT.md` | |

## 3. 시험 중 발견해 고친 것

- 시험 쪽: 하네스 명령 줄이 공백으로 나뉘므로 시험 파일명에 공백 금지, 기록 파일 이름(`transfer-history.json`), 파일 정렬 순서 — 코드 결함 아님.
- Windows 러너가 첫 실패에서 멈춰 나머지를 돌리지 않던 문제 → 판정 대상 단계와 전체(참고) 단계로 나눔.
- Android 알림의 "수락"이 처음 보는 기기에서는 이제 거절이 되므로 신뢰한 기기에만 두도록 수정.
- `labels.rs` 테스트 모듈 뒤 항목(clippy) 수정.

## 4. 실기에서 발견한 결함(2026-11-16, Galaxy S25 Ultra · One UI 9 · Android 17)

- **PDF 휴지통 이동 실패**: 내 파일에서 공유한 PDF도 MediaStore URI(`authority=media`)라 지원으로 판정했으나, 시스템이 `All requested items must be Media items`로 거부했다.
  원본은 그대로였고 화면은 "휴지통 이동 실패"였다. 여러 개 중 하나라도 섞이면 묶음 전체가 거부되는 문제도 있었다.
  수정: 보낼 때 MIME이 image·video·audio가 아니면 `OTHER`(미지원), 이미 만든 기록도 MIME으로 다시 판정, 묶음이 거부되면 항목별로 가려 거부된 것만 미지원으로 두고 나머지는 진행.
- 함께 선택됐던 실제 동영상(이전 기록)은 정리 대상이 아니었고, 확인해 보니 B3 설치 전날(11-15 16:46) 이미 내 파일 앱 자체 휴지통에 있었다 — NotchBridge와 무관.

- 재설치 뒤 Galaxy 기록이 비어 있었다: 기록 파일 읽기 실패 경고(`store history.json unreadable`)는 없었고 신뢰 기기·신원은 유지 — 사용자가 확인 중 "전체 기록 삭제"를 쓴 것으로 본다(추정).

## 5. 실기에서 확인할 것(남은 위험)

`BUILD3_RELEASE_REPORT.md` §실기 절차.
