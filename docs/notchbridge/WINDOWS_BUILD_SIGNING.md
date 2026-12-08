# NotchBridge for Windows — 빌드·서명·패키징 (v0.1.3 Build 1)

## 1. 빌드 경로

| 경로 | 상태 | 비고 |
|---|---|---|
| 이 Mac에서 교차 컴파일 `x86_64-pc-windows-gnu` | **사용 중** | 사용자 승인(2026-11, "1-a")으로 설치한 도구를 쓴다.<br>· rustup(keg-only `/opt/homebrew/opt/rustup/bin`) stable 1.99.1 + `x86_64-pc-windows-gnu`<br>· MinGW-w64 GCC(링커·`windres`)<br>· makensis 3.13<br>`build-windows.sh`가 rustup 도구를 PATH 앞에 둔다(Homebrew rustc를 잡지 않게) |
| GitHub Actions `windows-latest` | **준비됨, 미실행** | `.github/workflows/notchbridge-windows.yml`. 수동 실행 전용(workflow_dispatch)이고, 작업 공간 시험 + MSVC 릴리스 빌드 + 콘솔 도구 스모크 + exe 2개 산출을 한다.<br>· MSVC 경로(rc.exe 리소스 포함)는 GNU 교차 빌드와 다른 도구 모음이라 **한 번도 실행되지 않았다**<br>· push·실행은 사용자 승인 대기(비공개 저장소 Windows 분 과금) |
| 로컬 Windows 빌드 PC | 미정 | `cargo build --release -p notchbridge-windows` |

- 교차 컴파일 결과물은 이 Mac에서 실행할 수 없다. Windows 실행 증거는 Windows 러너나 실기에서만 나온다.
- 이 Mac에서 확인한 것:
  - Windows 대상 `cargo clippy --all-targets` 경고 0
  - `NotchBridge.exe`는 PE32+ GUI subsystem, `notchbridge-cli.exe`는 console
  - 가져오는 DLL은 Windows 10/11 기본 시스템 DLL과 UCRT(`api-ms-win-crt-*`)뿐이다. 별도 런타임 설치가 필요 없다
  - 리소스 표에 ICON·GROUP_ICON·VERSION·MANIFEST가 있다

## 2. 파이프라인 (`Notch_Management/make_app.sh`)

| 명령 | 동작 |
|---|---|
| `./make_app.sh` | 기존 그대로 macOS + Android(APK 재빌드) |
| `./make_app.sh --mac-only` | macOS 앱(원격 연결 helper 포함). 기존 APK 유지 |
| `./make_app.sh --windows-only` | Windows 일반 설치 파일만 빌드해 임시 폴더에 둔다(게시 안 함). 도구가 없으면 `WINDOWS_TOOLCHAIN_MISSING`(69)으로 아무것도 만들지 않는다 |
| `./make_app.sh` | **기본(2026-11-13 사용자 결정)**: macOS 앱 + Windows 설치 파일 + Android(이전 게시본 그대로) → `dist/v<버전>_B<빌드>/{NotchManager_macOS, Android_NotchBridge, Windows_NotchBridge}`. 사전 설정이 있으면 `Windows_NotchBridge/personal/`(이 Mac 전용, checksums·manifest 제외)도 만든다. 이전 버전 폴더·루트의 예전 파일은 `dist/old/`로, 같은 버전·빌드는 기존 폴더를 `old/<id>_<시각>/`으로 옮긴 뒤 새로 만든다 |
| `./make_app.sh --windows-personal` | "설치 준비" 뒤 개인 설치 파일만 현재 버전 폴더의 `Windows_NotchBridge/personal/`에 다시 만든다(이전 것은 `old/<id>_personal_<시각>/`) |
| `./make_app.sh --android-build` | 기본 + APK 다시 빌드(Android 코드를 바꿨을 때만). 다시 빌드했는지는 manifest에 사실대로 기록 |
| `./make_app.sh --all [--stage-only]` | macOS + Windows(APK는 다시 빌드하지 않음). Windows 도구 확인이 macOS 빌드보다 먼저다. 실기 검증 전 Windows 게시는 막혀 있어 `--stage-only`만 진행된다 |
| `./make_app.sh --verify` | 게시본 검증(기존) |

- 빌드만으로 설치하지 않는다(기존 규칙 유지).
- macOS helper: `build-standalone.sh`가 `cargo build --release --locked -p notchbridge-remote`를 실행한다.
  - 홈·저장소 경로는 `--remap-path-prefix`로 지운다(번들 helper의 홈 절대 경로 0건 확인).
  - 앱보다 먼저 같은 인증서·hardened runtime으로 서명한다. 앱의 `--deep` 서명이 helper를 다시 서명하므로 최종 식별자는 `notchbridge-remote`다.
  - cargo가 없으면 원격 없는 앱을 조용히 만들지 않고 69로 멈춘다.
  - 번들 helper를 실행해 `ready`가 나오는지 확인한다.

## 3. 서명

| 플랫폼 | 방법 | 상태 |
|---|---|---|
| macOS 앱 + helper | 기존 Apple Development 인증서(Team <TEAM_ID>), hardened runtime, timestamp | 서명됨(staging에서 `codesign --verify --deep --strict` 통과) |
| Windows(exe 2개·제거 프로그램·설치 파일) | **개인용 자체 서명**(사용자 결정, 2026-11-12) — `scripts/notchbridge-windows-signing.sh`, osslsigncode, SHA-256 | **self-signed**. 자체 인증서 기준 검증 통과(`signature_verified`). manifest에 `signing_status = "self-signed"`, `trusted_by_default = false`, 인증서 SHA-256 기록. 키가 없으면 unsigned |

- 자체 서명은 "서명이 있다"는 뜻일 뿐 Windows가 기본으로 신뢰하지 않는다. "신뢰된 정식 서명"이라고 보고하지 않는다.
  - 신뢰하려면 그 PC에서 공개 인증서(`NotchBridge_Personal_CodeSigning.cer`)를 사용자가 직접 가져와야 한다(OS 확인 창) — 완전 무인 아님.
  - 설치 프로그램이 인증서를 몰래 신뢰 저장소에 넣지 않는다.
- 키: `~/Library/Application Support/NotchBridge/signing/windows-codesign.*`(저장소 밖), 암호는 키체인 `NotchBridge.Windows.CodeSigning`.
  - `init`은 이미 있으면 거부한다(인증서 자동 교체 금지). Windows Agent의 TLS 키와 별개다.
  - 이 환경의 OpenSSL은 암호화 키의 암호를 `file:`/`pass:`/`-readpass`로 넘기면 같은 입력에도 실패해서, 표준 입력으로 풀어 사용자 전용 임시 폴더(0700)의 키로 서명하고 바로 지운다.
- 타임스탬프는 외부 TSA 호출이라 기본으로 하지 않는다(`NOTCH_WINDOWS_TSA=<url>`, 사용자 승인 필요).
- SmartScreen 평판 경고는 서명과 별개로 뜰 수 있다(새 실행 파일·다운로드 수 적음). 서명하지 않은 실행 파일은 경고가 거의 확실히 뜬다.
- 회사 관리형 PC에서는 AppLocker·WDAC·EDR 정책으로 실행이 막힐 수 있다 → POLICY_BLOCKED이며 우회하지 않는다.
- 인증서가 생기면(공인 코드 서명 인증서) 하는 일:
  - `build-windows.sh`가 `osslsigncode`(macOS) 또는 `signtool`(Windows 러너)로 서명하고 RFC 3161 타임스탬프를 붙이게 확장한다.
  - PFX 파일은 저장소 밖에 두고, 암호는 키체인·러너 비밀로만 넘긴다. 로그·명령줄에 남기지 않는다.
  - 인증서는 자동으로 바꾸지 않는다.

## 4. 패키지·설치 프로그램·manifest

`build-windows.sh <출력 폴더>`가 만드는 것:

| 산출물 | 내용 |
|---|---|
| `NotchBridge_Windows_v0.1.3_B1.exe` | **단일 설치 파일**(Installer Addendum). NSIS 3 유니코드, 사용자별 설치, x64 확인·CRC 강제·기존 설치 감지. 안에 `NotchBridge.exe`·`notchbridge-cli.exe`·`README.md`(= `WINDOWS_AGENT_SETUP.md`) |
| `personal/NotchBridge_Windows_v0.1.3_B1.exe` | `--provision`일 때만: 사전 설정(1회용 등록 비밀) 포함·자동 시작 기본. 게시·manifest·후보 복사에서 제외 |
| `windows-info.json` | 설치 파일·exe 2개 SHA-256, 서명 상태(`self-signed`/`unsigned`)·인증서·검증 여부·기본 신뢰(false)·타임스탬프, 구성요소, 런타임, 사전 설정 스키마 버전. 비밀 없음 |

실행 파일 버전 정보와 manifest의 빌드 번호는 `NOTCHBRIDGE_BUILD`(= 앱 타깃 빌드 번호)에서 온다.

**설치 프로그램의 동작**

| 항목 | 내용 |
|---|---|
| 권한·위치 | `RequestExecutionLevel user`, `%LOCALAPPDATA%\Programs\NotchBridge` |
| 실행 중 Agent | 새 실행 파일의 `--quit`으로 끝낸 뒤 1초 기다린다 |
| 복사 실패 | 이전 exe를 `.bak`으로 옮긴 뒤 복사하고, 실패하면 되돌린다 → 중단 |
| 구성 요소 | 필수 · 시작 메뉴(기본 켬) · 보내기 메뉴(기본 켬) · 자동 시작(기본 끔, `--set-autostart on`) · 바탕 화면(기본 끔) |
| 기록 | 설치 폴더의 `install.log`(UTF-16), 제거 정보는 HKCU Uninstall 키 |
| 하지 않는 것 | 방화벽 규칙·서비스·드라이버·HKLM 변경 |
| 제거 | `--quit`, `--set-autostart off`, 파일·바로 가기·키 삭제. 데이터 폴더는 기본 보존(묻는 창 기본값 "아니요", 조용한 제거는 보존). 받은 파일은 지우지 않는다 |

**검증 상태**
- 이 Mac에서 확인했다: makensis 컴파일(경고 0, 포함 파일 3개 + 언인스톨러), `file` 판별 "Nullsoft Installer self-extracting archive".
- Windows에서 설치·업그레이드·제거를 실행해 본 적은 없다(**UNVERIFIED**, `WINDOWS_MAC_QA.md` 여정 A).

**manifest(`release.json`) 추가 항목(v0.1.3)**
- `platforms.macos`: 패키지 SHA-256, 서명 상태, CDHash, Team ID, 서명 인증서 SHA-256(이름·이메일은 기록하지 않음), 원격 helper SHA-256·서명 상태
- `platforms.windows`(`--all`일 때):
  - 패키지·실행 파일 SHA-256, 대상, 서명 상태
  - `installer`(이름·SHA-256·서명 상태·크기). 실제 파일과 대조하고, 다르면 manifest 작성이 실패한다
  - `runtime_verified_on_windows: false`
- `protocols`(LocalSend 2.2, 원격 Signaling 1), `compatibility`, `build_toolchain`(Xcode·Swift·rustc)

- Android APK는 버전 숫자를 맞추려고 다시 빌드하지 않는다. `NotchBridge_v0.1.2_B3.apk`를 그대로 둔다.
