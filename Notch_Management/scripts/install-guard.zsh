# install-guard.zsh — 설치 경로 단일 작성자 잠금 · 설치 기록 · 실행 앱 식별 (v0.1.2_B3 수리 2차)
#
# source 해서 쓴다(build-standalone.sh · 루트 make_app.sh · QA 스크립트).
#   notch_lock_acquire <설치 대상 .app>   같은 대상에 대한 다른 빌드·설치를 막는다(원자적 mkdir). 실패 시 75.
#   notch_lock_release                   이 셸이 잡은 잠금만 푼다(trap EXIT로 호출).
#   notch_cdhash <.app 또는 pid>         코드 서명 CDHash(없으면 빈 문자열).
#   notch_running_identity <.app>        이 번들에서 실행 중인 프로세스 "pid CDHash"(줄 단위).
#   notch_install_log <event> <target> <prev> <new> <backup>   설치 기록(TSV) 한 줄 추가.
#   notch_prune_backups <백업 폴더> <앱 이름> <설치 대상>        이전 앱 백업을 최근 N개(기본 3)만 남긴다.
#
# 한계: 잠금은 이 스크립트들을 거치는 협력 작업에만 적용된다. Finder·다른 도구가 앱을 직접 바꾸는 것은 막지 못하며,
#       그런 변경은 설치 기록과 CDHash 비교(설치 전후·QA 시작/끝)로 탐지한다.

typeset -g NOTCH_LOCK_HELD=""
# 이 파일의 폴더(저장소 안) — 설치 기록의 HEAD는 대상 경로가 아니라 저장소에서 읽는다(임시 폴더 대상이면 "?"가 되던 문제).
typeset -g NOTCH_GUARD_DIR="${${(%):-%x}:A:h}"

notch_lock_path() { print -r -- "${1:h}/.${1:t}.install-lock" }

notch_actor() {
  local parent; parent="$(ps -o command= -p $PPID 2>/dev/null | cut -c1-80)"
  print -r -- "${AI_AGENT:-human}|${TERM_PROGRAM:-?}|pid=$$|parent=${parent:-?}"
}

notch_lock_acquire() {
  local target="$1" lock owner pid age
  lock="$(notch_lock_path "$target")"
  owner="$lock/owner"
  # 부모 작업(루트 make_app.sh)이 같은 대상의 잠금을 잡고 넘겨준 경우 — 소유자가 부모 pid일 때만 이어받는다(풀지 않음).
  if [[ "${NOTCH_LOCK_INHERITED:-}" == "$lock" && "$(sed -nE 's/^pid=([0-9]+).*/\1/p' "$owner" 2>/dev/null)" == "$PPID" ]]; then
    return 0
  fi
  for attempt in 1 2; do
    if mkdir "$lock" 2>/dev/null; then
      print -r -- "pid=$$ started=$(date '+%F %T') actor=$(notch_actor) script=${NOTCH_GUARD_SCRIPT:-${ZSH_ARGZERO:-?}}" > "$owner"
      NOTCH_LOCK_HELD="$lock"
      return 0
    fi
    pid="$(sed -nE 's/^pid=([0-9]+).*/\1/p' "$owner" 2>/dev/null)"
    if [[ -z "$pid" ]]; then
      # mkdir 직후 owner 기록 전일 수 있다 — 막 만들어진 잠금은 살아 있는 것으로 본다.
      age=$(( $(date +%s) - $(stat -f %m "$lock" 2>/dev/null || date +%s) ))
      if (( age < 10 )); then break; fi
    elif kill -0 "$pid" 2>/dev/null; then
      break
    fi
    # 소유자가 끝난 잠금(stale) — 이름을 바꿔 원자적으로 떼어 낸 뒤 다시 시도한다(동시에 떼려는 다른 작업과 충돌하지 않게).
    if mv "$lock" "$lock.stale.$$" 2>/dev/null; then
      print -u2 "[install-guard] 끝난 작업의 잠금을 정리했습니다: $(cat "$lock.stale.$$/owner" 2>/dev/null)"
      notch_install_log lock-stale-cleared "$target" "" "" ""
      rm -rf "$lock.stale.$$"
    fi
  done
  print -u2 "INSTALL_LOCKED: 다른 빌드·설치 작업이 같은 대상을 쓰고 있습니다 — 끝난 뒤 다시 실행하세요."
  print -u2 "  대상: $target"
  print -u2 "  잠금: $(cat "$owner" 2>/dev/null || print '(기록 없음)')"
  return 75
}

notch_lock_release() {
  [[ -n "$NOTCH_LOCK_HELD" && -d "$NOTCH_LOCK_HELD" ]] || return 0
  local pid; pid="$(sed -nE 's/^pid=([0-9]+).*/\1/p' "$NOTCH_LOCK_HELD/owner" 2>/dev/null)"
  [[ "$pid" == "$$" ]] && rm -rf "$NOTCH_LOCK_HELD"
  NOTCH_LOCK_HELD=""
}

notch_cdhash() {
  codesign -dvvv "$1" 2>&1 | sed -nE 's/^CDHash=([0-9a-f]+)$/\1/p' | head -1
}

notch_running_identity() {
  local exe="$1/Contents/MacOS/Notch_Management" pid
  for pid in $(pgrep -f "$exe" 2>/dev/null); do
    [[ "$(ps -o command= -p "$pid" 2>/dev/null)" == "$exe"* ]] || continue
    print -r -- "$pid $(notch_cdhash "$pid")"
  done
}

# 이전 앱 백업(<이름>.<YYYYmmdd-HHMMSS>.app)은 최근 N개(기본 3, NOTCH_APP_BACKUP_KEEP)만 남긴다.
# 이름 형식이 맞는 실제 폴더만 지운다(심볼릭 링크·다른 이름·설치 기록은 그대로). 지운 백업은 설치 기록에 backup-pruned로 남긴다.
notch_prune_backups() {
  setopt localoptions extendedglob
  local dir="$1" stem="$2" target="$3" keep="${NOTCH_APP_BACKUP_KEEP:-3}" old
  [[ "$keep" == <1-> ]] || keep=3
  [[ -d "$dir" && ! -L "$dir" ]] || return 0
  local -a backups=( "$dir"/"$stem".[0-9](#c8)-[0-9](#c6).app(N/on) )
  # 백업 앱이 Finder 서비스("NotchBridge로 보내기")로 등록되어 설치본 대신 불리지 않게 한다(v0.1.3 B10).
  local lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  if [[ -x "$lsregister" ]]; then
    for old in "${(@)backups}"; do "$lsregister" -u "$old" >/dev/null 2>&1 || true; done
    /System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
    # 방금 옮긴 백업은 시스템이 조금 뒤에 (다시) 등록한다 — 20초 뒤 한 번 더 해제한다(설치는 기다리지 않는다).
    ( sleep 20; for old in "${(@)backups}"; do [[ -d "$old" ]] && "$lsregister" -u "$old"; done; /System/Library/CoreServices/pbs -update ) >/dev/null 2>&1 &!
  fi
  (( ${#backups} > keep )) || return 0
  for old in "${(@)backups[1,$(( ${#backups} - keep ))]}"; do
    [[ -L "$old" || ! -d "$old" ]] && continue
    rm -rf -- "$old" || continue
    print "Old app backup removed: $old"
    notch_install_log backup-pruned "$target" "" "" "$old"
  done
}

notch_install_log() {
  local event="$1" target="$2" prev="$3" new="$4" backup="$5" log head
  log="${NOTCH_INSTALL_LOG:-${target:h}/_backups/install-log.tsv}"
  mkdir -p "${log:h}"
  [[ -f "$log" ]] || print -r -- $'time\tevent\ttarget\tprev_cdhash\tnew_cdhash\tbackup\thead\tactor' > "$log"
  head="$(git -C "$NOTCH_GUARD_DIR" rev-parse --short HEAD 2>/dev/null || print '?')"
  print -r -- "$(date '+%F %T')"$'\t'"$event"$'\t'"$target"$'\t'"${prev:--}"$'\t'"${new:--}"$'\t'"${backup:--}"$'\t'"$head"$'\t'"$(notch_actor)" >> "$log"
}
