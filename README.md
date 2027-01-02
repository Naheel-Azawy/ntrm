# ntrm

A terminal, menus, dialogs, an image viewer and small desktop elements (bars,
docks, launchers), all driven by one line protocol. GTK 4 and VTE, written in
Vala. Version 0.1. It succeeds `gmenu` and `gtrm`.

A plain line written to `ntrm` is an item. A line that starts with `:: ` is a
command.

## Installation

Requirements: valac, a C compiler, GTK 4, VTE (GTK 4), libgee, libX11, libpng, and
webkitgtk-6.0 for the web view. Used when present at build time: gtk4-layer-shell
and wayland-scanner (Wayland). Used at run time: wl-clipboard (`:: clip` of a
script on Wayland).

```sh
make                  # build into build/ (build/ntrm runs from there)
sudo make install     # PREFIX=/usr/local, with the man page and Emacs mode
```

Build options, given to both commands: `WEB=0` (no web view, no webkitgtk),
`GPU=1` (drawn by the GPU, which takes more memory; `GSK_RENDERER=ngl` or `cairo`
in the environment chooses at run time), `LAYER_SHELL=0`, `WAYLAND=0`. For Arch, see `packaging/arch/PKGBUILD`.

```sh
make check            # unit and end-to-end tests (Xvfb, xdotool; tmux optional)
make check-wayland    # the same on a headless sway (sway, wtype)
make fuzz             # parser fuzzing (clang with libFuzzer)
make ASAN=1           # AddressSanitizer build
```

## Usage

```sh
ntrm                                          # a terminal
ntrm -e htop                                  # a terminal running a command
printf 'a\nb\n' | ntrm menu                   # pick a line; it is printed
ls | ntrm menu --multi --prompt=Delete        # Tab marks several
ntrm menu start                               # programs, files, places, power
ntrm ask 'Delete build/?' --ok=Delete && rm -rf build
ntrm show photo.png                           # an image
ntrm show --layout=web report.html            # HTML, without scripts or network
```

In an `ntrm` terminal, and in tmux running in one (`set -g allow-passthrough
on`), menus, dialogs and images appear below the prompt; elsewhere they open a
window.

A script drives its own interface: it prints items and commands, and reads
events.

```sh
#!/usr/bin/env -S ntrm exec sh
echo ':: set prompt=Fruit'
printf '%s\n' Apple Banana Cherry
read -r event n rest           # "accept 1 view=main ..."
read -r value                  # the chosen line
echo "got $value" >&2          # stdout belongs to the protocol
```

[examples/EXAMPLES.md](examples/EXAMPLES.md) has more: shell selectors, bars,
docks, launchers, a file manager, web views, tmux and configuration.

### Emacs

```elisp
(require 'ntrm-mode)
(ntrm-mode 1)
```

Image files open as pictures, and Org, Markdown and similar buffers show the
local images they link to, also in `emacs -nw` inside `ntrm`.

### Appearance

ntrm uses the GTK 4 theme of the system, in its terminal too, and follows it when
it changes. [nthm](https://github.com/Naheel-Azawy/nthm) is a theme made for it:
black, for GTK 2, 3, 4 and Qt. `:: term background=#000000` in
`~/.config/ntrm/init` gives a black terminal under any theme.

## Documentation

- `man ntrm` ([docs/ntrm.1](docs/ntrm.1)): commands, options, protocol, keys,
  configuration, security and known limits.
- [docs/PROTOCOL.md](docs/PROTOCOL.md): the protocol and its design notes.
- [examples/EXAMPLES.md](examples/EXAMPLES.md): examples.

## Maintainer and license

Naheel Azawy. GPL-3.0-or-later.
