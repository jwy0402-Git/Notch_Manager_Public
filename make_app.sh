#!/bin/zsh
# 개발용 빌드 · 설치 · 실행 — 단계별로 분리(v0.1.2_B3 수리 2차).
#
#   ./make_app.sh                    빌드·서명만 한다(Notch_Management/build/staged/). 설치된 앱·실행 중인 앱·dist/는 건드리지 않는다.
#   ./make_app.sh --install          실행 중인 앱을 정상 종료하고 새 빌드로 교체한다(이전 앱은 _backups/에 보존·최근 3개만 유지, 설치 기록 남김).
#   ./make_app.sh --install --launch 교체 후 실행까지(이전 기본 동작). --run은 같은 뜻.
#   Finder 더블클릭: make_app.command(= --run). 이 Mac은 .sh의 기본 앱이 Xcode라 make_app.sh를 더블클릭하면 코드가 열린다.
#
# 같은 설치 대상에 대한 빌드·설치는 잠금으로 한 번에 하나만 실행된다(scripts/install-guard.zsh).
# 설치 기록: Notch_Management/_backups/install-log.tsv (시각 · 이전/새 CDHash · 백업 경로 · HEAD · 실행 주체).
# dist/(게시 패키지)는 이 스크립트가 만들지 않는다 — 게시용 Clean Build는 Notch_Management/make_app.sh(dist/ 게시 규칙).
set -euo pipefail

ROOT="${0:A:h}"
PROJECT_DIR="$ROOT/Notch_Management"
APP_PATH="${NOTCH_INSTALL_TARGET:-$PROJECT_DIR/Notch Manager.app}"
APP_EXEC="$APP_PATH/Contents/MacOS/Notch_Management"
COMPANION_DIR="$APP_PATH/Contents/Resources/Dust_Desktop_Pet/dust-desktop-pet"
DRY_RUN="${NOTCH_MAKE_DRY_RUN:-0}"

INSTALL=false
LAUNCH=false
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=true ;;
    --launch)  LAUNCH=true ;;
    --run)     INSTALL=true; LAUNCH=true ;;
    *) sed -n 2,10p "$0" | sed 's/^# \{0,1\}//' >&2; exit 64 ;;
  esac
done
if [[ "$LAUNCH" == true && "$INSTALL" != true ]]; then
  print -u2 -r -- "--launch는 --install과 함께 써야 합니다(설치하지 않은 빌드를 실행하지 않음)."
  exit 64
fi

step() { print "[maks] $*"; }

if [[ "$INSTALL" != true ]]; then
  # 결과는 매번 같은 위치(git 무시 대상 build/)에 둔다 — 임시 폴더 경로가 출력에 묻혀 "결과가 없다"로 보이던 문제(2026-11-04).
  STAGE_DIR="${NOTCH_STAGE_DIR:-$PROJECT_DIR/build/staged}"
  STAGED="$STAGE_DIR/Notch Manager.app"
  step "plan: build-only → $STAGED (설치·실행·종료·게시 없음)"
  [[ "$DRY_RUN" == 1 ]] && exit 0
  mkdir -p "$STAGE_DIR"
  if [[ -e "$STAGED" ]]; then
    # 이전 빌드 결과는 지우지 않고 임시 폴더로 옮겨 둔다(재부팅 때 정리).
    PREVIOUS="$(mktemp -d /tmp/notch-staged-previous.XXXXXX)"
    mv "$STAGED" "$PREVIOUS/"
    step "previous staged build moved to $PREVIOUS"
  fi
  WORK="$(mktemp -d /tmp/notch-stage.XXXXXX)"
  cd "$PROJECT_DIR"
  OUTPUT_APP="$STAGED" APP_BACKUP_DIR="$WORK/_backups" RELEASE_DERIVED="$WORK/DerivedData" NOTCH_INSTALL_LOG="$STAGE_DIR/build-log.tsv" NOTCH_INSTALL_EVENT=stage \
    ./scripts/build-standalone.sh
  rm -rf "$WORK/DerivedData"
  source "$PROJECT_DIR/scripts/install-guard.zsh"
  print ""
  step "빌드 완료 — 설치·실행·게시는 하지 않았습니다."
  step "  결과: $STAGED"
  step "        CDHash $(notch_cdhash "$STAGED") · Version $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$STAGED/Contents/Info.plist") Build $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$STAGED/Contents/Info.plist")"
  step "  설치·실행(이전 기본 동작): ./make_app.sh --run"
  step "  dist/ 게시 패키지: cd Notch_Management && ./make_app.sh --mac-only (같은 Version·Build가 이미 게시돼 있으면 빌드 전에 멈춤)"
  exit 0
fi

source "$PROJECT_DIR/scripts/install-guard.zsh"
NOTCH_GUARD_SCRIPT="make_app.sh"
step "plan: install → $APP_PATH (launch=$LAUNCH)"
step "installed CDHash: $(notch_cdhash "$APP_PATH" || true) · running: $(notch_running_identity "$APP_PATH" | tr '\n' ' ')"
[[ "$DRY_RUN" == 1 ]] && exit 0

notch_lock_acquire "$APP_PATH" || exit $?
trap 'notch_lock_release' EXIT
export NOTCH_LOCK_INHERITED="$(notch_lock_path "$APP_PATH")"

WAS_RUNNING=false
pgrep -f "$APP_EXEC" >/dev/null 2>&1 && WAS_RUNNING=true
step "stopping running Notch Manager..."
if pgrep -f "$APP_EXEC" >/dev/null 2>&1; then
  osascript -e 'tell application id "NTS.Notch-Management" to quit' >/dev/null 2>&1 || true
  for _ in {1..30}; do
    pgrep -f "$APP_EXEC" >/dev/null 2>&1 || break
    sleep 0.2
  done
fi
for pid in $(pgrep -f "$APP_EXEC" 2>/dev/null || true); do
  step "force stopping Notch Manager pid=$pid"
  kill "$pid" >/dev/null 2>&1 || true
done
for pid in $(pgrep -f "$COMPANION_DIR" 2>/dev/null || true); do
  step "stopping Dust companion pid=$pid"
  kill "$pid" >/dev/null 2>&1 || true
done

step "building and installing standalone app..."
cd "$PROJECT_DIR"
if ! OUTPUT_APP="$APP_PATH" ./scripts/build-standalone.sh; then
  # 빌드·서명·교체 실패 — 설치된 앱은 그대로(교체 실패 시 build-standalone이 이전 앱을 되돌린다). 실행 중이던 앱은 다시 켠다.
  print -u2 -r -- "[maks] 빌드 또는 설치 실패 — 설치된 앱은 바뀌지 않았습니다."
  if [[ "$WAS_RUNNING" == true && -d "$APP_PATH" ]]; then
    print -u2 -r -- "[maks] 종료했던 기존 앱을 다시 실행합니다: $APP_PATH"
    open "$APP_PATH"
  fi
  exit 1
fi

if [[ "$LAUNCH" == true ]]; then
  step "launching $APP_PATH"
  open "$APP_PATH"
fi
step "done"
