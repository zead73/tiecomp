#!/bin/bash
# Installs the built tiecomp and panel into ~/.local/bin and, if tiecomp is
# running on this display, restarts it with the same environment and slider
# values. Adds the example rules if you have none; never changes your settings.
# If the new build does not come up cleanly, the previous one is put back; it
# is also kept as ~/.local/bin/tiecomp.prev.
cd "$(dirname "$0")/.." || exit 1
BIN="$HOME/.local/bin"
CONF="${XDG_CONFIG_HOME:-$HOME/.config}/tiecomp"
LOG="$HOME/.local/state/tiecomp/tiecomp.log"
[ -x out/tiecomp ] && [ -x out/tcpanel ] || { echo "run ./build.sh first"; exit 1; }
mkdir -p "$BIN" "$CONF"
OLD=
for p in $(pgrep -x tiecomp); do
  [[ "$(readlink /proc/$p/exe)" == "$BIN/tiecomp"* ]] || continue
  tr '\0' '\n' </proc/$p/environ | grep -qx "DISPLAY=${DISPLAY:-:0}\(\.0\)\?" && OLD=$p
done
SAVED=
if [ -n "$OLD" ]; then
  mapfile -d '' SESSION_ENV </proc/$OLD/environ
  # a path setting keeps its file, spaces and all, after a tab
  SAVED=$(env "${SESSION_ENV[@]}" "$BIN/tiecomp" --msg list |
    awk '/^setting/ { print $2, $3 == "path" ? substr($0, index($0, "\t") + 1) : $8 }')
fi
# running the script twice must not lose the last good build
if [ -x "$BIN/tiecomp" ] && ! cmp -s out/tiecomp "$BIN/tiecomp"; then cp -p "$BIN/tiecomp" "$BIN/tiecomp.prev"; fi
install -m755 out/tiecomp out/tcpanel tools-session/tiecomp-session "$BIN/"
if [ ! -e "$CONF/rules.conf" ]; then
  install -m644 rules.conf.example "$CONF/rules.conf"
  echo "added $CONF/rules.conf (your picom rules)"
fi
if [ -z "$OLD" ]; then
  echo "installed; tiecomp is not running here, so it starts at the next login"
  exit 0
fi

run() { env "${SESSION_ENV[@]}" "$BIN/tiecomp" --msg "$@" 2>/dev/null; }
start() { env -i "${SESSION_ENV[@]}" setsid "$BIN/tiecomp-session" </dev/null >/dev/null 2>&1 & }
# answering, and nothing in its log about shaders or failures
healthy() {
  local i
  sleep 1
  for i in $(seq 20); do
    run list >/dev/null && break
    sleep 0.25
  done
  sleep 1
  run list >/dev/null && ! grep -qE 'shader|FAILED' "$LOG"
}
# only settings the build knows are accepted: others keep default or config
restore() { while read -r name value; do [ -n "$name" ] && run set "$name" "$value" >/dev/null; done <<<"$SAVED"; }
gone() { local i; for i in $(seq 50); do kill -0 $1 2>/dev/null || return 0; sleep 0.1; done; return 1; }

kill $OLD
gone $OLD || { kill -KILL $OLD; gone $OLD; }
start
if healthy; then
  restore
  echo "installed and restarted"
  exit 0
fi
echo "the new build did not come up cleanly; its log:"
grep -E 'tiecomp:|^exited' "$LOG" | tail -5
cp "$LOG" "$LOG.failed" 2>/dev/null
for p in $(pgrep -x tiecomp); do
  [[ "$(readlink /proc/$p/exe)" == "$BIN/tiecomp"* ]] && { kill -KILL $p; gone $p; }
done
[ -x "$BIN/tiecomp.prev" ] || { echo "NO PREVIOUS BUILD to go back to"; exit 1; }
install -m755 "$BIN/tiecomp.prev" "$BIN/tiecomp"
start
if healthy; then restore; echo "ROLLED BACK to the previous build, which is running"
else echo "ROLLED BACK, but it is not answering; see $LOG"; fi
exit 1
