#!/bin/zsh
# 커버리지 후퇴 차단 게이트.
#
# scripts/coverage-floors.tsv 의 하한선과 실측 커버리지를 대조한다.
# 목표 달성 여부를 묻는 도구가 아니라, 이미 확보한 검증이 조용히 사라지는 것을
# 막는 도구다.
#
# 사용법
#   scripts/ci-coverage-gate.sh [경로/Test-xxx.xcresult]
#   인자를 주지 않으면 -derivedDataPath 기본 위치에서 가장 최근 것을 찾는다.
#
# 종료 코드: 0 통과 / 1 하한선 위반 / 66 xcresult 없음 / 65 표 없음
set -uo pipefail

ROOT="${0:A:h:h}"
FLOORS="$ROOT/scripts/coverage-floors.tsv"
TARGET="Notch_Management.app"

if [[ ! -f "$FLOORS" ]]; then
  print -u2 "하한선 표가 없습니다: $FLOORS"
  exit 65
fi

# ── xcresult 찾기 ──────────────────────────────────────────────────────
if [[ $# -ge 1 ]]; then
  XCRESULT="$1"
else
  DD="${DERIVED_DATA:-/tmp/NotchManagerUnsignedDerivedData}"
  XCRESULT="$(ls -td "$DD"/Logs/Test/*.xcresult 2>/dev/null | head -1)"
fi

if [[ -z "${XCRESULT:-}" || ! -d "$XCRESULT" ]]; then
  print -u2 "xcresult를 찾을 수 없습니다: ${XCRESULT:-<없음>}"
  print -u2 "먼저 테스트를 실행하세요: npm test"
  exit 66
fi

print "Coverage gate"
print "  xcresult: $XCRESULT"
print "  floors:   ${FLOORS#$ROOT/}"
print ""

# ── 실측치 수집 ────────────────────────────────────────────────────────
# xccov 출력 예:
#   53  /abs/path/Managers/WindowPositioningService.swift   51   8.50% (25/294)
REPORT="$(xcrun xccov view --report --files-for-target "$TARGET" "$XCRESULT" 2>/dev/null)"
if [[ -z "$REPORT" ]]; then
  print -u2 "커버리지 리포트를 읽지 못했습니다. 테스트가 -enableCodeCoverage YES 로 실행됐는지 확인하세요."
  exit 66
fi

TOTAL_ACTUAL="$(xcrun xccov view --report --only-targets "$XCRESULT" 2>/dev/null \
  | awk -v t="$TARGET" '$0 ~ t { for (i=1;i<=NF;i++) if ($i ~ /%$/) { gsub(/%/,"",$i); print $i; exit } }')"

# 경로 접미사 → 퍼센트 조회.
lookup() {
  print -r -- "$REPORT" | awk -v suffix="$1" '
    {
      path = ""; pct = ""
      for (i = 1; i <= NF; i++) {
        if ($i ~ /\.swift$/) path = $i
        if ($i ~ /%$/)     { pct = $i; gsub(/%/, "", pct) }
      }
      if (path != "" && pct != "") {
        n = length(path); m = length(suffix)
        if (n >= m && substr(path, n - m + 1) == suffix) { print pct; exit }
      }
    }'
}

# ── 대조 ───────────────────────────────────────────────────────────────
FAILED=0
MISSING=0
CHECKED=0

printf '  %-52s %8s %8s   %s\n' "대상" "하한" "실측" "판정"
printf '  %-52s %8s %8s   %s\n' "$(printf '─%.0s' {1..52})" "────────" "────────" "────"

while IFS=$'\t' read -r key floor; do
  [[ -z "${key// /}" ]] && continue
  [[ "$key" == \#* ]] && continue
  [[ -z "${floor:-}" ]] && continue

  if [[ "$key" == "TOTAL" ]]; then
    actual="$TOTAL_ACTUAL"
    label="TOTAL (앱 타깃 전체)"
  else
    actual="$(lookup "$key")"
    label="$key"
  fi

  if [[ -z "${actual:-}" ]]; then
    printf '  %-52s %8s %8s   %s\n' "$label" "$floor" "-" "SKIP(대상 없음)"
    MISSING=$((MISSING + 1))
    continue
  fi

  CHECKED=$((CHECKED + 1))
  if (( $(printf '%s < %s\n' "$actual" "$floor" | bc -l) )); then
    printf '  %-52s %8s %8s   %s\n' "$label" "$floor" "$actual" "FAIL"
    FAILED=$((FAILED + 1))
  else
    printf '  %-52s %8s %8s   %s\n' "$label" "$floor" "$actual" "ok"
  fi
done < "$FLOORS"

print ""
print "  검사 ${CHECKED}건 · 위반 ${FAILED}건 · 건너뜀 ${MISSING}건"

if (( MISSING > 0 )); then
  print ""
  print "  건너뛴 항목은 파일이 이동/삭제됐다는 뜻입니다."
  print "  coverage-floors.tsv 의 경로를 갱신하세요 — 방치하면 게이트가 조용히 비어갑니다."
fi

if (( FAILED > 0 )); then
  print ""
  print -u2 "커버리지가 하한선 아래로 떨어졌습니다."
  print -u2 "의도한 하락이라면 coverage-floors.tsv 를 근거와 함께 낮추세요."
  exit 1
fi

print ""
print "  통과."
exit 0
