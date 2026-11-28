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
# never the user's own config or socket
export TIECOMP_SOCKET=$PWD/$O/ctl.sock TIECOMP_CONFIG=$PWD/$O/cfg/tiecomp.conf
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
# the earlier checks look at exact pixels, so every effect is switched off
mkdir -p $O/cfg
printf '%s_time = 0\n' fade open close show hide >$TIECOMP_CONFIG
echo 'wobble = 0' >>$TIECOMP_CONFIG
printf '%s = 0\n' inactive_dim corner_radius shadow_radius blur_strength cube_time >>$TIECOMP_CONFIG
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

# --- control socket and focus opacity ---
msg() { out/tiecomp --msg "$@" 2>&1; }
# reply NAME EXPECTED_SUBSTRING command...
reply() {
  local name=$1 want=$2; shift 2
  local got=$(msg "$@")
  [[ "$got" == *"$want"* ]] && ok "$name" || bad "$name: got '$got'"
}
reply "list names the settings" "setting inactive_opacity float 0.1 1 0.01 1 1 " list
reply "get" "value 1" get inactive_opacity
reply "unknown setting is refused" "err unknown setting" set nonsense 1
reply "non-number is refused" "err not a number" set inactive_opacity abc
reply "NaN is refused" "err" set inactive_opacity nan
reply "out of range is refused" "err inactive_opacity must be" set inactive_opacity 0
reply "unknown command is refused" "err commands:" frobnicate
printf 'set inactive_op' | socat - UNIX-CONNECT:$TIECOMP_SOCKET >/dev/null
head -c 5000 /dev/zero | tr '\0' x | socat - UNIX-CONNECT:$TIECOMP_SOCKET >/dev/null 2>&1
for i in $(seq 20); do echo list | socat -u - UNIX-CONNECT:$TIECOMP_SOCKET 2>/dev/null; done
reply "survives half lines, long lines and early hangups" "value 1" get inactive_opacity
perms=$(stat -c %a $TIECOMP_SOCKET); [ "$perms" = 600 ] && ok "socket is owner only" || bad "socket mode $perms"

tell red wallpaper 000000
for w in a:50:--managed b:200:--managed dock:350:dock panelless:500:--override; do
  IFS=: read -r name x kind <<<"$w"
  case $kind in
    dock) client $name $x 300 100 80 FF0000 --managed --type dock ;;
    *) client $name $x 300 100 80 FF0000 $kind ;;
  esac
done
client glass2 50 400 100 80 FF0000 --alpha 80 --managed
tell a activate
is 100 340 FF0000 "defaults leave windows opaque"
reply "set" ok set inactive_opacity 0.5
is 250 340 800000 "slider value applies to unfocused window"
is 100 340 FF0000 "focused window stays opaque"
is 400 340 FF0000 "dock is not faded"
is 550 340 800000 "override-redirect window is faded, as picom does"
is 100 440 400000 "opacity multiplies ARGB"
tell b activate
is 250 340 FF0000 "focus change repaints: newly focused"
is 100 340 800000 "focus change repaints: newly unfocused"
reply "set active" ok set active_opacity 0.75
is 250 340 BF0000 "active opacity"
tell b deactivate
is 250 340 800000 "nothing focused: all inactive"

# an unfocused fullscreen window must stay composited while it is see-through
client full2 0 0 800 600 0000FF --managed
sleep 0.6
is 400 200 000080 "see-through fullscreen window is not unredirected"
tell full2 activate
reply "opaque again" ok set active_opacity 1
sleep 0.6
is 400 200 0000FF "opaque fullscreen window"
tail -1 $O/comp.log | grep -q unredirected && ok "and is unredirected" || bad "bypass after opacity 1"
reply "see-through while bypassed" ok set active_opacity 0.5
is 400 200 000080 "redirects again to apply it"
tell full2 quit
reply "restore" ok set active_opacity 1

# save, reload, bad lines
reply "save" ok save
grep -q '^inactive_opacity = 0.5$' $TIECOMP_CONFIG && ok "saved to the config file" || bad "config contents"
reply "change without saving" ok set inactive_opacity 0.9
reply "reload" ok reload
reply "reload restores the saved value" "value 0.5" get inactive_opacity

# window types, as picom reads them
# (X reuses ids, so a closed window left in _NET_ACTIVE_WINDOW could name a new one)
tell a deactivate
K=_KDE_NET_WM_WINDOW_TYPE_OVERRIDE N=_NET_WM_WINDOW_TYPE
client k_normal 200 450 60 60 FF0000 --managed --types $K,${N}_NORMAL
client k_dock 270 450 60 60 FF0000 --managed --types $K,${N}_DOCK
client trans 340 450 60 60 FF0000 --managed --transient
client or_trans 410 450 60 60 FF0000 --override --transient
is 230 480 800000 "private type before normal: faded"
is 300 480 FF0000 "private type before dock: opaque"
is 370 480 FF0000 "untyped transient is a dialog: opaque"
is 440 480 800000 "override-redirect transient: faded"
for w in k_normal k_dock trans or_trans; do tell $w quit; done

# a window's own _NET_WM_WINDOW_OPACITY, as tray icon holders use it
client holder 650 300 60 60 FF0000 --override --opacity 0
is 680 330 000000 "a window that is fully transparent is not seen"
tell holder opacity 50
is 680 330 800000 "a change of its opacity is followed"
tell a activate
reply "own opacity beats the focus setting" ok set inactive_opacity 0.2
is 680 330 800000 "own opacity beats the focus setting, on screen"
tell holder opacity -1
is 680 330 330000 "without the property the focus setting applies again"
tell holder quit
reply "restore for the panel" ok set inactive_opacity 1
tell a deactivate

# the panel: moving a real slider must change the screen
reply "reset" ok set inactive_opacity 1
# a private runtime folder keeps its D-Bus services away from the live session's
mkdir -m 700 $O/run
env -u QT_QPA_PLATFORMTHEME -u WAYLAND_DISPLAY QT_QPA_PLATFORM=xcb XDG_CONFIG_HOME=$PWD/$O/qtcfg \
  XDG_RUNTIME_DIR=$PWD/$O/run QT_NO_XDG_DESKTOP_PORTAL=1 \
  dbus-run-session -- out/tcpanel >$O/panel.log 2>&1 &
PANEL=$!
PIDS+=($PANEL)
sleep 3
import -window root $O/panel.png
# the second slider of a 520x522 window centred on 800x600
tell red click 360 143
sleep 0.3
tell red key Home
sleep 0.3
reply "panel slider to minimum" "value 0.1" get inactive_opacity
is 100 340 1A0000 "and the screen follows"   # a window the panel does not cover
tell red key End
sleep 0.3
reply "panel slider to maximum" "value 1" get inactive_opacity
tell red key Left
sleep 0.3
reply "one step on the slider" "value 0.99" get inactive_opacity
reply "value set from outside" ok set inactive_opacity 0.5
sleep 1.5
import -window root $O/panel2.png
tell red click 195 511     # Save
sleep 0.5
grep -q '^inactive_opacity = 0.5$' $TIECOMP_CONFIG 2>/dev/null && ok "panel Save writes the config" || bad "panel Save"
pkill -P $PANEL 2>/dev/null; kill $PANEL 2>/dev/null

# a refused second instance must not take the socket away
out/tiecomp >$O/second2.log 2>&1
reply "refused instance leaves the socket alone" "value 0.5" get inactive_opacity

# kill -9: the server must take the screen back
kill -9 $TC; wait $TC 2>/dev/null
sleep 0.3
tell red raise
tell red color FF8000
is 60 60 FF8000 "after kill -9 the screen still works"

printf 'garbage\nactive_opacity = 7\n' >>$TIECOMP_CONFIG
comp again
kill -0 $TC 2>/dev/null && ok "restarts after kill -9" || bad "restart"
reply "stale socket is replaced, saved value loaded" "value 0.5" get inactive_opacity
reply "bad config lines are skipped" "value 1" get active_opacity
kill $TC; wait $TC; rc=$?
[ $rc = 0 ] && ok "clean exit on SIGTERM" || bad "SIGTERM exit status $rc"
[ -e $TIECOMP_SOCKET ] && bad "socket left behind" || ok "socket removed on exit"

# only errors that come from windows vanishing mid-request are expected:
# BadWindow 3, BadPixmap 4, BadMatch 8, BadDrawable 9, extension errors 128+
odd=$(grep -h 'X error' $O/comp.log $O/again.log | grep -vE 'X error (3|4|8|9|1[2-9][0-9]):')
[ -z "$odd" ] && ok "no unexpected X errors" || { bad "unexpected X errors"; echo "$odd" | sort | uniq -c; }

echo "$((n-fail))/$n passed"
exit $((fail>0))
