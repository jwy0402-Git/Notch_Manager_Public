#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
DERIVED="${RELEASE_DERIVED:-/tmp/NotchManagerReleaseDerivedData}"
PRODUCT="$DERIVED/Build/Products/Release/Notch_Management.app"
OUTPUT="${OUTPUT_APP:-$ROOT/Notch Manager.app}"
STAGING="${OUTPUT}.staging"
COMPANION_REL="Contents/Resources/Dust_Desktop_Pet/dust-desktop-pet"
COMPANION_SOURCE="$ROOT/../Dust_Desktop_Pet/dust-desktop-pet"
ENTITLEMENTS="$ROOT/Notch_Management/Notch_Management.entitlements"
REQUIREMENT='=designated => identifier "NTS.Notch-Management"'

# 같은 설치 대상에 대한 빌드·설치는 한 번에 하나만(협력 스크립트 간 단일 작성자 잠금 — scripts/install-guard.zsh).
NOTCH_GUARD_SCRIPT="build-standalone.sh"
source "$ROOT/scripts/install-guard.zsh"
notch_lock_acquire "$OUTPUT" || exit $?
trap 'notch_lock_release' EXIT

ADHOC=false
if [[ "${1:-}" == "--adhoc" ]]; then
  ADHOC=true
elif [[ $# -gt 0 ]]; then
  print -u2 "Usage: ./make_app.sh [--adhoc]"
  exit 64
fi

find_identity() {
  local identities match
  identities="$(security find-identity -v -p codesigning 2>/dev/null)"
  match="$(print -r -- "$identities" \
    | sed -nE '/"Developer ID Application:/{s/.* ([0-9A-F]{40}) ".*/\1/p;q;}')"
  if [[ -n "$match" ]]; then
    print -r -- "$match"
    return
  fi
  print -r -- "$identities" \
    | sed -nE '/"Apple Development:/{s/.* ([0-9A-F]{40}) ".*/\1/p;q;}'
}

IDENTITY="${SIGNING_IDENTITY:-$(find_identity)}"
if [[ -z "$IDENTITY" && "$ADHOC" != true ]]; then
  print -u2 "오류: 유효한 macOS 코드 서명 인증서가 없습니다."
  print -u2 "Xcode > Settings > Accounts > Manage Certificates에서"
  print -u2 "Apple Development 또는 Developer ID Application 인증서를 만든 뒤 다시 실행하세요."
  print -u2 "임시 빌드만 필요하면 ./make_app.sh --adhoc을 사용할 수 있지만 손쉬운 사용 권한은 유지되지 않습니다."
  exit 78
fi

# 이전 실행이 남긴 staging은 원인 확인 전까지 덮어쓰지 않는다.
if [[ -e "$STAGING" ]]; then
  print -u2 "오류: 이전 실행의 staging 경로가 남아 있습니다. 확인 후 제거하세요: $STAGING"
  exit 73
fi

xcodebuild \
  -project "$ROOT/Notch_Management.xcodeproj" \
  -scheme Notch_Management \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO \
  clean build

# 이번 실행이 만든 staging만 실패 시 정리한다. 기존 앱은 어떤 경우에도 삭제하지 않는다.
trap '[[ ! -e "$STAGING" ]] || rm -rf "$STAGING"; notch_lock_release' EXIT
ditto "$PRODUCT" "$STAGING"
mkdir -p "${STAGING}/${COMPANION_REL:h}"

if [[ -f "$COMPANION_SOURCE/package.json" ]]; then
  rsync -a --exclude='.DS_Store' \
    "$COMPANION_SOURCE/" "$STAGING/$COMPANION_REL/"
elif [[ -f "$OUTPUT/$COMPANION_REL/package.json" ]]; then
  rsync -a --exclude='.DS_Store' \
    "$OUTPUT/$COMPANION_REL/" "$STAGING/$COMPANION_REL/"
fi

# ── NotchBridge 원격 연결 helper(Rust, v0.1.3) ───────────────────────
# 원격 연결 없는 앱을 조용히 만들지 않는다 — cargo가 없거나 빌드가 실패하면 여기서 멈춘다.
# 홈·저장소 절대 경로가 바이너리에 남지 않게 경로를 바꿔 넣고(remap), 앱보다 먼저 같은 인증서로 따로 서명한다.
HELPER_REL="Contents/MacOS/notchbridge-remote"
REPO_ROOT="${ROOT:h}"
CARGO_BIN="${CARGO:-$(command -v cargo || true)}"
if [[ -z "$CARGO_BIN" ]]; then
  print -u2 "오류: cargo가 없어 NotchBridge 원격 연결 helper를 빌드할 수 없습니다(설치: brew install rust)."
  exit 69
fi
HELPER_TARGET="${HELPER_TARGET_DIR:-$DERIVED/cargo-target}"
RUSTFLAGS="--remap-path-prefix=$HOME=/build-home --remap-path-prefix=$REPO_ROOT=/src" \
  "$CARGO_BIN" build --release --locked -p notchbridge-remote \
  --manifest-path "$REPO_ROOT/Cargo.toml" --target-dir "$HELPER_TARGET"
install -m 755 "$HELPER_TARGET/release/notchbridge-remote" "$STAGING/$HELPER_REL"
HELPER_ID="NTS.Notch-Management.notchbridge-remote"
if [[ "$ADHOC" == true ]]; then
  codesign --force --sign - --identifier "$HELPER_ID" "$STAGING/$HELPER_REL"
else
  codesign --force --options runtime --timestamp --sign "$IDENTITY" --identifier "$HELPER_ID" "$STAGING/$HELPER_REL"
fi

if [[ "$ADHOC" == true ]]; then
  print -u2 "경고: ad-hoc 서명은 재빌드 후 손쉬운 사용 권한 유지를 보장하지 않습니다."
  codesign --force --deep --sign - \
    --requirements "$REQUIREMENT" \
    --entitlements "$ENTITLEMENTS" \
    "$STAGING"
else
  codesign --force --deep --options runtime --timestamp \
    --sign "$IDENTITY" \
    --entitlements "$ENTITLEMENTS" \
    "$STAGING"
fi
codesign --verify --deep --strict --verbose=2 "$STAGING"
codesign --verify --strict "$STAGING/$HELPER_REL"
"$STAGING/$HELPER_REL" < /dev/null | head -1 | grep -q '"event":"ready"' \
  || { print -u2 "오류: 번들의 NotchBridge 원격 연결 helper가 실행되지 않습니다."; exit 70; }

SIGNATURE_INFO="$(codesign -dvv "$STAGING" 2>&1)"
if [[ "$ADHOC" != true ]] && print -r -- "$SIGNATURE_INFO" | grep -q 'Signature=adhoc'; then
  print -u2 "오류: 인증서 서명 검증에 실패했습니다. 기존 앱은 교체하지 않습니다."
  exit 70
fi

# 기존 앱은 백업 위치로 옮긴 뒤 교체하고, 교체에 실패하면 되돌린다. 교체 전후 CDHash와 실행 중인 프로세스를 기록한다.
NEW_CDHASH="$(notch_cdhash "$STAGING")"
PREV_CDHASH=""
if [[ -e "$OUTPUT" ]]; then
  PREV_CDHASH="$(notch_cdhash "$OUTPUT")"
  RUNNING="$(notch_running_identity "$OUTPUT" | tr '\n' ' ')"
  [[ -z "$RUNNING" ]] || print -u2 "경고: 교체 대상에서 실행 중인 프로세스가 있습니다(pid CDHash): $RUNNING"
fi
if [[ -e "$OUTPUT" ]]; then
  BACKUP_DIR="${APP_BACKUP_DIR:-$ROOT/_backups}"
  BACKUP="$BACKUP_DIR/${OUTPUT:t:r}.$(date +%Y%m%d-%H%M%S).app"
  mkdir -p "$BACKUP_DIR"
  if [[ -e "$BACKUP" ]]; then
    print -u2 "오류: 백업 경로가 이미 존재합니다: $BACKUP"
    exit 73
  fi
  mv "$OUTPUT" "$BACKUP"
  if ! mv "$STAGING" "$OUTPUT"; then
    mv "$BACKUP" "$OUTPUT"
    notch_install_log install-failed "$OUTPUT" "$PREV_CDHASH" "$NEW_CDHASH" "$BACKUP"
    print -u2 "오류: 새 앱 설치에 실패해 기존 앱을 복구했습니다."
    exit 74
  fi
  print "Previous app preserved: $BACKUP"
  notch_install_log "${NOTCH_INSTALL_EVENT:-install}" "$OUTPUT" "$PREV_CDHASH" "$NEW_CDHASH" "$BACKUP"
  # 설치가 끝난 뒤에만 오래된 백업을 정리한다(최근 3개 유지). 정리에 실패해도 설치는 그대로 둔다.
  notch_prune_backups "$BACKUP_DIR" "${OUTPUT:t:r}" "$OUTPUT" || print -u2 "경고: 오래된 앱 백업 정리 실패 — $BACKUP_DIR"
else
  mv "$STAGING" "$OUTPUT"
  notch_install_log "${NOTCH_INSTALL_EVENT:-install}" "$OUTPUT" "" "$NEW_CDHASH" ""
fi
print "Standalone app: $OUTPUT"
codesign -d -r- "$OUTPUT" 2>&1 | tail -n 1
