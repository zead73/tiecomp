#!/bin/bash
# Timed trial on the REAL display: stops picom, runs tiecomp for 30 seconds
# (TRIAL_SECS=N for longer, e.g. to try the panel, out/tcpanel, meanwhile),
# then restarts picom exactly as it was. tiecomp is SIGKILLed when the time is
# up, so a hang cannot keep the screen. The screenshot stays in out/trial/.
#
# The swap runs in its own session: closing the terminal or pressing Ctrl+C
# only stops the progress display. The trial still ends on time and picom
# still comes back. To end it early, kill the tiecomp it started by PID (not by
# name: the session may be running its own). It needs picom to be the running
# compositor, so it refuses once tiecomp is the session's.
cd "$(dirname "$0")/.." || exit 1
export DISPLAY="${TRIAL_DISPLAY:-:0}"
O="${TRIAL_OUT:-out/trial}"; SECS=${TRIAL_SECS:-30}
mkdir -p "$O"

if [ -z "${TRIAL_DETACHED:-}" ]; then
  : >"$O/trial.log"
  TRIAL_DETACHED=1 setsid bash tests/trial.sh </dev/null >>"$O/trial.log" 2>&1 &
  exec tail -n +1 -f --pid=$! "$O/trial.log"
fi

set -u
trap '' HUP INT PIPE
[ -x out/tiecomp ] || { echo "run ./build.sh first"; exit 1; }
# only the picom of this display
PID=
for p in $(pgrep -x picom); do
  tr '\0' '\n' </proc/$p/environ 2>/dev/null | grep -qx "DISPLAY=$DISPLAY\(\.0\)\?" && PID="$PID $p"
done
set -- $PID
[ $# = 1 ] || { echo "expected one picom on $DISPLAY, found $#:$PID"; exit 1; }
PID=$1
mapfile -d '' CMD </proc/$PID/cmdline
echo "picom $PID: ${CMD[*]}"

TC=
running() { [ -n "$TC" ] && kill -0 $TC 2>/dev/null; }
restore() {
  # picom refuses to start while anything else is compositing
  if running; then
    pkill -KILL -P $TC 2>/dev/null; kill -KILL $TC 2>/dev/null; wait $TC 2>/dev/null
  fi
  local try pid
  for try in 1 2 3; do
    sleep 1
    setsid "${CMD[@]}" >"$O/picom.log" 2>&1 </dev/null &
    sleep 2
    for pid in $(pgrep -x picom); do
      if tr '\0' '\n' </proc/$pid/environ 2>/dev/null | grep -qx "DISPLAY=$DISPLAY\(\.0\)\?"; then
        echo "picom is back"
        return
      fi
    done
    echo "picom did not start (try $try)"
  done
  echo "PICOM DID NOT RESTART: run ${CMD[*]}"
}
trap restore EXIT
trap 'exit 1' TERM
kill $PID
for i in $(seq 50); do kill -0 $PID 2>/dev/null || break; sleep 0.1; done
kill -0 $PID 2>/dev/null && { echo "picom did not exit"; trap - EXIT; exit 1; }
echo "tiecomp for $SECS seconds"
TIECOMP_DEBUG=1 timeout -s KILL $SECS out/tiecomp >"$O/tiecomp.log" 2>&1 &
TC=$!
sleep $((SECS < 20 ? SECS / 2 : 10))
import -window root "$O/screen.png"
C=$(pgrep -P $TC) && ps -o rss=,pcpu=,time= -p $C | tee "$O/usage.txt"
wait $TC
echo "tiecomp ended with status $? (137 = stopped by the timer, as intended)"
grep -E 'renderer|running|redirected|window copy' "$O/tiecomp.log"
# at 60 Hz with vsync a 0.2 s animation is about 12 frames; far more means no vsync
grep 'animation ' "$O/tiecomp.log" | tail -12
echo "unexpected X errors:"
grep 'X error' "$O/tiecomp.log" | grep -vE 'X error (3|4|8|9|1[2-9][0-9]):'
