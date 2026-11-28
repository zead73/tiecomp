#!/bin/sh
# Spike check: orientation, live update, resize, rotation.
# Runs on a scratch Xvfb server; --live uses the current display (and real GPU).
cd "$(dirname "$0")"
rm -f out/*.ppm out/*.log
XV= SP= CL=
trap 'kill $SP $CL $XV 2>/dev/null' EXIT
if [ "$1" != --live ]; then
  D=${TCDISPLAY:-:77}
  Xvfb $D -screen 0 1280x800x24 >out/xvfb.log 2>&1 &
  XV=$!
  sleep 1
  export DISPLAY=$D
fi
out/tcclient >out/client.log &
CL=$!
sleep 0.5
ID=$(head -1 out/client.log)
fail=0
out/tcspike --id $ID --angle 0 --shot out/flat >out/spike.log 2>&1 &
SP=$!
sleep 1.5

# px FILE X Y -> rrggbb
px() { magick "$1" -format "%[hex:u.p{$2,$3}]" info: 2>/dev/null; }
check() { got=$(px "$1" $2 $3); if [ "$got" = "$4" ]; then echo "ok   $5"; else echo "FAIL $5: got $got want $4"; fail=1; fi; }
shot() { kill -USR1 $SP; sleep 0.7; }

# own window is 800x600, the 300x200 target is centred in it
shot
check out/flat-1.ppm 330 250 FF0000 "top left red"
check out/flat-1.ppm 470 250 00FF00 "top right green"
check out/flat-1.ppm 330 350 0000FF "bottom left blue"
check out/flat-1.ppm 470 350 FFFFFF "bottom right white"
kill -USR1 $CL; sleep 0.5; shot
check out/flat-2.ppm 330 250 FFFF00 "live update"
kill -USR2 $CL; sleep 0.5; shot
check out/flat-3.ppm 210 190 FFFF00 "resize: new size drawn"
check out/flat-3.ppm 590 410 FFFFFF "resize: far corner"
kill $SP; wait $SP

out/tcspike --id $ID --angle 45 --shot out/turned >out/spike45.log 2>&1 &
SP=$!
sleep 1.5; shot
cat out/spike.log
kill $SP; wait $SP
cat out/spike45.log
exit $fail
