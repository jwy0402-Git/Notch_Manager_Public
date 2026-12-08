# v0.1.3_B1 Release Qualification

판정 기준:

| 판정 | 뜻 |
|---|---|
| **PASS** | 확인됨 |
| **CONDITIONAL** | 이 Mac(호스트)에서만 확인 |
| **BUILT** | 산출물은 만들었지만 대상 OS(Windows)에서 실행하지 않음 |
| **BLOCKED** | 외부 조건으로 확인 불가 |
| **NOT MET** | 구현·산출물 없음 |

필수 Gate를 모두 실제로 확인하지 않았으므로 COMPLETE로 표시하지 않는다(갱신 2026-11-12). Installer Addendum 판정(WIN-1~7)은 `INSTALLER_ADDENDUM_REPORT.md`.

| Gate | 항목 | 판정 | 근거 |
|---|---|---|---|
| A Baseline | B4 기준선 | PASS | `dist/NotchManager_v0.1.2_B4.zip` SHA `15708234…d2d3`, release.json commit 7c212ca·dirty false 재확인(`qa/v0.1.3_B1/STAGE0_AUDIT.md`) |
| | 기존 기능 보존 | PASS(자동) | 회귀 전부 통과(Gate I) |
| | Version·Build | PASS | MARKETING_VERSION 0.1.3 · CURRENT_PROJECT_VERSION 1. Windows exe 버전 정보 0.1.3.1, 설치 프로그램 VIProductVersion 0.1.3.1 |
| B Windows Agent | 설치 가능 | BUILT | NSIS 사용자별 설치 프로그램(makensis 경고 0, 포함 파일 확인). Windows에서 실행 안 함 |
| | 실행 가능 | BUILT | `NotchBridge.exe` PE32+ GUI, `notchbridge-cli.exe` console. 가져오는 DLL은 시스템 DLL·UCRT뿐이고 manifest·아이콘·버전 리소스가 들어 있다. Windows 대상 clippy 0 |
| | Tray UI | BUILT | 트레이(상태 색·메뉴) + 창(기기·보내기·기록·설정·승인 띠·끌어다 놓기) + 받기 확인 창 + Send To. IPC 계약은 [자동](`ipc_agent.rs`) |
| | 파일 송수신 | CONDITIONAL | Agent 코어 ↔ 실제 Mac Swift 엔진, 양방향 SHA 일치(호스트) |
| C LAN Transfer | Mac → Windows | CONDITIONAL | Mac Swift 엔진 → Rust 엔진(`swift_interop`). Windows OS 아님 |
| | Windows → Mac | CONDITIONAL | Rust 엔진 → Mac Swift 엔진, 1GB 323.7MB/s 루프백 |
| | SHA-256 | PASS(호스트) | 모든 경로 대조 |
| D Trusted Device | 초기 Pairing | PASS(호스트) | 코드 + SPAKE2 + 양쪽 승인, 실제 helper 바이너리 ↔ Windows 코어 |
| | Identity Verification | PASS(호스트) | mTLS 지문, Rust 인증서가 Mac 프로필 통과, SAS |
| | Reconnect | CONDITIONAL | 유휴 후 필요할 때 다시 링크, Signaling 백오프 재연결(코드·단위). 실제 망 전환·잠자기는 UNVERIFIED |
| | Revoke | PASS(호스트) | 양방향 폐기 통지, 해제 후 403·송신 거부, 이전 신뢰 파일 호환 |
| E Remote Transfer | 서로 다른 네트워크 | **BLOCKED** | 운영 서버 없음. 무료 배포 키트(`NotchBridge_Relay/deploy`)는 준비했지만 사용자 계정이 필요해 배포하지 않음 |
| | 원격 양방향 | CONDITIONAL | 터널 위 LocalSend 양방향(루프백, 자체 Relay) |
| | 실패 시 안전 | PASS(자동) | 서버 미설정 → 원격 꺼짐, 해제 기기 거부, ICE 실패 → Failed(팝업 없음) |
| | Direct·Relay 상태 | PASS(호스트) | 선택 후보 쌍으로 판정(`remote-direct`·`remote-relay`). srflx·실제 NAT는 미실행 |
| | 서버 TLS(자체 서명 + 고정) | PASS(자동) | 배포 키트와 같은 openssl 명령으로 만든 인증서. 고정값이 맞을 때만 접속(`tls_pin.rs`) |
| F File Safety | 원본 보존(COPY) | PASS(호스트) | 시험에서 원본 존재 확인 |
| | Staging·Integrity | PASS(자동) | staging → 크기·SHA-256 → 원자적 확정, 실패 시 조각 삭제 |
| | Recovery | PASS(자동) | 재시작 시 미완료 → FAILED(TRANSFER_INTERRUPTED), 재시도 |
| | 경로·파일 이름 안전 | PASS(자동) | 경로 조작·Windows 예약어·스트림·한글·255바이트·링크 미추적. Windows 파일 시스템 실기는 UNVERIFIED |
| G Integration | File Tray 수신 | CONDITIONAL | 같은 엔진·같은 확정 경로(호스트 하네스가 tray 폴더에 확정). 실제 앱 GUI 흐름 미확인 |
| | Collection·Auto-Review | CONDITIONAL | 변경 없음(같은 파이프라인), 회귀 통과 |
| | Transfer History | PASS(자동) | 경로 필드 추가(이전 기록 호환) |
| | Activity Glow | PASS(자동) | 변경 없음 |
| H Windows Packaging | Installer | BUILT | 단일 `NotchBridge_Windows_v0.1.3_B1.exe`(NSIS 3, per-user, x64·CRC, 방화벽·HKLM 변경 없음, 복사 실패 시 되돌림, install.log). 개인용 사전 설정 빌드 별도 — `INSTALLER_ADDENDUM_REPORT.md` |
| | 서명 상태 | PASS(정직 기록) | 개인용 자체 서명(exe·cli·제거·설치 파일) — 자체 인증서 기준 검증 ok, `self-signed`·`trusted_by_default false`로 기록. Windows 기본 신뢰 아님, 타임스탬프 없음 |
| | 업데이트·재설치·제거 | BUILT | `--quit` 후 교체, 자동 시작 끄기, 데이터 보존 선택. Windows에서 실행 안 함 |
| I Regression | Android 전송 | CONDITIONAL | Android 소스 변경 없음. Mac 게이트가 같은 LAN의 처음 보는 기기(Galaxy) 승인 창을 유지함을 시험. 실기 없음 |
| | Mac 기존 기능 | PASS(자동) | 아래 표 |
| | DB 무손실 | PASS(자동) | SQLite 스키마 변경 없음, 신뢰 파일 선택 필드만 추가(호환 시험) |
| | GUI 회귀 | CONDITIONAL | Mac 새 UI는 오프스크린 렌더 배치만 확인. GUI 세션 QA 안 함. Windows 창은 이 Mac에서 띄우지 않음 |
| J Release | Clean Build | CONDITIONAL | `make_app.sh --all --stage-only`(미커밋 트리) — 결과는 `V013_B1_REPORT.md` M절. 최종 후보는 커밋 뒤 깨끗한 트리에서 다시 만든다 |
| | Package Verification | PASS | `codesign --verify --deep --strict`, helper 실행·서명, 홈 경로 0건, Windows PE 판별·subsystem·리소스 |
| | Manifest·SHA-256 | PASS | 플랫폼별 서명·인증서 지문·helper 해시·Windows zip·exe·설치 프로그램 해시 |
| | 기존 게시본 보존 | PASS | `dist/` 불변(B4 zip·B3 APK·old/). 게시하지 않음 |

**Gate I 회귀 결과(2026-11-12)**

| 묶음 | 결과 |
|---|---|
| Swift Core | 694 통과 |
| Swift App | 621 통과 |
| 커버리지 게이트 | 32건, 위반 0 |
| 경고 기준선 | 23건, 신규 0 |
| Python(릴리스) | 74 통과 |
| Dust | 218 통과 |
| Rust(`run-host-tests.sh`) | 70 통과 |
| clippy | 호스트 작업 공간 0, Windows 대상 0 |

## 남은 결정 (사용자)

1. 이번 묶음 커밋 승인 → 깨끗한 트리에서 `make_app.sh --all --stage-only` 최종 후보.
2. Windows 실기 확인(`WINDOWS_MAC_QA.md` §6). 개인 PC 먼저, 회사 PC는 정책 범위 안에서만.
3. 원격 서버 배포 여부. Oracle Always Free(사용자 계정, 유휴 회수 위험) — `NotchBridge_Relay/deploy/README.md`.
4. GitHub Actions(MSVC 경로) 실행 여부 — push 승인이 필요하다.
5. 게시 여부(1~3 이후).
