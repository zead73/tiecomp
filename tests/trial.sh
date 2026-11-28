#!/bin/bash
# Timed trial on the REAL display: stops picom, runs tiecomp for 30 seconds
# (TRIAL_SECS=N for longer, e.g. to try the panel, out/tcpanel, meanwhile),
# restarts picom exactly as it was. tiecomp is SIGKILLed when the time is up,
# so a hang cannot keep the screen. The screenshot stays in out/trial/.
set -u
cd "$(dirname "$0")/.." || exit 1
export DISPLAY="${TRIAL_DISPLAY:-:0}"
O=out/trial; SECS=${TRIAL_SECS:-30}
mkdir -p $O
[ -x out/tiecomp ] || { echo "run ./build.sh first"; exit 1; }
PID=$(pgrep -x picom) || { echo "picom is not running"; exit 1; }
[ "$(echo "$PID" | wc -l)" = 1 ] || { echo "several picom processes: $PID"; exit 1; }
mapfile -d '' CMD </proc/$PID/cmdline
echo "picom $PID: ${CMD[*]}"
restore() {
  pgrep -x picom >/dev/null && return
  setsid "${CMD[@]}" >$O/picom.log 2>&1 </dev/null &
  sleep 2
  pgrep -x picom >/dev/null && echo "picom is back" || echo "PICOM DID NOT RESTART: run ${CMD[*]}"
}
trap restore EXIT
trap 'exit 1' INT TERM HUP
kill $PID
for i in $(seq 50); do kill -0 $PID 2>/dev/null || break; sleep 0.1; done
kill -0 $PID 2>/dev/null && { echo "picom did not exit"; exit 1; }
TIECOMP_DEBUG=1 setsid timeout -s KILL $SECS out/tiecomp >$O/tiecomp.log 2>&1 &
TC=$!
sleep 10
import -window root $O/screen.png
C=$(pgrep -x tiecomp) && ps -o rss=,pcpu=,time= -p $C | tee $O/usage.txt
wait $TC
echo "tiecomp ended with status $? (137 = stopped by the timer, as intended)"
grep -E 'renderer|running|redirected|window copy' $O/tiecomp.log
# at 60 Hz with vsync a 0.2 s animation is about 12 frames; far more means no vsync
grep 'animation ' $O/tiecomp.log | tail -12
echo "unexpected X errors:"
grep 'X error' $O/tiecomp.log | grep -vE 'X error (3|4|8|9|1[2-9][0-9]):'
