#!/bin/zsh
# QA 바이너리 고정 — 시작 때 설치 앱·QA 번들·실행 프로세스의 CDHash를 기록하고, 끝(또는 단계마다)에 다시 비교한다.
#   qa-identity.sh start <기록파일> <app>...   기록
#   qa-identity.sh check <기록파일>            다시 계산해 다르면 QA_INVALIDATED(exit 3)
set -euo pipefail
source "${0:A:h:h:h:h}/Notch_Management/scripts/install-guard.zsh"
cmd="$1"; rec="$2"; shift 2
snapshot() { for app in "$@"; do print -r -- "$app|$(notch_cdhash "$app")|$(notch_running_identity "$app" | tr '\n' ' ')"; done }
case "$cmd" in
  start) snapshot "$@" > "$rec"; print "[qa-identity] recorded $(wc -l < "$rec" | tr -d ' ') apps → $rec"; cat "$rec" ;;
  check)
    apps=("${(@f)$(cut -d'|' -f1 "$rec")}")
    now="$(snapshot "${apps[@]}")"
    if [[ "$now" != "$(cat "$rec")" ]]; then
      print -u2 "QA_INVALIDATED: 바이너리 또는 실행 프로세스가 QA 도중 바뀌었습니다"; diff <(cat "$rec") <(print -r -- "$now") >&2 || true; exit 3
    fi
    print "[qa-identity] unchanged" ;;
  *) print -u2 "usage: qa-identity.sh start|check <record> [app...]"; exit 64 ;;
esac
