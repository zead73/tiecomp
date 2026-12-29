#!/bin/bash
# The desktop cube on a private Xvfb with the real tiewm, and what happens in
# every pairing of old and new window manager and compositor. Processes are
# signalled by PID only.
#   TIEWM_NEW  tiewm that keeps workspaces mapped (default ../tiewm/tiewm)
#   TIEWM_OLD  one that does not (default /usr/bin/tiewm)
#   COMP_OLD   a tiecomp without the cube (default out/old/tiecomp)
cd "$(dirname "$0")/.." || exit 1
D=${TCTEST_DISPLAY:-:93}
HERE=$PWD
O=$HERE/out/cube
TIEWM_NEW=${TIEWM_NEW:-$HERE/../tiewm/tiewm}
TIEWM_OLD=${TIEWM_OLD:-/usr/bin/tiewm}
COMP_OLD=${COMP_OLD:-$HERE/out/old/tiecomp}
XG=$HERE/../tiewm/tools/xgeom
rm -rf out/cube; mkdir -p $O/cfg
tests/oldbuild.sh
[ -e /tmp/.X11-unix/X${D#:} ] && { echo "display $D is in use"; exit 1; }
PIDS=()
cleanup() { for p in "${PIDS[@]}"; do kill $p 2>/dev/null; done; wait 2>/dev/null; }
trap cleanup EXIT
Xvfb $D -screen 0 800x600x24 >$O/xvfb.log 2>&1 &
PIDS+=($!)
export DISPLAY=$D TIECOMP_SOCKET=$O/ctl.sock TIECOMP_CONFIG=$O/cfg/tiecomp.conf TIECOMP_DEBUG=1
export TIEWM_CONFIG=$O/none.conf
sleep 1
fail=0 n=0
ok() { n=$((n+1)); echo "ok   $1"; }
bad() { n=$((n+1)); fail=$((fail+1)); echo "FAIL $1"; }
msg() { out/tiecomp --msg "$@" >/dev/null || bad "command $*"; }
px() { import -window root $O/screen.png; local c=$(magick $O/screen.png -format "%[hex:u.p{$1,$2}]" info:); echo ${c:0:6}; }
# is X Y RRGGBB NAME
is() {
  sleep 0.4
  local got=$(px $1 $2) i d
  for i in 0 2 4; do
    d=$(( 16#${got:$i:2} - 16#${3:$i:2} ))
    if (( d > 4 || d < -4 )); then bad "$4: got $got want $3"; return; fi
  done
  ok "$4"
}
declare -A IN ID
client() {
  local name=$1; shift
  rm -f $O/$name.in; mkfifo $O/$name.in
  out/tctest "$@" <$O/$name.in >$O/$name.log &
  PIDS+=($!)
  local fd
  exec {fd}>$O/$name.in
  IN[$name]=$fd
  sleep 0.7
  ID[$name]=$(head -1 $O/$name.log)
}
tell() { local name=$1; shift; echo "$*" >&${IN[$name]}; }
desk() { wmctrl -s $1; sleep 0.5; }
keeps() { xprop -root _TIEWM_KEEPS_MAPPED | grep -q CARDINAL; }
# is the frame around client NAME mapped?
up() { $XG | awk -v id="$(printf '0x%X' ${ID[$1]})" '/^win=/{v=$0} /^  win=/{ if ($1=="win="id) print v }' | sed -n 's/.*viewable=\([01]\).*/\1/p'; }
settings() {   # cube_time
  { printf '%s_time = 0\n' fade open close show hide
    printf '%s = 0\n' wobble inactive_dim corner_radius shadow_radius blur_strength cube_zoom
    echo "cube_time = $1"; } >$TIECOMP_CONFIG
}
start_wm() { "$1" >$O/wm-$2.log 2>&1 & WM=$!; PIDS+=($WM); sleep 1.2; }
start_comp() { "$1" >$O/comp-$2.log 2>&1 & TC=$!; PIDS+=($TC); sleep 1.2; }
stop() { kill $1 2>/dev/null; wait $1 2>/dev/null; sleep 0.5; }
# four windows in the same place, one per workspace
windows() {
  client wall 780 580 10 10 000000 --override
  tell wall wallpaper 000000
  desk 0; client red 100 150 600 300 FF0000
  desk 1; client green 100 150 600 300 00FF00
  desk 3; client blue 100 150 600 300 0000FF
  desk 0
}
close_windows() { for w in red green blue wall; do tell $w quit; done; sleep 0.5; }

echo "== new tiewm, new tiecomp"
settings 3
start_wm $TIEWM_NEW new
start_comp $HERE/out/tiecomp nn
windows
keeps && ok "tiewm keeps workspaces mapped when asked" || bad "not keeping"
[ "$(up green)" = 1 ] && ok "a window on another workspace is mapped" || bad "green unmapped"
sleep 3.2   # let the turns made while placing the windows finish
is 400 300 FF0000 "but only this workspace is drawn"
msg freeze 0
wmctrl -s 1
is 200 300 FF0000 "turn at 0%: the old side faces us exactly (left)"
is 600 300 FF0000 "turn at 0%: (right)"
msg freeze 50
is 200 300 D20000 "half way to the next: old side turned away on the left, shaded"
is 600 300 00D200 "half way: new side coming in on the right"
# the cube's corner points at us: the sides recede, the corner comes forward
is 3 3 0D0F17 "half way: background beyond the far edge"
msg freeze 100
is 400 300 00FF00 "turn done: the new workspace, flat"
msg freeze 100; msg freeze off

# a picture behind the cube. Red over blue shows which way up it is; the name
# has spaces and no ending, so only the contents say what it is
desk 0; sleep 3.2
magick -size 800x300 xc:'#A01010' -size 800x300 xc:'#1010A0' -append "png:$O/two tone picture"
magick -size 200x200 xc:'#108010' "jpg:$O/green.jpg"
magick -size 800x600 xc:none "png:$O/clear.png"
echo "not a picture" >$O/broken.png
msg set cube_image "$O/two tone picture"
[ "$(out/tiecomp --msg get cube_image | head -1)" = "value $O/two tone picture" ] && ok "a path with spaces is kept whole" || bad "path: $(out/tiecomp --msg get cube_image)"
out/tiecomp --msg list | grep -q "^setting cube_image path .*$(printf '\t')$O/two tone picture$" && ok "and listed for the panel" || bad "not listed"
msg freeze 50
wmctrl -s 1
is 3 3 A01010 "the picture shows beyond the cube, top"
is 3 596 1010A0 "and the right way up, bottom"
is 200 300 D20000 "the cube is drawn over it"
for f in "$O/broken.png" "$O/nothing.png" "relative.png" "$O"; do
  out/tiecomp --msg set cube_image "$f" | grep -q '^err ' && ok "refused: ${f#$O/}" || bad "accepted $f"
done
is 3 3 A01010 "a refused picture leaves the old one"
msg set cube_image $O/green.jpg
is 3 3 108010 "a JPEG, stretched over the screen from a smaller one"
is 797 596 108010 "to the far corner"
msg set cube_image $O/clear.png
is 3 3 0D0F17 "a transparent picture shows the plain colour"
msg set cube_image "$O/two tone picture"
msg save
grep -qx "cube_image = $O/two tone picture" $TIECOMP_CONFIG && ok "saved" || bad "not saved: $(cat $TIECOMP_CONFIG)"
msg set cube_image
is 3 3 0D0F17 "cleared: the plain colour again"
msg reload
msg set cube_time 3
is 3 3 A01010 "reload brings the saved one back"
sed -i "s|^cube_image = .*|cube_image = $O/broken.png|" $TIECOMP_CONFIG
msg reload; msg set cube_time 3
is 3 3 0D0F17 "a bad picture in the config file: the plain colour"
out/tiecomp --msg get cube_image | grep -q "broken.png" && ok "and stays named, so save does not drop it" || bad "dropped"
msg set cube_image
msg freeze 100; msg freeze off
desk 0; sleep 3.2
msg freeze 50
wmctrl -s 3
is 200 300 0000D2 "first to last goes the short way: new side from the left"
is 600 300 D20000 "short way: old side on the right"
msg freeze 100; msg freeze off
is 400 300 0000FF "arrived on the last workspace"
desk 0; sleep 3.2
mark=$(wc -l <$O/comp-nn.log)
msg set cube_time 0.3
desk 1; sleep 1
tail -n +$((mark+1)) $O/comp-nn.log | grep -q 'cube: [0-9]* frames' && ok "the turn ends by itself" || bad "no end of turn"
tail -n +$((mark+1)) $O/comp-nn.log | grep -qE 'animation (hide|show)' && bad "windows slid as well as the cube" || ok "no slide animations with the cube"
is 400 300 00FF00 "and shows the new workspace"
desk 0; sleep 0.6

# a window on another workspace must not count as fullscreen here
n0=$(grep -c unredirected $O/comp-nn.log)
desk 1; client full 0 0 800 600 808080; wmctrl -i -r ${ID[full]} -b add,fullscreen; sleep 0.8; desk 0; sleep 1
is 400 300 FF0000 "a fullscreen window elsewhere does not take over the screen"
tell full quit; sleep 0.5

# an always-on-top window elsewhere must not show through the bypass
desk 1; client onabove 100 150 600 300 FFFF00; wmctrl -i -r ${ID[onabove]} -b add,above; sleep 0.5; desk 0; sleep 0.6
client full2 0 0 800 600 808080; wmctrl -i -r ${ID[full2]} -b add,fullscreen; sleep 2
is 400 300 808080 "fullscreen: another workspace's on-top window does not show through"
grep -c . $O/comp-nn.log >/dev/null; tail -3 $O/comp-nn.log | grep -q unredirected && ok "and the bypass still happens" || bad "no bypass: $(tail -2 $O/comp-nn.log)"
tell full2 quit; tell onabove quit; sleep 0.8

# moving windows between workspaces, as the window menu does
msg set cube_time 3
mark=$(wc -l <$O/comp-nn.log)
wmctrl -i -r ${ID[red]} -t 1; sleep 0.8
is 400 300 000000 "a window moved away is no longer drawn"
wmctrl -i -r ${ID[red]} -t 0; sleep 0.8
is 400 300 FF0000 "moved back, it is"
tail -n +$((mark+1)) $O/comp-nn.log | grep -q 'cube:' && bad "moving a window turned the cube" || ok "moving a window turns no cube"
msg set cube_time 0.3
wmctrl -i -r ${ID[red]} -b add,sticky; sleep 0.5; desk 2; sleep 1.2
is 400 300 FF0000 "a window on every workspace stays on screen"
wmctrl -i -r ${ID[red]} -b remove,sticky; sleep 0.3; wmctrl -i -r ${ID[red]} -t 0; desk 0; sleep 1.2

# cube off: back to plain unmapping, with the slides
msg set cube_time 0; sleep 0.5
! keeps && [ "$(up green)" = 0 ] && ok "cube off: other workspaces are unmapped again" || bad "still keeping"
msg set cube_time 0.3; sleep 0.5
keeps && [ "$(up green)" = 1 ] && ok "cube on again: mapped again" || bad "not keeping again"

# the compositor is killed outright
kill -9 $TC; wait $TC 2>/dev/null; sleep 0.8
! keeps && [ "$(up green)" = 0 ] && [ "$(up blue)" = 0 ] && ok "kill -9: other workspaces are unmapped" || bad "left mapped after kill -9"
is 400 300 FF0000 "kill -9: only this workspace shows"

# and asked to stop
start_comp $HERE/out/tiecomp nn2
keeps && ok "a compositor started later is obeyed" || bad "restart"
stop $TC
! keeps && [ "$(up green)" = 0 ] && ok "clean exit: unmapped again" || bad "left mapped after exit"
close_windows
stop $WM

echo "== compositor first, window manager second (as a login may order them)"
settings 3
start_comp $HERE/out/tiecomp first
start_wm $TIEWM_NEW first
windows
keeps && ok "the window manager arriving later keeps them mapped" || bad "not keeping"
sleep 3.2
is 400 300 FF0000 "only this workspace is drawn"
msg freeze 50
wmctrl -s 1
is 200 300 D20000 "turns: old side"
is 600 300 00D200 "turns: new side"
msg freeze 100; msg freeze off
close_windows; stop $TC; stop $WM

echo "== new tiewm, old tiecomp"
if [ -x $COMP_OLD ]; then
  start_wm $TIEWM_NEW new2
  start_comp $COMP_OLD old
  windows
  ! keeps && [ "$(up green)" = 0 ] && ok "old compositor: nothing is kept mapped" || bad "kept mapped for an old compositor"
  is 400 300 FF0000 "shows only this workspace"
  desk 1; sleep 1
  is 400 300 00FF00 "and switches as before"
  close_windows; stop $TC; stop $WM
else
  echo "skip: no $COMP_OLD"
fi

echo "== old tiewm, new tiecomp"
if [ -x $TIEWM_OLD ] && ! grep -qa _TIEWM_KEEPS_MAPPED $TIEWM_OLD; then
  settings 0.3
  start_wm $TIEWM_OLD old
  start_comp $HERE/out/tiecomp on
  windows
  ! keeps && [ "$(up green)" = 0 ] && ok "old tiewm: as today" || bad "old tiewm"
  mark=$(wc -l <$O/comp-on.log)
  desk 1; sleep 1.2
  is 400 300 00FF00 "switches"
  tail -n +$((mark+1)) $O/comp-on.log | grep -q 'cube:' && bad "turned a cube without its window manager's help" || ok "no cube"
  close_windows; stop $TC; stop $WM
else
  echo "skip: $TIEWM_OLD is missing or already keeps workspaces mapped"
fi

grep -h 'X error' $O/comp-*.log | grep -vE 'X error (3|4|8|9|1[2-9][0-9]):' | grep -q . && bad "unexpected X errors" || ok "no unexpected X errors"
echo "$((n-fail))/$n passed"
exit $((fail>0))
