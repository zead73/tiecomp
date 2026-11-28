#!/bin/bash
# Checks trial.sh on a private Xvfb with its own picom: the live one, on
# another display, must be left alone. The terminal is "closed" mid-trial.
cd "$(dirname "$0")/.." || exit 1
D=:86; O=$PWD/out/trialtest; rm -rf out/trialtest; mkdir -p $O
[ -e /tmp/.X11-unix/X86 ] && { echo "display $D is in use"; exit 1; }
before=$(pgrep -x picom | tr '\n' ' ')
Xvfb $D -screen 0 800x600x24 >$O/xvfb.log 2>&1 & XV=$!
trap 'kill $(cat $O/pid 2>/dev/null) 2>/dev/null; kill $XV 2>/dev/null' EXIT
sleep 1
printf 'backend = "xrender";\n' >$O/picom.conf
DISPLAY=$D picom --config $O/picom.conf >$O/first.log 2>&1 & first=$!
sleep 1
fail=0
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
mine() { for p in $(pgrep -x picom); do tr '\0' '\n' </proc/$p/environ | grep -qx "DISPLAY=$D" && echo $p; done; }
export TIECOMP_SOCKET=$O/ctl.sock TIECOMP_CONFIG=$O/tiecomp.conf
# run it as a terminal would, then hang up the whole terminal session
TRIAL_DISPLAY=$D TRIAL_OUT=$O TRIAL_SECS=8 setsid bash tests/trial.sh >$O/terminal.log 2>&1 & term=$!
sleep 3
# a tiecomp on this display: the session may have one of its own on another
tc() { for p in $(pgrep -x tiecomp); do tr '\0' '\n' </proc/$p/environ | grep -qx "DISPLAY=$D" && echo $p; done; }
[ -z "$(mine)" ] && [ -n "$(tc)" ] && ok "picom swapped for tiecomp" || bad "swap"
kill -HUP -- -$term; sleep 1
kill -0 $term 2>/dev/null && bad "terminal session still alive" || ok "terminal closed mid-trial"
sleep 9
new=$(mine); echo $new >$O/pid
[ -n "$new" ] && [ "$new" != $first ] && ok "picom came back anyway" || bad "picom did not come back"
grep -q 'status 137' $O/trial.log && ok "tiecomp ended by the timer" || bad "timer"
after=$(pgrep -x picom | grep -vx "$new" | tr '\n' ' ')
[ "$after" = "$before" ] && ok "other picoms untouched" || bad "other picoms: '$before' then '$after'"
cat $O/trial.log
exit $fail
