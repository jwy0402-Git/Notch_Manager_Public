# NotchManager v0.1.3 Build 1 — 최종 보고 (A–P)

> 2026-11-12 Installer Addendum(개인용 Zero-Configuration 설치·자동 등록·자체 서명·버전별 dist)의 구현·판정은 `INSTALLER_ADDENDUM_REPORT.md`에 있다.

작성 2026-11-11, 갱신 2026-11-12. 지시서 `qa/v0.1.3_B1/DIRECTIVE.md`, 범위 갱신 `qa/v0.1.3_B1/DIRECTIVE_ADDENDUM_REMOTE.md`. 결함 원장 `qa/v0.1.3_B1/LEDGER.md`.

## A. Executive Summary

**판정: INCOMPLETE.** 구현과 산출물은 모두 갖췄지만, 실제 Windows에서 실행하지 않았고(Gate B·H = BUILT), 서로 다른 네트워크 실기는 BLOCKED다(Gate E, 서버 미배포).

- Version / Build: 0.1.3 / 1(`v0.1.3_B1`).
- 구현·검증된 것:
  - **Native Remote Connectivity**: 자체 Signaling·STUN·TURN 서버, 봉인 Signaling, SPAKE2 코드 등록과 양쪽 승인, WebRTC P2P/TURN 다중화 터널, 기존 LocalSend mTLS 엔진 재사용 [호스트]
  - **Mac 앱 통합**: helper 번들·서명, 신뢰 게이트·해제, 경로 선택, 원격 등록 UI [자동·호스트]
  - **NotchBridge for Windows** [교차 빌드]
    - 트레이 Agent와 창(기기·보내기·기록·설정), 받기 확인 창, 탐색기 Send To
    - 자가 진단·로그, 콘솔 도구
    - 실행 파일 리소스(manifest·아이콘·버전), NSIS 사용자별 설치 프로그램
  - **무료 서버 배포 키트**: Oracle Always Free 기준. 공식 조건을 확인했고 배포는 하지 않았다
  - **릴리스 파이프라인**: `--windows-only`·`--all`, 플랫폼별 서명 manifest, 설치 프로그램 해시 대조
- 서명: macOS는 Apple Development 서명, Windows는 **unsigned**(Authenticode 인증서 없음).
- Release Readiness: **게시 불가.** 이유는 Windows 실기 미확인과 미커밋 트리다. 커밋 승인을 받으면 깨끗한 트리에서 staging 후보를 만든다.

## B. Baseline Audit

- 게시본 B4: `dist/NotchManager_v0.1.2_B4.zip` SHA-256 `15708234a6f458048d27c5c00ac4471b88d216ab341cd58eb9387fe98351d2d3`, commit 7c212ca, dirty false. 실제 파일·manifest로 재확인했다.
- 기존 NotchBridge: Mac Swift 엔진(LocalSend v2.2 + mTLS 지문 + staging/SHA-256 + 큐·재시도)을 그대로 재사용했다. 감사 표는 `qa/v0.1.3_B1/STAGE0_AUDIT.md`.
- Notch Sense 관련 작업은 없다. stash 1개(이전 quota WIP)는 손대지 않았다.

## C. Architecture

- 기존 LAN Transport: 변경 없음(LocalSend v2.2 mTLS, 멀티캐스트 탐색).
- Windows Adapter: Rust `nb-localsend`(같은 계약) + `NotchBridge_Windows`.
  - 라이브러리: 코어·Agent·IPC. GUI 없이 macOS에서 시험한다.
  - 바이너리: 트레이·창·Send To(`NotchBridge.exe`), 콘솔 도구(`notchbridge-cli.exe`).
- Remote Connectivity:
  - 터널: 링크당 DataChannel 하나(offer 전에 생성, 닫지 않음) 위에 TCP를 다중화한다. 대상은 상대 LocalSend 포트 하나뿐이다.
  - 경로 순서: LAN 직접 → 원격 P2P → TURN 암호문 중계.
  - 서버(`NotchBridge_Relay`)와 클라이언트(`nb-remote`)는 분리돼 있다.
- Protocol Compatibility:
  - LocalSend v2.2 필드·상태 이름이 같고, Rust 인증서가 Mac 프로필 검사를 통과한다.
  - Android는 변경하지 않았다.
  - 공식 Windows LocalSend 앱과의 상호운용은 UNVERIFIED.

## D. Windows Agent

- Technology Stack:
  - Rust, 런타임이 필요 없다(UCRT·시스템 DLL만 씀).
  - 트레이는 tray-icon 0.26 + winit 0.30, 창은 eframe 0.37(wgpu, 실패하면 OpenGL).
  - 한글 글꼴은 맑은 고딕을 쓴다.
- Installer:
  - NSIS 3 사용자별(`%LOCALAPPDATA%\Programs\NotchBridge`), 관리자 권한 불필요.
  - 설치 전 Agent를 끝내고(`--quit`), 복사가 실패하면 되돌린다. 기록은 `install.log`, 제거 정보는 HKCU에 둔다.
  - 제거할 때 데이터 보존은 기본, 받은 파일은 지우지 않는다. 방화벽·HKLM은 바꾸지 않는다.
- Tray UI:
  - 상태 색: 연결·전송·없음·승인 대기.
  - 메뉴: 열기·파일 보내기·받은 폴더·Mac 등록·설정·자가 진단·종료.
  - 창: 기기·보내기·기록·설정, 받기 승인 띠, 끌어다 놓기.
  - 받기 확인 창은 MessageBox(맨 앞)이고 60초 동안 답이 없으면 거절한다.
- Explorer Integration: `shell:sendto` 바로 가기(`NotchBridge.exe --send`).
  - 신뢰한 Mac이 하나면 바로 보내고, 아니면 보내기 화면을 연다.
  - Agent가 꺼져 있으면 띄워서 최대 15초 기다린다.
  - Shell Extension DLL은 쓰지 않는다.
- Background Operation:
  - 사용자 세션 트레이 프로세스로 돈다. 서비스·SYSTEM 권한은 쓰지 않는다.
  - 자동 시작(HKCU Run `--background`)은 사용자가 켤 때만 쓴다.
  - 단일 실행 잠금이 있다.
  - 창 ↔ Agent는 127.0.0.1 토큰 IPC이고, 명령은 고정 목록이다.
- 검증: [교차 빌드]
  - PE·subsystem·리소스·DLL 확인, Windows 대상 clippy 0.
  - IPC 계약 시험(`ipc_agent.rs` 3건).
  - **Windows 실행은 UNVERIFIED.**

## E. Device Pairing

- Discovery: LAN 멀티캐스트(기존), 원격은 서버 presence.
- Enrollment:
  - LAN: 지문 짧은 코드(창 상단 표시 ↔ Mac 기기 목록).
  - 원격: 일회용 코드 `37-1234-5678` + SPAKE2 + 8자리 확인 코드 + 양쪽 승인. 1회 사용, 10분 만료. [호스트 시험]
  - Mac·Windows 안내 문구를 서로의 실제 화면 이름으로 맞췄다.
- Cryptographic Trust: TLS 인증서 지문(mTLS), 페어링 비밀 K(유도), 키체인·DPAPI 보관.
- Revocation: 해제 기록 유지 → 403·송신 거부. 원격 기기에는 봉인된 폐기 통지를 보내 상대도 해제한다. [호스트 시험]
- Reconnection: Signaling 지수 백오프+지터, 필요할 때 다시 링크(5분 유휴 종료), helper 재시작. 실제 망 전환·잠자기는 UNVERIFIED.

## F. LAN Transfer

- Mac → Windows: Mac Swift 엔진 → Rust 엔진. 승인 창, SHA 일치, staging 잔여 없음 [호스트].
- Windows → Mac: Rust 엔진 → Mac Swift 엔진. 한글 파일명 3MB·200MB·1GB·100개 SHA 일치 [호스트].
- Verification: 실제 Windows·실제 LAN은 **UNVERIFIED**(Journey A·B, `WINDOWS_MAC_QA.md` §6 A4~A7).

## G. Remote Transfer

- Connectivity Method: 자체 Signaling(WebSocket/TLS) + STUN + TURN(UDP, 임시 자격) + WebRTC(`webrtc` 0.21).
- Direct / Relay: 선택 ICE 후보 쌍으로 판정한다. 호스트에서 P2P와 강제 TURN 모두 SHA 일치.
- NAT Handling: ICE(host·srflx·relay). **srflx·실제 NAT는 한 번도 실행되지 않았다.**
- Security: 서버는 SDP·파일을 볼 수 없다(봉인 + DTLS + 안쪽 mTLS). 강제 TURN에서 서버가 받은 바이트에 평문 표식은 0건이었다.
- Server: 배포 키트(`NotchBridge_Relay/deploy`)를 준비했다.
  - 구성: Ubuntu 설정 스크립트, 권한 최소화 systemd, 자체 서명 인증서 + 클라이언트 고정값, 접근 키.
  - 인증서 경로는 `tls_pin.rs`로 시험했다.
  - **미배포 → 외부망 BLOCKED.**
- 무료 조건(Oracle 공식 문서, 2026-11-12):
  - 나가는 데이터 월 10TB, E2.1.Micro 2대, A1 2 OCPU·12GB, 홈 지역만.
  - **7일 동안 CPU p95·네트워크(A1은 메모리도) 20% 미만이면 유휴로 회수될 수 있다.** 개인용 중계는 회수 위험이 높다.
  - 결론: 무료로 운영할 수는 있지만 지속성은 보장되지 않는다. 서버가 상태를 갖지 않으므로 백업으로 다시 세울 수 있다.
- Tested Limitations: TURN-TCP/TLS 미지원(UDP 차단 망은 실패로 보고), 자동 ICE restart 없음.

## H. Mac UI Integration

- Device Tile: Windows 아이콘, 경로 줄, 원격 도달 반영, 해제 기기 "다시 신뢰".
- 원격 등록 안내: 코드 표시 문구가 Windows 창 이름(기기 › 코드로 등록)을 가리킨다.
- File Tray / Collection / Auto-Review / Activity Glow: 기존 경로를 그대로 쓴다(변경 없음).
- 검증: 단위 시험과 오프스크린 렌더까지 했다. GUI 세션 QA는 하지 않았다 → GUI UNVERIFIED.

## I. Security

- Threat Model: `DEVICE_PAIRING_SECURITY.md` §4.
- TLS:
  - LocalSend mTLS(지문 고정).
  - Signaling wss(OS 신뢰 저장소 또는 인증서 고정).
  - 원격 DTLS.
- 로컬 IPC: 127.0.0.1, 무작위 토큰(상수 시간 비교), 고정 명령 목록. 원격 명령 실행·파일 탐색 명령은 없다.
- Identity: RSA-2048 X.509 v3, SHA-256 지문.
- Credential Protection: 키체인(Mac), DPAPI(Windows, 교차 빌드). 접근 키는 IPC로 "설정됨" 여부만 돌려준다. 로그·명령줄에 비밀을 남기지 않는다.
- Enterprise Policy:
  - 원격은 outbound만 쓴다. 방화벽 규칙을 바꾸지 않고, 프록시·UDP 차단도 우회하지 않는다 → POLICY_BLOCKED로 기록한다.
  - 회사 PC 실기 확인도 이 규칙을 따른다.

## J. Windows Signing

- Signing Method: 없음. Authenticode 인증서가 없다.
- Certificate: 없음. 자체 서명을 신뢰 게시자로 보고하지 않는다.
- Installer: unsigned. manifest가 실제 파일 해시와 대조한다.
- SmartScreen: 경고가 뜰 것으로 예상한다. 회사 PC는 정책으로 차단될 수 있고, 우회하지 않는다.

## K. Automated QA (2026-11-12)

| 묶음 | 결과 |
|---|---|
| Swift Core | 694 통과 |
| Swift App | 621 통과 |
| 커버리지 게이트 | 32건 · 위반 0 |
| 경고 기준선 | 23 · 신규 0 |
| Python(릴리스) | 74 통과(설치 프로그램 manifest 대조 1건 추가) |
| Dust | 218 통과 |
| Rust 작업 공간(`run-host-tests.sh`) | 70 통과 |
| clippy | 호스트 0, Windows 대상(`x86_64-pc-windows-gnu`) 0 |

Rust 69건에 포함된 주요 시험:
- 상호운용 3 · 원격 E2E 5 · 전체 경로 2 · 단일 인스턴스 1
- Agent IPC 3 · 서버 TLS 고정 1 · GUI 순수 로직 3

- 반복성: 다중화 터널 전환 뒤 전체 경로 시험 20회 중 1회 실패(강제 TURN, 루프백 TURN 구성 한계 — O절). 직접 경로는 36회 실패 0.
- 이번 차수 결함과 수정은 원장 ⑪~⑰에 있다.
  - IPC 바쁜 루프(41분 멈춤)
  - 다시 시작이 창을 닫음
  - 빌드 스크립트 종료 코드·경로
  - 등록 안내 불일치
  - CLI 설정 덮어쓰기
  - 콜드 스타트 Send To에서 창이 열리지 않음(⑰)

## L. Real Device QA

- Windows: **UNVERIFIED.** 실행 파일·설치 프로그램은 있지만 Windows PC에서 실행하지 않았다.
  - 사용자 확인 순서는 `WINDOWS_MAC_QA.md` §6(A1~A12, C1~C4)이다.
  - 회사 PC는 정책 범위 안에서만 하고, 막히면 POLICY_BLOCKED로 기록한다.
- MacBook: 실제 앱 GUI QA는 하지 않았다.
- Local Network: Journey A·B UNVERIFIED. Remote: Journey C·D BLOCKED.
- File Hash: 호스트 시험 전부 일치.
- Performance(루프백 상한, 실제 망 아님):

| 경로 | 크기 | 처리량 |
|---|---|---|
| LAN | 1GB | 323.7MB/s |
| 원격 P2P(다중화 터널) | 1GB | 65.5MB/s |
| 강제 TURN | 200MB | 13.4MB/s |

- Galaxy ↔ Mac: UNVERIFIED(Android 변경 없음).

## M. Release Engineering

- Version / Build: 0.1.3 / 1.
- Windows 패키지(이 Mac 교차 빌드, unsigned, 게시 안 함): M.1 표.
- staging(`make_app.sh --all --stage-only`, 미커밋 트리 → `working_tree_dirty: true`라 최종 후보 아님): M.1 표.
- dist / old: 변경 없음(B4 zip·B3 APK·old/ 보존, 실행 전후 해시 비교).

### M.1 산출물 (`/tmp/notch-release.CNIlMF/`, 2026-11-12 12:07 — 미커밋 트리, 최종 후보 아님)

| 산출물 | SHA-256 | 크기 | 서명 |
|---|---|---|---|
| `NotchManager_v0.1.3_B1.zip` | `19aac504…059e86` | 213,414,255 | Apple Development, Team <TEAM_ID>, CDHash `ed9fb4f5…a095` |
| helper `notchbridge-remote`(앱 안) | `f12cc856…` | 7.6MB | 앱과 같은 인증서 |
| `NotchBridge_Windows_v0.1.3_B1_x64.zip` | `d930c79e…` | 15,453,706 | unsigned |
| `…_x64_Setup.exe` | `32a388a1…ad65` | 10,832,257 | unsigned |
| `NotchBridge.exe` / `notchbridge-cli.exe` | `c169cd34…` / `de9d22dc…` | — | unsigned |

- 확인한 것:
  - `release.json`의 `git_commit`은 c371f94, `working_tree_dirty: true`다.
  - Windows 항목: `runtime_verified_on_windows: false`, 설치 프로그램 해시를 실제 파일과 대조해 통과했다.
  - `codesign --verify --deep --strict`가 통과했고, 번들 helper가 `ready`를 냈다.
  - `dist/` 파일 26개의 해시가 실행 전후로 같다.
- 참고: 세션 앞부분(11/11)의 `/tmp` staging은 다중화 터널 변경 전 것이라 낡았다.
- **주의:** 이 staging은 결함 ⑰(콜드 스타트 Send To) 수정 **전**에 만들었다. 수정 뒤 Windows 패키지는 scratchpad에 다시 빌드했다(아래 표). 최종 후보는 커밋 뒤 깨끗한 트리에서 `--all --stage-only`로 다시 만든다.

| 수정 뒤 Windows 산출물(scratchpad `winbuild/`) | SHA-256 |
|---|---|
| `NotchBridge_Windows_v0.1.3_B1_x64.zip` | `e0f9cc97…2cb3` |
| `…_x64_Setup.exe` | `489ca428…6a03` |
| `NotchBridge.exe` / `notchbridge-cli.exe` | `94e95557…` / `6cbcc1bf…` |

## N. Git Preservation

- Branch: `feat/quota-latest-cli-windows`. HEAD: c371f94(v0.1.3_B1 코어 커밋, 사용자 승인).
- 이번 차수 변경은 **미커밋**이다.
  - 수정 19개(3,831줄 추가·256줄 삭제)
  - 새 파일: Windows GUI 모듈·IPC·Agent·설치 프로그램·build.rs·배포 키트·시험 2개
- Commit / Push / Tag:
  - 커밋은 승인 대기다(이전 승인은 c371f94에 적용했다).
  - push·tag·Actions 실행은 하지 않았다.
- Stash: 1개(이전 것, 손대지 않음).

## O. Residual Risks

| 우선순위 | 위험 | 원인 | 사용자 영향 | 후속 |
|---|---|---|---|---|
| P0 | Windows 실행 미확인 | 이 Mac에서 실행 불가 | 첫 실행 때 창·트레이·대화상자 결함 가능 | `WINDOWS_MAC_QA.md` §6 실기 확인 |
| P1 | 실제 NAT·인터넷 경로 미시험 | 서버 미배포, srflx 미실행 | 일부 망에서 P2P 실패 → 중계 의존 또는 실패 | 키트로 배포 → Journey C·D |
| P1 | 무료 서버 회수 | Oracle 유휴 회수 규칙 | 원격이 갑자기 끊김 | 백업으로 재설치, 클라이언트 주소 갱신 |
| P1 | 관리자 권한 없는 PC의 LAN 받기 | 방화벽 허용 불가 | 같은 Wi-Fi에서 Mac → Windows 실패(자가 진단으로 감지 못 함) | 원격 경로 사용 또는 조직 승인 |
| P1 | MSVC 빌드 경로 미실행 | Actions push 미승인 | CI에서 rc.exe·리소스 문제 가능 | 승인 후 workflow 실행 |
| P1 | Mac GUI 미확인 | GUI 세션 QA 안 함 | 배치·흐름 결함 가능 | QA 번들 GUI 세션(승인 필요) |
| P2 | 창 포그라운드 | Windows 포커스 제한 | 창이 다른 창 뒤에 열릴 수 있음 | AllowSetForegroundWindow 최선 노력, 실기 확인 |
| P2 | 받기 확인 이중 표시 | MessageBox + 창 띠 | 한쪽에서 답한 뒤 다른 쪽이 남음(눌러도 무해) | 창이 앞에 있으면 MessageBox 생략 검토 |
| P2 | 받기 완료 토스트 없음 | 구현 범위 | 완료를 기록 화면에서 확인해야 함 | Windows 알림 추가 |
| P2 | 창 두 개가 뜰 수 있음 | 첫 창이 구독하기 전에 Show가 두 번 오면(Send To를 빠르게 두 번) 둘 다 새 창을 띄운다 | 창이 중복됨(기능 영향 없음) | 창 프로세스 단일화(잠금) |
| P2 | Send To 대량 선택 | 경로를 명령줄 인수로 받는다(약 32K자 한도) | 아주 많은 파일을 고르면 일부가 넘어오지 않을 수 있음 | 창 끌어다 놓기 사용, 목록 파일 방식 검토 |
| P3 | `tls_pin.rs`의 openssl 의존 | PATH의 첫 openssl을 쓴다(Ubuntu OpenSSL 3을 흉내 냄) | macOS 기본 LibreSSL이면 SKIP이 아니라 실패할 수 있음 | 시험 환경에 OpenSSL 3(Homebrew) |
| P2 | TURN UDP만·ICE restart 없음 | 구현 범위 | UDP 차단 망 불가, 망 전환 직후 1회 실패 | coturn 병행·ICE restart |
| P2 | 폴더 평탄화 | 공식 호환 수신 이름 규칙 | 폴더 구조가 사라짐 | 상대 경로 보존 평가 |
| P2 | 루프백 강제 TURN 시험 간헐 실패(20회 중 1회) | 시험 구성(127.0.0.1 TURN) | 실서버 영향 없을 것으로 추정(UNVERIFIED) | 실서버 시험 |
| P2 | 받기 게이트의 "같은 LAN" 판정 | 사설 주소 기준 | 공인 IP LAN에서 처음 보는 기기의 첫 전송 거부 | 서브넷 비교 |

## P. Final Recommendation

- Installation Readiness:
  - Mac 앱은 설치하지 않았다. 원격 서버가 없으면 Mac 쪽 실익은 신뢰 해제 강화 정도다.
  - Windows는 개인 PC에서 `…_Setup.exe`로 §6 순서를 먼저 확인하기를 권한다.
- Release Readiness: 게시하지 않는다. Windows 실기 결과와 커밋된 깨끗한 후보가 먼저다.
- Windows PC Requirements:
  - Windows 10/11 x64, 관리자 권한은 필요 없다.
  - 원격을 쓰려면 outbound HTTPS(서버 포트)·UDP가 허용돼야 한다.
  - LAN 받기에는 방화벽 개인 네트워크 허용이 필요하다.
- Remaining User Decisions:
  1. 이번 묶음 커밋 승인 → 깨끗한 트리 staging 후보
  2. Windows 실기 확인(개인 PC 우선)
  3. 원격 서버 배포(Oracle Always Free, 사용자 계정 — 회수 위험 감수 여부)
  4. GitHub Actions(MSVC) 실행 승인(선택)
  5. 게시 여부
