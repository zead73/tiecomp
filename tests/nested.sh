#!/bin/bash
# tiewm plus real LXQt apps inside Xephyr (a window on the current desktop):
# own X server (:3), own D-Bus session, own copies of the configs. tiecomp is
# started separately, so the session can be compared with and without it.
#   tests/nested.sh start [WxH] | comp | panel | stop | shot [file]
set -u
D=:3
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
N="$ROOT/out/nested"
# the nested compositor and panel never touch the real config or socket
export TIECOMP_SOCKET="$N/ctl.sock" TIECOMP_CONFIG="$N/tiecomp.conf"
TIEWM="${TIEWM:-/usr/bin/tiewm}"
case "${1:-}" in
start)
  [ -e /tmp/.X11-unix/X${D#:} ] && { echo "display $D is in use"; exit 1; }
  SIZE="${2:-1600x900}"
  rm -rf "$N"; mkdir -p "$N/cfg" "$N/cache"
  mkdir -m 700 "$N/run"
  cp -r "$HOME/.config/lxqt" "$N/cfg/lxqt"
  cp "$HOME/.config/tiewm/tiewm.conf" "$N/tiewm.conf" 2>/dev/null
  Xephyr $D -screen "$SIZE" -title "tiewm nested test" -no-host-grab >"$N/xephyr.log" 2>&1 &
  echo $! >"$N/xephyr.pid"; sleep 1.5
  DISPLAY=$D TIEWM_CONFIG="$N/tiewm.conf" TIEWM_LOG="$N/tiewm.log" "$TIEWM" >"$N/wm.log" 2>&1 &
  echo $! >"$N/tiewm.pid"; sleep 1
  ( unset WAYLAND_DISPLAY; export DISPLAY=$D XDG_SESSION_TYPE=x11 XDG_CONFIG_HOME="$N/cfg" XDG_CACHE_HOME="$N/cache" XDG_RUNTIME_DIR="$N/run"
    exec setsid dbus-run-session -- bash -c 'pcmanfm-qt --desktop & lxqt-panel & sleep 2; pcmanfm-qt "$HOME" & qterminal & wait' ) >"$N/apps.log" 2>&1 &
  echo $! >"$N/apps.pid"
  ;;
comp)
  DISPLAY=$D TIECOMP_DEBUG=1 "$ROOT/out/tiecomp" >"$N/tiecomp.log" 2>&1 &
  echo $! >"$N/tiecomp.pid"
  ;;
panel)
  env -u QT_QPA_PLATFORMTHEME -u WAYLAND_DISPLAY DISPLAY=$D XDG_CONFIG_HOME="$N/cfg" XDG_CACHE_HOME="$N/cache" \
    XDG_RUNTIME_DIR="$N/run" setsid dbus-run-session -- "$ROOT/out/tcpanel" >"$N/panel.log" 2>&1 &
  echo $! >"$N/panel.pid"
  ;;
stop)
  for f in panel tiecomp apps tiewm xephyr; do
    if [ -f "$N/$f.pid" ]; then
      P=$(cat "$N/$f.pid"); kill -- -"$P" 2>/dev/null || kill "$P" 2>/dev/null; rm -f "$N/$f.pid"
    fi
  done
  ;;
shot) DISPLAY=$D import -window root "${2:-$N/shot.png}" ;;
*) echo "usage: $0 start [WxH] | comp | panel | stop | shot [file]"; exit 2 ;;
esac
