#!/bin/zsh
# B2 수리 확인 세션 — 이웃 가림, 선택 칩 충돌 회피, 동작 줄이기, 라이트 이웃 전환.
S=/tmp/notch-qa
Q=$S/qa/qatool
OUT=$S/qa/session2
mkdir -p $OUT
: > $OUT/session.log
USER_APP="${PROJECT_ROOT:-$HOME/Desktop/Notch_Manager}/Notch_Management/Notch Manager.app"
PID=""

log() { echo "[$(date +%H:%M:%S)] $*" >> $OUT/session.log; }
ts() { python3 -c 'import time; print(f"{time.time():.3f}")'; }
cap() { screencapture -x -R 504,20,720,80 $OUT/$1.png; log "cap $1"; }
quit_qa() {
  osascript -e 'tell application id "NTS.Notch-Management.qa" to quit' >/dev/null 2>&1
  for i in $(seq 1 20); do pgrep -f "NM-QA[-a-z]*.app/Contents/MacOS/Notch_Management" >/dev/null || break; sleep 0.3; done
  pkill -f "NM-QA[-a-z]*.app/Contents/Resources/Dust_Desktop_Pet" 2>/dev/null; sleep 0.5
}
launch() { local bundle=$1 tag=$2; shift 2; quit_qa; cd $S/qa
  NOTCH_QA_DATA_ROOT=$S/qa/data nohup $bundle/Contents/MacOS/Notch_Management "$@" > $OUT/run-$tag.log 2>&1 &
  sleep 4; PID=$(pgrep -f "$bundle/Contents/MacOS/Notch_Management" | head -1); log "launch $tag pid=$PID args=$*"; }
open_panel() { $Q move 864 320; sleep 0.25; $Q move 864 4; sleep 1.1; $Q path 864 4 864 230 200; sleep 0.5; }
ax() { $Q axnav $PID 30 90 > $OUT/ax-$1.txt; log "ax $1: $(awk '{printf "%s:%d%s ", $5, $1, ($6=="selected"?"*":"")}' $OUT/ax-$1.txt)"; }
cx() { awk -v i=$1 'NR==i {printf "%d", $1+$3/2}' $OUT/ax-$2.txt; }
sel() { awk '/selected/ {print NR}' $OUT/ax-$1.txt; }

osascript -e 'tell application id "NTS.Notch-Management" to quit' >/dev/null 2>&1
for i in $(seq 1 30); do pgrep -f "Notch Manager.app/Contents/MacOS/Notch_Management" >/dev/null || break; sleep 0.3; done
log "user app stopped"

# 1. 다크 Frosted — 선택을 '도구'(5)로 두고 이웃 전환·충돌 회피 확인
launch $S/qa/NM-QA.app dark -glassAppearance.texture frosted -glassAppearance.tint systemAuto
open_panel; ax base
SELI=$(sel base)
if [[ "$SELI" != "5" ]]; then $Q click $(cx 5 base) 58; sleep 0.9; $Q path $(cx 5 base) 58 864 230 150; sleep 0.5; ax base; SELI=$(sel base); fi
log "selected index $SELI"
X2=$(cx 2 base); X3=$(cx 3 base); X4=$(cx 4 base); X6=$(cx 6 base); X8=$(cx 8 base)
$Q path $X2 230 $X2 58 250; sleep 0.6; cap n1-text
$Q path $X2 58 $X3 58 300; sleep 0.6; cap n2-web          # 웹 → 미러 아이콘을 덮는 쪽
$Q path $X3 58 $X4 58 300; sleep 0.6; cap n3-mirror       # 선택(5) 왼쪽 이웃
$Q path $X4 58 $X6 58 400; sleep 0.6; cap n4-right-of-selected   # 선택(5) 오른쪽 이웃 → 반대쪽(오른쪽)으로
$Q path $X6 58 $X8 58 400; sleep 0.6; cap n5-system
$Q path $X8 58 $X8 230 150; sleep 0.6; cap n6-idle
# 짧은 녹화: 선택 칩 주변 왕복
$Q path $X8 230 $X3 58 200; sleep 0.4
ffmpeg -hide_banner -loglevel error -y -f avfoundation -framerate 60 -capture_cursor 1 -i "2:none" \
  -vf "crop=1440:160:1008:40" -t 6 -c:v libx264 -preset ultrafast -crf 16 -pix_fmt yuv420p $OUT/around-selected.mp4 > $OUT/ffmpeg.log 2>&1 &
FF=$!; sleep 1.2
$Q path $X3 58 $X8 58 1800; sleep 0.3; $Q path $X8 58 $X3 58 1800; sleep 0.4
wait $FF

# 2. 동작 줄이기
launch $S/qa/NM-QA.app reduce-motion -NotchForceReduceMotion YES
open_panel; ax rm
X2=$(cx 2 rm); X3=$(cx 3 rm)
$Q path $X2 230 $X2 104 200; sleep 0.5; cap rm-30
$Q path $X2 104 $X2 90 150; sleep 0.5; cap rm-16
$Q path $X2 90 $X2 58 150; sleep 0.5; cap rm-hover
$Q path $X2 58 $X3 58 300 & PJ=$!; sleep 0.15; cap rm-switch-mid; wait $PJ; sleep 0.4; cap rm-switch-end
ffmpeg -hide_banner -loglevel error -y -f avfoundation -framerate 60 -capture_cursor 1 -i "2:none" \
  -vf "crop=1440:160:1008:40" -t 5 -c:v libx264 -preset ultrafast -crf 16 -pix_fmt yuv420p $OUT/reduce-motion.mp4 >> $OUT/ffmpeg.log 2>&1 &
FF=$!; sleep 1.2
$Q path $X3 58 $(cx 10 rm) 58 1500; sleep 0.3; $Q path $(cx 10 rm) 58 $(cx 10 rm) 230 150; sleep 0.5
wait $FF

# 3. 라이트 이웃 전환
launch $S/qa/NM-QA-light.app light -glassAppearance.texture frosted
open_panel; ax light
X2=$(cx 2 light); X3=$(cx 3 light); X6=$(cx 6 light)
$Q path $X2 230 $X2 58 250; sleep 0.5; $Q path $X2 58 $X3 58 300; sleep 0.6; cap light-web
$Q path $X3 58 $X6 58 400; sleep 0.6; cap light-right-of-selected
$Q path $X6 58 $X6 230 150; sleep 0.4

quit_qa
open "$USER_APP"; sleep 3
log "user app relaunched: $(pgrep -f 'Notch Manager.app/Contents/MacOS/Notch_Management' | head -1)"
log "done"
