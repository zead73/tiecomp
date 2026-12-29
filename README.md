# tiecomp

An X11 compositor written in Free Pascal (FPC 3.2.2, plain Xlib and GLX), with a slider control panel, wobbly windows and a
desktop cube. It takes the place of picom. It is a companion to [tiewm](https://github.com/zead73/tiewm), but runs under
other window managers too, without the two effects that need tiewm's help.

Status (tiecomp 0.7.0): new. In use on the author's desktop on one machine (AMD Radeon RX 7600 XT, one 2560x1440 screen).
Other drivers and several monitors have not been tried on real hardware.

## Features

| Effect | Needs tiewm 0.6.0 or newer |
|---|---|
| Compositing of ARGB and shaped windows, vsync, fullscreen bypass | no |
| Focused / unfocused opacity, dimming, fades | no |
| Open, close, minimize and restore animations | no |
| Shadows, rounded corners, dual kawase background blur | no |
| Per-window rules | no |
| Wobbly windows while dragging | **yes** |
| Desktop cube on workspace switch, with a picture behind it if you like | **yes** |

All values are adjusted live with sliders in the panel, or from a shell.

## Install

Download the package for your distribution from the [Releases page](https://github.com/zead73/tiecomp/releases), then:

| Distribution | Install |
|---|---|
| Debian 12+ / Ubuntu (amd64) | `sudo apt install ./tiecomp_0.7.0_amd64.deb` |
| Fedora, RHEL / AlmaLinux / Rocky 9+ (x86_64) | `sudo dnf install ./tiecomp-0.7.0-1.el9.x86_64.rpm` |
| Arch Linux (x86_64) | `sudo pacman -U tiecomp-0.7.0-1-x86_64.pkg.tar.zst` |

On RHEL, AlmaLinux and Rocky, enable EPEL first (`sudo dnf install epel-release`): the panel needs `qt5pas` from it.

The packages install `tiecomp`, `tcpanel` (also in the menu as "tiecomp settings") and `tiecomp-session`. Nothing starts by
itself: stop your current compositor, then run `tiecomp-session`, which logs to `~/.local/state/tiecomp/tiecomp.log`. To keep it,
add `tiecomp-session` to your session's autostart and disable the other compositor. For example rules:

```
mkdir -p ~/.config/tiecomp && cp /usr/share/doc/tiecomp/rules.conf.example ~/.config/tiecomp/rules.conf
```

## Requirements

- An X server with the Composite, Damage, Shape and XFixes extensions.
- OpenGL 3.3 with `GLX_EXT_texture_from_pixmap`.
- To build: FPC 3.2.2 or 3.2.4, the X11 and GL development libraries, and Lazarus with the Qt5 widgetset and `qt5pas` for the panel.
  On Arch: `fpc lazarus-qt5 qt5pas libxcomposite libxdamage libxfixes libxext mesa`.

## Build and run from source

```
./build.sh
```

This puts `tiecomp` and the panel, `tcpanel`, in `out/`. Only one compositor can run at a time, so stop picom (or whichever
you use) first, then:

```
out/tiecomp
```

```
out/tcpanel
```

To start your own build with your session, run `tools-session/deploy.sh`. It copies both programs and the `tiecomp-session` wrapper to
`~/.local/bin`, adds an example `rules.conf` if you have none, and restarts a running tiecomp, putting the old build back if
the new one does not come up. Then point your session's autostart at `~/.local/bin/tiecomp-session` and disable your other
compositor. The wrapper logs to `~/.local/state/tiecomp/tiecomp.log`.

## Configuration

- **Settings** live in `~/.config/tiecomp/tiecomp.conf`, written by the panel's Save button.
- **Rules** live in `~/.config/tiecomp/rules.conf`, which is only ever read. See [rules.conf.example](rules.conf.example).
- **From a shell**, while it is running:

```
tiecomp --msg list
tiecomp --msg set inactive_opacity 0.8
tiecomp --msg save
tiecomp --msg reload
```

Set `cube_time`, `wobble` or `blur_strength` to 0 to turn that effect off.

`cube_image` names a picture to show behind the turning cube: PNG, JPEG or BMP, scaled to fill the screen with the
overhang cut off. Choose it with "Browse..." at the bottom of the panel, or give a full path; with no path it is cleared:

```
tiecomp --msg set cube_image ~/Pictures/stars.jpg
tiecomp --msg set cube_image
```

## Testing

The scripts in `tests/` run on private Xvfb or Xephyr displays. Several expect a [tiewm](https://github.com/zead73/tiewm)
checkout beside this one (`../tiewm`) with its tools built, and use ImageMagick, `wmctrl`, `xprop` and, for the comparisons,
picom. `tests/trial.sh` is the exception: it swaps a running picom for tiecomp on your real display for 30 seconds.

## Known limits

- Shadows are always black, and a shaped window's shadow follows its rectangle.
- With several monitors, one cube spans them all.
- Keyboard moves and resizing do not wobble.
- Every change redraws the whole screen.

[PLAN.md](PLAN.md) records the design and what each phase did and did not verify.

## Credits

The look and behaviour were matched against [picom](https://github.com/yshui/picom) 13 (MPL-2.0 and MIT). The window
animations follow picom's presets, and the blur level table and sample pattern are picom's.

## License

MIT, see [LICENSE](LICENSE).
