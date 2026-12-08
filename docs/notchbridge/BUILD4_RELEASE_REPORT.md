# v0.1.3 Build 4 — 릴리스 보고 (2026-11-16)

판정: **CONDITIONAL PASS** — 폴더 트리 송수신(세 플랫폼) 구현·자동 시험·호스트 상호운용·Windows 러너·Android 에뮬레이터(실제 MediaStore)·통합 클린 빌드·게시·Mac/Galaxy 설치까지 완료.
폴더 송수신 실기(Galaxy·회사 PC)는 NOT TESTED(사용자 결정: 실기 시험 최소화).

범위(사용자 결정): 지시서 중 Windows → Galaxy 수리(원인 = Galaxy 수신 꺼짐)와 Windows 백그라운드 수신 개선은 제외 — `qa/v0.1.3_B4/DIRECTIVE.md` 머리말. dist는 11/13 구조(지시서의 `dist/releases/…` 대신).

## 1. 식별자

| 항목 | 값 |
|---|---|
| 릴리스 | v0.1.3_B4 (CFBundleShortVersionString 0.1.3 · CFBundleVersion 4) |
| 소스 커밋 | `539fdb8`(빌드 때 작업 트리 dirty 표시 = 빌드 중 작성한 `BUILD4_TEST_REPORT.md`(문서)뿐) |
| Android | versionName 0.1.3 · versionCode 5(이전 게시 4) · 같은 서명 인증서 `F8DC7C1C…DCCB` |
| Windows | 0.1.3 Build 4 · `x86_64-pc-windows-gnu` · 개인용 자체 서명 |

## 2. 게시 결과 — `dist/v0.1.3_B4/`

| 결과물 | SHA-256(앞 16자) |
|---|---|
| `NotchManager_macOS/NotchManager_v0.1.3_B4.zip` | `c396862619ef89f0` (앱 CDHash `c425c7a3eb4ca4be09b0f3b38b318249c7828b67`) |
| `Android_NotchBridge/NotchBridge_Android_v0.1.3_B4.apk` | `14a02121b37a4b37` |
| `Windows_NotchBridge/NotchBridge_Windows_v0.1.3_B4.exe` | `7251fbdbea3d1813` |
| `Windows_NotchBridge/personal/` | 이 Mac 전용 사전 설정 개인용 설치 파일 |

`verify_release.py`: checksums 5개 일치, zip = manifest, APK 다시 빌드·서명 유효(v2), Windows 자체 서명 유효(Windows 기본 신뢰 아님, 실기 미실행).
이전 게시본 `v0.1.3_B3` → `dist/old/v0.1.3_B3`.

## 3. 검증 요약 — `BUILD4_TEST_REPORT.md`

Rust 110 · Swift Core 726 · App 624 · Android 89(실패 0, 건너뜀 2) · Python 98 · clippy 0 ·
Windows 러너 `43797506778`(엔진·Windows Agent 판정 PASS, 실제 NTFS) · Rust↔Swift 폴더 3경로 · Rust↔Kotlin 폴더 3경로 · 에뮬레이터 API 36 실제 MediaStore(구조·한글·`(1)`·바이트 일치).

## 4. 설치

| 기기 | 결과 |
|---|---|
| 이 Mac | B3(`e49ae20d`) → B4(`c425c7a3`), 실행 확인, DB `user_version` 6 그대로. 설치 전 백업 `.release-work/v0.1.3_B4/preinstall_20261116_122337`, 앱 백업 `_backups/Notch Manager.20261116-122404.app` |
| Galaxy S25 Ultra(SM-S938N) | versionCode 4 → 5(`adb install -r`, 데이터 유지). 설치를 위해 사용자가 '보안 위험 자동 차단'을 잠시 끔 — 다시 켜야 함 |
| 회사 PC | 사용자 단계(일반 설치 파일을 기존 설치 위에) |

## 5. 알려야 할 동작·한계

- 구조를 모르는 상대(이전 버전·LocalSend 앱)에게는 파일만 펼쳐 보내고 기록에 "구조 없이 파일만".
- Galaxy는 점(.)으로 시작하는 이름 앞에 `_`를 붙여 저장한다(`.git` → `_.git` — MediaStore 규칙). 피하려면 받는 위치를 시스템 폴더 선택(SAF)으로 바꾸는 후속 설계가 필요.
- Galaxy가 받는 폴더의 같은 이름 확인은 이 앱이 넣은 항목만 본다.
- 폴더 단위 원본 휴지통은 없다(파일 단위 B3 규칙 그대로).
