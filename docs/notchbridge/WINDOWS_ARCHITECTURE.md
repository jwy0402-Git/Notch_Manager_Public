# NotchBridge for Windows — 구조 (v0.1.3 Build 1)

표기:
- **[구현]** 코드·자동 시험(이 Mac)
- **[교차 빌드]** Windows 전용 코드. x86_64-pc-windows-gnu로 컴파일·clippy 0을 확인했지만 Windows에서 실행하지는 않았다
- **[제안]** 미구현
- **UNVERIFIED** Windows 실기 미확인

## 1. 기술 선택 — Rust 단일 실행 파일

| 기준 | Rust(채택) | .NET(WinForms/WPF) |
|---|---|---|
| 런타임 | 없음(단일 exe, 수 MB) | 자체 포함 시 수십~100MB+, 아니면 .NET Desktop Runtime 설치 필요 |
| 이 Mac에서 코어 시험 | 가능 — 엔진·원격 연결이 macOS에서 그대로 돌고, 실제 Mac Swift 엔진과 상호운용 시험 | SDK 설치 필요, Windows UI는 실행 불가 |
| LocalSend·WebRTC | `hyper`+`rustls`(mTLS), `webrtc` 0.21(순수 Rust) | 직접 구현 또는 네이티브 래퍼 |
| Mac helper와 공유 | 같은 원격 crate(`nb-remote`)를 Mac helper가 쓴다 | 불가 |
| CI | windows-latest 러너에서 `cargo test/build` | 가능 |

## 2. 구성 (저장소 루트 Cargo 작업 공간)

```
NotchBridge_Windows/
  src/lib.rs …                라이브러리(GUI 없이 macOS에서 시험)
    core.rs                   LocalSend 엔진 + 원격 연결 결합, 기기 상태(UNPAIRED…POLICY_BLOCKED), 페어링 결과 반영 [구현]
    agent.rs                  Agent = 코어 + IPC 서버 + UI 상태. 트레이·창·확인 창은 훅으로 붙는다 [구현·시험]
    ipc.rs                    창·Send To·명령줄 ↔ Agent 로컬 IPC(127.0.0.1, 토큰, 줄 단위 JSON, 고정 명령 목록) [구현·시험]
    view.rs                   창이 그리는 상태(UiState) — 비밀 없음 [구현·시험]
    store.rs                  설정 JSON, 보호 저장소(신원·페어링 키·접근 키), 단일 실행 잠금 [구현·시험]
    platform.rs               Windows 경계: Known Folder·DPAPI·HKCU Run·탐색기·포그라운드 허락 [교차 빌드] / macOS 개발용 대체 [구현]
    selftest.rs · logfile.rs  자가 진단(PASS/FAIL) · 로그 파일(2MB 교체, 3개 보관) [구현]
  src/main.rs + src/gui/      NotchBridge.exe(GUI subsystem): 트레이 Agent · 창 · Send To · 설치 프로그램용 옵션 [교차 빌드]
    tray.rs                   winit 이벤트 루프 + tray-icon(메뉴·상태 색·툴팁), 받기 확인 창(MessageBox) [교차 빌드]
    window.rs · pages.rs · settings.rs · bridge.rs   eframe(egui) 창 — Agent의 IPC 클라이언트 [교차 빌드]
    prompt.rs · fonts.rs · icon.rs · labels.rs      확인 창 · 한글 글꼴(맑은 고딕) · 아이콘 그림 · 한국어 문구
  src/bin/notchbridge-cli.rs  콘솔 도구(selftest·status·devices·config·send·pair·run) [구현]
  build.rs                    Windows 대상에서만 실행 파일 리소스(아이콘·버전·manifest) [교차 빌드]
  installer/notchbridge.nsi   사용자별 설치 프로그램(NSIS) [교차 빌드 — makensis]
NotchBridge_Shared/nb-localsend  LocalSend v2.2 송수신 엔진(Mac Swift 엔진과 같은 계약) [구현]
NotchBridge_Shared/nb-remote     원격 연결 클라이언트(봉인 Signaling·SPAKE2·WebRTC 터널) [구현]
NotchBridge_MacHelper            NotchManager.app 안의 helper(같은 nb-remote) [구현, 번들·서명 확인]
NotchBridge_Relay                Signaling·STUN·TURN 서버 [구현] + deploy/ 무료 서버 배포 키트 [미배포]
```

## 3. 전송 엔진 재사용(지시서 §7)

- 상태 머신: Mac `BridgeTransferState`와 같은 이름·같은 전이 규칙이다. [구현]
  - READY → QUEUED → WAITING_FOR_DEVICE → WAITING_FOR_APPROVAL → TRANSFERRING → VERIFYING → COMPLETED
  - 어느 단계에서든 FAILED·CANCELLED로 갈 수 있고, FAILED만 재시도한다.
  - 지시서 §7.2 이름과의 대응:

| 지시서 | 구현 |
|---|---|
| QUEUED | QUEUED |
| DISCOVERING·CONNECTING | WAITING_FOR_DEVICE(경로 확인 포함) |
| AUTHORIZING | WAITING_FOR_APPROVAL |
| PREPARING·TRANSFERRING | TRANSFERRING |
| VERIFYING·FINALIZING | VERIFYING(수신기가 SHA-256 확인 후 확정) |
| COMPLETED·FAILED·CANCELLED | 같음 |
| RECOVERY_REQUIRED | 재시작 시 끝나지 않은 전송을 FAILED(TRANSFER_INTERRUPTED)로 복원 → 사용자가 다시 시도 |

- 무결성: 선언 크기 확인, SHA-256, staging(받는 폴더 안 `.notchbridge-staging`, 같은 볼륨) → 자리 예약 후 원자적 rename. 이름 충돌은 " (n)"으로 피한다. 디스크 여유를 미리 확인한다. [구현·시험]
- COPY: 보낸 쪽 원본은 읽기만 한다(시험으로 확인). 기기 간 전송은 COPY, Smart File Tray의 물리 보관 MOVE와 구분된다. [구현]
- 재개(Range resume): LocalSend v2.2 업로드에는 오프셋 재개가 없으므로 **지원하지 않는다**. 실패하면 파일 단위로 처음부터 다시 보낸다(재시도).
- 폴더: 안의 파일을 펼쳐 보낸다. 링크·Junction은 따라가지 않는다. 받는 Mac은 파일 이름만 쓰므로 **폴더 구조는 평탄화**되고, 같은 이름은 "(1)"로 갈린다. 상대 경로 보존은 공식 LocalSend 호환 위험이 있어 [제안]으로 둔다.
- 진행률은 메모리에만 둔다. 기록 파일은 상태가 바뀔 때만 쓴다(1GB 전송에서 수만 번 다시 쓰지 않게). [구현]

## 4. Windows 통합

| 기능 | 상태 | 비고 |
|---|---|---|
| 받는 폴더 기본값 | [교차 빌드] | `SHGetKnownFolderPath(FOLDERID_Downloads)\NotchBridge`. 사용자 이름·드라이브를 하드코딩하지 않음 |
| 데이터 폴더 | [교차 빌드] | `FOLDERID_LocalAppData\NotchBridge`(관리자 권한 불필요) |
| 비밀 보호 | [교차 빌드] | DPAPI `CryptProtectData`(현재 사용자) |
| 로그인 시 자동 시작 | [교차 빌드] | `HKCU\…\Run` = `"NotchBridge.exe" --background`. 사용자가 설치 화면이나 창 › 설정에서 켤 때만. 서비스·SYSTEM 권한 없음 |
| 긴 경로 | UNVERIFIED | manifest `longPathAware` + Rust std의 `\\?\` 처리 |
| 트레이 아이콘 | [교차 빌드] | 상태 색: 초록 연결 · 파랑 전송 · 회색 없음 · 주황 승인 대기. 메뉴: 열기·파일 보내기·받은 폴더·Mac 등록·설정·자가 진단·종료 |
| 창 | [교차 빌드] | 화면: 기기·보내기·기록·설정. 위쪽에 받기 승인 띠, 끌어다 놓기, 한글 글꼴. wgpu(DX12 등)가 실패하면 OpenGL로 다시 띄움 |
| 받기 확인 | [교차 빌드] | MessageBox(맨 앞, 예/아니요). 창이 열려 있으면 띠도 함께 뜨고, 먼저 답한 쪽이 적용됨. 60초 무응답이면 거절 |
| 탐색기 "보내기(Send To)" | [교차 빌드] | 설치 프로그램이 `shell:sendto`에 `NotchBridge.exe --send` 바로 가기를 만든다. 신뢰한 Mac이 하나면 바로 보내고, 아니면 보내기 화면을 연다. Shell Extension(DLL)은 탐색기 안정성 위험으로 쓰지 않음 |
| 알림 | 부분 | 보내기 실패는 MessageBox로 알림. 받기 완료 토스트는 [제안](로그와 기록 화면에는 남음) |
| 설치·제거 | [교차 빌드] | NSIS 사용자별 설치(`WINDOWS_BUILD_SIGNING.md` §3). 방화벽 규칙을 만들지 않음 |
| 실행 파일 리소스 | [교차 빌드] | 아이콘·버전 정보·manifest(asInvoker, Per-Monitor V2 DPI, Common Controls v6). 리소스 표 ICON·GROUP_ICON·VERSION·MANIFEST 확인 |

## 5. 기기 연결 상태

- 지시서 §6.1의 10개 상태를 `ConnectionState`로 정의했다.
- 실제로 계산되는 상태: UNPAIRED(해제) · TRUSTED_OFFLINE · DISCOVERING · CONNECTING · CONNECTED · TRANSFERRING · RECONNECTING. 근거는 원격 presence·링크, LAN 탐색 5분, 진행 중 전송이다.
- **ERROR·POLICY_BLOCKED는 정의만 있고 자동 판정하지 않는다.**
  - 정책 차단(UDP·도메인·프록시)과 일반 연결 실패를 코드에서 구분할 신호가 없다. 지금은 서버 Offline·링크 Failed와 상세 문구로만 보인다.
  - 보고서에서는 사람이 원인을 확인한 뒤 POLICY_BLOCKED로 분류한다.

## 6. 백그라운드 동작

- Agent는 사용자 세션의 트레이 프로세스(`NotchBridge.exe`)다. Windows 서비스는 쓰지 않는다. 받는 폴더·알림·승인에는 사용자 세션이 필요하고, SYSTEM 상주는 불필요한 권한이다.
- 원격은 나가는 연결만 쓴다(wss + UDP).
- 같은 LAN 수신 포트(53317, 사용 중이면 53318~53327)는 첫 실행 때 Windows 방화벽 확인이 뜰 수 있다.
  - 관리자 권한이 없는 PC에서는 허용하지 못할 수 있다. 그러면 LAN 받기가 막히고, 자가 진단으로도 알 수 없다.
  - 설치 프로그램은 방화벽 규칙을 바꾸지 않는다. **UNVERIFIED**

## 7. 프로세스와 IPC

```
NotchBridge.exe (인수 없음·--background)      트레이 Agent: 코어 + IPC 서버 + 트레이(winit 메인 스레드) + tokio 작업 스레드
   │  ipc.json {port, token, pid}  (데이터 폴더, 실행 중에만)
   ├─ NotchBridge.exe --window <페이지>        창(eframe). 구독하면 UiState·focus를 받고, 명령만 보낸다
   ├─ NotchBridge.exe --send <파일…>           Send To. Agent가 없으면 띄우고(--background), 막 띄운 경우 신뢰한 Mac에 닿을 때까지 최대 15초 기다린 뒤 보냄(구독하지 않는 `state` 조회로 기다린다 — 구독은 창으로 센다)
   ├─ NotchBridge.exe --quit / --set-autostart on|off / --selftest     설치 프로그램·진단용
   └─ notchbridge-cli.exe send|pair|revoke|config …                    Agent가 실행 중이면 IPC로 넘김
```

**프로세스 구성**
- 창을 따로 띄운다. GPU·렌더러 문제로 창이 실패해도 수신·전송(Agent)은 계속 돈다.
- 창은 Agent가 띄우고, 이미 열린 창이 있으면 그 창을 앞으로 가져온다(파일 목록 포함).
- 단일 실행: 데이터 폴더의 `agent.lock`(OS 잠금, 프로세스가 끝나면 풀림).

**IPC 보안**
- 127.0.0.1에서만 연다.
- 접속하면 첫 줄로 `ipc.json`의 무작위 토큰(24바이트)을 보내야 한다. 비교는 상수 시간으로 하고, 틀리면 바로 끊는다.
- 명령은 고정 목록뿐이다. 임의 명령 실행·파일 탐색 명령은 없다(시험: 모르는 `cmd`는 거부).

**종료·다시 시작**

| 상황 | 동작 |
|---|---|
| 종료(트레이·창·`--quit`) | 열린 창에 `quit`을 보내 닫게 한 뒤 Agent가 끝난다 |
| 다시 시작(설정 변경) | 새 Agent를 `--background --wait-lock`으로 띄우고 지금 Agent가 끝난다. 창은 닫지 않고 새 Agent에 다시 접속한다(시험: `restart_keeps_windows_open`) |

**포그라운드**
- Windows는 포그라운드가 아닌 프로세스가 창을 앞으로 가져오지 못하게 막는다.
- 사용자가 클릭해 띄운 프로세스가 Agent·창에 `AllowSetForegroundWindow`로 허락을 넘긴다(최선 노력, **UNVERIFIED**).
