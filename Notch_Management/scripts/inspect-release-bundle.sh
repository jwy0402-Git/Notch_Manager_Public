#!/bin/zsh
# Release 산출물 위생 검사.
#
# 검사 항목
#   1. 바이너리에 빌드 머신의 절대 경로 / 사용자명이 남았는지
#   2. 번들에 개발 전용 파일(테스트·문서·개발 캐시)이 포함됐는지
#   3. 번들 크기 보고
#
# 사용법
#   scripts/inspect-release-bundle.sh [경로/앱.app]
#   기본 경로: <repo>/Notch Manager.app
#
# 종료 코드: 0 통과 / 1 위반 발견 / 64 사용법 오류 / 66 대상 없음
set -uo pipefail

ROOT="${0:A:h:h}"
APP="${1:-$ROOT/Notch Manager.app}"

if [[ $# -gt 1 ]]; then
  print -u2 "Usage: inspect-release-bundle.sh [path/to/App.app]"
  exit 64
fi
if [[ ! -d "$APP" ]]; then
  print -u2 "대상 앱이 없습니다: $APP"
  exit 66
fi

BINARY="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist" 2>/dev/null)"
BINARY_PATH="$APP/Contents/MacOS/${BINARY:-Notch_Management}"
if [[ ! -f "$BINARY_PATH" ]]; then
  print -u2 "실행 바이너리를 찾을 수 없습니다: $BINARY_PATH"
  exit 66
fi

FAILURES=0
fail() { print -u2 "  FAIL  $1"; FAILURES=$((FAILURES + 1)); }
pass() { print "  ok    $1"; }

print "Release bundle inspection"
print "  target: $APP"
print ""

# ── 1. 바이너리 절대 경로 / 사용자명 ─────────────────────────────────
print "[1] 바이너리 경로 위생"

# /Users/<something>/ 형태의 홈 절대 경로. 시스템 프레임워크 경로(/System, /usr)는 정상.
HOME_PATHS="$(strings -a "$BINARY_PATH" 2>/dev/null | grep -oE '/Users/[A-Za-z0-9._-]+/[^"[:space:]]*' | sort -u)"
if [[ -n "$HOME_PATHS" ]]; then
  fail "빌드 머신 홈 절대 경로 $(print -r -- "$HOME_PATHS" | wc -l | tr -d ' ')건 발견"
  print -r -- "$HOME_PATHS" | head -10 | sed 's/^/        /'
else
  pass "홈 절대 경로 0건"
fi

# 현재 사용자명이 바이너리에 남았는지 (경로 형태가 아니어도 검출)
CURRENT_USER="$(id -un)"
if strings -a "$BINARY_PATH" 2>/dev/null | grep -qF -- "$CURRENT_USER"; then
  fail "빌드 사용자명 '$CURRENT_USER' 문자열 발견"
else
  pass "빌드 사용자명 노출 없음"
fi

# DerivedData / SourcePackages 등 빌드 경로 흔적
if strings -a "$BINARY_PATH" 2>/dev/null | grep -qE 'DerivedData|/private/var/folders/'; then
  fail "빌드 중간 경로(DerivedData 등) 문자열 발견"
else
  pass "빌드 중간 경로 노출 없음"
fi

# ── 2. 번들 내 개발 전용 파일 ────────────────────────────────────────
print ""
print "[2] 번들 개발 파일 배제"

check_absent() {
  local label="$1"; shift
  local found
  found="$(find "$APP" "$@" 2>/dev/null | head -20)"
  if [[ -n "$found" ]]; then
    fail "$label $(print -r -- "$found" | wc -l | tr -d ' ')건"
    print -r -- "$found" | head -6 | sed "s|$APP|        \$APP|"
  else
    pass "$label 없음"
  fi
}

check_absent "테스트 디렉터리"      -type d -name test -o -type d -name tests -o -type d -name __tests__
check_absent "테스트 파일"          -type f \( -name '*.test.js' -o -name '*.spec.js' -o -name '*Tests.swift' \)
check_absent "문서/마크다운"        -type f \( -name '*.md' -o -type d -name docs \)
check_absent "개발 캐시"            -type f \( -name '.DS_Store' -o -name '*.profraw' -o -name '.eslintrc*' \) -o -type d -name '.git'
check_absent "소스맵"               -type f -name '*.map'

# ── 3. 크기 보고 ─────────────────────────────────────────────────────
print ""
print "[3] 번들 크기"
TOTAL="$(du -sk "$APP" | cut -f1)"
printf '  총 %s MB\n' "$((TOTAL / 1024))"
if [[ -d "$APP/Contents/Resources/Dust_Desktop_Pet" ]]; then
  COMPANION="$(du -sk "$APP/Contents/Resources/Dust_Desktop_Pet" | cut -f1)"
  printf '  companion %s MB (%s%%)\n' "$((COMPANION / 1024))" "$((COMPANION * 100 / TOTAL))"
fi

# ── 결과 ─────────────────────────────────────────────────────────────
print ""
if (( FAILURES > 0 )); then
  print -u2 "위생 검사 실패: $FAILURES 항목"
  exit 1
fi
print "위생 검사 통과"
