# ntrm examples

Inside an `ntrm` terminal (and tmux running in one), `menu`, `script`, `exec`,
`show` and `ask` appear below the prompt. Elsewhere they open a window.
See `man ntrm` for the options and the protocol.

- [Quick start](#quick-start)
- [Selectors in the shell](#selectors-in-the-shell)
- [Colors and CSS](#colors-and-css)
- [Dialogs and output in scripts](#dialogs-and-output-in-scripts)
- [A script with its own interface (sh)](#a-script-with-its-own-interface-sh)
- [Other languages](#other-languages)
- [Views and key bindings](#views-and-key-bindings)
- [Desktop elements](#desktop-elements)
- [A file manager](#a-file-manager)
- [One window, several tools](#one-window-several-tools)
- [Web views](#web-views)
- [Output that stays in the scrollback](#output-that-stays-in-the-scrollback)
- [Plotting in IPython with matplotlib](#plotting-in-ipython-with-matplotlib)
- [tmux](#tmux)
- [Configuration](#configuration)
- [Trust](#trust)
- [More scripts](#more-scripts)

## Quick start

```sh
ntrm                                          # terminal
ntrm -e htop                                  # terminal running htop
printf 'hello\nhi\nwelcome\n' | ntrm menu     # pick a line
printf 'Alpha\nBravo\n' | ntrm menu --multi   # pick several
ntrm show photo.jpg                           # look at an image
ntrm ask "Delete build/?" --ok=Delete         # exit status 0 or 1
ntrm script < launcher.nt                     # an interface described in a file
status_loop | ntrm --window --layout=bar      # piped input: script mode
```

`launcher.nt` and `status_loop` stand for a file and a command of your own.

## Selectors in the shell

```sh
cd "$(fd -td | ntrm menu --prompt=cd)"

git branch --format='%(refname:short)' | ntrm menu --prompt=branch | xargs -r git switch

ps -eo pid=,comm= | ntrm menu --multi --prompt=kill | awk '{print $1}' | xargs -r kill

# preview through stpv in a nested terminal, so images show
fd -tf | ntrm menu --multi --preview="stpv {}" --preview-as=term | xargs -r -d '\n' xdg-open

# du prints "size<TAB>path": show both as a table, return the path
du -sh -- * | ntrm menu --fields=tab --layout=table --columns="Size:1:num Path:2" --value=2

ls | ntrm menu --files --thumbs --layout=grid
```

`fd` and `stpv` are separate programs. zsh widgets:

```zsh
ntrm-files() {                                   # Ctrl-T: insert files
    LBUFFER+=$(fd | ntrm menu --multi --preview="stpv {}" --preview-as=term | tr '\n' ' ')
    zle reset-prompt
}
zle -N ntrm-files; bindkey '^T' ntrm-files

ntrm-history() {                                 # Ctrl-R: history
    BUFFER=$(fc -rln 1 | ntrm menu --query="$BUFFER" --prompt=history) && CURSOR=$#BUFFER
    zle reset-prompt
}
zle -N ntrm-history; bindkey '^R' ntrm-history
```

## Colors and CSS

```sh
printf 'a\nb\n' | ntrm menu -nb black -nf white -sb '#ffc107' -sf black
ls | ntrm menu --css='.itemrow { padding: 8px; }'    # a CSS file or string
```

These apply to windows.

## Dialogs and output in scripts

```sh
ntrm ask "Overwrite $out?" --ok=Overwrite || exit 1
name=$(ntrm ask "Branch name" --input=feature/) || exit 1
mode=$(printf 'fast\nsafe\nthorough\n' | ntrm menu --prompt=Mode) || exit 1

python3 plot.py && ntrm show plot.png      # the plot stays in the scrollback
ntrm show --modal ~/Pictures/*.jpg         # viewer: arrows, zoom, Esc closes
ntrm show --layout=grid ~/Pictures/*.jpg   # thumbnails; Enter prints the path
ntrm show --layout=mosaic ~/Pictures/*.jpg # the same, each in its own shape and as large as fits
ntrm show README.md                        # text view with search
```

## A script with its own interface (sh)

`examples/color.sh`:

```sh
#!/usr/bin/env -S ntrm exec sh
#
# Pick a color from a list, then confirm it in a dialog.
#
# ntrm starts this script with two pipes:
#   stdout -> ntrm    every line printed is protocol: "::" lines are commands,
#                     all other lines are items
#   stdin  <- ntrm    every user action arrives as an event
#   stderr            untouched: still goes to the terminal or a log

# --- Step 1: show the list ----------------------------------------------

# A command: set the prompt shown before the search box.
echo ':: set prompt=Color'

# Three plain lines, so three items. No view was declared, so they go to
# an implicit view that appears on the first line.
printf '%s\n' red green blue

# --- Step 2: wait for the choice ----------------------------------------

# Every event starts with one header line:  NAME N key=value...
#   ev    the event name: "accept" (Enter) or "abort" (Esc)
#   n     how many value lines follow the header
#   rest  the remaining keys, e.g. "view=main key=enter query=gr"
read -r ev n rest

# On abort (n is 0, no value lines follow), stop with status 1.
# ntrm exits with the same status.
[ "$ev" = accept ] || exit 1

# One value line follows an accept in a single-choice list: the item.
# Values are never quoted; an item cannot contain a newline.
read -r color

# --- Step 3: ask for confirmation ---------------------------------------

# The list closed when the user accepted. This line starts a fresh view
# that holds only a dialog:
#   paint            the dialog's id, repeated in its answer
#   kind=confirm     two buttons, no text field
#   text="..."       the message; quoted because it contains spaces
#   ok=Paint         the label of the OK button
# $color is safe inside the quotes because it is one of our fixed words.
# For arbitrary text, use nt_quote from "ntrm shell-lib".
echo ":: ask paint kind=confirm text=\"Paint it $color?\" ok=Paint"

# --- Step 4: read the answer --------------------------------------------

# The answer is "answer 0 id=paint button=ok" or "... button=cancel".
# n is 0: a confirmation returns no text (an input dialog would send one line).
read -r ev n rest

# Match the whole key, so text inside another key cannot match by accident.
case " $rest " in
*" button=ok "*)
    # stderr, not stdout: a line on stdout would become a new item.
    echo "painting $color" >&2
    ;;
esac

# The script ends here, and ntrm closes with it.
```

The exchange when the user types `gr`, presses Enter and clicks Paint:

```
script -> ntrm   :: set prompt=Color
script -> ntrm   red
script -> ntrm   green
script -> ntrm   blue
ntrm -> script   accept 1 view=main key=enter query=gr
ntrm -> script   green
script -> ntrm   :: ask paint kind=confirm text="Paint it green?" ok=Paint
ntrm -> script   answer 0 id=paint button=ok
```

## Other languages

`examples/fruit.py`:

```python
#!/usr/bin/env -S ntrm exec python3
import sys

def send(*lines):
    print(*lines, sep="\n", flush=True)

def event():
    head = sys.stdin.readline().split()       # quoted header values are not split correctly here;
    n = int(head[1])                          # a real client parses them with the rules of 5.1
    return head[0], head[2:], [sys.stdin.readline().rstrip("\n") for _ in range(n)]

send(":: set prompt=Fruit multi",
     ":: items <<X7q", "apple", "banana", "cherry", "X7q")
name, keys, values = event()
if name == "accept":
    send(f':: note "{len(values)} chosen"')
```

`examples/theme.lua`:

```lua
#!/usr/bin/env -S ntrm exec lua
print(":: set prompt=Theme")
print("light") print("dark")
io.stdout:flush()
if io.read("l"):match("^(%S+)") == "accept" then
    os.execute("theme-set " .. io.read("l"))
end
```

## Views and key bindings

A todo list.

`examples/todo.sh`:

```sh
#!/usr/bin/env -S ntrm exec --window sh
# A todo list: ctrl-n adds, ctrl-d deletes the marked or current items.
eval "$(ntrm shell-lib)"
file=$HOME/todo.txt

list() {
    echo ':: view todo'
    echo ':: set prompt=todo stay multi status="%t items" empty="Nothing to do"'
    echo ':: bind ctrl-d emit delete'
    echo ':: bind ctrl-n emit new'
    nt_items < "$file"                          # data block, random sentinel
    echo ':: show todo'
}

list
while nt_event; do
    case $ev in
    emit)
        case $ev_name in
        delete) printf '%s\n' "$ev_vals" | grep -vxF -f - "$file" > "$file.tmp"
                mv "$file.tmp" "$file"; list ;;
        new)    echo ':: ask add kind=input text="New item"' ;;
        esac ;;
    answer)
        [ "$ev_button" = ok ] && printf '%s\n' "$ev_vals" >> "$file"; list ;;
    closed)
        exit 0 ;;
    esac
done
```

## Desktop elements

Launcher.

`examples/launcher.sh`:

```sh
#!/bin/sh
exec ntrm script <<'EOF'
:: window size=640x420 float
:: set layout=grid prompt=Run
:: source apps
EOF
```

Power menu.

`examples/power.sh`:

```sh
#!/bin/sh
exec ntrm script <<'EOF'
:: window size=300x260 float
:: set prompt=Power search=off
:: item Lock        icon=system-lock-screen run=slock
:: item Suspend     icon=system-suspend     run="systemctl suspend"
:: item Reboot      icon=system-reboot      run="systemctl reboot" confirm
:: item "Shut down" icon=system-shutdown    run="systemctl poweroff" confirm
EOF
```

Window switcher.

`examples/windows.sh`:

```sh
#!/bin/sh
exec ntrm script <<'EOF'
:: window size=60%x50% float
:: set layout=grid prompt=Windows
:: source windows
EOF
```

Clipboard history.

`examples/clipboard.sh`:

```sh
#!/usr/bin/env -S ntrm exec --window sh
eval "$(ntrm shell-lib)"
echo ':: set prompt=Clipboard run=off'
nt_items < "$HOME/.cache/cliphist"
nt_event && [ "$ev" = accept ] && printf '%s\n' "$ev_vals" | nt_block "clip copy"
```

Popup terminal:

```sh
ntrm term --popup --size=700x400 -e pulsemixer
```

Status bar for bspwm (`at=` regions, updates by `id`, clicks as events).

`examples/bar.sh`:

```sh
#!/usr/bin/env -S ntrm exec --window sh
echo ':: window dock=top size=100%x24'
echo ':: set layout=bar'

clock() {
    while :; do
        echo ":: item \"$(date '+%a %d %H:%M')\" id=clock at=right"
        sleep 20
    done
}

battery() {
    while :; do
        b=$(cat /sys/class/power_supply/BAT0/capacity)
        if [ "$b" -lt 15 ]; then c=warn; else c=ok; fi
        echo ":: item \"bat $b%\" id=bat at=right class=$c"
        sleep 60
    done
}

desktops() {                     # desktop names are assumed to be valid ids
    bspc subscribe report | while read -r _; do
        f=$(bspc query -D -d focused --names)
        for d in $(bspc query -D --names); do
            if [ "$d" = "$f" ]; then c=focused; else c=normal; fi
            echo ":: item $d id=d$d at=left class=$c"
        done
    done
}

clock & battery & desktops &

# a click on a desktop item switches to it
while read -r ev n rest; do
    i=0; while [ "$i" -lt "$n" ]; do read -r v; i=$((i + 1)); done
    [ "$ev" = click ] && bspc desktop -f "$v"
done
```

Each `echo` is a single write under 4 KiB, so lines from the background loops do not interleave. A bar without clicks, from a pipe:

```sh
while :; do
    echo ":: item \"$(date +%H:%M)\" id=clock at=center"
    sleep 30
done | ntrm --window --dock=bottom --size=100%x22 --layout=bar
```

Dock of launchers.

`examples/dock.sh`:

```sh
#!/bin/sh
exec ntrm script <<'EOF'
:: window dock=bottom size=480x56 opacity=0.9
:: set layout=bar icon-size=40
:: item "" id=term  icon=utilities-terminal  run=ntrm    tip=Terminal at=center
:: item "" id=web   icon=firefox             run=firefox tip=Firefox  at=center
:: item "" id=files icon=system-file-manager run=fmz     tip=Files    at=center
EOF
```

`~/.config/ntrm/style.css` for the bar:

```css
.bar .warn    { color: #ff5555; }
.bar .focused { background: alpha(currentColor, 0.2); }
```

## A file manager

`examples/files.sh`:

```sh
#!/usr/bin/env -S ntrm exec --window sh
eval "$(ntrm shell-lib)"
dir=$HOME

show() {
    echo ':: view files layout=grid'
    echo ":: set files thumbs stay multi base=$(nt_quote "$dir") path=$(nt_quote "$dir")"
    command -v stpv >/dev/null && echo ':: set preview="stpv {}" preview-as=term'
    echo ':: bind ctrl-c emit copy'
    echo ':: bind mouse-3 popup ctx'
    printf 'Open\nTrash\n' | nt_block "menu ctx"
    echo ":: source dir $(nt_quote "$dir") watch"
    echo ':: show files'
}

each() {                          # run "$@" FILE for every value, with the full path
    printf '%s\n' "$ev_vals" | while IFS= read -r f; do "$@" "$dir/$f"; done
}

show
while nt_event; do
    case $ev in
    accept)
        [ "$ev_n" -eq 1 ] || continue
        if [ -d "$dir/$ev_vals" ]; then dir=$dir/$ev_vals; show
        else xdg-open "$dir/$ev_vals" & fi ;;
    go)                           # path bar crumb or sidebar entry
        dir=$ev_vals; show ;;
    emit)                         # ctrl-c: copy the marked files
        each printf '%s\n' | nt_block "clip copy files" ;;
    menu)
        case $ev_entry in
        Open)  each xdg-open ;;
        Trash) each gio trash -- ;;
        esac ;;
    closed)
        exit 0 ;;
    esac
done
```

## One window, several tools

`examples/project.sh`:

```sh
#!/usr/bin/env -S ntrm exec --window sh
echo ':: window size=1400x850 title=project'

echo ':: view tree'
echo ':: set files'
echo ':: source dir . watch'
echo ':: show tree'

echo ':: view edit layout=term'
echo ':: term run="nvim --listen /tmp/nv.sock"'
echo ':: show edit at=right size=72%'

echo ':: view log layout=term'
echo ':: term run="make watch"'
echo ':: show log at=down size=25%'

while read -r ev n rest; do
    i=0; while [ "$i" -lt "$n" ]; do read -r v; i=$((i + 1)); done
    [ "$ev" = accept ] && nvim --server /tmp/nv.sock --remote "$v"
done
```

Each terminal view is a full terminal: programs inside it open their own menus and images, scoped to that view.

## Web views

`layout=web` renders the items as HTML (build with `WEB=1`, the default). JavaScript and the network are off. Files such as images and style sheets are read only from below the view's `base` directory, by default the current one.

A file, or generated HTML on standard input:

```sh
ntrm show --layout=web report.html
printf '<h1>Disk</h1><pre>%s</pre>\n' "$(df -h /)" | ntrm show --layout=web
ntrm show --layout=web --base="$HOME/site" "$HOME/site/index.html"
```

`report.html` can use relative paths:

```html
<h1>Report</h1>
<p><img src="logo.png"> from the base directory</p>
<style> td { padding: 4px 12px; } </style>
<table border="1"><tr><td>builds</td><td>12</td></tr></table>
```

A page that a script redraws:

```sh
#!/usr/bin/env -S ntrm exec --window sh
eval "$(ntrm shell-lib)"
echo ':: window size=500x350'
echo ':: set layout=web'
while :; do
    echo ':: clear'
    printf '<h1>Load</h1>\n<p>%s</p>\n' "$(cut -d' ' -f1-3 /proc/loadavg)" | nt_items
    sleep 5
done
```

A list of pages beside the rendered page. Run it in a directory with `.html` files.

`examples/pages.sh`:

```sh
#!/usr/bin/env -S ntrm exec --window sh
# Pages listed on the left, the chosen one rendered on the right.
eval "$(ntrm shell-lib)"
echo ':: window size=760x420'
echo ':: view list'
echo ':: set stay=on'
printf '%s\n' *.html | nt_items
echo ':: show list'
echo ':: view page layout=web'
echo ':: show page at=right size=65%'
while nt_event; do
    case $ev in
    accept)
        echo ':: view page layout=web'          # a fresh page ...
        nt_items < "$ev_vals"
        echo ':: show page'                     # ... swapped in at once
        ;;
    closed) exit 0 ;;
    esac
done
```

HTML that comes from elsewhere should be sent with `nt_items`, as above, so that no line of it is read as a command.

## Output that stays in the scrollback

```sh
python3 analysis.py --plot out.png && ntrm show out.png

sqlite3 -separator "$(printf '\t')" db.sqlite 'select name, size from files' |
    ntrm show --layout=table --fields=tab --columns="Name:1 Size:2:num" --keep
```

## Plotting in IPython with matplotlib

In an `ntrm` terminal, each figure appears below the cell that made it and stays
in the scrollback. It needs `ipython` and `matplotlib`.

```sh
ipython -i examples/ipython_ntrm.py
```

```python
In [1]: plt.plot([1, 4, 2, 8]); plt.title("first")   # shown after the cell
In [2]: plt.bar(["a", "b"], [3, 5]); plt.show()      # or on request
```

To load it in every session, copy the file to
`~/.ipython/profile_default/startup/`. IPython then imports matplotlib at each
start. Running `%matplotlib` afterwards selects another backend.

`examples/ipython_ntrm.py`:

```python
# Matplotlib figures in IPython, drawn by ntrm below the prompt.
#
#   ipython -i ipython_ntrm.py
#
# or copy this file to ~/.ipython/profile_default/startup/ to have it always.
# Outside an ntrm terminal each figure opens in a window, and IPython waits
# until it is closed.
import atexit, itertools, os, shutil, subprocess, tempfile

import matplotlib
matplotlib.use("Agg")                  # draw to files, no toolkit window
import matplotlib.pyplot as plt
from IPython import get_ipython

_dir = tempfile.mkdtemp(prefix="ntrm-plot-")          # private to this user
atexit.register(shutil.rmtree, _dir, ignore_errors=True)
_count = itertools.count(1)


def show(*args, **kwargs):
    """Show every open figure, then close it."""
    for number in plt.get_fignums():
        path = os.path.join(_dir, f"{next(_count)}.png")
        plt.figure(number).savefig(path)
        plt.close(number)
        subprocess.run(["ntrm", "show", path], check=False)


plt.show = show
# as in notebooks: figures appear after the cell that made them
get_ipython().events.register("post_execute", show)
```

## tmux

`~/.tmux.conf`:

```
set -g allow-passthrough on
```

Menus, dialogs and scripts then work inside panes. A previewer for lf or ranger replaces its image by reusing an id:

```sh
ntrm show --id=preview --pos="$x,$y" --size="${w}x$h" "$file"
```

A menu or script drawn by `ntrm` takes its keys from the window, so `tmux send-keys` does not reach it. `ntrm key`
does. A key binding of the window manager that asks the focused window to quit, whatever runs in it:

```sh
pid=$(xdotool getactivewindow getwindowpid)
ntrm key --pid="$pid" ctrl-q esc || tmux send-keys -t "$session" C-q
```

## Configuration

`~/.config/ntrm/init` (also `examples/init`):

```
:: term font="JetBrains Mono 11" scrollback=10000 cursor-shape=block
:: term background=#000000 foreground=#ffffff
:: term palette="#000000 #b90101 #01b901 #b9b901 #0101d7 #b901b9 #01b9b9 #cfcfcf #747474 #e60101 #01e601 #e6e601 #5454e6 #e601e6 #01e6e6 #e6e6e6"
:: window opacity=0.95
:: bind ctrl-j down
:: bind ctrl-k up
```

## Trust

```sh
ntrm                  # keyed: only programs that can read this terminal's key create elements
ntrm --trust=open     # any output may draw elements; they cannot run commands
```

| A hostile file printed with `cat` | keyed | open |
|---|---|---|
| creates a menu or image | no | yes, without `run=` |
| runs a command | no | no |
| types into the shell | no | no |

## More scripts

Also in this directory:

- `inline-pick.sh`: one choice, then a confirmation, below the prompt
- `inline-multi.sh`: mark several files
- `inline-todo.sh`: a menu that stays open and redraws itself
- `item-menu.sh`: an item with its own context menu
- `start.sh`: a two-pane start menu from the protocol alone
