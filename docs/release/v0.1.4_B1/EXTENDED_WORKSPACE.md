# v0.1.4 Build 1 — Galaxy Tab Extended Workspace

상태: **개발 중**(2026-12-07). 이 문서는 구현된 것과 아직 아닌 것을 사실대로 적는다. 실기에서 확인하지 않은 것은 "실기 미확인"이다.

## 1. 구조

```
Galaxy Tab(NotchBridge Android — 휴대폰과 같은 앱)
  ├─ 확장 화면 뷰어(DisplayActivity)   ── USB 서비스 흐름 "display" ──┐
  ├─ Control Deck(DeckActivity)        ── mTLS HTTP(케이블·같은 네트워크) ─┤
  └─ 파일·텍스트(기존)                 ── 기존 엔진 ─────────────────────┤
                                                                         ▼
Mac(NotchManager)
  BridgeWorkspaceCenter(문지기: 신뢰 → 작업 공간 허용 → 케이블 확인 → 토큰)
  ├─ WorkspaceDisplayHost: 가상 디스플레이 → 그 화면만 캡처 → 저지연 HEVC/H.264 → USB
  │   └─ WorkspaceInputInjector: 터치·펜 → 마우스 이벤트
  └─ BridgeDeckCenter → WorkspaceDeckHost: 앱 열기 · 주소 · 단축키 · 미디어 · 시스템 · 상태
```

- 케이블 하나로 모두 간다. USB 통로의 쓰기 차선: 링크 제어(0) → 화면·입력(1) → 파일(2). 파일을 보내는 중에도 화면·입력은 프레임 하나 뒤에 나간다.
- Mac의 화면은 케이블로만 연다(Windows PC는 아래 — 네트워크). 끊기면 Wi-Fi로 돌리지 않고 멈춘다. 20초 안에 다시 붙으면 가상 디스플레이(창 배치)가 유지된다.
- 화면 흐름이 실패해도 파일·텍스트 전송은 그대로다(서비스 흐름은 엔진 서버를 거치지 않는다).
- v0.1.3 기기와 섞여도 이전처럼 동작한다: HELLO에서 `services:["svc1"]`를 서로 알린 뒤에만 새 흐름을 쓴다.

## 2. 계약(세 플랫폼 공용)

| 파일 | 내용 |
|---|---|
| `NotchBridge_Shared/contracts/display_stream.json` | 화면 흐름의 메시지·입력 14바이트·해상도 계획 |
| `NotchBridge_Shared/contracts/deck.json` | Deck 경로·동작 다섯 종류·단축키 표기 |
| `NotchBridge_Shared/contracts/usb_link_frames.json` | USB 링크 프레임(기존 + 서비스 OPEN) |

## 3. 구현 현황

| 항목 | Mac | Android | Windows | 확인 |
|---|---|---|---|---|
| USB 서비스 흐름·차선 | 구현 | 구현 | 미구현 | 자동 시험 통과 |
| 작업 공간 허용(신뢰와 분리) | 구현(기기 목록 UI) | 요청·대기 | 구현(기기 화면 토글) | 자동 시험 통과 |
| 확장 화면(가상 디스플레이·캡처·인코딩) | 구현 | — | 구현(화면 비추기 + 선택 설치 드라이버로 확장) | 흐름은 Rust↔Kotlin 왕복 자동 시험 통과, 캡처·인코딩·드라이버 설치는 **Windows에서 실행해 보지 못함** |
| 화면 뷰어(디코딩·터치·펜) | — | 구현 | — | **실기 미확인** |
| Control Deck 실행 | 구현 | — | 구현(PC가 태블릿에서 요청을 받아 간다) | 문지기·Rust↔Kotlin 왕복 자동 시험 통과, 실행 **실기 미확인** |
| Control Deck 화면·편집 | — | 구현 | — | 규약 자동 시험 통과, 화면 **실기 미확인** |
| Hybrid 모드(화면 + Deck 동시) | 미구현 | 미구현 | 미구현 | — |
| Smart File Shelf 원격 화면 | 미구현 | 미구현 | — | — |
| Windows 확장 모니터(IddCx 드라이버·WinUSB) | — | — | 미구현 | — |

### Windows PC ↔ 태블릿(Control Deck)

회사 PC는 들어오는 연결이 막혀 있다(보안 프로그램의 방화벽). 그래서 파일 가져가기와 같은 방향을 쓴다:

```
태블릿(서버)                                   PC(NotchBridge)
  Deck 화면 → 대기열에 요청 ──┐
                               └─ GET  …/workspace/host/next?wait=25   ← PC가 먼저 접속(지문 고정 mTLS), 요청이 생길 때까지 기다림
                                  PC: 신뢰 → 작업 공간 허용 → 동작 종류 확인 → 실행
  Deck 화면 ← 답 ────────────── POST …/workspace/host/reply
```

- 요청의 모양은 Mac이 직접 받는 것과 같다(method · path · body) — 태블릿은 호스트에 따라 길만 바꾼다. 계약 `contracts/deck.json`의 `host`.
- PC는 파일 가져가기가 최근(90초)에 닿은 Android 기기에만 붙는다. 태블릿의 "받기"(서버)가 켜져 있어야 한다.
- 태블릿이 포기한 요청은 대기열에서 지운다 — 뒤늦게 붙은 PC가 오래된 명령을 실행하지 않는다.
- Windows에서 관리자 권한으로 실행 중인 창에는 단축키가 들어가지 않는다(Windows의 보호). Ctrl+Alt+Del·Win+L은 보낼 수 없다(화면 잠금은 "화면 잠금" 칸).

### Windows PC → 태블릿(화면 공유 · 확장 모니터)

```
태블릿                                          PC(NotchBridge)
  "PC 화면" → 대기열에 POST …/workspace/display ─→ (PC가 받아 감) 허용 확인 → 보낼 모니터 고름 → 답: 크기·토큰
  서버: 그 토큰의 연결을 기다림 ←──────────────── POST …/workspace/host/display?token=…  Upgrade: nb-display (PC가 여는 두 번째 연결)
  디코더(MediaCodec) ←── CONFIG · VIDEO(H.264 Annex-B) · PING · BYE
  터치·펜 ──→ INPUT · KEYFRAME ──→ 마우스(SendInput)
```

- 보낼 모니터: 가상 모니터(모니터 ID `MTT1337` 등)가 있으면 그것 = 확장 모니터, 없으면 주 모니터를 그대로 비춘다. 드라이버를 요구하지 않는다.
- 잡기 DXGI Desktop Duplication → BGRA→NV12(CPU) → Media Foundation H.264(소프트웨어, 지연 낮춤) · 초당 30장까지 · 4~24Mbps. 커서는 직접 그린다.
- 화면이 그대로면 영상을 보내지 않고 2초마다 PING만 보낸다(태블릿은 8초 조용하면 끊긴 것으로 본다).
- 한 번에 한 기기. 작업 공간 허용을 끄면 보내던 화면도 끝난다. PC의 기기 카드에 "화면 보내는 중"·"화면 끝내기"가 보인다.
- Mac과 달리 케이블이 아니라 네트워크로 간다(PC↔태블릿 USB 직접 연결이 아직 없다) — 연결은 서버 지문을 고정한 mTLS다.
- 가상 모니터 드라이버(선택): `NotchBridge_Windows/vendor/vdd/`(출처·서명·확인 방법은 그 폴더의 README). 설치본은 파일만 `vdd\`에 두고, 설치는 사용자가
  설정 화면에서 누를 때 `notchbridge-cli vdd install`을 관리자 권한으로 돌린다. 게시자 인증서를 신뢰 저장소에 넣지 않는다(Windows가 한 번 묻는다).
  설정은 `%ProgramData%\NotchBridge\VDD\vdd_settings.xml`(기본 1920×1200 · 2560×1600 · 2800×1752 …).
- 한계: 관리자 권한 창·잠금 화면은 잡히지 않는다(그동안 멈췄다가 이어진다). 돌려 세운 모니터·HDR·하드웨어 인코더·여러 손가락 터치는 다루지 않는다.
  드라이버를 설치하면 태블릿을 쓰지 않을 때도 모니터가 하나 더 있다.

## 4. 알려진 제약(근거)

- Mac 가상 디스플레이는 공개 API가 없어 `CGVirtualDisplay`(비공개)를 쓴다 — macOS 27.0.1에서 생성·제거 확인(개발 중 실험). App Store 판에는 넣을 수 없다.
  코드는 `Managers/Workspace/`에만 있고 복원 엔진·스냅샷·디스플레이 매핑과 분리돼 있다. 스냅샷은 이 화면을 실제 모니터로 기록하지 않는다(제조사 번호로 구분).
- Mac에는 터치 입력이 없다 — 터치·펜은 마우스 이벤트로 옮긴다(누르기·끌기·두 손가락 휠·펜 옆 버튼 = 오른쪽 버튼, 필압 전달). 핀치 확대 같은 다중 터치 제스처는 없다.
- 필요한 권한(Mac): 화면 기록(캡처), 손쉬운 사용(입력·단축키). 없으면 이유를 태블릿에 알리고 시작하지 않는다.
- Tab S7+(2800×1752, 120Hz)에는 60fps로 보낸다(가상 디스플레이 HiDPI 1400×876 @2x). 120fps는 측정 뒤 판단한다.
- Control Deck의 앱 아이콘·상태는 2초마다·필요할 때만 묻는다. 호스트가 꺼져 있으면 값을 지어내지 않고 "—"로 둔다.

## 5. 검증

- Rust: `cargo test --workspace` 전부 통과(2026-12-07, 새 시험: `nb-localsend/tests/workspace.rs`, `notchbridge-windows` deck). Windows 대상 컴파일(`x86_64-pc-windows-gnu`) 통과 — 실행은 못 해 봤다.
- Rust(PC 역할) ↔ Kotlin(태블릿 역할) 왕복: `RustInteropTest.theDeckReachesAPcThatOnlyMakesOutgoingConnections` 통과(이 Mac의 루프백).
- Mac Core: `xcodebuild test -scheme Notch_ManagementCore` — 885건 전부 통과(새 시험 포함)(2026-12-07).
- Android: `./gradlew testDebugUnitTest` — 142건 통과(상호운용 포함)(2026-12-07).
- 경고 게이트: 기준선 23건 · 신규 0건.
- 실기(Mac ↔ Tab S7+ 케이블): **NOT TESTED**. 지연·프레임·필압·복구는 실기에서 재야 한다.

## Windows PC ↔ Galaxy: USB 직접 연결(케이블만) — 2026-12-08 추가, Windows 실기 NOT TESTED

사용자 PC(Windows 10 22H2, 회사 PC)에서 USB 테더링 어댑터가 생기지 않아(원인은 정책으로 추정) 테더링 방식을 쓸 수 없었다 → Mac과 같은 방식(AOA)으로 간다.

- PC가 USB 호스트: Galaxy(04E8:6860~686F)에 요청 51·52·53 → `18D1:2D00/2D01`로 다시 잡힘 → 벌크 통로 → 다중화 계층(Rust `nb-localsend/src/usblink.rs`, 계약 `usb_link_frames.json`) → 문(127.0.0.1) → 엔진의 첫 번째 주소(경로 `usb`). 그 위에서 mTLS 그대로.
- 드라이버: 새 파일·인증서를 설치하지 않는다. Windows에 들어 있는 `winusb.inf`의 "WinUsb Device"를 그 장치에 붙인다(`DiInstallDevice`, 관리자 권한 한 번 — 평소 모드 장치와 액세서리 모드 장치 각각). `DeviceInterfaceGUIDs`를 적어 그 GUID로 연다. `NotchBridge_Windows/src/usb.rs`, `notchbridge-cli usb status|bind|unbind`, 기록 `logs/usb.log`.
- 대가: 붙어 있는 동안 그 PC의 탐색기에서 그 Galaxy의 파일 보기(MTP)가 되지 않는다. "설정 되돌리기"(unbind)로 원래 드라이버로 돌린다.
- 화면·Control Deck은 기존 구조 그대로(PC가 태블릿으로 연결을 연다) — 주소만 케이블의 문이 된다. PC는 서비스 흐름(svc1)을 알리지 않는다.
- 자동 시험: Rust 다중화기 3건(계약·조각난 통로·끊김), Rust↔Kotlin 교차 1건(`thePcAndTheTabletReachEachOtherOverTheCableLink` — 양방향, 다른 지문 거부), 장치 판별·끝점·쓰기 조각·상태 문구 4건.
- 미검증: 드라이버 붙이기, 액세서리 전환, 벌크 입출력, 회사 정책 통과 여부 — 전부 Windows 실기.

## 가상 모니터 드라이버 판(2026-12-08)

26.12.3은 사용자 PC(Windows 10 19045, Intel UHD)에서 장치는 시작되지만 Windows가 어댑터 준비를 끝내지 않아 모니터가 생기지 않았다(드라이버 기록: `IddCxAdapterInitAsync` 성공 뒤 완료 콜백 없음, 재시작 후에도 같음; upstream issue #355에 같은 보고). 24.12.24(같은 하드웨어 ID·설정 형식·EDID)로 바꿨다 — 이 PC에서의 동작은 NOT TESTED. 설정 › "드라이버 다시 설치…"(`vdd reinstall`).
