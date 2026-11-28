#!/bin/bash
# Draws the same set of windows under picom (with the rules of the user's
# config) or under tiecomp, on a private Xvfb, and saves screenshots.
#   tests/scene.sh picom|tiecomp OUTDIR [picom.conf]
cd "$(dirname "$0")/.." || exit 1
who=$1 O=$(mkdir -p "$2" && cd "$2" && pwd) HERE=$PWD
D=:92
[ -e /tmp/.X11-unix/X92 ] && { echo "display $D is in use"; exit 1; }
PIDS=()
cleanup() { for p in "${PIDS[@]}"; do kill $p 2>/dev/null; done; wait 2>/dev/null; }
trap cleanup EXIT
Xvfb $D -screen 0 1000x700x24 >$O/xvfb.log 2>&1 &
PIDS+=($!)
export DISPLAY=$D TIECOMP_SOCKET=$O/ctl.sock TIECOMP_CONFIG=$HERE/tests/picom-like/tiecomp.conf TIECOMP_DEBUG=1
sleep 1
declare -A IN
n=0
client() {
  local name=$1; shift
  n=$((n+1)); local p=$(mktemp -u $O/pipe.XXXXXX)
  mkfifo $p
  $HERE/out/tctest "$@" <$p >$O/$name.log &
  PIDS+=($!)
  local fd
  exec {fd}>$p
  IN[$name]=$fd
  sleep 0.2
}
tell() { local name=$1; shift; echo "$*" >&${IN[$name]}; }
client wall 990 690 5 5 000000 --override
tell wall checker
if [ $who = picom ]; then
  picom --config "$3" --log-file $O/picom.log >$O/comp.log 2>&1 &
else
  $HERE/out/tiecomp >$O/comp.log 2>&1 &
fi
PIDS+=($!)
sleep 1.5
client kitty  40  40 180 130 202020 --managed --class kitty
client other 260  40 180 130 C0C0C0 --managed --class foo
client files 480  40 180 130 404040 --managed --class Pcmanfm-qt
client dock  700  40 180 130 808080 --managed --type dock --class conky-semi
client desk   40 220 180 130 606060 --managed --type desktop --class bar
client menu  260 220 180 130 C0C0C0 --override --type menu
client over  480 220 180 130 C0C0C0 --override
client argb  700 220 180 130 FF0000 --managed --alpha 80 --class baz
client shape  40 400 180 130 C0C0C0 --managed --shape 40 --class qux
client dlg   260 400 180 130 C0C0C0 --managed --type dialog --class dlg
client tip   480 400 180 130 C0C0C0 --override --type tooltip
client dock2 700 400 180 130 C0C0C0 --managed --type dock --class lxqt-panel
shot() { sleep 1.5; import -window root $O/$1.png; }
# repainting after a focus change: picom's xrender and glx may lag one behind
focus() { tell $1 activate; sleep 0.5; tell wall color 000000; sleep 0.3; tell $1 activate; }
focus kitty; shot kittyfocus
focus other; shot otherfocus
client full 0 0 1000 700 303030 --managed --class full
focus full; shot fullfocus
focus other; tell other raise; shot fullbelow
