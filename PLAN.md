# tiecomp (working name): plan

An X11 compositor in Free Pascal with a slider control panel, wobbly windows and a desktop cube.
Status 2026-11-27: phases 0 (`spike/`) and 1 (`src/`) done. Phase 1 also ran on the real display (30 s trial).

## Decided

- Separate program from tiewm; tiewm sends it hints.

## Proposed (not yet confirmed)

- Name `tiecomp`.
- FPC 3.2.2, plain Xlib + GLX. Control panel in Lazarus (`lazbuild --ws=qt5`).
- picom stays the daily compositor until tiecomp covers the current picom config.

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

| Message | Data | Sent from |
|---|---|---|
| move begin | frame, grab point | `BeginDrag` (move only), keyboard move |
| move end | frame | `EndDrag`, end of keyboard move |
| desktop switch | from, to | `SwitchDesktop`, before it changes anything |

Window positions during a move come from ordinary `ConfigureNotify` events.

### Off-desktop windows (needed for the cube)

Today `ApplyVisibility` (`twwm.pas`) unmaps frames on other desktops, so they have no pixmap.
While tiecomp runs:

- keep those frames mapped, with an empty XShape input region so they cannot be clicked;
- tiecomp does not draw them except on a cube face (it compares `_NET_WM_DESKTOP` to the current one);
- if tiecomp exits or crashes, redirection ends and every mapped window would appear at once, so
  tiewm must watch the selection (XFixes) and unmap them again, restoring input shapes.

To check: focus cycling, focus-follows and the panel's pager with mapped off-desktop windows.
Minimized windows stay unmapped.

## Control socket

Unix socket `$XDG_RUNTIME_DIR/tiecomp.sock`, line based: `list`, `get`, `set`, `save`, `reload`.
`list` returns each setting's type, range and default, so the panel builds its sliders from it and a
new effect needs no panel change. Settings persist in `~/.config/tiecomp/tiecomp.conf`.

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
- Not done: `_NET_WM_WINDOW_OPACITY`; bypass only when one window covers all monitors together.
- No buffer-age or partial repaint: every change redraws the whole screen.

## Safety and testing

- Develop nested in Xephyr and test on Xvfb; texture_from_pixmap works on both (software GL).
- A hung compositor can leave the screen frozen. Before running on the real display: a shortcut that
  runs `pkill -9 tiecomp` from outside the process, plus an internal frame watchdog.
- Scenario checks that compare screenshots, in the style of tiewm's.

## Open questions

- Cube with two monitors: one cube per screen, or one across both?
- Number of desktops the cube should assume (it needs at least 3 to look like one; 4 is natural).
