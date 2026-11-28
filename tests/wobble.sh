#!/bin/bash
# Wobbly windows on a private Xvfb. Physics is held with "freeze" and advanced
# with "step", so frames are exact. The last part drags with a tiewm that sends
# move hints (TIEWM, default the one built next door) and checks that the
# installed one, which does not, changes nothing. Processes are signalled by PID.
cd "$(dirname "$0")/.." || exit 1
D=${TCTEST_DISPLAY:-:90}
O=out/wobble
HERE=$PWD
TIEWM=${TIEWM:-$HERE/../tiewm/tiewm}
XDO=$HERE/../tiewm/tools/xdo
rm -rf out/wobble; mkdir -p $O/cfg
[ -e /tmp/.X11-unix/X${D#:} ] && { echo "display $D is in use"; exit 1; }
PIDS=()
cleanup() { for p in "${PIDS[@]}"; do kill $p 2>/dev/null; done; wait 2>/dev/null; }
trap cleanup EXIT
Xvfb $D -screen 0 800x600x24 >$O/xvfb.log 2>&1 &
PIDS+=($!)
export DISPLAY=$D TIECOMP_SOCKET=$PWD/$O/ctl.sock TIECOMP_CONFIG=$PWD/$O/cfg/tiecomp.conf TIECOMP_DEBUG=1
sleep 1
fail=0 n=0
ok() { n=$((n+1)); echo "ok   $1"; }
bad() { n=$((n+1)); fail=$((fail+1)); echo "FAIL $1"; }
msg() { out/tiecomp --msg "$@" >/dev/null || bad "command $*"; }
shot() { sleep 0.3; import -window root $O/$1.png; }
pixel() { local c=$(magick $O/$1.png -format "%[hex:u.p{$2,$3}]" info:); echo ${c:0:6}; }
# at SHOT X Y RRGGBB NAME
at() { local got=$(pixel $1 $2 $3); [ "$got" = "$4" ] && ok "$5" || bad "$5: got $got want $4"; }
same() { local d=$(magick compare -metric AE $O/$1.png $O/$2.png null: 2>&1 | cut -d' ' -f1); [ "$d" = 0 ] && ok "$3" || bad "$3: $d pixels differ"; }
declare -A IN
client() {
  local name=$1; shift
  mkfifo $O/$name.in
  out/tctest "$@" <$O/$name.in >$O/$name.log &
  PIDS+=($!)
  local fd
  exec {fd}>$O/$name.in
  IN[$name]=$fd
  sleep 0.3
}
tell() { local name=$1; shift; echo "$*" >&${IN[$name]}; }
printf '%s_time = 0\n' fade open close show hide >$TIECOMP_CONFIG
printf '%s = 0\n' inactive_dim corner_radius shadow_radius blur_strength cube_time >>$TIECOMP_CONFIG

client wall 780 580 10 10 000000 --override
tell wall wallpaper 000000
out/tiecomp >$O/comp.log 2>&1 &
PIDS+=($!)
sleep 1
client w 100 100 200 150 FF0000 --override
shot start

msg set wobble 0
shot off
same start off "a window that has not moved looks the same with wobble off or on"
tell w hint 1 5 5; tell w move 200 100; sleep 0.3
shot offmoved
at offmoved 395 245 FF0000 "wobble 0: a held window moves rigidly (far corner)"
at offmoved 150 175 000000 "wobble 0: nothing left behind"
tell w hint 0 0 0; tell w move 100 100
msg set wobble 1

# held at the top left corner and moved 100 right, with time stopped
msg freeze 0
tell w hint 1 2 2
tell w move 200 100
shot bent
at bent 203 103 FF0000 "the held corner follows the pointer"
at bent 150 175 FF0000 "the middle has stayed behind"
at bent 103 245 FF0000 "the far bottom left corner has not moved yet"
at bent 395 245 000000 "nor arrived at its new place"
magick $O/bent.png $O/bent-view.png
msg step 120
shot swinging
cmp -s <(magick $O/bent.png rgb:-) <(magick $O/swinging.png rgb:-) && bad "springs move the window" || ok "springs move the window"
tell w hint 0 0 0
msg step 20000
shot settled
at settled 395 245 FF0000 "settled: far corner arrived"
at settled 150 175 000000 "settled: old place clear"
tell w move 100 100; tell w move 200 100
shot rigid
same settled rigid "settled is pixel exact, and a move without a drag is rigid"
grep -q 'wobble settled after' $O/comp.log && ok "settling is logged" || bad "no settle line"

# without freezing, it comes to rest by itself and the loop goes idle
msg freeze off
tell w hint 1 100 5
tell w move 400 300
tell w hint 0 0 0
sleep 4
[ "$(grep -c 'wobble settled after' $O/comp.log)" -ge 2 ] && ok "settles by itself" || bad "never settled"
pid=${PIDS[2]}
t0=$(awk '{print $14+$15}' /proc/$pid/stat); sleep 2; t1=$(awk '{print $14+$15}' /proc/$pid/stat)
(( t1 - t0 < 10 )) && ok "idle once at rest" || bad "still busy: $((t1-t0)) ticks in 2 s"

# a window unmapped mid-wobble must not come back bent
msg freeze 0
tell w hint 1 5 5; tell w move 100 100; tell w unmap; sleep 0.3; tell w map
shot remapped
at remapped 295 245 FF0000 "remapped flat"
msg freeze off
tell w quit

# a bent window is never taken for fullscreen
client full 0 0 800 600 0000FF --override
sleep 0.8
n0=$(grep -c unredirected $O/comp.log)
[ $n0 -ge 1 ] && ok "fullscreen bypassed at rest" || bad "no bypass"
tell full quit; sleep 0.5

# --- with tiewm ---
run_wm() {   # binary name
  TIEWM_CONFIG=$PWD/$O/none.conf TIEWM_LOG=$PWD/$O/$2.log $1 >$O/$2.out 2>&1 &
  WM=$!
  PIDS+=($WM)
  sleep 1.5
}
drag_app() {
  client $1 300 200 200 150 FF00FF
  sleep 0.8
  import -window root $O/$1.png
  IFS='x+' read AW AH AX AY <<<"$(magick $O/$1.png -fill black +opaque '#FF00FF' -format '%@' info:)"
  # the titlebar is just above the client area
  $XDO move $((AX+50)) $((AY-9)) down 1 move $((AX+90)) $((AY+11)) move $((AX+130)) $((AY+41)) up 1
  sleep 4
  shot $1-after
  IFS='x+' read BW BH BX BY <<<"$(magick $O/$1-after.png -fill black +opaque '#FF00FF' -format '%@' info:)"
}
if [ -x "$TIEWM" ] && [ -x "$XDO" ]; then
  run_wm "$TIEWM" branch
  before=$(grep -c 'wobble settled' $O/comp.log)
  drag_app app
  grep -q 'move hint .* start 1 grab 55,10' $O/comp.log && ok "tiewm sends begin with the grab point" || bad "begin hint: $(grep 'move hint' $O/comp.log | tail -2)"
  grep -q 'move hint .* start 0' $O/comp.log && ok "and end" || bad "no end hint"
  [ "$(grep -c 'wobble settled' $O/comp.log)" -gt $before ] && ok "the drag wobbled and settled" || bad "no wobble from a drag"
  [ "${BW}x${BH}" = "${AW}x${AH}" ] && [ $BX = $((AX+80)) ] && [ $BY = $((AY+50)) ] \
    && ok "the window ends exactly where it was dragged" || bad "ended at ${BW}x${BH}+$BX+$BY from ${AW}x${AH}+$AX+$AY"
  tell app quit; sleep 0.5
  kill $WM; wait $WM 2>/dev/null; sleep 0.5
else
  echo "skip: no hint-sending tiewm"
fi
if [ -x /usr/bin/tiewm ] && [ -x "$XDO" ] && ! grep -qa _TIECOMP_MOVE /usr/bin/tiewm; then
  run_wm /usr/bin/tiewm installed
  hints=$(grep -c 'move hint' $O/comp.log)
  drag_app old
  [ "$(grep -c 'move hint' $O/comp.log)" = $hints ] && [ $BX = $((AX+80)) ] \
    && ok "installed tiewm without hints: moves as before, no wobble" || bad "the installed tiewm behaved unexpectedly"
else
  echo "skip: the installed tiewm is missing or already sends hints"
fi

grep -h 'X error' $O/comp.log | grep -vE 'X error (3|4|8|9|1[2-9][0-9]):' | grep -q . && bad "unexpected X errors" || ok "no unexpected X errors"
echo "$((n-fail))/$n passed"
exit $((fail>0))
