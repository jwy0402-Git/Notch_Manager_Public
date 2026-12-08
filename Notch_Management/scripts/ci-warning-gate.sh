#!/bin/zsh
# 컴파일러 경고 증가 차단 게이트 — 신규 경고 검출 방식.
#
# 감사(2026-07-30) 시점 105건, 이후 원시 grep 기준 42건으로 고정했었다. 그러나 원시 개수는
# 소스 발췌 안의 경고 반복 출력, 같은 줄 중복, 타임스탬프가 붙은 도구 출력까지 세어 부풀려졌고,
# 개수만 비교하면 경고 하나를 고치고 다른 경고를 새로 만들어도 통과한다.
#
# 이제는 경고를 "저장소 상대 경로 + 메시지"(줄·열 번호 제외)로 정규화해 기준선 목록
# (scripts/warning-baseline.tsv)과 대조한다. 기준선에 없던 경고가 생기면 실패한다.
# 기존 경고는 감축 대상으로 기준선에 남아 있고, 줄어들면 --update-baseline으로 고정한다.
#
# 세는 대상은 **앱 타깃 프로덕션 빌드**의 경고다(감사와 동일 기준).
# build-for-testing은 테스트 타깃 경고까지 합산하므로 쓰지 않는다.
#
# 사용법
#   scripts/ci-warning-gate.sh                    # 기준선과 대조
#   scripts/ci-warning-gate.sh --report           # 정규화 목록만 출력하고 통과
#   scripts/ci-warning-gate.sh --update-baseline  # 경고가 줄었을 때 기준선 고정
#
# 종료 코드: 0 통과 / 1 신규 경고 또는 빌드 실패

set -uo pipefail

ROOT="${0:A:h:h}"
PROJECT="$ROOT/Notch_Management.xcodeproj"
SCHEME="Notch_Management"
BASELINE_FILE="$ROOT/scripts/warning-baseline.tsv"
NORMALIZER="$ROOT/scripts/warning_baseline.py"
DD="${DERIVED_DATA:-/tmp/NotchManagerWarningGate}"
LOG="$(mktemp -t nm-warnings)"
MODE="${1:-check}"

print "Warning gate"
print "  scheme:   $SCHEME (앱 타깃 프로덕션 빌드)"
print "  baseline: ${BASELINE_FILE#$ROOT/}"
print ""

# 증분 빌드는 캐시된 파일의 경고를 다시 내보내지 않아 실제보다 적게 센다.
# 기준선 비교는 항상 클린 빌드에서 해야 의미가 있다.
rm -rf "$DD"

xcodebuild build \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -destination 'platform=macOS' \
  -derivedDataPath "$DD" \
  CODE_SIGNING_ALLOWED=NO > "$LOG" 2>&1
BUILD_STATUS=$?

if ! grep -q "BUILD SUCCEEDED" "$LOG"; then
  print -u2 "빌드 실패 (exit $BUILD_STATUS)"
  grep -E "error:" "$LOG" | head -20
  rm -f "$LOG"
  exit 1
fi

case "$MODE" in
  --report)
    python3 "$NORMALIZER" report "$LOG" "$ROOT"; STATUS=$? ;;
  --update-baseline)
    python3 "$NORMALIZER" update "$LOG" "$BASELINE_FILE" "$ROOT"; STATUS=$? ;;
  check)
    python3 "$NORMALIZER" check "$LOG" "$BASELINE_FILE" "$ROOT"; STATUS=$? ;;
  *)
    print -u2 "알 수 없는 옵션: $MODE"; STATUS=64 ;;
esac

rm -f "$LOG"
(( STATUS == 0 )) && print "" && print "  통과."
exit $STATUS
