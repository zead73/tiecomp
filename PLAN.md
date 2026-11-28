# tiecomp: plan

An X11 compositor in Free Pascal with a slider control panel, wobbly windows and a desktop cube.
Status 2026-11-27: phases 0 (`spike/`) and 1 (`src/`) done. Phase 1 also ran on the real display (30 s trial). Phases 2 and 3 done and tried on the real display. Phase 4 done and in use. Phases 5 and 6 done in nested and virtual sessions only.

## Decided

- Separate program from tiewm; tiewm sends it hints.
- Name `tiecomp`. Released as 0.6.0 on 2026-11-28.

## Approach

- FPC 3.2.2, plain Xlib + GLX. Control panel in Lazarus (`lazbuild --ws=qt5`).
- picom stayed the daily compositor until tiecomp covered the author's picom config.

## Programs

| Program | Job |
|---|---|
| `tiecomp` | redirect, render, effects, control socket |
| `tiecomp-panel` | sliders; talks only to the socket |
| tiewm (changed) | sends hints, keeps off-desktop windows available |

## Rendering

Each window is a textured mesh in a 3D scene. Flat compositing is the identity case, wobbly deforms
the mesh (spring grid), the cube is a transform per desktop. Textures come from
`GLX_EXT_texture_from_pixmap` (present on the RX 7600 XT, as are `buffer_age` and `swap_control`).

Hand-written bindings needed: XComposite, XDamage, XPresent if used, texture_from_pixmap.

## tiewm to tiecomp

tiecomp owns `_NET_WM_CM_S0` and also its own selection, `_TIECOMP_S0`. tiewm changes behaviour only
while `_TIECOMP_S0` is owned, so under picom nothing changes.

Client messages to the selection owner:

| Message | Data | Sent from | State |
|---|---|---|---|
| `_TIECOMP_MOVE` | frame, 1 = begin / 0 = end, grab point in the frame | `BeginDrag` (move only), `EndDrag` | done (phase 4) |
| desktop switch | from, to | `SwitchDesktop`, before it changes anything | phase 5 |

Keyboard moves send nothing. Window positions during a move come from ordinary `ConfigureNotify`.

### Other workspaces (the cube)

Negotiated, so that any pairing of old and new programs is safe:

1. tiecomp, once redirected and watching, puts `_TIECOMP_CUBE` = 1 on its selection window (0 when
   `cube_time` is 0) and sends a `_TIECOMP_CUBE` client message to the root.
2. tiewm then keeps the frames of other workspaces mapped, with an empty input shape, and sets
   `_TIEWM_KEEPS_MAPPED` (its check window) on the root.
3. Only while that property names a live window does tiecomp leave out other workspaces' windows
   (by `_NET_WM_DESKTOP` on the client) and turn a cube on a `_NET_CURRENT_DESKTOP` change.
4. tiewm unmaps them again when the value becomes 0 or the selection window is destroyed, which
   covers `kill -9`. tiecomp sends 0 before a clean exit.

Minimized windows stay unmapped.

## Control socket

Unix socket `$XDG_RUNTIME_DIR/tiecomp-<display>.sock` (override: `TIECOMP_SOCKET`), mode 600, one
command per line. Every reply ends in `ok` or `err <why>`. `tiecomp --msg <command>` sends one.

| Command | Reply |
|---|---|
| `list` | one `setting NAME float MIN MAX STEP DEFAULT VALUE DESCRIPTION` line per setting |
| `get NAME` | `value V` |
| `set NAME VALUE` | applies at once |
| `save` | writes `~/.config/tiecomp/tiecomp.conf` (override: `TIECOMP_CONFIG`) |
| `reload` | rereads it; settings not in it go back to their defaults |

A new setting is one entry in `src/tcconf.pas`; the panel builds its slider from `list`.
Only `float` exists so far.

## Animations and fades

picom 13's `appear`, `disappear`, `slide-in` (from above) and `slide-out` (downwards), curves and all,
from its `data/animation_presets.conf`. Slide directions are fixed to the current picom config.
Settings: `fade_time`, `open_time`, `open_scale`, `close_time`, `close_scale`, `show_time`,
`hide_time` (seconds, 0 = off). Defaults follow the current picom config.

Triggers, as picom behaves under tiewm (watched in the nested session):

| Event | Plays |
|---|---|
| window or menu appears | open |
| destroyed, or client withdrawn | close |
| minimize, or leaving a workspace (client still managed) | hide |
| restore, or returning to a workspace | show |
| focus change with a different opacity | fade |

- An unmap is classified 20 ms later, once the window manager has said why.
- tiecomp draws a copy of each window's contents, since unmapping repaints the pixmap.
- On close the server repaints the frame where the client was before tiewm unmaps the frame.
  tiecomp watches the client and stops updating the copy when it leaves. A repaint that lands
  between that event arriving and the copy being taken could still show an empty frame.
- Phase 5 (cube) will need workspace switches to stop playing hide and show.

## Focus opacity

`active_opacity` and `inactive_opacity`, both default 1. Which windows fade follows picom 13 with
no wintypes options (checked against it on Xvfb): the first known type in the list decides.
Normal, utility and untyped windows fade, including override-redirect ones such as tiewm's menus;
an untyped managed transient counts as a dialog. Docks, desktop, menus, dialogs, tooltips,
notifications and splash stay opaque. A see-through fullscreen window is not unredirected.

## Phases

| # | Work | Done when |
|---|---|---|
| 0 | Spike: redirect one window, draw it rotated | live contents update while rotated |
| 1 | Compositing: stacking, ARGB, shape, damage, vsync, fullscreen bypass | a nested session is usable |
| 2 | Control socket and first panel | a slider changes opacity live |
| 3 | Fades; open, close, minimize animations | matches the current picom presets |
| 4 | Wobbly, with tiewm move hints | |
| 5 | Cube, with the tiewm visibility change | |
| 6 | Shadows, corners, dim, opacity rules, dual_kawase blur | current picom config covered |

Phase 6 can move ahead of 4 and 5 if an earlier switch from picom matters more.

## Phase 0 results (2026-11-27)

`spike/build.sh`, then `spike/test.sh` (Xvfb) or `spike/test.sh --live` (current display).

- The seven checks (orientation, live update, resize) pass on Xvfb/llvmpipe and on the RX 7600 XT.
- `glxgears` (GL client) also updates live on the RX 7600 XT (checked by hand, not in `test.sh`),
  including with the mesh held at 45 degrees.
- All seven checks also pass in Xephyr (software GL there: llvmpipe).
- Automatic redirection of a single window works while picom is running.
- `GLX_Y_INVERTED_EXT` comes back as -1 on both drivers' configs: treat any non-zero as inverted.
  Do not switch to `glXQueryDrawable`: it returned 0 although the texture is inverted. The
  orientation checks in `test.sh` guard this.
- FPC must mask FPU exceptions before using Mesa (`SetExceptionMask`).
- Not tested: ARGB (depth 32) windows, shaped windows, a root/overlay redirect, vsync,
  frame cost. The spike rebinds on a 10 ms loop and uses fixed-function GL; the real renderer
  should use shaders.

## Phase 1 results (2026-11-27)

`./build.sh`, `tests/run.sh` (36 checks on Xvfb :88), `tests/nested.sh start|comp|stop` (tiewm and
LXQt apps in Xephyr :3).

- Stacking, map/unmap, move, resize, damage, ARGB, shape, X borders, override-redirect, wallpaper,
  click-through, fullscreen bypass, single-instance and `kill -9` recovery are covered by `run.sh`.
- Nested session, compared by hand with the same screen uncomposited: move, resize, window menu,
  panel menu, tooltip, workspace switch, Alt+Tab list, fullscreen, minimize and restore.
- The server reports an unshaped bordered window's shape rectangle one border short on the right and
  bottom; ask `XShapeQueryExtents` whether it is shaped.
- 5 s `SIGALRM` watchdog is in (the outside kill shortcut is not set up).
- `tests/trial.sh` swaps picom for tiecomp on the real display for 30 s. Run by the user
  2026-11-27: worked. RX 7600 XT, 2560x1440, no X errors, picom restarted; at the 10 s mark about
  158 MB RSS and 0.5 % average CPU.
- Not measured: tearing/vsync and frame cost under load. Not tested: several monitors,
  screen resize, wallpaper changes from a real setter, DPMS or suspend with the watchdog.
- Not done: bypass only when one window covers all monitors together.
- No buffer-age or partial repaint: every change redraws the whole screen.

## Phase 2 results (2026-11-27)

- `tests/run.sh` now has 84 checks, including the protocol, bad input, save/reload, opacity pixels
  and the real panel slider driven by keyboard.
- Nested tiewm session (by hand): dragging a slider applies live; opacity follows focus.
- `panel/` is the Lazarus (qt5) panel, built to `out/tcpanel` by `build.sh`.
- Not done: no menu entry or autostart for either program; 
- Test sessions that start a D-Bus session must use a private `XDG_RUNTIME_DIR`, or their portals
  share the live session's.

## Phase 3 results (2026-11-27)

- `tests/anim.sh` (37 checks, Xvfb :89): curves, each preset's pixels at a held half way point
  (`freeze P`, debug only), fades, no bypass mid-animation, and the real tiewm's open, hide, show,
  workspace and close events. `tests/run.sh` (84) runs with every effect off.
- Nested tiewm with the LXQt apps, by eye: all behave as under picom, contents intact.
- Real display trial (RX 7600 XT, 2560x1440, 2026-11-27): 12-13 frames per 0.2 s animation and 15 per
  0.25 s, so frames are paced at 60 Hz. Copying works for both window depths. Tearing and load
  with video or games are still unmeasured. The copy costs one texture per window.

## trial.sh failure (2026-11-27)

After the phase 3 trial, picom was not running; the script's restart step had not run. Cause not
confirmed (likely the terminal running it was closed). `trial.sh` now does the swap in its own
session, so closing the terminal cannot stop it; `tests/trialtest.sh` checks that on Xvfb.

## Phase 4 results (2026-11-27)

- Wobbly windows: a 4x4 spring grid per window (`src/tcwobble.pas`), bent in the vertex shader with
  Catmull-Rom curves. Settings `wobble` (amount, 0 = off), `wobble_stiffness`, `wobble_friction`.
  Resize, unmap and shade flatten the window. Keyboard moves and resizing do not wobble.
- tiewm side: branch `compositor-hints` in `../tiewm`.
- `tests/wobble.sh` (22 checks, Xvfb :90): held frames via `freeze` and `step`, a real drag with the
  branch tiewm, and tiewm 0.5.1 behaving as before.
- The feel (stiffness, friction) has not been judged by hand, and nothing here has run on the GPU.
- To get it on the real desktop: tiewm must be committed, packaged and reinstalled.

## Installed on the desktop (2026-11-27)

- `~/.local/bin/{tiecomp,tcpanel,tiecomp-session}` (copies; source of the wrapper:
  `tools-session/tiecomp-session`). Menu entry `~/.local/share/applications/tcpanel.desktop`.
- Autostart: `~/.config/autostart/tiecomp.desktop` added; `picom.desktop` has `Hidden=true` (keep the
  file, it also hides `/etc/xdg/autostart/picom.desktop`). Backup: `picom.desktop.bak-20261127`.
- Log: `~/.local/state/tiecomp/tiecomp.log` (debug on for this test period).
- First real-desktop use found 2 of 16 animations skipped: an animation started after the frame's
  clock was read, and the unsigned subtraction wrapped. Fixed in `AnimProgress`, checked in
  `tests/anim.sh`.
- tiewm: the package from branch `compositor-hints` is in `../tiewm/dist`, the released one beside it
  as `*.released`. The user installs with `pacman -U` and logs in again.
- Revert: Session Settings, Autostart: check picom, uncheck tiecomp.
- Updating while tiecomp is the session's: build, copy into `~/.local/bin`, restart it by PID (never
  by name in scripts). `trial.sh` no longer applies, as it expects picom.

`_NET_WM_WINDOW_OPACITY` is honoured on root children (as picom by default; not on clients inside
frames) and replaces the focus settings. Without it, lxqt-panel's 128x128 holder for the
nm-applet tray icon, which sets 0, showed as a square at the top left.

## Phase 6 results (2026-11-27)

Shadows, rounded corners (with picom's edge band from `_NET_FRAME_EXTENTS`), inactive dim, opacity
and exclusion rules, dual kawase blur. Matched to picom 13, not to its documentation:

- shadow offset 0 places the shadow's corner at the window's corner, so it falls down and right;
- every window is rounded except fullscreen ones; every window but the desktop casts a shadow;
- dim = `inactive_dim` x window opacity, for the same kinds that fade;
- an opacity rule applies focused or not; invisible windows get no shadow or blur.

Rules are in `rules.conf` beside the config (`rules.conf.example` mirrors the picom config); `save`
never touches it. Shadow colour is always black. A shaped window's shadow follows its rectangle,
not its shape.

Checks: `tests/look.sh` (12; same scene under picom and tiecomp, at most 29 of 700000 pixels
differ), `tests/nestedlook.sh` (nested tiewm: about 100 of 1440000 differ without a menu open). Not run on the GPU.

## Phase 5 results (2026-11-27)

- Desktop cube: each workspace on the way is drawn into a texture and the textures are the sides of
  a prism with as many sides as workspaces (at least 3). It turns the short way. Docks, the desktop
  and sticky windows appear on every side. Settings `cube_time` (0 = plain switch) and `cube_zoom`.
- With the cube on, switching workspace no longer plays the hide and show slides. With `cube_time`
  0, tiewm unmaps as before and the slides return.
- Windows on other workspaces keep running and drawing while the cube is on.
- No bypass while turning. A switch from an unredirected fullscreen window is instant. A second
  switch mid-turn starts a new turn from the previous target.
- `tests/cube.sh` (39 checks, Xvfb :93): exact frames at 0, 50 and 100 %, moves between workspaces,
  either start order, `kill -9`, clean exit, and old/new pairings of tiewm and tiecomp. tiewm's `wmtest.sh` section 47; 354/354.
- One screen only was tried; with several monitors the cube spans them all.
- Not run on the GPU, and its cost at 2560x1440 is unmeasured.

## Deploying phases 5 and 6

1. `./build.sh && tools-session/deploy.sh`: installs and restarts the session's tiecomp (phase 6
   and the first GPU run of these phases). It rolls back by itself if the new build does not come up,
   and keeps `~/.local/bin/tiecomp.prev`. `tests/deploytest.sh` checks it.
2. Later, for the cube: commit tiewm's branch, run its `packaging/arch/build.sh`, `pacman -U` the
   package, log in again. The tiewm packaged on 2026-11-27 (wobble, no cube) is saved in
   `../tiewm/dist/*.pkg.tar.zst.949908d`, the 0.5.1 release in `*.released`.

Either order is safe (tests/cube.sh); this one changes one thing at a time.

## Safety and testing

- Develop nested in Xephyr and test on Xvfb; texture_from_pixmap works on both (software GL).
- A hung compositor can leave the screen frozen. Before running on the real display: a shortcut that
  runs `pkill -9 tiecomp` from outside the process, plus an internal frame watchdog.
- Scenario checks that compare screenshots, in the style of tiewm's.

## Open questions

- Cube with two monitors: one cube per screen, or one across both?
- Number of desktops the cube should assume (it needs at least 3 to look like one; 4 is natural).
