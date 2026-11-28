#!/bin/bash
# Scenario checks on a private Xvfb (never the current display). Screenshots
# are taken from the root window, so they show what the screen shows.
# Processes are only ever signalled by PID.
cd "$(dirname "$0")/.." || exit 1
D=${TCTEST_DISPLAY:-:88}
O=out/test
rm -rf $O; mkdir -p $O
[ -e /tmp/.X11-unix/X${D#:} ] && { echo "display $D is in use"; exit 1; }
PIDS=()
cleanup() { for p in "${PIDS[@]}"; do kill $p 2>/dev/null; done; wait 2>/dev/null; }
trap cleanup EXIT
Xvfb $D -screen 0 800x600x24 >$O/xvfb.log 2>&1 &
PIDS+=($!)
export DISPLAY=$D
sleep 1
fail=0 n=0
ok() { n=$((n+1)); echo "ok   $1"; }
bad() { n=$((n+1)); fail=$((fail+1)); echo "FAIL $1"; }
settle() { sleep 0.4; }
# is X Y RRGGBB NAME: screen pixel, 3 levels of tolerance per channel
is() {
  settle
  import -window root $O/screen.png
  local got=$(magick $O/screen.png -format "%[hex:u.p{$1,$2}]" info:)
  got=${got:0:6}
  local i d
  for i in 0 2 4; do
    d=$(( 16#${got:$i:2} - 16#${3:$i:2} ))
    if (( d > 3 || d < -3 )); then bad "$4: got $got want $3"; return; fi
  done
  ok "$4"
}
declare -A IN ID
# client NAME args...: starts tctest with a command pipe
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
comp() {
  TIECOMP_DEBUG=1 out/tiecomp >$O/$1.log 2>&1 &
  TC=$!
  PIDS+=($TC)
  sleep 1
}

# one window exists before the compositor starts
client red 50 50 200 150 FF0000
comp comp
kill -0 $TC 2>/dev/null && ok "starts" || bad "starts"
is 100 100 FF0000 "window mapped before start is drawn"

client blue 150 100 200 150 0000FF
is 200 150 0000FF "new window is above"
tell red raise
is 200 150 FF0000 "raise restacks"
tell red lower
is 200 150 0000FF "lower restacks"

tell blue unmap
is 300 220 2E3340 "unmap removes the window"
tell blue map
is 300 220 0000FF "map brings it back"
tell blue move 400 300
is 450 350 0000FF "move: new position"
is 300 220 2E3340 "move: old position cleared"
tell blue resize 300 200
is 690 490 0000FF "resize: new area drawn"
tell blue color 00FF00
is 450 350 00FF00 "content change is redrawn (damage)"

client glass 100 100 100 80 FF0000 --alpha 80
tell blue move 100 100
is 150 140 807F00 "ARGB window blends over the one below"

client cut 500 50 100 100 FFFF00 --shape 40
is 580 130 FFFF00 "shaped window: inside"
is 510 60 2E3340 "shaped window: cut corner not drawn"

client menu 520 450 80 60 FF00FF --override
is 550 480 FF00FF "override-redirect window is drawn"
tell menu quit
is 550 480 2E3340 "destroyed window disappears"

# X borders lie outside the window's width and height, on all four sides
client edge 650 200 60 40 000080 --override --border 4
is 652 202 FFFFFF "border: top left"
is 715 220 FFFFFF "border: right edge"
is 680 245 FFFFFF "border: bottom edge"
is 680 220 000080 "border: contents"
tell edge quit

# the overlay must not take the pointer
tell red click 60 60
settle
grep -q '^click 60 60' $O/red.log && ok "clicks reach windows through the overlay" || bad "click-through"

# a second compositor is refused
out/tiecomp >$O/second.log 2>&1
[ $? != 0 ] && grep -q 'another compositor' $O/second.log && ok "refuses to start twice" || bad "second instance"
kill -0 $TC 2>/dev/null && ok "first instance unaffected" || bad "first instance died"

# wallpaper from _XROOTPMAP_ID; the 64x64 pixmap must tile
tell red wallpaper 204060
is 750 30 204060 "root wallpaper is drawn and tiled"

# fullscreen bypass
client full 0 0 800 600 008080
sleep 0.6
grep -q 'unredirected for a fullscreen' $O/comp.log && ok "fullscreen window is unredirected" || bad "unredirect"
is 400 300 008080 "fullscreen window shows while unredirected"
tell full color 804000
is 400 300 804000 "fullscreen window updates while unredirected"
client tip 10 10 50 50 FFFFFF --override
is 30 30 FFFFFF "window above fullscreen redirects again"
grep -q '^tiecomp: redirected' $O/comp.log && ok "redirect logged" || bad "redirect logged"
is 400 300 804000 "fullscreen still drawn after redirect"
tell tip quit
tell full quit
is 150 140 807F00 "stack is right after fullscreen closes"

# churn: windows that vanish at once must not hurt
for i in $(seq 40); do
  out/tctest $((i*10)) 300 50 50 123456 </dev/null >/dev/null &
done
sleep 1
kill -0 $TC 2>/dev/null && ok "survives short-lived windows" || bad "crashed on short-lived windows"

# kill -9: the server must take the screen back
kill -9 $TC; wait $TC 2>/dev/null
sleep 0.3
tell red raise
tell red color FF8000
is 60 60 FF8000 "after kill -9 the screen still works"

comp again
kill -0 $TC 2>/dev/null && ok "restarts after kill -9" || bad "restart"
kill $TC; wait $TC; rc=$?
[ $rc = 0 ] && ok "clean exit on SIGTERM" || bad "SIGTERM exit status $rc"

# only errors that come from windows vanishing mid-request are expected:
# BadWindow 3, BadPixmap 4, BadMatch 8, BadDrawable 9, extension errors 128+
odd=$(grep -h 'X error' $O/comp.log $O/again.log | grep -vE 'X error (3|4|8|9|1[2-9][0-9]):')
[ -z "$odd" ] && ok "no unexpected X errors" || { bad "unexpected X errors"; echo "$odd" | sort | uniq -c; }

echo "$((n-fail))/$n passed"
exit $((fail>0))
