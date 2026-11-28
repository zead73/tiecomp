#!/bin/bash
# The nested tiewm session drawn by picom and then by tiecomp, with matching
# settings; prints how many pixels differ. Opens a Xephyr window for a minute.
cd "$(dirname "$0")/.." || exit 1
N=$PWD/out/nested; X=$PWD/../tiewm/tools/xdo
tests/nested.sh start >/dev/null && sleep 8 || exit 1
cp tests/picom-like/tiecomp.conf $N/tiecomp.conf; cp tests/picom-like/rules.conf $N/rules.conf
x() { DISPLAY=:3 $X "$@"; }
shots() {   # name
  x move 760 175 click 1; sleep 1.5; tests/nested.sh shot $N/p6-$1.png
  x keydown Alt_L key space keyup Alt_L; sleep 1.5; tests/nested.sh shot $N/p6-$1-menu.png; x key Escape; sleep 0.5
}
x drag 700 222 560 170; sleep 0.5
DISPLAY=:3 picom --config $PWD/tests/picom-like/picom.conf --log-file $N/picom.log >$N/picom.out 2>&1 & PC=$!
sleep 3; shots picom
kill $PC; wait $PC 2>/dev/null; sleep 1
tests/nested.sh comp; sleep 3; shots tc
tests/nested.sh stop
for s in "" -menu; do
  big=$(magick $N/p6-picom$s.png $N/p6-tc$s.png -compose difference -composite -colorspace gray -threshold 4% -format '%[fx:int(mean*w*h)]' info:)
  echo "nested$s: $big of 1440000 pixels differ"
done
magick $N/p6-picom.png $N/p6-tc.png -compose difference -composite -level 0,15% $N/p6-diff.png
