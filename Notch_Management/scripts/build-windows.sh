#!/bin/zsh
# NotchBridge for Windows — x64 트레이 Agent·창(NotchBridge.exe)·콘솔 도구(notchbridge-cli.exe)를 빌드하고
# 단일 설치 파일(NSIS, 사용자별)로 묶는다 · 서명 상태를 사실대로 기록한다 (v0.1.3 Build 1, Installer Addendum).
#
# 사용: scripts/build-windows.sh <출력 폴더> [--provision <사전 설정 JSON>]
#       scripts/build-windows.sh --preflight
# 출력: <출력 폴더>/NotchBridge_Windows_v<ver>_B<build>.exe        일반 설치 파일(사전 설정 없음 — 게시 대상)
#       <출력 폴더>/windows-info.json                              해시·서명 상태·구성요소(비밀 없음)
#       <출력 폴더>/personal/NotchBridge_Windows_v<ver>_B<build>.exe  --provision일 때만: 지정된 Mac 한 대용 개인 설치 파일
#       <출력 폴더>/personal/personal-info.json                     대상 이름·등록 ID·만료·해시(비밀 없음)
#
# macOS 교차 컴파일: x86_64-pc-windows-gnu 표준 라이브러리(rustup) + MinGW-w64 링커 + makensis.
# 하나라도 없으면 아무것도 만들지 않고 WINDOWS_TOOLCHAIN_MISSING(69)으로 멈춘다.
#
# 서명(사용자 결정: 개인용 자체 서명): scripts/notchbridge-windows-signing.sh의 키가 있으면 exe·cli·제거 프로그램·설치 프로그램을
# 서명하고 자체 인증서 기준으로 검증한다 → signing_status "self-signed"(Windows 기본 신뢰 아님). 키가 없으면 "unsigned".
#   NOTCH_WINDOWS_SIGNING=off       서명하지 않는다(시험용)   =required  키가 없으면 실패
# 타임스탬프는 외부 TSA 호출이라 기본으로 하지 않는다(NOTCH_WINDOWS_TSA=<url>을 사용자가 정한 경우만).
set -euo pipefail

SCRIPTS="${0:A:h}"
ROOT="${SCRIPTS:h:h}"
OUT="${1:?usage: build-windows.sh <out-dir> [--provision <json>] | --preflight}"
PROVISION=""
if [[ "${2:-}" == --provision ]]; then PROVISION="${3:?--provision needs a file}"; fi
TARGET="x86_64-pc-windows-gnu"
VERSION="$(sed -nE 's/^version = "([0-9.]+)"/\1/p' "$ROOT/Cargo.toml" | head -1)"
BUILD="${NOTCH_EXPECTED_BUILD:-1}"
SIGNER="$SCRIPTS/notchbridge-windows-signing.sh"

fail() { print -u2 "[windows] $1: $2"; exit "${3:-1}"; }

missing=()
# rustup 도구 모음을 PATH 맨 앞에 둔다 — rustup의 cargo가 Homebrew rustc(Windows 표준 라이브러리 없음)를 잡지 않게.
RUSTUP_BIN="${NOTCH_RUSTUP_BIN:-/opt/homebrew/opt/rustup/bin}"
[[ -x "$HOME/.cargo/bin/rustup" ]] && RUSTUP_BIN="$HOME/.cargo/bin"
if [[ -x "$RUSTUP_BIN/cargo" && -x "$RUSTUP_BIN/rustc" ]]; then
  export PATH="$RUSTUP_BIN:$PATH"
  CARGO_BIN="$RUSTUP_BIN/cargo"
  RUSTC_BIN="$RUSTUP_BIN/rustc"
  export RUSTC="$RUSTC_BIN"
else
  missing+=("rustup (brew install rustup)")
fi
if [[ -n "${RUSTC_BIN:-}" ]]; then
  LIBDIR="$("$RUSTC_BIN" --print target-libdir --target "$TARGET" 2>/dev/null || true)"
  [[ -n "$LIBDIR" && -d "$LIBDIR" ]] && ls "$LIBDIR"/libstd-*.rlib >/dev/null 2>&1 || missing+=("rust std for $TARGET (rustup target add $TARGET)")
fi
command -v x86_64-w64-mingw32-gcc >/dev/null 2>&1 || missing+=("MinGW-w64 (x86_64-w64-mingw32-gcc)")
command -v makensis >/dev/null 2>&1 || missing+=("makensis (brew install makensis) — 단일 설치 파일")
if [[ -n "${NOTCH_WINDOWS_TOOLCHAIN_MISSING:-}" ]]; then missing+=("forced by NOTCH_WINDOWS_TOOLCHAIN_MISSING"); fi
if (( ${#missing[@]} > 0 )); then
  print -u2 "WINDOWS_TOOLCHAIN_MISSING: Windows 설치 파일을 이 Mac에서 만들 수 없습니다 — 빌드하지 않았습니다."
  for m in "${missing[@]}"; do print -u2 "  · 없음: $m"; done
  print -u2 "  선택: (a) 로컬 교차 컴파일 도구 설치  (b) GitHub Actions windows-latest 러너(사용자 승인 후 push)"
  exit 69
fi

[[ "$OUT" == --preflight ]] && { print "Windows toolchain OK"; exit 0; }

# 사전 설정은 빌드 전에 검사한다(형식·만료). 비밀은 어디에도 출력하지 않는다.
TARGET_ALIAS=""
if [[ -n "$PROVISION" ]]; then
  [[ -f "$PROVISION" ]] || fail PROVISION_MISSING "사전 설정 파일이 없습니다: $PROVISION"
  TARGET_ALIAS="$(python3 "$SCRIPTS/windows_provisioning.py" check "$PROVISION")" || fail PROVISION_INVALID "사전 설정을 쓸 수 없습니다(형식·만료)"
fi

# 서명 준비
SIGN_STATUS="unsigned"
CERT_FP=""
case "${NOTCH_WINDOWS_SIGNING:-auto}" in
  off) ;;
  *)
    if STATUS="$("$SIGNER" status 2>/dev/null)"; then
      SIGN_STATUS="self-signed"
      CERT_FP="${STATUS#ready }"
    elif [[ "${NOTCH_WINDOWS_SIGNING:-auto}" == required ]]; then
      fail SIGNING_MISSING "Windows 서명 키가 없습니다 — $SIGNER init"
    else
      print -u2 "[windows] 서명 키 없음 — unsigned로 만듭니다($SIGNER init으로 개인용 자체 서명 키를 만들 수 있습니다)."
    fi
    ;;
esac

mkdir -p "$OUT"
export CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER=x86_64-w64-mingw32-gcc
export NOTCHBRIDGE_BUILD="$BUILD"   # build.rs: 실행 파일 버전 정보·manifest의 빌드 번호
RUSTFLAGS="--remap-path-prefix=$HOME=/build-home --remap-path-prefix=$ROOT=/src" \
  "$CARGO_BIN" build --release --locked --target "$TARGET" -p notchbridge-windows \
  --manifest-path "$ROOT/Cargo.toml" --target-dir "${NOTCH_WINDOWS_TARGET_DIR:-$OUT/cargo-target}"
RELEASE_DIR="${NOTCH_WINDOWS_TARGET_DIR:-$OUT/cargo-target}/$TARGET/release"
for bin in "$RELEASE_DIR/NotchBridge.exe" "$RELEASE_DIR/notchbridge-cli.exe"; do
  [[ -f "$bin" ]] || fail BUILD_FAILED "${bin:t}가 만들어지지 않았습니다"
  file "$bin" | grep -q "PE32+ executable" || fail BUILD_FAILED "${bin:t}: x64 PE 실행 파일이 아닙니다"
done
# 트레이 Agent는 콘솔 창 없이 떠야 한다(GUI subsystem), 콘솔 도구는 콘솔.
file "$RELEASE_DIR/NotchBridge.exe" | grep -q "(GUI)" || fail BUILD_FAILED "NotchBridge.exe가 GUI subsystem이 아닙니다"
file "$RELEASE_DIR/notchbridge-cli.exe" | grep -q "(console)" || fail BUILD_FAILED "notchbridge-cli.exe가 console subsystem이 아닙니다"

NAME="NotchBridge_Windows_v${VERSION}_B${BUILD}"
STAGE="$OUT/stage"
rm -rf "$STAGE"; mkdir -p "$STAGE"
cp "$RELEASE_DIR/NotchBridge.exe" "$STAGE/NotchBridge.exe"
cp "$RELEASE_DIR/notchbridge-cli.exe" "$STAGE/notchbridge-cli.exe"
cp "$ROOT/docs/notchbridge/WINDOWS_AGENT_SETUP.md" "$STAGE/README.md"
# 확장 모니터용 가상 디스플레이 드라이버(선택 설치, 남이 만든 것 — NotchBridge_Windows/vendor/vdd/README.md). 서명된 파일을 그대로 넣는다.
mkdir -p "$STAGE/vdd"
cp "$ROOT/NotchBridge_Windows/vendor/vdd/"{MttVDD.inf,MttVDD.dll,MttVDD.cat,vdd_settings.xml,LICENSE.txt,README.md} "$STAGE/vdd/" || fail BUILD_FAILED "가상 디스플레이 드라이버 파일이 없습니다"
SIGN_DEFINE=()
if [[ "$SIGN_STATUS" == self-signed ]]; then
  for bin in "$STAGE/NotchBridge.exe" "$STAGE/notchbridge-cli.exe"; do
    "$SIGNER" sign "$bin" || fail SIGNING_FAILED "${bin:t} 서명 실패"
    "$SIGNER" verify "$bin" >/dev/null || fail SIGNING_FAILED "${bin:t} 서명 검증 실패"
  done
  SIGN_DEFINE=(-DSIGN_SCRIPT="$SIGNER")
fi
EXE_SHA="$(shasum -a 256 "$STAGE/NotchBridge.exe" | cut -c1-64)"
CLI_SHA="$(shasum -a 256 "$STAGE/notchbridge-cli.exe" | cut -c1-64)"
NSI="$ROOT/NotchBridge_Windows/installer/notchbridge.nsi"

make_installer() {  # <출력 exe> [추가 makensis 정의…]
  local setup="$1"; shift
  rm -f "$setup"
  makensis -V2 -INPUTCHARSET UTF8 -DVERSION="$VERSION" -DBUILD="$BUILD" -DSRC="$STAGE" -DOUTFILE="$setup" "${SIGN_DEFINE[@]}" "$@" "$NSI" \
    || fail INSTALLER_FAILED "makensis 실패"
  file "$setup" | grep -q "PE32 executable" || fail INSTALLER_FAILED "설치 파일이 PE 실행 파일이 아닙니다"
  if [[ "$SIGN_STATUS" == self-signed ]]; then
    "$SIGNER" verify "$setup" >/dev/null || fail SIGNING_FAILED "${setup:t} 서명 검증 실패"
  fi
}

SETUP="$OUT/$NAME.exe"
make_installer "$SETUP"
SHA="$(shasum -a 256 "$SETUP" | cut -c1-64)"
VERIFIED=false
[[ "$SIGN_STATUS" == self-signed ]] && VERIFIED=true
python3 - "$OUT/windows-info.json" <<PY
import json, sys
info = {
    "package_name": "$NAME.exe", "package_kind": "installer", "sha256": "$SHA",
    "executable_sha256": "$EXE_SHA", "cli_sha256": "$CLI_SHA", "target": "$TARGET",
    "version": "$VERSION", "build": $BUILD,
    "signing_status": "$SIGN_STATUS", "signing_cert_sha256": "$CERT_FP" or None,
    "signature_verified": $([[ $VERIFIED == true ]] && print True || print False),
    "trusted_by_default": False, "timestamped": bool("${NOTCH_WINDOWS_TSA:-}"),
    "builder": "makensis $(makensis -VERSION)", "scope": "per-user",
    "components": ["NotchBridge.exe (tray agent + window)", "notchbridge-cli.exe (diagnostics)", "uninstall.exe"],
    "runtime": "none — static Rust binaries; Windows 10/11 x64 built-in UCRT",
    "provisioning_schema_version": 1, "provisioned": False,
    "toolchain": "$("$RUSTC_BIN" --version)",
}
json.dump(info, open(sys.argv[1], "w"), indent=1)
PY
print "Windows installer ($SIGN_STATUS, not run on Windows): $SETUP"

if [[ -n "$PROVISION" ]]; then
  PERSONAL_DIR="$OUT/personal"
  mkdir -p "$PERSONAL_DIR"; chmod 700 "$PERSONAL_DIR"
  PERSONAL="$PERSONAL_DIR/$NAME.exe"
  make_installer "$PERSONAL" -DPROVISION="$PROVISION" -DTARGET_ALIAS="$TARGET_ALIAS"
  chmod 600 "$PERSONAL"
  python3 "$SCRIPTS/windows_provisioning.py" summary "$PROVISION" "$PERSONAL" "$SIGN_STATUS" "$CERT_FP" > "$PERSONAL_DIR/personal-info.json"
  [[ "$SIGN_STATUS" == self-signed ]] && "$SIGNER" export-cer "$PERSONAL_DIR"
  print "Personal installer for $TARGET_ALIAS ($SIGN_STATUS, not run on Windows): $PERSONAL"
fi
