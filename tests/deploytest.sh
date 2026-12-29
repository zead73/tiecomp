#!/bin/bash
# deploy.sh on a private HOME and Xvfb: a good build replaces the old one, a
# broken build is rolled back. The real session is not touched.
cd "$(dirname "$0")/.." || exit 1
OLDBUILD=${COMP_OLD:-out/old/tiecomp}
tests/oldbuild.sh
[ -x $OLDBUILD ] || { echo "skip: no earlier build at $OLDBUILD"; exit 0; }
[ -e /tmp/.X11-unix/X94 ] && { echo "display :94 is in use"; exit 1; }
mkdir -p out; T=$(mktemp -d "$PWD/out/deploytest.XXXXXX")
mkdir -p $T/home/.local/bin $T/run $T/tree/out $T/tree/tools-session; chmod 700 $T/run
cp $OLDBUILD $T/home/.local/bin/tiecomp; cp tools-session/tiecomp-session $T/home/.local/bin/
Xvfb :94 -screen 0 800x600x24 >$T/x.log 2>&1 & XV=$!
E="HOME=$T/home DISPLAY=:94 XDG_RUNTIME_DIR=$T/run XDG_CONFIG_HOME=$T/home/.config"
mine() { for p in $(pgrep -x tiecomp); do [[ "$(readlink /proc/$p/exe)" == $T/home/.local/bin/tiecomp* ]] && echo $p; done; }
cleanup() { for p in $(mine); do kill $p; done; sleep 0.5; kill $XV 2>/dev/null; wait 2>/dev/null; }
trap cleanup EXIT
sleep 1
fail=0
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
tc() { env $E $T/home/.local/bin/tiecomp --msg "$@"; }
env $E setsid $T/home/.local/bin/tiecomp-session </dev/null >/dev/null 2>&1 &
sleep 2
tc set inactive_opacity 0.7 >/dev/null
env $E bash tools-session/deploy.sh >$T/good.log 2>&1 && ok "a good build deploys" || bad "deploy: $(cat $T/good.log)"
cmp -s out/tiecomp $T/home/.local/bin/tiecomp && ok "the new build is installed" || bad "not installed"
cmp -s $OLDBUILD $T/home/.local/bin/tiecomp.prev && ok "the old one is kept" || bad "no .prev"
[ "$(tc get inactive_opacity | head -1)" = "value 0.7" ] && ok "slider values carried over" || bad "value lost"
[ -f $T/home/.config/tiecomp/rules.conf ] && ok "example rules added" || bad "no rules"
# an unsaved picture, spaces in its name, survives a redeploy
magick -size 20x20 xc:red "png:$T/two words.png"
tc set cube_image "$T/two words.png" >/dev/null
env $E bash tools-session/deploy.sh >$T/again.log 2>&1
[ "$(tc get cube_image | head -1)" = "value $T/two words.png" ] && ok "a picture path with spaces is carried over" || bad "picture: $(tc get cube_image | head -1)"
tc set cube_image >/dev/null
# a build that dies at once, from a copy of the tree
cp tools-session/deploy.sh tools-session/tiecomp-session $T/tree/tools-session/
cp rules.conf.example $T/tree/; cp out/tcpanel $T/tree/out/
printf '#!/bin/sh\n[ "$1" = --msg ] && exit 1\necho "tiecomp: shader: broken on purpose" >&2\nexit 1\n' >$T/tree/out/tiecomp; chmod +x $T/tree/out/tiecomp
env $E bash $T/tree/tools-session/deploy.sh >$T/bad.log 2>&1; rc=$?
[ $rc = 1 ] && grep -q 'ROLLED BACK to the previous build, which is running' $T/bad.log && ok "a broken build is rolled back" || bad "rollback: $(cat $T/bad.log)"
cmp -s out/tiecomp $T/home/.local/bin/tiecomp && ok "the build from before is installed again" || bad "wrong binary after rollback"
[ "$(tc get inactive_opacity | head -1)" = "value 0.7" ] && ok "and answers, with the slider values" || bad "not answering"
exit $fail
