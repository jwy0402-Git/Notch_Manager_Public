#!/bin/zsh
# NotchManager 통합 Clean Build — 한 번 실행으로 dist/<v버전_B빌드>/에 플랫폼별 결과를 만든다.
#
#   ./make_app.sh                    기본: macOS 앱 + Windows 설치 파일 + Android(다시 빌드하지 않고 이전 게시본 그대로)
#                                    → dist/v<버전>_B<빌드>/NotchManager_macOS · Android_NotchBridge · Windows_NotchBridge
#                                    (v0.1.3 B13부터 개인용 설치 파일은 만들지 않는다 — PC는 Mac의 "연결 파일"로 등록한다)
#   ./make_app.sh --android-build    기본 + Android APK를 다시 빌드(Android 코드를 바꿨을 때만)
#   ./make_app.sh --mac-only         macOS 앱(+ Android 이전 게시본)만 — Windows 도구가 없을 때
#   ./make_app.sh --windows-personal 개발용: 기기 팝오버 "연결 파일 만들기…" 뒤 현재 버전 폴더의 Windows_NotchBridge/personal/만 다시 만든다
#   ./make_app.sh --windows-only     Windows 일반 설치 파일만 임시 폴더에 빌드(dist에 넣지 않음)
#   ./make_app.sh --android-only     APK만 빌드·서명·검증(dist에 넣지 않음)
#   ./make_app.sh --verify           최신 버전 폴더(dist/v…)를 다시 검증
#   --stage-only                     빌드·검증만 하고 dist에 넣지 않는다(임시 폴더를 남긴다)
#   --adhoc                          macOS ad-hoc 서명(build-standalone.sh로 전달)
#
# dist 규칙(2026-11-13 사용자 결정, publish_versioned.py): 새 버전·빌드를 만들면 이전 버전 폴더와 루트에 남은 예전 게시 파일은
# dist/old/로 자동으로 옮긴다. 같은 버전·빌드를 다시 만들면 기존 폴더를 dist/old/<id>_<시각>/으로 옮긴 뒤 새로 만든다(지우거나 덮어쓰지 않음).
# Windows 설치 파일은 아직 실제 Windows에서 확인하지 않았다 — manifest에 runtime_verified_on_windows: false로 기록한다.
set -euo pipefail

ROOT="${0:A:h}"
DIST="${${NOTCH_DIST:-$ROOT/../dist}:A}"
PROV_DIR="${NOTCH_PROVISIONING_DIR:-$HOME/Library/Application Support/NotchIsland/NotchBridge/Provisioning}"
MODE=all
STAGE_ONLY=false
ANDROID_BUILD=false
PASS=()
for arg in "$@"; do
  case "$arg" in
    --stage-only)       STAGE_ONLY=true ;;
    --mac-only)         MODE=mac ;;
    --android-build)    ANDROID_BUILD=true ;;
    --android-only)     MODE=android ;;
    --windows-only)     MODE=windows ;;
    --windows-personal) MODE=personal ;;
    --all)              MODE=all ;;   # 예전 이름 — 기본과 같다
    --verify)           MODE=verify ;;
    --adhoc)            PASS+=(--adhoc) ;;
    *) sed -n 2,15p "$0" | sed 's/^# \{0,1\}//' >&2; exit 64 ;;
  esac
done

# ── --verify: 최신 버전 폴더(없으면 예전 루트 배치)를 검증 ───────────────────────
if [[ "$MODE" == verify ]]; then
  LATEST="$(python3 "$ROOT/scripts/publish_versioned.py" --latest "$DIST" 2>/dev/null || true)"
  python3 "$ROOT/scripts/verify_release.py" "${LATEST:-$DIST}"
  exit $?
fi

# ── Windows 도구 먼저 확인 — 만들 수 없으면 아무것도 빌드하지 않는다 ──────────────────
if [[ "$MODE" == all || "$MODE" == windows || "$MODE" == personal ]]; then
  if ! NOTCH_WINDOWS_PREFLIGHT=1 zsh "$ROOT/scripts/build-windows.sh" --preflight 2>/tmp/notch-windows-preflight.$$; then
    cat /tmp/notch-windows-preflight.$$ >&2; rm -f /tmp/notch-windows-preflight.$$
    print -u2 "빌드를 시작하지 않았고 dist/는 바뀌지 않았습니다. (macOS만: ./make_app.sh --mac-only)"
    exit 69
  fi
  rm -f /tmp/notch-windows-preflight.$$
fi

# ── Release identity(단일 기준: 앱 타깃 빌드 설정) ──────────────────────────────────
if [[ -n "${NOTCH_EXPECTED_VERSION:-}" && -n "${NOTCH_EXPECTED_BUILD:-}" ]]; then   # 시험용(xcodebuild 생략)
  EXPECTED_VERSION="$NOTCH_EXPECTED_VERSION"; EXPECTED_BUILD="$NOTCH_EXPECTED_BUILD"
else
  SETTINGS="$(xcodebuild -project "$ROOT/Notch_Management.xcodeproj" -target Notch_Management \
    -configuration Release -showBuildSettings 2>/dev/null)"
  EXPECTED_VERSION="$(print -r -- "$SETTINGS" | awk -F' = ' '/^ *MARKETING_VERSION = /{print $2; exit}')"
  EXPECTED_BUILD="$(print -r -- "$SETTINGS" | awk -F' = ' '/^ *CURRENT_PROJECT_VERSION = /{print $2; exit}')"
fi
RELEASE_ID="v${EXPECTED_VERSION}_B${EXPECTED_BUILD}"

WORK="$(mktemp -d /tmp/notch-release.XXXXXX)"
# 빌드 임시 폴더의 앱이 Finder 서비스("NotchBridge로 보내기")로 등록된 채 남지 않게 한다(v0.1.3 B10) —
# LaunchServices는 빌드 산출물도 앱으로 등록한다. 남으면 Finder 메뉴가 설치본이 아닌 임시 앱을 부를 수 있다.
unregister_work_apps() {
  local lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  [[ -x "$lsregister" && -d "$WORK" ]] || return 0
  local app
  for app in "${(@f)$(find "$WORK" /private"$WORK" -maxdepth 6 -name '*.app' -type d -prune 2>/dev/null)}"; do
    [[ -n "$app" ]] && "$lsregister" -u "$app" >/dev/null 2>&1 || true
  done
  /System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
}
if [[ "$STAGE_ONLY" != true && "$MODE" != android && "$MODE" != windows ]]; then
  trap 'unregister_work_apps; rm -rf "$WORK"' EXIT
else
  trap 'unregister_work_apps' EXIT
fi

# 개인용 사전 설정(기기 팝오버 "설치 준비") — 1회용 등록 비밀이 들어 있다. 만료 전 가장 최근 것 하나만 쓴다.
PROVISION="${NOTCH_PROVISIONING:-$(python3 "$ROOT/scripts/windows_provisioning.py" latest "$PROV_DIR" 2>/dev/null || true)}"
[[ -n "$PROVISION" && -f "$PROVISION" ]] || PROVISION=""

personal_readme() {
  cat > "$1/README.txt" <<'TXT'
NotchBridge for Windows — 개인용 설치 파일(이 Mac 한 대 전용)

1. NotchBridge_Windows_v*.exe를 Windows PC로 복사해 실행합니다(관리자 권한 불필요).
   - 서명은 개인용 자체 서명이라 Windows가 기본으로 신뢰하지 않습니다. 경고가 뜨면 출처를 확인한 경우에만 실행하세요.
   - (선택) 같은 폴더의 NotchBridge_Personal_CodeSigning.cer을 그 PC에서 직접 가져오면 게시자가 표시됩니다(Windows 확인 창).
2. 설치가 끝나면 NotchBridge가 Mac에 자동으로 등록을 요청합니다. Mac의 NotchManager 기기 팝오버에서 확인 코드를 보고 승인하세요.
3. 이 설치 파일에는 1회용 등록 비밀이 들어 있습니다(72시간 · PC 한 대). 다른 사람과 공유하지 마세요.
TXT
}

# dist는 git 제외 폴더여야 한다(개인용 설치 파일에 1회용 등록 비밀이 들어간다).
require_ignored_dist() {
  git -C "$ROOT/.." check-ignore -q "$DIST/$RELEASE_ID/Windows_NotchBridge/personal/x.exe" \
    || { print -u2 "DIST_NOT_IGNORED: $DIST가 git 제외 대상이 아닙니다 — 개인용 설치 파일을 넣지 않습니다."; exit 73; }
}

# ── 개인용 Windows 설치 파일만 다시 만들기(현재 버전 폴더에 추가) ─────────────────────
if [[ "$MODE" == personal ]]; then
  if [[ -z "$PROVISION" ]]; then
    print -u2 "PROVISIONING_MISSING: 쓸 수 있는 사전 설정이 없습니다 — NotchManager 파일 트레이 › 기기 › Windows PC 연결 파일 › '연결 파일 만들기…'를 먼저 누르세요(72시간 유효)."
    exit 66
  fi
  [[ -d "$DIST/$RELEASE_ID" ]] || { print -u2 "RELEASE_MISSING: $DIST/$RELEASE_ID가 없습니다 — 먼저 ./make_app.sh로 이 버전·빌드를 만드세요."; exit 66; }
  require_ignored_dist
  NOTCH_EXPECTED_BUILD="$EXPECTED_BUILD" zsh "$ROOT/scripts/build-windows.sh" "$WORK/windows" --provision "$PROVISION"
  personal_readme "$WORK/windows/personal"
  python3 "$ROOT/scripts/publish_versioned.py" --add-personal "$DIST" "$RELEASE_ID" "$WORK/windows/personal"
  exit 0
fi

# ── Android Companion ────────────────────────────────────────────────────────────
# 이전 게시 APK(최신 버전 폴더 → dist 루트, 새 이름 NotchBridge_Android_v*·예전 이름 NotchBridge_v* 모두):
# 다시 빌드하면 versionCode 증가 비교 기준, 다시 빌드하지 않으면 그 파일을 이름·해시 그대로 넣는다.
PREVIOUS_APK="$(python3 "$ROOT/scripts/publish_versioned.py" --find-apk "$DIST" 2>/dev/null || true)"
APK=""
APK_INFO=""
APK_STATUS=unchanged
if [[ "$MODE" == android || "$ANDROID_BUILD" == true ]]; then
  # v0.1.3_B3부터 APK 이름은 릴리스 식별자(NotchBridge_Android_v<버전>_B<빌드>.apk), 내부 versionCode는 별개(apk-info.json).
  NOTCH_EXPECTED_VERSION="$EXPECTED_VERSION" NOTCH_EXPECTED_BUILD="$EXPECTED_BUILD" NOTCH_PREVIOUS_APK="$PREVIOUS_APK" \
    zsh "$ROOT/scripts/build-android.sh" "$WORK/android"
  APK="$(print -l "$WORK"/android/NotchBridge_Android_v*_B*.apk(N) "$WORK"/android/NotchBridge_v*.apk(N) | head -1)"
  APK_INFO="$WORK/android/apk-info.json"
  [[ -n "$APK" && -f "$APK_INFO" ]] || { print -u2 "BUILD_FAILED: APK가 만들어지지 않았습니다"; exit 1; }
  APK_STATUS=rebuilt
  if [[ "$MODE" == android ]]; then
    print "Verified APK (not placed in dist): $APK"
    exit 0
  fi
fi

# ── NotchBridge for Windows ─────────────────────────────────────────────────────
WIN_PKG=""
WIN_INFO=""
if [[ "$MODE" == all || "$MODE" == windows ]]; then
  WIN_ARGS=("$WORK/windows")
  # v0.1.3 B13: 기본 게시는 개인용 설치 파일을 만들지 않는다 — 연결 파일(Mac '연결 파일 만들기…')을 만들 때마다 초대가 생기므로
  # 예전처럼 대기 중인 초대가 있다고 dist에 몰래 넣지 않는다. 개발용은 `./make_app.sh --windows-personal`로만.
  NOTCH_EXPECTED_BUILD="$EXPECTED_BUILD" zsh "$ROOT/scripts/build-windows.sh" "${WIN_ARGS[@]}"
  WIN_PKG="$(print -l "$WORK"/windows/NotchBridge_Windows_v*_B*.exe(N) | head -1)"
  WIN_INFO="$WORK/windows/windows-info.json"
  [[ -n "$WIN_PKG" && -f "$WIN_INFO" ]] || { print -u2 "BUILD_FAILED: Windows 설치 파일이 만들어지지 않았습니다"; exit 1; }
  if [[ "$MODE" == windows ]]; then
    print "Windows installer (not placed in dist; signing status in windows-info.json): $WIN_PKG"
    exit 0
  fi
fi

# ── macOS 앱 ─────────────────────────────────────────────────────────────────────
export OUTPUT_APP="$WORK/NotchManager.app"
export RELEASE_DERIVED="$WORK/DerivedData"
"$ROOT/scripts/build-standalone.sh" "${PASS[@]}"
# Release identity의 단일 기준은 앱 타깃 빌드 설정이다. 실제 번들과 대조한다.
INFO="$OUTPUT_APP/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO")"
[[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && "$BUILD" =~ '^[1-9][0-9]*$' ]] \
  || { print -u2 "Invalid bundle version: $VERSION ($BUILD)"; exit 65; }
[[ "$VERSION" == "$EXPECTED_VERSION" && "$BUILD" == "$EXPECTED_BUILD" ]] \
  || { print -u2 "Bundle release identity mismatch: $VERSION/$BUILD != $EXPECTED_VERSION/$EXPECTED_BUILD"; exit 65; }
print "Release identity: $RELEASE_ID"
[[ -x "$OUTPUT_APP/Contents/MacOS/Notch_Management" ]] || { print -u2 'App executable missing'; exit 65; }
[[ -f "$OUTPUT_APP/Contents/Resources/Dust_Desktop_Pet/dust-desktop-pet/package.json" ]] || { print -u2 'Dust resource missing'; exit 65; }
PACKAGE="$WORK/NotchManager_${RELEASE_ID}.zip"
ditto -c -k --sequesterRsrc --keepParent "$OUTPUT_APP" "$PACKAGE"
unzip -Z1 "$PACKAGE" > "$WORK/zip-contents.txt"
rg -q 'NotchManager.app/Contents/MacOS/Notch_Management' "$WORK/zip-contents.txt"
codesign --verify --deep --strict "$OUTPUT_APP"
MANIFEST_EXTRA=()
[[ -n "$WIN_INFO" ]] && MANIFEST_EXTRA+=(--windows "$WIN_PKG" "$WIN_INFO")
if [[ -n "$APK" ]]; then
  python3 "$ROOT/scripts/write_manifest.py" "$PACKAGE" "$WORK/release.json" "$ROOT/.." "$OUTPUT_APP" "$APK" "$APK_INFO" "${MANIFEST_EXTRA[@]}"
else
  python3 "$ROOT/scripts/write_manifest.py" "$PACKAGE" "$WORK/release.json" "$ROOT/.." "$OUTPUT_APP" "${MANIFEST_EXTRA[@]}"
fi
if [[ "$STAGE_ONLY" == true ]]; then
  [[ -n "$WIN_PKG" ]] && print "Validated staging Windows installer: $WIN_PKG"
  print "Validated staging package: $PACKAGE"
  [[ -n "$APK" ]] && print "Validated staging APK: $APK"
  print "Staging manifest: $WORK/release.json"
  print "후보를 재부팅 뒤에도 남기려면(데스크톱 대신): python3 scripts/release_workspace.py keep-candidate $RELEASE_ID $WORK"
  exit 0
fi

# ── dist/<id>/에 넣기(이전 것은 old/로) ─────────────────────────────────────────────
publish_failed() {
  print -u2 -r -- "PUBLISH_FAILED: dist에 넣는 단계에서 멈췄습니다(위 오류 참고). 확정 전에 실패하면 dist/는 이전 상태 그대로입니다(임시 폴더만 지움)."
  exit 1
}
PUBLISH_ARGS=("$DIST" "$RELEASE_ID" --package "$PACKAGE" --manifest "$WORK/release.json")
if [[ -n "$APK" ]]; then
  PUBLISH_ARGS+=(--apk "$APK" --apk-status rebuilt)
elif [[ -n "$PREVIOUS_APK" ]]; then
  PUBLISH_ARGS+=(--apk "$PREVIOUS_APK" --apk-status unchanged)
fi
if [[ -n "$WIN_PKG" ]]; then
  PUBLISH_ARGS+=(--windows "$WIN_PKG" "$WIN_INFO")
  if python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["signing_status"] == "self-signed" else 1)' "$WIN_INFO"; then
    "$ROOT/scripts/notchbridge-windows-signing.sh" export-cer "$WORK/cer" && PUBLISH_ARGS+=(--cer "$WORK/cer/NotchBridge_Personal_CodeSigning.cer")
  fi
  if [[ -d "$WORK/windows/personal" ]]; then
    require_ignored_dist
    personal_readme "$WORK/windows/personal"
    PUBLISH_ARGS+=(--personal "$WORK/windows/personal")
  fi
fi
QA_SRC="$ROOT/../qa/$RELEASE_ID"
if [[ -d "$QA_SRC" ]]; then
  mkdir -p "$WORK/qa"; cp "$QA_SRC"/*.md "$WORK/qa/" 2>/dev/null || true
  PUBLISH_ARGS+=(--qa "$WORK/qa")
fi
python3 "$ROOT/scripts/publish_versioned.py" "${PUBLISH_ARGS[@]}" || publish_failed
python3 "$ROOT/scripts/verify_release.py" "$DIST/$RELEASE_ID" || { print -u2 "VERIFY_FAILED: 만든 폴더 검증 실패 — $DIST/$RELEASE_ID"; exit 1; }
[[ -d "$DIST/$RELEASE_ID/Windows_NotchBridge/personal" ]] && print "Personal installer (this Mac only): $DIST/$RELEASE_ID/Windows_NotchBridge/personal"
# 끝난 빌드의 작업 폴더(.release-work)는 정리한다 — 설치된 앱을 되돌릴 때 쓰는 설치 전 DB 백업(preinstall_*)은 남긴다.
python3 "$ROOT/scripts/release_workspace.py" prune --published "$RELEASE_ID" \
  || print -u2 "[release-work] 작업 폴더 정리 실패 — 결과물은 만들어졌음(수동: scripts/release_workspace.py prune --published $RELEASE_ID)"
