#!/bin/zsh
# v0.1.1_B2 Proximity Navigation GUI 세션 — 실제 CGEvent 커서 이동 + screencapture + ffmpeg 녹화.
S=/tmp/notch-qa
Q=$S/qa/qatool
OUT=$S/qa/session
mkdir -p $OUT
: > $OUT/session.log
USER_APP="${PROJECT_ROOT:-$HOME/Desktop/Notch_Manager}/Notch_Management/Notch Manager.app"
PID=""
TAG=""

log() { echo "[$(date +%H:%M:%S.%3N 2>/dev/null || date +%H:%M:%S)] $*" >> $OUT/session.log; }
ts() { python3 -c 'import time; print(f"{time.time():.3f}")'; }
cap() { screencapture -x -R 504,20,720,80 $OUT/$1.png; log "cap $1"; }

quit_qa() {
  osascript -e 'tell application id "NTS.Notch-Management.qa" to quit' >/dev/null 2>&1
  for i in $(seq 1 20); do pgrep -f "NM-QA[-a-z]*.app/Contents/MacOS/Notch_Management" >/dev/null || break; sleep 0.3; done
  pkill -f "NM-QA[-a-z]*.app/Contents/Resources/Dust_Desktop_Pet" 2>/dev/null
  sleep 0.5
}

launch() {  # launch <bundle> <tag> [args...]
  local bundle=$1; TAG=$2; shift 2
  quit_qa
  cd $S/qa
  NOTCH_PROXIMITY_DEBUG=1 NOTCH_QA_DATA_ROOT=$S/qa/data nohup $bundle/Contents/MacOS/Notch_Management "$@" > $OUT/run-$TAG.log 2>&1 &
  sleep 4
  PID=$(pgrep -f "$bundle/Contents/MacOS/Notch_Management" | head -1)
  log "launch $TAG pid=$PID args=$*"
}

open_panel() {
  $Q move 864 320; sleep 0.25
  $Q move 864 4; sleep 1.1
  $Q path 864 4 864 230 200; sleep 0.5
}

ax() { $Q axnav $PID 30 90 > $OUT/ax-$1.txt; log "ax $1: $(awk '{printf "%s:%d ", $5, $1}' $OUT/ax-$1.txt)"; }
cx() { awk -v i=$1 'NR==i {printf "%d", $1+$3/2}' $OUT/ax-$2.txt; }
selected_label() { awk '/selected/ {print $5}' $OUT/ax-$1.txt; }
selected_index() { awk '/selected/ {print NR}' $OUT/ax-$1.txt; }
pick() {  # pick <axTag> <preferred...> : 선택되지 않은 첫 인덱스
  local tag=$1; shift; local sel=$(selected_index $tag)
  for i in "$@"; do [[ "$i" != "$sel" ]] && { echo $i; return; }; done
}

hover_cap() {  # hover_cap <chipIndex> <axTag> <name> : 아래에서 칩 위로 접근해 캡처
  local x=$(cx $1 $2)
  $Q path $x 230 $x 58 260; sleep 0.65; cap $3
}

# ── 0. 사용자 앱 정상 종료 ─────────────────────────────────────────────
osascript -e 'tell application id "NTS.Notch-Management" to quit' >/dev/null 2>&1
for i in $(seq 1 30); do pgrep -f "Notch Manager.app/Contents/MacOS/Notch_Management" >/dev/null || break; sleep 0.3; done
log "user app stopped"

# ── 1. 다크 · Frosted (기본) ─────────────────────────────────────────
launch $S/qa/NM-QA.app dark-frosted -glassAppearance.texture frosted -glassAppearance.tint systemAuto
open_panel
ax base
SEL=$(selected_label base)
log "selected at start: $SEL"
T=$(pick base 2 3); N=$(pick base $((T+1)) $((T+2))); C=$(pick base 5 6)
X3=$(cx $T base); X4=$(cx $N base); X5=$(cx $C base)
log "target=$T neighbor=$N click=$C"
LEFT=$(awk 'NR==1 {printf "%d", $1-30}' $OUT/ax-base.txt)
RIGHT=$(awk 'END {printf "%d", $1+$3+30}' $OUT/ax-base.txt)

# 1a. 접근 단계 (칩 3, 칩 아래 가장자리 73.5 기준)
for d in 84 70 60 40 30 20 10; do
  y=$(python3 -c "print(int(73.5 + $d))")
  $Q path $X3 240 $X3 $y 220; sleep 0.65; cap approach-$d
  $Q path $X3 $y $X3 240 120; sleep 0.35
done
$Q path $X3 240 $X3 58 260; sleep 0.65; cap approach-0
ax hover3
# 1b. 이웃 전환 (칩3 → 칩4, 600ms) — 중간·끝
$Q path $X3 58 $X4 58 600 & PJ=$!; sleep 0.30; cap neighbor-mid; wait $PJ; sleep 0.6; cap neighbor-end
ax hover4
X8=$(cx 8 base); $Q path $X4 58 $X8 58 500; sleep 0.6; ax hover8; cap hover8

# 1c. 녹화 + CPU 샘플
$Q path $X8 58 $LEFT 58 300; sleep 0.4
log "record start $(ts)"
ffmpeg -hide_banner -loglevel error -y -f avfoundation -framerate 60 -capture_cursor 1 -i "2:none" \
  -vf "crop=1440:160:1008:40" -t 17 -c:v libx264 -preset ultrafast -crf 16 -pix_fmt yuv420p $OUT/motion.mp4 > $OUT/ffmpeg.log 2>&1 &
FF=$!
( for i in $(seq 1 64); do echo "$(ts) $(ps -o %cpu=,rss= -p $PID)"; sleep 0.25; done ) > $OUT/cpu.txt &
CPU=$!
sleep 1.5
log "seg slow-traverse $(ts)";   $Q path $LEFT 58 $RIGHT 58 3200; sleep 0.4
log "seg fast-traverse $(ts)";   $Q path $RIGHT 58 $LEFT 58 380; sleep 0.6
log "seg quick-exit $(ts)";      $Q path $X3 58 $X3 58 10; sleep 0.3; $Q path $X3 58 $X3 260 120; sleep 0.8
log "seg re-approach $(ts)";     $Q path $X3 260 $X3 58 450; sleep 0.8
log "seg prehover-traverse $(ts)"; $Q path $LEFT 95 $RIGHT 95 2600; sleep 0.5
log "seg zigzag $(ts)";          for k in 1 2 3; do $Q path $X3 58 $X4 58 120; $Q path $X4 58 $X3 58 120; done; sleep 0.6
log "seg exit $(ts)";            $Q path $X3 58 $X3 300 220; sleep 1.2
log "seg end $(ts)"
wait $FF; wait $CPU 2>/dev/null
log "record end $(ts)"
ax after-motion
log "selected after hover-only motion: $(selected_label after-motion) (start $SEL)"

# 1d. 클릭 — hover만으로는 선택 불변, 클릭에서만 변경 (칩 5 = 도구)
$Q path $X5 240 $X5 58 260; sleep 0.6; ax before-click; cap hover-before-click
$Q click $X5 58; sleep 0.9; ax after-click; cap after-click
log "selected before click: $(selected_label before-click) / after click: $(selected_label after-click)"
$Q path $X5 58 $X5 300 220; sleep 0.8; cap exit-idle
ax after-click-layout

# 1e. 접힘·재펼침
$Q path $X5 300 864 640 200; sleep 1.6; screencapture -x -R 504,0,720,140 $OUT/collapsed.png; log "cap collapsed"
open_panel; ax reopen
hover_cap $(pick reopen 2 3) reopen reopen-hover

# ── 2. Reduce Motion ────────────────────────────────────────────────
launch $S/qa/NM-QA.app reduce-motion -NotchForceReduceMotion YES
open_panel; ax rm
T=$(pick rm 2 3); X3=$(cx $T rm); X4=$(cx $(pick rm $((T+1)) $((T+2))) rm)
y=$(python3 -c "print(int(73.5 + 20))"); $Q path $X3 240 $X3 $y 220; sleep 0.5; cap rm-approach-20
$Q path $X3 $y $X3 58 200; sleep 0.5; cap rm-hover
$Q path $X3 58 $X4 58 500 & PJ=$!; sleep 0.25; cap rm-neighbor-mid; wait $PJ; sleep 0.4; cap rm-neighbor-end
$Q path $X4 58 $X4 300 200; sleep 0.5

# ── 3. 텍스처 · Tint · 접근성 ─────────────────────────────────────────
for variant in "texture-clear -glassAppearance.texture clear" "texture-deep -glassAppearance.texture deep" \
               "tint-violet -glassAppearance.texture frosted -glassAppearance.tint violet" \
               "increase-contrast -glassAppearance.tint systemAuto -NotchForceIncreaseContrast YES" \
               "reduce-transparency -NotchForceReduceTransparency YES"; do
  parts=(${=variant}); name=$parts[1]; args=(${parts[2,-1]})
  launch $S/qa/NM-QA.app $name $args
  open_panel; ax $name
  T=$(pick $name 2 3); hover_cap $T $name $name-hover
  y=$(python3 -c "print(int(73.5 + 22))"); x=$(cx $T $name); $Q path $x 58 $x $y 150; sleep 0.6; cap $name-prehover
  $Q path $x $y $x 300 150; sleep 0.3
done

# ── 4. 라이트 모드 (QA 번들만 Aqua 강제) ───────────────────────────────
launch $S/qa/NM-QA-light.app light -glassAppearance.texture frosted -glassAppearance.tint systemAuto
open_panel; ax light
T=$(pick light 2 3); hover_cap $T light light-hover
y=$(python3 -c "print(int(73.5 + 22))"); x=$(cx $T light); $Q path $x 58 $x $y 150; sleep 0.6; cap light-prehover
x4=$(cx $(pick light $((T+1)) $((T+2))) light); $Q path $x $y $x4 58 300; sleep 0.6; cap light-neighbor
$Q path $x4 58 $x4 300 150; sleep 0.6; cap light-idle

# ── 5. 정리 · 사용자 앱 재실행 ─────────────────────────────────────────
quit_qa
open "$USER_APP"
sleep 3
log "user app relaunched: $(pgrep -f 'Notch Manager.app/Contents/MacOS/Notch_Management' | head -1)"
log "done"
