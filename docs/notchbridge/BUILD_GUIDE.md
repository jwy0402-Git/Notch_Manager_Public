# NotchBridge Build Guide

## 1. 도구 (이 Mac에 이미 있는 것을 재사용)

| 도구 | 위치 |
|---|---|
| Xcode / Swift | `/Applications/Xcode.app` (macOS 앱) |
| JDK 21 | `/opt/homebrew/opt/openjdk@21` (`JAVA_HOME` 기본값) |
| Android SDK | `/opt/homebrew/share/android-commandlinetools` (`ANDROID_HOME` 기본값) — platform 36, build-tools 36.0.0(apksigner·aapt2), adb |
| Gradle | `NotchBridge_Android/gradlew` (Wrapper 9.6.1, AGP 9.4.0, Kotlin 2.2.10) |

시스템 전역 설정은 바꾸지 않는다. 다른 위치를 쓰려면 `JAVA_HOME`·`ANDROID_HOME`을 지정한다.

## 2. Android Release 서명키 (최초 1회)

```bash
Notch_Management/scripts/notchbridge-keystore.sh init     # 이미 있으면 거부 — 덮어쓰지 않는다
Notch_Management/scripts/notchbridge-keystore.sh info     # 인증서 SHA-256
Notch_Management/scripts/notchbridge-keystore.sh backup /Volumes/백업디스크/NotchBridge
```

- 키 파일: `~/Library/Application Support/NotchBridge/signing/release.jks` (JKS, RSA-4096, 30년, 저장소 밖, 0600)
- 암호: macOS 로그인 키체인 `NotchBridge.Android.Release` / `store-password` — 저장소·로그·명령줄 인자에 남기지 않는다
- **백업 필수**: 키를 잃으면 Galaxy에서 앱을 지우지 않고는 업데이트할 수 없다. 키 파일과 암호를 서로 다른 곳에 보관한다.
- 복원: `notchbridge-keystore.sh restore <백업한 release.jks>` (암호는 대화형으로 키체인에 저장)
- 처음 게시한 서명 인증서 지문은 `Notch_Management/scripts/notchbridge-android-cert.sha256`에 고정된다.
  이후 빌드의 인증서가 다르면 빌드·게시가 중단된다(업데이트 설치가 깨지는 것을 막는다).

## 3. 통합 Clean Build

```bash
cd Notch_Management
./make_app.sh                 # macOS + Android 모두 빌드·검증, 둘 다 통과해야 게시
./make_app.sh --mac-only      # macOS만(기존 APK는 그대로)
./make_app.sh --android-only  # APK만 빌드·서명·검증(게시 안 함, 임시 폴더 경로 출력)
./make_app.sh --verify        # dist/ 게시본 해시·서명·인증서 재검증
./make_app.sh --stage-only    # 빌드·검증만, 게시 안 함
```

순서: Android(Gradle clean · 단위 테스트 · assembleRelease · apksigner 검증 · 인증서 고정 비교) → macOS(격리 DerivedData
clean build · Developer 서명 · 번들 identity 대조 · ZIP 구조 · codesign 검증) → manifest → 원자적 게시(journal, 실패 시 롤백) → reports.
어느 하나라도 실패하면 게시하지 않는다. 기존 산출물은 새 빌드가 모든 검증을 통과한 뒤에만 `dist/old/`로 옮겨진다.

> 저장소 루트의 `make_app.sh`는 사용자의 "다시 빌드·설치·실행" 버튼(옛 `maks.add.sh`)이며 이 게시 파이프라인과 다르다.

## 4. 산출물

```text
dist/
├── NotchManager_v0.1.1_B1.zip         macOS 앱(NotchManager.app)
├── NotchBridge_v0.1.1_B1.apk          Android Companion (Release 서명)
├── release.json                       manifest(android·notchbridge 항목 포함, 비밀 없음)
├── reports/
│   ├── build_manifest.json
│   ├── build_verification.md
│   └── checksums.sha256               dist/에서 `shasum -a 256 -c reports/checksums.sha256`
└── old/                               이전 게시본(원래 이름·manifest 보존)
```

기존 배포 규칙(`dist/` 루트 최신본 + `dist/old/`)을 유지하기 위해 지시서 예시의 `dist/macOS/`·`dist/Android/` 하위 폴더 대신
같은 루트에 두었다. 앱 이름은 기존 규칙대로 ZIP(`NotchManager.app` 포함)으로 게시한다.

## 5. 버전

- NotchManager 0.1.1 / build 1 — 기존 규칙(버전이 오르면 build 1부터) — `v0.1.1_B1`
- NotchBridge v0.1.1 Build 1 = Android `versionName 0.1.1`, `versionCode 1`
- Android `versionCode`는 Mac build 번호와 별개로 **항상 증가**해야 한다(`build-android.sh`가 이전 게시 APK와 비교해 검사, versionName은 릴리스 버전과 같아야 한다).
- APK 파일 이름(2026-11-16 사용자 결정, v0.1.3_B3부터): 릴리스 식별자 `NotchBridge_Android_v<버전>_B<빌드>.apk`(예: `NotchBridge_Android_v0.1.3_B3.apk` = versionName 0.1.3 / versionCode 4).
  그 전 게시본 이름 `NotchBridge_v<versionName>_B<versionCode>.apk`는 이전 게시본 찾기·검증·`old/` 이동에서 계속 인식한다.
- LocalSend 프로토콜 2.2 (`release.json` → `notchbridge.protocol_version`)

## 6. 테스트 명령

```bash
cd Notch_Management
npm run test:core          # Core(비호스팅) — NotchBridge 프로토콜·상태 머신·스테이징·루프백 mTLS 통합
npm run test:app           # 앱 호스트 테스트 — File Tray 통합
npm run test:release       # 게시 파이프라인(APK 게시·롤백·인증서 변경 거부 포함)
npm run test:android       # Android JVM 단위 테스트
```
