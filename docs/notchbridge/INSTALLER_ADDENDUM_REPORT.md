# v0.1.3_B1 Installer Addendum — 구현·검증 보고 (2026-11-12)

> v0.1.3 B13 갱신: 개인용 설치 파일(저장소 빌드)은 **Mac 연결 파일**로 대체됐다 — `WINDOWS_AGENT_SETUP.md` §0. 아래는 B1 당시 기록이며, "지정 Mac에서만 받는다"는 B3부터 사실이 아니다(신뢰한 다른 기기도 받는다).

원문: `qa/v0.1.3_B1/DIRECTIVE_ADDENDUM_INSTALLER.md` · 결정·설계: `qa/v0.1.3_B1/INSTALLER_PLAN.md`

판정은 Addendum 기준(PASS · PARTIAL · FAIL · BLOCKED · NOT TESTED)이다. **실제 Windows PC에서는 아직 한 번도 실행하지 않았다.**
"호스트"는 이 Mac에서 실제 Mac Swift 엔진, 실제 Mac helper, Windows 코어(Rust)로 돌린 자동 시험이다(127.0.0.1).

## 1. 사용자 결정 반영

| 결정 | 반영 |
|---|---|
| 자체 원격 유지 | Addendum의 "VPN Endpoint" 자리에 자체 서버 주소와 인증서 고정값을 넣는다. Tailscale은 감지·설치하지 않는다 |
| 개인용 자체 서명 | osslsigncode로 서명하고 자체 인증서로 검증한다. manifest에는 `self-signed`로 기록하고 `trusted_by_default: false`로 둔다 |
| dist 구조(2026-11-13 재결정) | `dist/v<버전>_B<빌드>/{NotchManager_macOS, Android_NotchBridge, Windows_NotchBridge(+personal)}`. 이전 버전 폴더·루트의 예전 파일은 `dist/old/`로 자동 이동, 같은 버전·빌드는 기존 폴더를 `old/<id>_<시각>/`으로 옮긴 뒤 새로 만든다. Windows는 기본 빌드에 포함(실기 미확인으로 기록) |
| B3 APK 유지 | 다시 빌드하지 않는다. 원래 이름과 해시를 그대로 release 폴더에 넣는다 |
| Windows 게시는 실기 뒤 | `--all`은 `NOTCH_WINDOWS_VERIFIED=1` 없이는 막힌다 |

## 2. 구현 요약

- **사전 설정(Provisioning)** `notchbridge.provisioning/v1`
  - 생성: Mac 기기 팝오버 "개인용 Windows 설치 › 설치 준비"
  - 담는 것: 대상 Mac 지문·이름·포트, LAN 힌트(`.local`과 사설 IP), 서버 주소와 고정값(설정된 경우), 1회용 비밀 S(72시간)
  - 담지 않는 것: 장기 접근 키, 개인키
- **자동 등록**
  - 기존 SPAKE2 등록(`PairingSession`)을 S에서 유도한 비밀번호로 재사용한다.
  - 같은 LAN은 Mac HTTPS `/api/notchbridge/v1/enroll`, 다른 네트워크는 S에서 유도한 room을 쓴다.
  - Windows는 상대가 지정된 Mac 지문일 때만 자동 승인한다. Mac은 확인 코드를 보고 한 번 승인한다.
  - S 규칙:
    - 1회용이다. 같은 PC가 다시 시도하면 Mac 승인 없이 키만 갱신한다.
    - Mac에서 거부하면 무효가 된다.
    - 동시에 진행하는 세션은 하나뿐이다.
    - 만료는 Mac 시계로 판정한다.
- **Windows 단일 대상 모드**
  - 다른 기기에서 오는 받기는 승인 창 없이 403으로 거부한다.
  - 보내기 대상은 지정된 Mac으로 고정한다.
  - 기기 검색과 등록 코드 UI는 숨긴다.
  - §3.4 원인 분류와 §2.3·§6.3 문구, §6.1 트레이 메뉴(연결 상태, 받은 파일, 전송 기록, 다시 연결)를 넣었다.
  - IPC(창·명령줄)로는 대상 Mac을 바꿀 수 없다.
- **설치 파일**
  - 단일 `NotchBridge_Windows_v0.1.3_B1.exe`(NSIS)이다.
  - 설치할 때: x64 확인, CRC 강제, 기존 설치 감지(업데이트), 관리자 권한 불필요.
  - 개인 빌드는 사전 설정을 데이터 폴더에 넣고 자동 시작을 기본으로 켠다. Agent가 읽자마자 DPAPI로 옮기고 평문은 지운다.
  - 제거할 때 쓰지 않은 사전 설정을 지운다.
- **서명**
  - 대상: exe·cli·제거 프로그램(`!uninstfinalize`)·설치 프로그램(`!finalize`). 모두 자체 서명 후 검증한다.
  - 키: 저장소 밖(`~/Library/Application Support/NotchBridge/signing/`)에 두고, 암호는 키체인에 둔다.
  - 서명할 때만 사용자 전용 임시 폴더에 키를 풀었다가 바로 지운다.
- **게시**
  - `publish_versioned.py`가 임시 폴더를 rename하고 checksums를 확인한다. `verify_release.py`도 releases 폴더를 검증한다.
  - 개인 설치 파일(비밀 포함)은 `Windows_NotchBridge/personal/`(git 제외 확인, 0700/0600)에만 두고 checksums·manifest 해시에서 뺀다.

## 3. Gate 판정

| Gate | 항목 | 판정 | 근거 |
|---|---|---|---|
| WIN-1 원클릭 설치 | 단일 설치 파일 | PASS(빌드) · NOT TESTED(Windows) | `build-windows.sh` → exe 1개(일반·개인) |
| | 필수 구성요소 포함·런타임 수동 설치 없음 | PASS(빌드) · NOT TESTED | 정적 Rust 실행 파일. 시스템 DLL과 UCRT(Windows 10+ 내장)만 쓴다 |
| | 설정 파일·IP·포트·인증서 수동 입력 없음 | PASS(호스트) | `enroll_lan`·`enroll_remote`: 사전 설정만으로 등록하고, 입력이 없다. 등록 직후 Windows → Mac과 지정 Mac → Windows 전송, SHA-256 일치(탐색 끔) |
| WIN-2 자동 설정 | 기존 VPN 감지·VPN 설치 | 해당 없음(사용자 결정 1) | 자체 원격 사용. 서버 주소는 사전 설정에서 자동 구성한다 |
| | 안전한 사전 설정 | PASS(호스트·자동) | 72시간·1회용·Mac 승인. 비밀이 manifest·요약·로그에 없다(시험) |
| | Mac 신원 검증 | PASS(호스트) | 다른 Mac이면 Windows가 거부(`wrong_mac…`) |
| | Windows 기기 등록 | PASS(호스트) | LAN·원격 모두 같은 K, 양쪽 신뢰 |
| | 설정 유지 | PASS(자동) · NOT TESTED(Windows DPAPI) | `store` 시험 |
| WIN-3 전용 대상 | Mac 한 대만·올바른 신원·다른 기기 대체 없음 | PASS(호스트) | 등록 뒤 다른 인증서는 403(승인 창 없음) |
| | IP 변경·연결 복구 | PARTIAL | LAN 탐색, `.local`·IP 힌트, 원격 재연결은 코드·시험 수준. 실제 망 전환은 NOT TESTED |
| WIN-4 서명 | exe·설치 파일 서명, SHA-256, 개인키 비노출 | PASS(자체 서명) | osslsigncode 검증 ok. 기록 파일 비밀 0건 |
| | 인증서 체인 | PARTIAL | 자체 서명 단일 인증서. Windows는 기본으로 신뢰하지 않는다 |
| | 타임스탬프 | BLOCKED | 외부 TSA 호출이라 사용자 승인이 필요하다(`NOTCH_WINDOWS_TSA`) |
| | Windows에서 서명 확인 | NOT TESTED | |
| WIN-5 사용 경험 | 설치·첫 실행·보내기·받기·진행·기록·재시작 | NOT TESTED | 창·트레이 빌드만 했다. Windows 대상 clippy 0 |
| WIN-6 원격 E2E | 다른 네트워크 양방향·대용량·실패·재시도 | BLOCKED | 서버 미배포, Windows 실기 없음. 등록 room은 루프백 relay에서 PASS |
| WIN-7 수명주기 | 새 설치·업데이트·재설치·제거·신원과 데이터 보존 | NOT TESTED | 설치 프로그램 논리(업데이트 감지, 데이터 보존, 미사용 사전 설정 삭제)만 구현했다 |

## 4. 완료 기준(§9)

| # | 기준 | 상태 |
|---|---|---|
| 1 | 설치 파일 하나 | 충족(빌드) |
| 2 | 필수 구성요소 포함 | 충족(빌드) |
| 3 | IP·포트·설정 파일 입력 없음 | 충족(호스트) — Windows 미확인 |
| 4 | 지정 Mac이 기본 대상 | 충족(호스트) |
| 5 | Windows 신원 생성·보존 | 충족(호스트) — DPAPI 실기 미확인 |
| 6 | 상호 신원 검증 | 충족(호스트) |
| 7 | VPN 자동 구성·재사용 | 대체(사용자 결정): 자체 원격 서버 주소를 자동 구성 |
| 8 | 원격 양방향 송수신 | **BLOCKED** — 서버 미배포 |
| 9 | 크기·결과·무결성 확인 | 기존 엔진(호스트) 충족 — 원격 실망 미확인 |
| 10 | Mac 무응답이면 연결 실패 처리 | 충족(자동) — 원인을 추측하지 않는 문구 |
| 11 | 서명 상태 실제 검증 | 부분 — 자체 서명 검증 ok. Windows OS 검증 미확인 |
| 12 | macOS·Android 회귀 없음 | 충족(아래 회귀) |
| 13 | 기존 dist 보존 | 충족 — 루트·old 불변 시험 |
| 14 | 불필요한 Windows 수동 설정 없음 | 부분 — Mac → Windows LAN 받기는 방화벽 허용 창이 뜰 수 있다(관리자 권한 없는 PC는 허용 불가) |
| 15 | 제약 정확히 보고 | 이 문서 |

## 5. 회귀 (2026-11-12)

| 묶음 | 결과 |
|---|---|
| Rust(`run-host-tests.sh`) | 85 통과(신규: 사전 설정 3, 등록 5, 등록 room 1, 저장소 1, 문구·분류 2, LAN E2E 2, 원격 E2E 1) |
| clippy | 호스트 0, Windows 대상 0 |
| Swift Core | 697 통과(신규 3) |
| Swift App | 624 통과(신규 3) |
| Python | 89 통과(신규 6) |

## 6. 이번에 찾아 고친 결함

- **원격 room 가입 경쟁(기존 잠재 결함)**
  - 증상: 서버 연결 직후 재가입 목록을 만드는 시점과 agent가 "연결됨"을 처리하는 시점 사이에 추가된 room이 Join되지 않았다(등록이 45초 실패한 뒤 두 번째 시도에서 성공).
  - 수정: 연결 전 추가된 room을 "연결됨" 처리 때 다시 Join한다.
  - 영향: 신뢰 기기 room에도 같은 경쟁이 있었다.
- **원격 등록 응답의 세션 값**: Windows가 자기 세션으로 알아보지 못하던 형식을 고쳤다.
- **등록 직후 첫 전송 주소**
  - 증상: LAN 등록에 성공한 Mac 주소를 신뢰 기록에 남기지 않아, 탐색 패킷이 막힌 PC에서는 등록 뒤 보낼 곳이 없었다(시험으로 재현).
  - 수정: 응답한 주소를 기억하고, 사전 설정 LAN 힌트도 지문 확인 후보로 둔다. Mac에 이 PC 주소를 알린다(register).
- **"다시 연결" 신호 유실**: 재시도 중에 누르면 신호가 사라지던 문제를 고쳤다(`notify_one`).
- **Windows 서명 도구**
  - 증상: 이 환경의 OpenSSL에서 암호화 키의 암호 전달(`-passin file:`/`pass:`, osslsigncode `-readpass`)이 같은 입력으로도 실패했다.
  - 수정: 표준 입력으로 풀어 임시 키로 서명한다(10/10 결정적).

## 7. 남은 위험·사용자 작업

| 우선 | 내용 |
|---|---|
| P0 | Windows 실기 0회. 개인 PC에서 설치 → 자동 등록 → 양방향 전송 → 재부팅 → 업데이트·제거(`WINDOWS_MAC_QA.md` §6) |
| P0 | 이 기능이 든 Mac 앱이 아직 설치되지 않았다. 새 후보 빌드·설치(승인) → "설치 준비" → `./make_app.sh --windows-personal` |
| P1 | 원격(다른 네트워크): 서버 배포(Oracle Always Free, 사용자 계정)가 있어야 BLOCKED가 풀린다. 그 전에는 같은 LAN 등록·전송만 된다 |
| P1 | 방화벽: Mac → Windows LAN 받기는 첫 실행 때 Windows 방화벽 허용이 필요할 수 있다. 관리자 권한이 없는 PC의 대응(역방향 연결)은 후속 과제 |
| P1 | 자체 서명: SmartScreen 경고가 뜰 수 있다. 신뢰하려면 그 PC에서 `.cer`을 직접 가져와야 한다(완전 무인 아님) |
| P2 | 처음 등록 경로: 탐색 패킷이 막힌 PC에서는 `.local`·IP 힌트에 기대게 된다. 실기 확인이 필요하다 |
| P2 | 서버 접근 키를 쓰는 서버라면 원격 첫 등록에 등록 전용 토큰(P2b)이 필요하다(미구현). 서버를 접근 키 없이 운영하면 필요 없다 |
