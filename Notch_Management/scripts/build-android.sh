#!/bin/zsh
# NotchBridge Android Release APK — clean build, Release 서명, apksigner 검증, 서명 인증서 고정 비교.
#
# 사용: [NOTCH_EXPECTED_VERSION=<릴리스 버전> NOTCH_EXPECTED_BUILD=<릴리스 빌드>] [NOTCH_PREVIOUS_APK=<이전 게시 APK>] \
#        scripts/build-android.sh <출력 폴더>          (make_app.sh가 세 값을 넘긴다)
# 출력: <출력 폴더>/NotchBridge_Android_v<릴리스 버전>_B<릴리스 빌드>.apk, <출력 폴더>/apk-info.json
#   v0.1.3_B3부터(2026-11-16 사용자 결정) 파일 이름은 릴리스 식별자를 따르고, 내부 versionName/versionCode는 apk-info.json에
#   기록한다(예: NotchBridge_Android_v0.1.3_B3.apk = versionName 0.1.3 / versionCode 4). 예전 이름
#   NotchBridge_v<versionName>_B<versionCode>.apk(~v0.1.2_B3 게시본)는 게시 도구가 계속 인식하지만 새로 만들지 않는다.
#   versionName은 릴리스 버전과 같아야 하고, versionCode는 이전 게시 APK보다 커야 한다(같은 릴리스를 다시 빌드할 때만 같아도 된다).
#   릴리스 식별자 없이 직접 실행하면 게시용이 아닌 NotchBridge_Android_dev_<versionName>_vc<versionCode>.apk를 만든다 —
#   새·예전 게시 이름 어느 쪽과도 겹치지 않아 make_app.sh·write_manifest.py·publish_versioned.py가 받지 않는다.
# 서명 암호는 키체인에서 읽어 Gradle 프로세스 환경 변수로만 넘긴다(명령줄·로그·파일에 남기지 않는다).
set -euo pipefail

SCRIPTS="${0:A:h}"
ROOT="${SCRIPTS:h:h}"
PROJECT="$ROOT/NotchBridge_Android"
OUT="${1:?usage: build-android.sh <out-dir>}"
# JDK 21: 유효한 JAVA_HOME → /usr/libexec/java_home -v 21 → Homebrew openjdk@21 (verify_release.py와 같은 순서).
if [[ ! -x "${JAVA_HOME:-}/bin/java" ]]; then
  JAVA_HOME="$(/usr/libexec/java_home -v 21 2>/dev/null || true)"
  [[ -x "$JAVA_HOME/bin/java" ]] || JAVA_HOME="/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home"
fi
export JAVA_HOME
export ANDROID_HOME="${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}"
KEY_DIR="${NOTCHBRIDGE_SIGNING_DIR:-$HOME/Library/Application Support/NotchBridge/signing}"
KEYSTORE="$KEY_DIR/release.jks"
PINNED="$SCRIPTS/notchbridge-android-cert.sha256"
SERVICE="NotchBridge.Android.Release"

fail() { print -u2 "[android] $1: $2"; exit "${3:-1}"; }

# 릴리스 식별자(둘 다 주거나 둘 다 비운다)·이전 게시 APK — 오래 걸리는 빌드 전에 확인한다.
EXPECTED_VERSION="${NOTCH_EXPECTED_VERSION:-}"
EXPECTED_BUILD="${NOTCH_EXPECTED_BUILD:-}"
if [[ -n "$EXPECTED_VERSION" || -n "$EXPECTED_BUILD" ]]; then
  [[ "$EXPECTED_VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && "$EXPECTED_BUILD" =~ '^[1-9][0-9]*$' ]] \
    || fail BUILD_FAILED "릴리스 식별자가 올바르지 않습니다(NOTCH_EXPECTED_VERSION='$EXPECTED_VERSION', NOTCH_EXPECTED_BUILD='$EXPECTED_BUILD') — 둘 다 주거나 둘 다 비우세요"
fi
PREVIOUS_APK="${NOTCH_PREVIOUS_APK:-}"
[[ -z "$PREVIOUS_APK" || -f "$PREVIOUS_APK" ]] || fail BUILD_FAILED "이전 게시 APK가 없습니다($PREVIOUS_APK)"

# ── Preflight · Toolchain ─────────────────────────────────────────────
[[ -x "$JAVA_HOME/bin/java" ]] || fail BUILD_FAILED "JDK가 없습니다($JAVA_HOME)"
[[ -d "$ANDROID_HOME/platforms" ]] || fail BUILD_FAILED "Android SDK가 없습니다($ANDROID_HOME)"
BUILD_TOOLS="$(print -l "$ANDROID_HOME"/build-tools/*(N/) | sort -V | tail -1)"
[[ -x "$BUILD_TOOLS/apksigner" && -x "$BUILD_TOOLS/aapt2" ]] || fail BUILD_FAILED "build-tools(apksigner·aapt2)가 없습니다"
[[ -x "$PROJECT/gradlew" ]] || fail BUILD_FAILED "Gradle Wrapper가 없습니다($PROJECT/gradlew)"
[[ -f "$KEYSTORE" ]] || fail SIGNING_FAILED "서명키가 없습니다 — Notch_Management/scripts/notchbridge-keystore.sh init" 78
STORE_PASS="$(security find-generic-password -s "$SERVICE" -a store-password -w 2>/dev/null)" \
  || fail SIGNING_FAILED "키체인에서 서명 암호를 읽지 못했습니다($SERVICE)" 78

# ── Clean Build + 단위 테스트 ─────────────────────────────────────────
mkdir -p "$OUT"
print "[android] clean build (testDebugUnitTest assembleRelease)"
(
  cd "$PROJECT"
  NOTCHBRIDGE_KEYSTORE_FILE="$KEYSTORE" NOTCHBRIDGE_KEYSTORE_PASSWORD="$STORE_PASS" \
  NOTCHBRIDGE_KEY_ALIAS="notchbridge" NOTCHBRIDGE_KEY_PASSWORD="$STORE_PASS" \
    ./gradlew --no-daemon --no-build-cache -q clean testDebugUnitTest assembleRelease
) || fail BUILD_FAILED "Gradle 빌드 또는 단위 테스트 실패"
unset STORE_PASS

APK="$(print -l "$PROJECT"/app/build/outputs/apk/release/*.apk(N) | grep -v unsigned | head -1)"
[[ -n "$APK" ]] || fail SIGNING_FAILED "서명된 Release APK가 없습니다(unsigned만 생성됨)"

# ── 서명 검증 ─────────────────────────────────────────────────────────
VERIFY="$("$BUILD_TOOLS/apksigner" verify --verbose --print-certs "$APK" 2>&1)" || fail SIGNING_FAILED "apksigner 검증 실패"
CERT="$(print -r -- "$VERIFY" | sed -nE 's/^Signer #1 certificate SHA-256 digest: ([0-9a-fA-F]+)$/\1/p' | head -1 | tr 'a-f' 'A-F')"
[[ ${#CERT} -eq 64 ]] || fail SIGNING_FAILED "서명 인증서 지문을 읽지 못했습니다"
SCHEMES="$(print -r -- "$VERIFY" | sed -nE 's/^Verified using (v[0-9.]+) scheme.*: true$/\1/p' | paste -sd, -)"
if print -r -- "$VERIFY" | grep -q "DOES NOT VERIFY"; then fail SIGNING_FAILED "서명이 유효하지 않습니다"; fi

# 처음 게시한 인증서와 같아야 한다 — 다르면 Galaxy에서 업데이트 설치가 불가능해지므로 중단한다.
if [[ -f "$PINNED" ]]; then
  EXPECTED="$(tr -d '[:space:]' < "$PINNED" | tr 'a-f' 'A-F')"
  [[ "$EXPECTED" == "$CERT" ]] || fail SIGNING_FAILED "서명 인증서가 바뀌었습니다($CERT ≠ 고정값 $EXPECTED) — 배포 중단" 70
  PIN_STATUS="matches pinned certificate"
else
  print -r -- "$CERT" > "$PINNED"
  PIN_STATUS="pinned on first release"
fi

# ── 패키지 정보 ───────────────────────────────────────────────────────
BADGING="$("$BUILD_TOOLS/aapt2" dump badging "$APK" 2>/dev/null)"
APP_ID="$(print -r -- "$BADGING" | sed -nE "s/^package: name='([^']+)'.*/\1/p")"
VERSION_CODE="$(print -r -- "$BADGING" | sed -nE "s/^package: .*versionCode='([0-9]+)'.*/\1/p")"
VERSION_NAME="$(print -r -- "$BADGING" | sed -nE "s/^package: .*versionName='([^']+)'.*/\1/p")"
MIN_SDK="$(print -r -- "$BADGING" | sed -nE "s/^(minSdkVersion|sdkVersion):'([0-9]+)'.*/\2/p" | head -1)"
TARGET_SDK="$(print -r -- "$BADGING" | sed -nE "s/^targetSdkVersion:'([0-9]+)'.*/\1/p")"
[[ "$VERSION_NAME" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && "$VERSION_CODE" =~ '^[1-9][0-9]*$' ]] \
  || fail BUILD_FAILED "versionName/versionCode가 올바르지 않습니다($VERSION_NAME/$VERSION_CODE)"

# 파일 이름 = 릴리스 식별자. versionName은 릴리스 버전과 같아야 한다.
RELEASE_ID=""
if [[ -n "$EXPECTED_VERSION" ]]; then
  [[ "$VERSION_NAME" == "$EXPECTED_VERSION" ]] \
    || fail BUILD_FAILED "versionName($VERSION_NAME)이 릴리스 버전($EXPECTED_VERSION)과 다릅니다 — NotchBridge_Android/app/build.gradle.kts의 versionName을 맞추세요"
  RELEASE_ID="v${EXPECTED_VERSION}_B${EXPECTED_BUILD}"
  NAME="NotchBridge_Android_${RELEASE_ID}.apk"
  # 화면에 보이는 빌드 번호(v0.1.3 B5)가 게시 식별자와 같은지 — versionCode와 다르므로 APK 매니페스트의 표기를 직접 읽는다.
  APK_RELEASE_ID="$("$BUILD_TOOLS/aapt2" dump xmltree --file AndroidManifest.xml "$APK" 2>/dev/null \
    | grep -A1 'com.nixuslab.notchbridge.RELEASE_ID' | sed -nE 's/.*android:value\([^)]*\)="([^"]*)".*/\1/p' | head -1 || true)"
  [[ "$APK_RELEASE_ID" == "$RELEASE_ID" ]] \
    || fail BUILD_FAILED "APK의 표기 빌드($APK_RELEASE_ID)가 릴리스 식별자($RELEASE_ID)와 다릅니다 — pbxproj CURRENT_PROJECT_VERSION·versionName을 확인하세요"
else
  NAME="NotchBridge_Android_dev_${VERSION_NAME}_vc${VERSION_CODE}.apk"
  print -u2 "[android] 릴리스 식별자 없음(NOTCH_EXPECTED_VERSION/BUILD) — 게시용이 아닌 ${NAME}(으)로 만듭니다"
fi

# versionCode는 이전 게시 APK보다 커야 한다(작거나 같으면 Galaxy에서 업데이트 설치가 거부되거나 구분되지 않는다).
# 같은 릴리스를 다시 빌드해 그 릴리스의 APK(같은 이름)를 대신할 때만 같은 versionCode를 허용한다.
PREV_CODE=""
if [[ -n "$PREVIOUS_APK" ]]; then
  PREV_BADGING="$("$BUILD_TOOLS/aapt2" dump badging "$PREVIOUS_APK" 2>/dev/null)" \
    || fail BUILD_FAILED "이전 게시 APK를 읽지 못했습니다(${PREVIOUS_APK:t})"
  PREV_CODE="$(print -r -- "$PREV_BADGING" | sed -nE "s/^package: .*versionCode='([0-9]+)'.*/\1/p")"
  [[ "$PREV_CODE" =~ '^[1-9][0-9]*$' ]] || fail BUILD_FAILED "이전 게시 APK의 versionCode를 읽지 못했습니다(${PREVIOUS_APK:t})"
  if [[ "${PREVIOUS_APK:t}" == "$NAME" ]]; then
    (( VERSION_CODE >= PREV_CODE )) \
      || fail BUILD_FAILED "versionCode($VERSION_CODE)가 같은 릴리스의 이전 APK(${PREVIOUS_APK:t}, versionCode $PREV_CODE)보다 작습니다"
  else
    (( VERSION_CODE > PREV_CODE )) \
      || fail BUILD_FAILED "versionCode($VERSION_CODE)가 이전 게시 APK(${PREVIOUS_APK:t}, versionCode $PREV_CODE)보다 커야 합니다 — NotchBridge_Android/app/build.gradle.kts의 versionCode를 올리세요"
  fi
  print "[android] versionCode $VERSION_CODE — 이전 게시 ${PREVIOUS_APK:t}(versionCode $PREV_CODE) 확인"
else
  print "[android] 이전 게시 APK 없음 — versionCode 증가 검사를 건너뜁니다"
fi

cp "$APK" "$OUT/$NAME"
python3 - "$OUT/apk-info.json" <<EOF
import json, sys
json.dump({
    "package_name": "$NAME", "application_id": "$APP_ID",
    "release_identity": "$RELEASE_ID" or None,
    "version_name": "$VERSION_NAME", "version_code": int("$VERSION_CODE"),
    "previous_version_code": int("$PREV_CODE") if "$PREV_CODE" else None,
    "min_sdk": int("${MIN_SDK:-0}"), "target_sdk": int("${TARGET_SDK:-0}"),
    "signing_cert_sha256": "$CERT", "signature_schemes": "$SCHEMES",
    "pin_status": "$PIN_STATUS", "protocol_version": "2.2",
}, open(sys.argv[1], "w"), indent=2)
EOF
print "[android] $NAME ($APP_ID $VERSION_NAME/$VERSION_CODE, min $MIN_SDK target $TARGET_SDK)"
print "[android] signer SHA-256 $CERT ($PIN_STATUS, $SCHEMES)"
