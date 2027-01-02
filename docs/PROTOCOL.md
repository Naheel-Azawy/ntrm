# ntrm protocol

The protocol of `ntrm` with its design notes. Where this file and the code differ, the code governs; report the difference as a fault.

## 5. Protocol

### 5.1 Lexical rules

1. Input is UTF-8 text in lines ending with LF; a CR before LF is removed. A line longer than 64 KiB is dropped with an `error` event.
2. **A line that starts with `::` followed by a space or the end of the line is a command. Every other line is an item whose text is the whole line.** There is no other special syntax in items.
3. A line beginning with `\` has that one backslash removed and is otherwise an item: `\:: x` is the item `:: x`; `\\x` is the item `\x`.
4. A command is `:: NAME` followed by words. A word is positional (`grid`) or `key=value`. A bare `key` means `key=on`.
5. A value is a bare word (no spaces, no `"`) or a double-quoted string in which `\"` and `\\` are the only escapes. Unquoted values cannot contain spaces.
6. Ids (item ids, view names, dialog ids, menu names, binding names) are tokens of `[A-Za-z0-9_.-]`, 1 to 64 bytes, and never need quoting.
7. Values that are commands (`run=`, `preview=`, `:: term run=`) are split into argv by the same rules. `{}` in an argv word is replaced by the item value; a word that is exactly `{}` becomes exactly one argument. `~` and `$VAR` are not expanded.
8. Unknown commands and keys produce an `error` event and are otherwise ignored. They never become items.

### 5.2 Items

A plain line is an item with only a text. `:: item` adds attributes:

```
:: item "Firefox" id=ff icon=firefox run=firefox tip="Web browser"
```

| Key | Meaning |
|---|---|
| `id` | an item with the same id is replaced in place; needed for updates (bars) |
| `value` | what events report; default: the text |
| `icon` | icon name or absolute image path |
| `sub` | a second, dimmer line of text |
| `tip` | tooltip |
| `run` | argv run on accept; the view then closes unless `stay=on` |
| `confirm` | ask "TEXT?" before `run` |
| `at` | `left`, `center`, `right` (bar regions), `toolbar` (a button beside the search box; Alt and the first letter or digit of its text that no other button or binding has taken presses it, underlined while Alt is down) |
| `class` | CSS class for the user's style sheet |
| `fg`, `bg` | `#rrggbb` or `#rrggbbaa` |
| `mark` | starts marked (with `multi=on`) |
| `ellipsize` | `on`: in a bar, this text is cut with `…` when room runs out |
| `spacing` | in a bar, pixels added between the characters (0 to 64): `:: item "●○○" id=ws spacing=2` |
| `hover` | `off`: in a bar, no highlight under the pointer, for items that do nothing when clicked: `:: item "  " id=gap hover=off` |

Data blocks add many items without any syntax inside:

```
:: items <<END
anything here is an item
:: this line too
END
```

The writer chooses the sentinel; the shell library chooses a random one. Quoted,
`"<<text"` is an ordinary value and starts no block.

### 5.3 Commands

| Command | Effect |
|---|---|
| `:: item TEXT [key=value...]` | add an item, or replace the one with the same `id` |
| `:: items <<SENT` | the following lines up to `SENT` are items, verbatim |
| `:: items list=NAME <<SENT` | the block replaces all items of the view at once. If NAME equals that of the previous such block, it is the same list again: unchanged items stay, and the scroll position and cursor do not move. Otherwise it starts afresh, as after `:: clear`. Other keys are settings (`layout=table sort=Size:desc`), in force together with the new items |
| `:: del ID...` | remove items |
| `:: clear` | remove all items of the view |
| `:: source apps` | items from `.desktop` files in XDG data directories: name, icon, comment, `run` from `Exec` (field codes expanded as argv words) |
| `:: source dir PATH [hidden] [watch]` | the entries of a directory, read natively; with `watch`, kept up to date. Names containing LF are shown and reported escaped as `\n` |
| `:: source file PATH [follow]` | the lines of a file; with `follow`, appended as the file grows |
| `:: source power` | sleep, shutdown, restart, hibernate, logout, lock; commands from `NTRM_POWER_<NAME>_CMD` (or `GMENU_POWER_<NAME>_CMD`). `source apps` lists these after the applications |
| `:: source windows` | open windows (X11; on Wayland where the compositor has wlr-foreign-toplevel-management: sway, Hyprland, labwc ...); accept activates the window |
| `:: set key=value...` | view settings (5.4) |
| `:: view NAME [key=value...]` | create view NAME, empty and hidden, and direct the following lines to it |
| `:: show NAME [at=left\|right\|up\|down] [size=N%]` | display view NAME in place of the current one, or with `at=` beside it in a split |
| `:: group NAME size=WxH [text=T] [cursor=VALUE] [pos=X,Y] [open=on]` | a group of a mosaic, before its items; `clear` removes it |
| `:: hide NAME` | remove a view from a split |
| `:: bind KEY ACTION [ARG]` | key binding (5.6); `:: unbind KEY` removes one |
| `:: menu NAME <<SENT` | define a popup menu; each line is an entry |
| `:: popup NAME` | open that popup menu at the cursor item; ignored while the view is not on screen. A long press on a touch screen does what the right button does |
| `:: side <<SENT` | sidebar entries: `TEXT` or `TEXT<TAB>VALUE` per line |
| `:: ask ID kind=confirm\|input\|choice text=TEXT [ok=LABEL] [cancel=LABEL] [value=DEFAULT]` | dialog; answered by an `answer` event. For `choice`, the view's items are the choices |
| `:: note TEXT [kind=info\|error]` | short message that disappears by itself |
| `:: clip copy\|cut [files] <<SENT` | put text, or a file list, on the clipboard |
| `:: clip get` | request the clipboard; answered by a `clip` event |
| `:: watch PATH`, `:: unwatch PATH` | `changed` events for a path |
| `:: window key=value...` | frame settings (5.5) |
| `:: term key=value...` | terminal settings: `font`, `background` and `foreground` (`#rrggbb`; default: those of the theme), `palette` (16 colors; default: one that reads well on the background), `cursor`, `scrollback`, `trust`, `bidi`; in a `layout=term` view also `run=` (argv, default `$SHELL`) |
| `:: close` | close the host (`exec`: hide it until new content) |

Colors are those of the GTK 4 theme of the system, for the terminal too, and follow it while programs run. A black terminal under a light theme: `:: term background=#000000 foreground=#ffffff` in `~/.config/ntrm/init`. A program can ask for the colors in use as in any terminal (`OSC 10 ; ? BEL`, `OSC 11 ; ? BEL`).

`bidi=on` lets the terminal reorder right-to-left text (Arabic, Hebrew). It is off by default, for programs that reorder their own output (`fribidi`, `python-bidi`, `bicon`): `ntrm --bidi -e cat notes-ar.txt`, or `:: term bidi=on` in `~/.config/ntrm/init` for all.

Once a terminal prints Arabic, its Arabic comes from the installed fonts that have both the joined letter shapes and the most marks (tashkeel): VTE loses a letter whose mark is in another font. To choose the font, name it after the main one: `ntrm --font="CaskaydiaMono NF, FreeMono 12"`. It is used if it has the letter shapes and the common marks.

Lines apply in order; rendering is coalesced per frame. When no `:: view` was given, lines go to an implicit view `main`, shown on its first line, so `printf 'a\nb\n' | ntrm` works with no setup. `:: view` plus `:: show` replace content atomically.

### 5.4 View settings (`:: set`)

| Key | Values | Default |
|---|---|---|
| `layout` | `list grid mosaic table bar text image term web` | `list` |
| `prompt`, `header`, `placeholder` | text | empty |
| `query` | initial search text | empty |
| `search` | `fuzzy exact prefix off` | `fuzzy`; `off` for `bar text image term web` |
| `highlight` | on/off: tint what the query matched in each item | on |
| `multi` | `on off`. Without it, and but for files, one click accepts and the pointer moves the cursor: hence `report=focus` follows it too | `off` |
| `cursor` | index, or `id:ID` | 0 |
| `sort` | `none`, `text`, or a column name, optional `:desc` | `none` |
| `fields` | `tab` or one character: lines are split into fields | off |
| `label`, `value` | field numbers shown and reported (with `fields`) | 1, 1 |
| `columns` | `"Title:FIELD[:num][:WIDTH] ..."` for `table`; FIELD is a number or `@size @mtime @type @perm` | text only |
| `files` | `on`: items are paths relative to `base`; file icons, tooltips, `@` columns, drag and drop | `off` |
| `base` | directory for relative paths and for `preview` | current directory |
| `thumbs` | `on`: image, video and PDF thumbnails (needs `files`) | `off` |
| `preview` | argv, `{}` is the item value | none |
| `preview-at`, `preview-size` | `right down off`, percent | `right`, 32 |
| `preview-as` | `text` (captured output, SGR colors) or `term` (a nested terminal) | `text` |
| `path` | path shown as clickable crumbs | none |
| `status` | template: `%n` shown, `%t` total, `%m` marked, `%c` current | none |
| `empty` | text shown when nothing is listed | none |
| `ansi` | `on`: SGR colors in item text are rendered | `on` for `script`/`exec`, `off` for `menu` |
| `run` | `off` disables `run=` in this view | `on` |
| `stay` | `on`: accept does not close the view | `off`; `on` for `bar` |
| `report` | comma list of optional events: `focus`, `query`, `layout`, `sort` | none |
| `icon-size` | pixels; in a `mosaic` the least height of the pictures | per layout |
| `label-width` | grid and label-at=right: longest label line, in characters | 12 in a grid |
| `gap` | bar: pixels between items; items and the bar's ends then have no padding, items no hover color, so the writer does the spacing | 4, with padding |
| `symbol-font` | bar: `"Family:size=N"` for characters of the Unicode Private Use Areas (icon fonts) | none |
| `symbol-pad` | bar: with `symbol-font`, extra pixels of room for each such character (icons often draw wider than they advance) | 0 |

### 5.5 Frame settings (`:: window`)

| Key | Window host | Inline host |
|---|---|---|
| `title`, `class` | title, X11 class / Wayland app id | ignored |
| `size` | `WxH` pixels, or `W%xH%` of the monitor. For a terminal also `COLSxROWSc`: character cells (`68x35c`) | `COLSxROWS` cells |
| `pos` | `center`, `cursor` (X11; centred on Wayland), `X,Y` | `cursor` (default), `top`, `bottom`, `COL,ROW` |
| `float` | floating above the others (default, except for terminals). On Wayland with layer-shell, `off` makes an ordinary window | ignored |
| `dock` | `top bottom left right` | error |
| `monitor`, `margin` | monitor index or name; pixels. For a `place`d window on X11 also `X,Y` (`margin=0,27`: at the left edge, below a bar) | ignored |
| `popup` | `on`: a terminal behaves as a menu does: floating and centred, closed by Esc (which the program then never sees) and by losing focus. Set from the command line: `ntrm term --popup` | ignored |
| `lazy` | `on`: a terminal whose window appears only if the program needs it: it switches to the alternate screen (an editor, a pager) or waits at a prompt. Otherwise it runs unseen until it exits. For running a command that may or may not be a terminal program. Set from the command line: `ntrm term --lazy` | ignored |
| `unfocus` | `close` (default) or `keep`; a terminal closes only as a `popup` | `close` or `keep` |
| `radius` | rounded corners of floating windows in pixels (default 10); `0` for square ones: `--radius=0`, or `:: window radius=0` in `~/.config/ntrm/init` for all. X11 needs a compositor for this, else they stay square | ignored |
| `opacity` | 0 to 1 | ignored |
| `fullscreen` | `on`: the whole monitor (not with `dock`) | ignored |
| `fg`, `bg` | `#rrggbb` or `#rrggbbaa`: the window's default colors, over the style sheet; may be changed at any time. Alpha needs a compositor | ignored |
| `css` | a CSS file, or CSS text, laid over the style sheets (`--css`) | ignored |
| `nb`, `nf`, `sb`, `sf` | normal and selected background and foreground colors, any CSS color, over `css` (`--sb=#ffc107`, or `-sb` as in dmenu) | ignored |
| `on-eof` | `close`: close when the writer's input ends. By default the window stays | ignored |
| `picture` | image file shown behind everything, as large as covers the window, tinted with the background of the theme | ignored |
| `solid` | `on` or `off` (`--transparent`). Without it windows are solid, unless the theme lets floating ones show what is behind (nthm does) | ignored: always solid |
| `clip` | ignored | `ABOVE,ROWS`: the element is a part of a picture ROWS rows tall, starting ABOVE rows down; `size` is the part. For a picture at the edge of a program's own window |
| `mode` | ignored | `float` (default, below the cursor) or `replace` (covers the terminal until closed) |
| `modal` | ignored | `on`: keys go to the element, not the terminal (default `on` when a subscriber exists) |
| `keep` | ignored | `on`: after close, a static snapshot stays in the scrollback |

### 5.6 Key bindings

Key names follow fzf: `enter esc tab ctrl-x alt-up shift-down f5 del home mouse-2 mouse-3`.

Actions: `accept abort up down first last page-up page-down toggle toggle-all clear-query preview-up preview-down toggle-preview toggle-side layout-list layout-grid layout-mosaic layout-table zoom-in zoom-out popup NAME emit NAME`.

`emit NAME` produces an `emit` event with `name=NAME` and the marked items (or the current item) as values.

### 5.7 Events

Every event is a header line followed by exactly N value lines:

```
NAME N [key=value...]
value 1
...
value N
```

NAME is one word; N is always present, also when 0; everything else is a header key (lexical rules of 5.1). Values are raw lines without quoting. A shell reads any event with `read -r ev n rest` and N more `read -r`.

| Event | Values | Header keys |
|---|---|---|
| `accept` | chosen or marked item values | `view key query` |
| `abort` | none | `view` |
| `emit` | marked or current item values | `name view key` |
| `click` | the item value | `view id button` (items without `run`) |
| `menu` | the target items | `name entry view` |
| `answer` | none, or the entered text or choice | `id button=ok\|cancel` (or `b1`..., or a key of `keys=`) |
| `go` | the path crumb or sidebar value | `view from=path\|side` |
| `drop` | dropped paths | `view target action=copy\|move\|link` |
| `clip` | clipboard content | `kind=text\|files` |
| `changed` | the path | none |
| `focus`, `query` | the current value or query (only with `report=`) | `view` |
| `layout` | none (only with `report=`) | `view name=list\|grid\|mosaic\|table` |
| `sort` | marked or current item values (only with `report=`) | `view name=COLUMN[:desc]` |
| `error` | the message | `line` |
| `closed` | none | none |

`ntrm menu` does not print events, only the accepted values.

### 5.8 Writing protocol safely

The only injection risk is a program printing untrusted text that begins with `::` or `\`. Rules (in the spec, applied by the shell library):

- Untrusted data goes in a block with a random sentinel, or each line is escaped with a leading `\` when needed.
- Data never becomes a key: attributes exist only in `:: item` with quoted values.
- Views that list untrusted data and do not need `run=` set `run=off`.
- `ntrm menu` never interprets input; `:: source dir` avoids listing directories through the protocol.
- A command is one line. A value taken from a variable or a file name must not carry a line break: `ntrm` replaces them in what it writes from its options, and a script must do the same for what it writes.

### 5.9 Shell library

`ntrm shell-lib` prints a short POSIX library, embedded in the binary by the Makefile:

| Function | Effect |
|---|---|
| `nt_quote STRING` | prints STRING as a quoted value |
| `nt_block CMD` | prints `:: CMD <<SENT`, stdin, and `SENT`, with a random sentinel not present in the data |
| `nt_items` | `nt_block items` |
| `nt_event` | reads one event; sets `ev` (name), `ev_n`, `ev_vals` (values, one per line) and `ev_KEY` per header key (`ev_button`, `ev_name`, ...); returns non-zero at end of input |
| `nt_toggle_bidi` | turns `bidi` of the current terminal on or off and keeps the state in `NT_BIDI`; fails outside an ntrm terminal |

### 6.9 Trust modes

| | `keyed` (default) | `open` (`--trust=open` or `:: term trust=open`) |
|---|---|---|
| Requests without a valid key | ignored | accepted |
| `run=` in elements created without the key | not applicable | disabled |
| `:: source`, `:: watch`, thumbnails and icons read from paths, without the key | not applicable | refused |
| `:: clip get` without the key | not applicable | refused |
| Events | socket only, key required | socket only, key required |
| Input injection into the pty | impossible | impossible |
| Remaining risk | any process of the user that reads the key | any output (a hostile file printed with `cat`, a remote host) can draw elements, including fake prompts |

Over ssh, remote programs have neither key nor socket and cannot create elements in keyed mode. For a trusted host the user may forward the socket (`ssh -R`) and copy the key file; this is documented, never automated.

### 11.5 Limits

| Resource | Limit |
|---|---|
| line | 64 KiB |
| APC message | 16 MiB |
| items per view | 1,000,000 |
| views per host | 64 |
| elements per terminal | 64 |
| element creation rate | 20 per second per terminal |
| image file, pixels | 64 MiB, 1000 million in all (GIF: 25, WebP and BMP: 64); shown at most 4096 per side |
| image file, pixels | 64 MiB, 4096 per side |
| preview output, time | 1 MiB, 5 s |

## Implementation notes (version 0.1)

- `emit`, `abort` and the other events are never written into a terminal's input.
- `abort` on a view with `stay=on` closes the view and then sends `closed`.
- `:: term cursor=` and `:: term cursor-shape=` set the terminal cursor shape. On the command line, `--cursor` is the list cursor (`:: set`) and `--cursor-shape` the terminal cursor.
- `:: window pos=off` hides an inline element without closing it.
- Subscribers of an inline element send frame changes (`:: window ...`) over the socket, not through the terminal. The socket also carries the control events `@empty` and `@dismissed`, which scripts never receive.
- The preview command of `preview-as=text` runs with `NTRM_PREVIEW=1`; a line `@@image PATH` as its first output shows that image. Lines `@@info TEXT` before anything else are shown above the text or image, as soon as they are written.
- `-e` takes every following word as the command, so ntrm options must precede it.

In tmux an inline element in the text flow also carries a token (`anchor=`, set
by the client). When it stays behind (`show`, `keep`), the client writes
invisible private-use characters into the rows it covers (U+F8F0, the token and
the row number). tmux moves them with the pane's text, and the terminal draws
the element where they appear on screen. Detaching the client drops nothing
while the ntrm terminal stays open; another terminal shows blank rows there.

## File-manager additions

These serve programs that keep one view open and drive it, such as fmz.

| Command | Meaning |
| --- | --- |
| `:: tool ID icon=N [side=end] [menu=M] [do=ACTION] [tip=T] [text=T] [enabled=off] [active=on] [when=narrow]` | A header button. Without `do` or `menu` it sends `emit name=ID`. `:: tool ID remove` removes it. |
| `:: progress ID text=T [detail=D] [value=0..1|-1] [cancel=on]` | A running task; `:: progress ID done` removes it. Cancel sends `cancel id=ID`. |
| `:: mark <<S` | Mark the listed values. |
| `:: emit NAME` | Send `emit name=NAME` back, after earlier commands. |
| `:: unbind all` | Restore the default keys. |
| `:: ask ID kind=confirm|input|choice|pick|log ...` | Dialogs: `buttons="A|B"` (answer `button=b1..`), `danger`, `mono`, `wide`, `select=stem`, `free` (pick: what is typed and matches nothing is an answer; `free=typed`: so is what matches a choice in part), `keys="ctrl-u ..."` (each answers with what is chosen and `button=ctrl-u`), `file`/`offset` (log). Up, Down, PageUp, PageDown, Home and End scroll a text longer than the window. `:: ask ID close`. |
| `:: note TEXT id=I action=LABEL timeout=MS` | A note; its button sends `emit name=I`. |

Settings: `path`, `path-home` (breadcrumbs; a click sends `go from=path`), `side-active`, `status-right`,
`empty-icon`, `empty-filtered`, `menu`, `menu-empty` (names of `menu` blocks), `group=dirs`, `remember=KEY`
(layout, sort, zoom, preview and sidebar are kept per key in `$XDG_STATE_HOME/ntrm/`).

With `report=layout,sort` the script keeps these two and `remember` does not. A layout chosen by the user is
shown at once and reported. A sort order is only reported: the script sends the items in that order, with
`sort=` naming it for the header's arrow and the menu's check mark; ntrm does not sort them. Example, a list
of files that `ls` sorts:

    :: set files=on base=/etc report=layout,sort columns="Name:0 Size:@size:num:80"
    :: items list=/etc layout=table sort=Size:desc <<END
    (the output of `ls -S /etc`)
    END

A click on the Size header then sends `sort 1 view=main name=Size` with the current item.

`group=dirs` keeps folders, and links to folders, before files: under every sort order and while a
filter is typed (within each group the usual order or score decides; what has the typed words whole is before
what only has their letters). Example: `:: set base=/etc files=on group=dirs`

A `side` block holds lines `TEXT TAB VALUE TAB ICON TAB SECTION TAB eject`; clicks send `go from=side` or
`go from=eject`. A `menu NAME` block holds `LABEL`, `-`, or `ID TAB LABEL TAB options`
(`key=`, `do=`, `when=one,many,file,dir,ext:a;b`, `checked=on`).

`ntrm script --aux=FIFO` reads a second command stream (single commands only), for background jobs.
`ntrm --inside` exits 0 inside an ntrm terminal and 1 elsewhere.

`ntrm key ctrl-q esc` presses a key in the inline element that has the keyboard, as
`tmux send-keys` does for a program that reads its terminal. The keys are named as in `:: bind`. The
first one with a use there is taken (status 0); with none, or no such element, the status is 1. The
terminal is the one it runs in, `--tty=PATH`, or `--pid=PID`: the process that owns the window. The
program running in the terminal itself never receives anything.

Layout and input:

- `label-at=right` puts a grid item's name beside its icon; `grid-columns=N` fixes the number of columns.
- `:: window size=576xfit` makes a window as high as its content;
  `size=fitxfit` also fits the width to a grid's items (the power menu does).
- The sidebar and preview dividers can be dragged; with `remember=KEY` the sizes are kept.
- Action `toggle-search` opens or closes the search box. The menus named by `menu` and `menu-empty` have one.
- In the path bar, a parent crumb sends `go from=path`; the current crumb and the free space send `go from=bar`.
- Files drag only by their icon or name; dragging from elsewhere selects a rectangle.
- `FONT_SIZE="Family:size=N"` sets the font, as in gtrm. `font=` of `:: term` wins for the terminal.

### Mosaic

`layout=mosaic` shows each picture in its own shape, in as many rows as make them all largest. What is
filtered out leaves its room to the rest. Only when the pictures would be lower than `icon-size` does it
scroll. For screenshots of windows, photos, pages:

    :: set layout=mosaic
    :: item "Editor" icon=/tmp/a.png
    :: item "Terminal" icon=/tmp/b.png

Without `size` the shape is that of the picture, known once it is read; with it nothing moves while pictures
load, and small things stay smaller than large ones. If every item has a `pos` too, they are arranged about as
they really are, and the arrows follow that; otherwise they are in the order given:

    :: item "Editor" icon=/tmp/a.png size=960x1080 pos=960,0
    :: item "Terminal" icon=/tmp/b.png size=960x1080 pos=0,0

Groups keep the real arrangement, overlaps included. Each has a size, which the places of its items are in, and
a name to show under it. The groups are what is packed, each in its own shape, and those of one shape are in a
grid. They come before their items; what comes later is over what came before, and the item under the cursor is
over all of its group:

    :: set layout=mosaic cursor=value:b
    :: group 1 size=1920x1080 text="1" cursor=a pos=0,0 open=on
    :: item "Editor" value=a group=1 size=960x1080 pos=0,0 icon=/tmp/a.png
    :: item "Terminal" value=b group=1 size=960x1080 pos=960,0 icon=/tmp/b.png

The arrows go to what is on that side, in the group and then in the next one. `cursor=` of a group is the value
of the item that stands for it: a click beside its items opens that one, and Home and End go to those of the
first and last group. The name of the item under the cursor is shown after that of its group. Items in no group are not shown.
With `pos=X,Y` a group belongs at that place of the window, in its own size. The one with `open=on` is there when
the view opens, which then zooms out from it: what was on the screen before seems to shrink into the view.
Accepting an item zooms into its group, and aborting into the open one; the event is sent before, and the view
closes after. Neither happens without a `pos`, or with animations off. Pictures that
are BMP files of 32 bits, not compressed and from the top down, are there from the first frame.

Files work as in a grid: `:: set layout=mosaic files=on thumbs=on base=/home/me/Pictures`.

## Refreshing a list

A program that shows the same place again (a file manager after opening a file, or after a
file changed) sends the whole list in one named block. The view does not jump to the top.

    :: items list="/home/me/music" <<END
    one.ogg
    two.ogg
    END

## Bars

A bar item is kept as long as its `id` is there: a new line for the id changes what it
shows, not the widget under the pointer. An item with no text and no icon takes no room,
so a writer can declare every id once, in order, and fill them as it goes. A click on an
item without `run` is a `click` event with `id=` and `button=`.

    :: window dock=top size=100%xfit on-eof=close bg=#000000 fg=#ffffff
    :: set layout=bar gap=0 ansi=on run=off symbol-font="CaskaydiaMono NF:size=16"
    :: item "Menu" id=menu
    :: item "  A long window title" id=title ellipsize=on
    :: item "" id=warning at=right
    :: item "12:00 " id=clock at=right

Colors inside one item are SGR sequences (with `ansi=on`). Text from outside should have its
control characters removed first, so that it cannot bring colors of its own.

## Popups and context menus

    # open a file with whatever handles it; a terminal only if that needs one
    ntrm term --lazy -e xdg-open notes.txt
    ntrm term --popup --transparent --size=75x3c -e sh -c 'watch -tn 1 acpi -i'
    printf 'Close\nToggle float\n' | ntrm menu --pos=cursor --size=240xfit --solid --search=off

The first is a small terminal that leaves with Esc or a click elsewhere; it closes when its
program ends, so add `; read x` to keep the output of a short command. The second is a small
menu at the pointer (on Wayland it is centred).

## Menus, launchers and small screens

Everything `ntrm menu apps|power|start` does uses the keys below, so a script can
do the same. `examples/start.sh` and `examples/item-menu.sh` are complete.

A `run=` line is split into words like a protocol line (double quotes only) and
started without a shell. Commands run only for a program of the user (never for
an element drawn by a terminal program) and not after `:: set run=off`.

### Item keys

| Key | Meaning | Example |
| --- | --- | --- |
| `menu=NAME` | the item's own context menu | `:: item Notes menu=file` |
| `data=V` | `{data}` in that menu's `run=` | `:: item Notes menu=file data=/tmp/n` |
| `when=idle` / `when=search` | shown only without / only with a query | `:: item Calculator when=search` |
| `size=WxH` | in a mosaic, the shape of the item, and its size relative to the others | `:: item Editor icon=/tmp/a.png size=1280x720` |
| `pos=X,Y` | in a mosaic, where the item really is (top left corner) | `:: item Editor icon=/tmp/a.png size=1280x720 pos=1920,0` |
| `group=NAME` | in a mosaic, what `size` and `pos` are in: see Mosaic | `:: item Editor group=1 size=960x1080 pos=0,0` |
| `at=footer` | a button pinned below the items; arrows walk into it | `:: item "All apps" at=footer run="ntrm menu apps"` |
| `at=footer menu=NAME` | a button and an arrow that opens the menu | `:: item Lock at=footer menu=power run=lock` |
| `show=VIEW` | activating the item puts that view where this one is (instead of `run=`) | `:: item "All apps" at=footer show=all` |

### Menu entry options

`run=CMD`, `confirm=on|QUESTION` (asked in red before running), `icon=NAME`,
with `do=ACTION` run afterwards. `do=remove-item` drops the item.

    :: menu file <<M
    rm	Delete	confirm=on do=remove-item run="rm -- {data}"
    M

### View settings

| Setting | Meaning | Example |
| --- | --- | --- |
| `max-columns=N` | a grid uses as many columns as fit, at most N | `:: set layout=grid label-at=right max-columns=3` |
| `side-below=W` | below this width the sidebar opens over the items (default 640) | `:: set side-below=500` |
| `preview-below=W` | below this room the preview goes underneath, or away (default 560) | `:: set preview-below=700` |
| `search-at=bottom` | the search box under the items | `:: set search-at=bottom` |
| `search-command=CMD` | once the query rests, CMD's lines join the items; `{}` is the query | `:: set search-command="locate -i -l 40 -- {}"` |
| `search-delay=MS` | how long it rests (default 350) | `:: set search-delay=600` |
| `search-run=CMD` | what a found line runs | `:: set search-run="xdg-open {}"` |
| `shell=PREFIX` | Enter with a search text that begins with PREFIX runs the rest with `sh -c`, in a terminal that appears only if needed; needs `run` | `:: set shell="$"` |
| `history=NAME` | remember what was started, in `$XDG_CACHE_HOME/ntrm/history-NAME` | `:: set history=apps` |
| `closes=window` | accepting or Esc closes the whole window, not one view | `:: set closes=window` |
| `back=VIEW` | Esc with an empty search box returns to that view | `:: view all back=apps` |
| `type-to=VIEW` | typing here goes to that view's search box | `:: set type-to=main` |

### Panes, sources and placement

    :: show side at=right size=40 narrow-below=520   # narrower: underneath
    :: source apps                                   # every application
    :: source apps recent=8                          # 8 recent or usual ones; all of them in searches
    :: source apps power=search                      # all of them; power actions only in searches
    :: source places bookmarks=5                     # folders, Settings, terminal, Lock
    :: window place=south,west                       # north south east west, or none: centred

A pane at the right can fold away in a narrow window instead of moving underneath,
with the same button that opens fmz's sidebar. `do=toggle-side` opens the view's
own `side` list, or else this pane; `when=narrow` shows the button only while the
pane is folded. Right and Left open and close it, as do Esc and a click beside it:

    :: view main
    One
    :: tool sidebar icon=sidebar-show-right-symbolic side=end do=toggle-side when=narrow
    :: view places
    Home
    :: show main
    :: show places at=right size=30 narrow-below=520 narrow=drawer

In a menu, an entry with `confirm=` is red; `danger=off` keeps the question
without the color.

`ntrm menu start --south --west` is the same placement from the command line.
Left and right move between panes when the search box is empty.

A second page in the same place (the start menu's "All apps" is built this way):

    :: view main
    Hello
    :: item "More" at=footer show=more
    :: view more layout=grid back=main
    One
    Two
    :: item "Back" at=footer show=main

In the start menu a found file is shown in its folder with `fmz --select PATH`.
Without fmz it is opened with `xdg-open`; `NTRM_OPEN_CMD` overrides both.

### Environment of the built-in menus

| Variable | Default |
| --- | --- |
| `NTRM_SEARCH_CMD` | `locate -i -b -l 40 -- {}` |
| `NTRM_OPEN_CMD` | `fmz --select {}` (shows the file in its folder), else `xdg-open {}` |
| `NTRM_FILES_CMD` | `fmz` if installed, else `xdg-open {}` |
| `NTRM_BOOKMARKS_CMD` | `fmz --bookmarks` (one folder a line, or NAME TAB folder) |
| `NTRM_SETTINGS_CMD` | `ntrm menu settings`: the installed settings programs, and ntrm's own `init` and `style.css` |
| `NTRM_POWER_{LOCK,SLEEP,...}_CMD` | `ndg lockscreen`, `systemctl suspend`, ... |
| `NTRM_EDITOR` | `$EDITOR` |
| `NTRM_PKG_QUERY_CMD`, `NTRM_PKG_UNINSTALL_CMD` | `pacman -Qo`, `sudo pacman -R` |
