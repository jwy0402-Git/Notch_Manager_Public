#!/bin/zsh
# GUI QA 전용 번들을 만든다 — 실제 앱과 설정 도메인·권한(TCC·위치) 식별자를 분리한다.
#
# 인증서로 서명해야 지정 요구사항(designated requirement)이 재빌드 사이에 유지된다.
# ad-hoc 서명은 cdhash가 요구사항이 되어 재빌드할 때마다 locationd·TCC가 저장된 권한을 초기화하고,
# 실행할 때마다 권한 요청이 다시 쌓인다(v0.1.0_B2 QA에서 위치 권한 요청이 96회 게시됨).
# 실제 Bundle ID로 ad-hoc 빌드를 실행하면 설치된 앱의 권한까지 초기화되므로 QA ID만 허용한다.
set -euo pipefail

ROOT="${0:A:h:h}"
RELEASE_ID="NTS.Notch-Management"
QA_ID="${QA_BUNDLE_ID:-NTS.Notch-Management.qa}"
ENTITLEMENTS="$ROOT/Notch_Management/Notch_Management.entitlements"

usage() {
  print -u2 "Usage: scripts/make-qa-app.sh <source.app> <output.app> [--light]"
  exit 64
}

[[ $# -ge 2 && $# -le 3 ]] || usage
SOURCE="$1"
OUTPUT="$2"
LIGHT=false
if [[ $# -eq 3 ]]; then
  [[ "$3" == "--light" ]] || usage
  LIGHT=true
fi

if [[ "$QA_ID" == "$RELEASE_ID" ]]; then
  print -u2 "오류: QA 번들에 실제 Bundle ID($RELEASE_ID)를 쓸 수 없습니다 — 설치된 앱의 권한이 초기화됩니다."
  exit 65
fi
if [[ ! -f "$SOURCE/Contents/Info.plist" ]]; then
  print -u2 "오류: 원본 앱이 없습니다: $SOURCE"
  exit 66
fi
if [[ -e "$OUTPUT" ]]; then
  print -u2 "오류: 출력 경로가 이미 존재합니다(덮어쓰지 않음): $OUTPUT"
  exit 73
fi

IDENTITY="${SIGNING_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
  | sed -nE '/"Apple Development:/{s/.* ([0-9A-F]{40}) ".*/\1/p;q;}')}"
if [[ -z "$IDENTITY" || "$IDENTITY" == "-" ]]; then
  print -u2 "오류: Apple Development 인증서가 없습니다. ad-hoc QA 번들은 재빌드마다 권한이 초기화되므로 만들지 않습니다."
  exit 78
fi

ditto "$SOURCE" "$OUTPUT"
PLIST="$OUTPUT/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$QA_ID" "$PLIST"
plutil -replace CFBundleDisplayName -string "NotchManager QA" "$PLIST"
if [[ "$LIGHT" == true ]]; then
  # 시스템 설정을 바꾸지 않고 QA 앱만 라이트 모드로 강제한다.
  plutil -replace NSRequiresAquaSystemAppearance -bool YES "$PLIST"
fi

codesign --force --deep --options runtime \
  --sign "$IDENTITY" \
  --entitlements "$ENTITLEMENTS" \
  "$OUTPUT"
codesign --verify --deep --strict "$OUTPUT"
if codesign -dvv "$OUTPUT" 2>&1 | grep -q 'Signature=adhoc'; then
  print -u2 "오류: 인증서 서명이 적용되지 않았습니다: $OUTPUT"
  exit 70
fi
print "QA app: $OUTPUT ($QA_ID)"
codesign -d -r- "$OUTPUT" 2>&1 | tail -n 1
