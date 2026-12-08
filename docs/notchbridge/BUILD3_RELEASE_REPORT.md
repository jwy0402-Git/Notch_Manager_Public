# v0.1.3 Build 3 — 릴리스 보고 (2026-11-16)

판정: **CONDITIONAL PASS** — 구현·자동 시험·호스트 상호운용·Windows 러너·Android 에뮬레이터·통합 클린 빌드·게시까지 완료. Galaxy 실기 일부 확인(원본 종류·사진 휴지통, PDF 결함 발견·수정 — Android 시험은 사용자 결정으로 종료), 사용자 Windows PC 실기는 NOT TESTED(절차: `qa/v0.1.3_B3/REAL_DEVICE_QA.md`).

## 1. 식별자

| 항목 | 값 |
|---|---|
| 릴리스 | v0.1.3_B3 (macOS CFBundleShortVersionString 0.1.3 · CFBundleVersion 3) |
| 기준 커밋 | `8f124cc`(Android PDF 수정 뒤 같은 B3로 다시 빌드 — 첫 게시본 `df06059`는 `dist/old/v0.1.3_B3_20261116_094133`) |
| Android | versionName 0.1.3 · versionCode 4(이전 게시 3) · minSdk 29 · targetSdk 36 |
| Windows | ProductVersion 0.1.3.3("0.1.3 (Build 3)") |

## 2. 게시 결과 — `dist/v0.1.3_B3/`

| 결과물 | SHA-256(앞 16자) | 서명 |
|---|---|---|
| `NotchManager_macOS/NotchManager_v0.1.3_B3.zip` | `a75a95212c6dab99` | 기존 서명 신원(codesign --deep --strict 통과) |
| `Android_NotchBridge/NotchBridge_Android_v0.1.3_B3.apk` | `97fbce6730be0079` | v2, 인증서 `F8DC7C1C…DCCB` = 고정 인증서(이번 빌드에서 다시 빌드) |
| `Windows_NotchBridge/NotchBridge_Windows_v0.1.3_B3.exe` | `f929eb36ec6fe854` | 개인용 자체 서명 — 게시한 인증서로 검증 PASS, Windows 기본 신뢰 아님, 실기 미실행 |
| `Windows_NotchBridge/personal/` | — | 이 Mac 전용 사전 설정 포함 개인용 설치 파일(업데이트에는 쓰지 않음) |

`verify_release.py`: checksums 5개 일치, zip SHA-256 = manifest, APK 다시 빌드·서명 유효, Windows 자체 서명 유효.
이전 게시본 `v0.1.3_B2` → `dist/old/v0.1.3_B2`(지우지 않음). 게시 뒤 `.release-work/v0.1.3_B2` 작업 폴더는 규칙대로 정리됨.

## 3. 시험 요약

`BUILD3_TEST_REPORT.md` — Rust 98 · Swift Core 701 · App 624 · Android 67(+상호운용 2) · Python 98 · clippy 0 · Windows 러너(엔진·Agent 판정 PASS, 실제 휴지통 6건) · Rust↔Kotlin(양방향·가져가기·페어링 필요, 2.2GB) · 에뮬레이터 화면 10장.

## 4. 알려야 할 동작

- 회사 망에서 Galaxy가 닿지 않으면 Windows는 30초마다 신뢰한 Android의 마지막 주소와 **기본 게이트웨이:53317**로 TLS 연결을 시도한다(지문 고정, 한 주소씩 — 망 스캔 아님). Galaxy 핫스팟이 아닐 때는 회사 게이트웨이로 가는 시도다.
- Galaxy 받기를 켜 두면 Windows가 2초마다 Galaxy 목록을 확인한다(새 TLS 연결) — 배터리 영향이 있을 수 있다(실기 미측정).
- Galaxy의 "이번만 받기"가 없어졌다(처음 보는 기기는 신뢰해야 받음).
- 원본 정리 근거는 B3부터 보낸 기록에만 있다 — 이전 기록은 정리 대상이 아니다.

## 5. 실기 절차

`qa/v0.1.3_B3/REAL_DEVICE_QA.md`: Galaxy 원본 종류(갤러리·내 파일 URI) → 페어링(IP로 추가) → 양방향(같은 Wi-Fi·핫스팟·회사 PC) → 원본 정리(양쪽) → 기록 삭제.
Galaxy는 `adb install -r`로 B3 APK 업데이트(같은 서명, 데이터 유지 — 사용자 승인 후), Windows는 일반 설치 파일을 기존 설치 위에.
