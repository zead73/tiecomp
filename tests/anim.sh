#!/bin/bash
# Animation and fade checks on a private Xvfb (never the current display).
# "freeze P" holds every animation at P percent, so frames can be checked
# against picom's preset formulas. The second half runs the real tiewm.
# Processes are only ever signalled by PID.
cd "$(dirname "$0")/.." || exit 1
D=${TCTEST_DISPLAY:-:89}
O=out/anim
rm -rf out/anim; mkdir -p $O/cfg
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
pixel() { import -window root $O/screen.png; local c=$(magick $O/screen.png -format "%[hex:u.p{$1,$2}]" info:); echo ${c:0:6}; }
# is X Y RRGGBB NAME
is() {
  sleep 0.3
  local got=$(pixel $1 $2) i d
  for i in 0 2 4; do
    d=$(( 16#${got:$i:2} - 16#${3:$i:2} ))
    if (( d > 3 || d < -3 )); then bad "$4: got $got want $3"; return; fi
  done
  ok "$4"
}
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

# --- the curves, against bisection done here ---
out/tcanimtest >$O/curves.txt
python3 - $O/curves.txt <<'PY' && ok "bezier curves" || bad "bezier curves"
import sys
def curve(x1,y1,x2,y2,u):
    axis=lambda a,b,t: 3*(1-t)**2*t*a + 3*(1-t)*t*t*b + t**3
    lo,hi=0.0,1.0
    for _ in range(60):
        m=(lo+hi)/2
        if axis(x1,x2,m)<u: lo=m
        else: hi=m
    return axis(y1,y2,lo)
rows=[l.split() for l in open(sys.argv[1])]
assert len(rows)==21
for i,(a,d) in enumerate(rows):
    assert abs(float(a)-curve(.24,.64,.79,.98,i/20))<1e-4
    assert abs(float(d)-curve(.21,.02,.76,.36,i/20))<1e-4
PY
got=$(out/tcanimtest clock)
[ "$got" = "0.00 0.00 0.50 1.00" ] && ok "a clock read before the start does not end the animation" || bad "progress: $got"
# curve values at one half: appear/slide-in, disappear/slide-out
read EA ED <<<"$(sed -n 11p $O/curves.txt)"
calc() { python3 -c "print(round($1))"; }

printf 'open_time = 2\nclose_time = 2\nshow_time = 2\nhide_time = 2\nfade_time = 2\nopen_scale = 0.5\nclose_scale = 0.5\nwobble = 0\ninactive_dim = 0\ncorner_radius = 0\nshadow_radius = 0\nblur_strength = 0\ncube_time = 0\n' >$TIECOMP_CONFIG
client wall 780 580 10 10 000000 --override
tell wall wallpaper 000000
out/tiecomp >$O/comp.log 2>&1 &
PIDS+=($!)
sleep 1

# a 200x100 window at 300,200: centre 400,250
msg freeze 50
client w 300 200 200 100 FF0000 --override
is 400 250 800000 "open: half way is half opaque"
s=$(python3 -c "print(0.5+0.5*$EA)")
left=$(calc "400-100*$s")
is $((left+3)) 250 800000 "open: inside the scaled edge"
is $((left-3)) 250 000000 "open: outside the scaled edge"
msg freeze 100
is 302 202 FF0000 "open: ends full size and opaque"

msg freeze 50
tell w quit
is 400 250 800000 "close: a destroyed window fades from its last contents"
s=$(python3 -c "print(1-0.5*$ED)")
left=$(calc "400-100*$s")
is $((left+3)) 250 800000 "close: inside the shrinking edge"
is $((left-3)) 250 000000 "close: outside the shrinking edge"
msg freeze 100
is 400 250 000000 "close: gone at the end"

# slides: a managed window that is unmapped was hidden
msg freeze 100
client m 300 200 200 100 00FF00 --managed
sleep 0.3
msg freeze 50
tell m unmap
dy=$(calc "100*$ED")
is 400 $((200+dy+3)) 00FF00 "hide: slid down by the curve"
is 400 $((200+dy-3)) 000000 "hide: uncovered above"
is 400 303 000000 "hide: clipped to the window's rectangle"
msg freeze 100
is 400 280 000000 "hide: gone at the end"
msg freeze 50
tell m map
dy=$(calc "100*(1-$EA)")
is 400 $((300-dy-3)) 00FF00 "show: sliding in from above"
is 400 $((300-dy+3)) 000000 "show: not yet down there"
is 400 197 000000 "show: clipped to the window's rectangle"
msg freeze 100
is 400 298 00FF00 "show: ends in place"

# focus fades
tell m activate
sleep 0.3
msg set inactive_opacity 0.5
msg freeze 100
is 400 250 00FF00 "fade: focused stays opaque"
msg freeze 50
tell m deactivate
is 400 250 00BF00 "fade: half way between 1 and 0.5"
msg freeze 100
is 400 250 007F00 "fade: ends at the new opacity"
msg set inactive_opacity 1
tell m quit
sleep 0.5
msg freeze off

# fullscreen is not bypassed until its animation is over
msg freeze 50
client full 0 0 800 600 0000FF --override
sleep 0.8
grep -q unredirected $O/comp.log && bad "bypassed mid-animation" || ok "no bypass while animating"
msg freeze off
sleep 0.5
msg set open_time 0.2
sleep 2.2
grep -q unredirected $O/comp.log && ok "bypass after the animation" || bad "never bypassed"
tell full quit
sleep 2.5

# --- under the real tiewm: its event order decides open, hide and close ---
TIEWM=${TIEWM:-/usr/bin/tiewm}
if [ -x "$TIEWM" ]; then
  TIEWM_CONFIG=$PWD/$O/tiewm.conf TIEWM_LOG=$PWD/$O/tiewm.log "$TIEWM" >$O/wm.out 2>&1 &
  PIDS+=($!)
  sleep 1.5
  for k in open close show hide; do msg set ${k}_time 0.3; done
  mark=0
  # kinds EXPECTED NAME: the animations logged since the last call
  kinds() {
    sleep 1
    local got=$(tail -n +$((mark+1)) $O/comp.log | sed -n 's/.*animation \([a-z]*\):.*/\1/p' | sort -u | tr '\n' ' ')
    mark=$(wc -l <$O/comp.log)
    [ "$got" = "$1" ] && ok "tiewm $2" || bad "tiewm $2: animations were '$got' want '$1'"
  }
  sleep 0.5; mark=$(wc -l <$O/comp.log)   # only count what the actions below cause
  client app 100 100 200 150 FF00FF
  kinds "open " "new window opens"
  # where did tiewm put the client area?
  find_app() {
    import -window root $O/screen.png
    magick $O/screen.png -fill black +opaque '#FF00FF' -format '%@' info:
  }
  cp $O/screen.png $O/found.png 2>/dev/null
  box=$(find_app); cp $O/screen.png $O/found.png; echo "client area: $box"
  IFS='x+' read AW AH AX AY <<<"$box"
  CX=$((AX+AW/2)) CY=$((AY+AH/2))
  msg set hide_time 3
  msg freeze 1
  tell app iconify
  is $CX $((AY+AH-5)) FF00FF "tiewm minimize keeps the contents, not an empty frame"
  msg set hide_time 0.3
  msg freeze 100
  kinds "hide " "minimize hides"
  msg freeze off
  tell app present
  kinds "show " "restore shows"
  tell wall desktop 1
  kinds "hide " "leaving a workspace hides"
  tell wall desktop 0
  kinds "show " "returning shows"
  msg set close_time 3
  msg freeze 1
  tell app quit
  is $CX $CY FF00FF "tiewm close keeps the contents, not an empty frame"
  msg freeze 100
  kinds "close " "closing closes"
  msg freeze off
  is $CX $CY 000000 "nothing is left behind"
  # an app closing several times in a row, as the race is a matter of timing
  msg set close_time 3
  for i in 1 2 3 4 5; do
    client again$i 100 100 200 150 FF00FF
    sleep 1
    box=$(find_app); IFS='x+' read AW AH AX AY <<<"$box"
    msg freeze 1
    tell again$i quit
    is $((AX+AW/2)) $((AY+AH/2)) FF00FF "close keeps the contents, run $i"
    msg freeze 100
    sleep 0.3
    msg freeze off
  done
else
  echo "skip tiewm checks (not installed)"
fi

grep -q 'window copy.*(ok)' $O/comp.log && ! grep -q 'window copy.*FAILED' $O/comp.log \
  && ok "contents can be copied" || bad "window copy failed"

echo "$((n-fail))/$n passed"
exit $((fail>0))
