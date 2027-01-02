#!/bin/sh
# Short end-to-end tests: `make check'. Needs Xvfb and xdotool; tmux is used
# when present. Everything happens on a private display and runtime directory.
# `make check-wayland' runs the same on a headless sway, and needs sway, wtype.
cd "$(dirname "$0")/.." || exit 2
ROOT=$PWD
WL=${NTRM_TEST_WAYLAND:-}
if [ -n "$WL" ]; then needs="sway swaymsg wtype"; else needs="Xvfb xdotool"; fi
for c in $needs; do
	command -v $c >/dev/null || { echo "skip: $c is not installed"; exit 0; }
done
T=$(mktemp -d "${TMPDIR:-/tmp}/ntrm-test.XXXXXX") || exit 2
mkdir -m 700 "$T/run" "$T/cfg" "$T/home"
BUILD=${NTRM_BUILD:-build}
case $BUILD in /*) ;; *) BUILD=$ROOT/$BUILD ;; esac
export PATH="$BUILD:$PATH" XDG_RUNTIME_DIR="$T/run" XDG_CONFIG_HOME="$T/cfg" HOME="$T/home"
unset TMUX WAYLAND_DISPLAY DISPLAY NTRM
# descriptors of our caller would look like leaks in the check below
exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&-
# the toolkit keeps allocations for the life of the process: not leaks of ours
export ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}"
cleanup() {
	[ -n "$KPID" ] && kill "$KPID" 2>/dev/null
	kill "$XPID" 2>/dev/null
	[ -n "$T" ] && rm -rf -- "$T"
}
KPID=
trap cleanup EXIT
trap 'exit 1' INT TERM
i=0
if [ -n "$WL" ]; then
	printf 'output HEADLESS-1 resolution 1024x700\ndefault_border none\nxwayland disable\n' >"$T/sway.conf"
	WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
		sway -c "$T/sway.conf" >"$T/sway.log" 2>&1 &
	XPID=$!
	while [ ! -S "$T/run/wayland-1" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
	export WAYLAND_DISPLAY=wayland-1 GDK_BACKEND=wayland
	export SWAYSOCK="$(ls "$T"/run/sway-ipc.*.sock | head -n1)"
	# a headless seat has no keyboard: keep one, or each wtype would take the
	# keyboard away again as it exits
	wtype -s 600000 -k Shift_L &
	KPID=$!
else
	Xvfb -displayfd 3 -noreset -screen 0 1024x700x24 3>"$T/display" >/dev/null 2>&1 &
	XPID=$!
	while [ ! -s "$T/display" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
	export DISPLAY=":$(cat "$T/display")"
fi
cd "$T" || exit 2

fails=0
check() {  # NAME EXPECTED ACTUAL
	if [ "$2" = "$3" ]; then echo "ok   $1"; else
		echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails + 1))
	fi
}
# waits until a window of ntrm is shown, then a little more
win() {
	if [ -n "$WL" ]; then
		i=0
		while [ $i -lt 80 ] && ! pgrep -x ntrm-ui >/dev/null; do sleep 0.1; i=$((i + 1)); done
		sleep 1.2; return 0
	fi
	i=0
	while [ $i -lt 80 ]; do
		W=$(xdotool search --onlyvisible --class ntrm 2>/dev/null | head -n1)
		[ -n "$W" ] && { xdotool windowfocus "$W" 2>/dev/null; sleep 0.7; return 0; }
		sleep 0.1; i=$((i + 1))
	done
	return 1
}
waitfile() { i=0; while [ ! -s "$1" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done; }
key() {
	if [ -z "$WL" ]; then xdotool key "$1"
	else case $1 in
		alt+*) wtype -M alt -k "${1#alt+}" -m alt ;;
		*) wtype -k "$1" ;;
	esac; fi
	sleep 0.3
}
click() {  # X Y
	if [ -n "$WL" ]; then
		swaymsg -q seat - cursor set "$1" "$2"
		swaymsg -q seat - cursor press button1
		swaymsg -q seat - cursor release button1
	else xdotool mousemove "$1" "$2" click 1; fi
	sleep 0.3
}

# ---- without a display
check version 0 "$(env -u DISPLAY ntrm --version >/dev/null 2>&1; echo $?)"
check help 0 "$(env -u DISPLAY ntrm --help >/dev/null 2>&1; echo $?)"
check unknown-option 2 "$(env -u DISPLAY ntrm menu --no-such=1 </dev/null >/dev/null 2>&1; echo $?)"
got=$(printf 'accept 2 view=main key=enter query="a b"\none\ntwo\n' |
	sh -c 'eval "$(ntrm shell-lib)"; nt_event; printf %s "$ev|$ev_query|$ev_vals"' | tr '\n' ,)
check shell-lib 'accept|a b|one,two' "$got"

# ---- windows
printf 'a\nb\nc\n' | { timeout 20 ntrm menu >menu.out 2>/dev/null; echo $? >menu.st; } &
win; key Down; key Return; waitfile menu.st
check menu-choice b "$(cat menu.out)"
check menu-status 0 "$(cat menu.st)"
printf 'a\n' | { timeout 20 ntrm menu >/dev/null 2>&1; echo $? >abort.st; } &
win; key Escape; waitfile abort.st
check menu-abort 1 "$(cat abort.st)"
{ timeout 20 ntrm ask --input=seed 'Name?' >ask.out 2>/dev/null; echo $? >ask.st; } &
win; key Return; waitfile ask.st
check ask-input "seed 0" "$(cat ask.out) $(cat ask.st)"

cat >flow.sh <<'S'
eval "$(ntrm shell-lib)"
printf '%s\n' red green
nt_event && [ "$ev" = accept ] || exit 1
echo ":: ask paint kind=confirm text=\"Paint it $ev_vals?\""
nt_event && [ "$ev_button" = ok ] || exit 1
echo "$ev_vals" >&2
printf '%s\n' "$ev_vals" >flow.out
S
{ timeout 20 ntrm exec --window sh flow.sh >/dev/null 2>&1; echo $? >flow.st; } &
win; key Down; key Return; sleep 0.5; key Return; waitfile flow.st
check exec-flow 0 "$(cat flow.st)"

# children see only the standard descriptors (no pipeline here: the shell would
# hold the pipe open while it is being listed)
timeout 20 ntrm exec --window sh -c 'for f in /proc/$$/fd/*; do [ -e "$f" ] && echo "${f##*/}"; done >fds.out' >/dev/null 2>&1
check exec-fds "0 1 2 " "$(grep -v '^1[0-9]$' fds.out | tr '\n' ' ')"

# a value with line breaks in it cannot add commands
cat >inj.sh <<'S'
v=$(printf 'y\n:: term run="touch %s/injected"\n:: set layout=term' "$PWD")
timeout 8 ntrm ask X --input="$v" >inj.out 2>/dev/null
S
{ timeout 20 ntrm term -e sh inj.sh >/dev/null 2>&1; echo $? >inj.st; } &
win; sleep 0.8; key Return; sleep 1; key Escape; waitfile inj.st
check no-injection none "$([ -e injected ] && echo ran || echo none)"

# an empty line in a menu, and a popup for a view that is not on screen
cat >pop.sh <<'S'
printf '%s\n' ':: menu m <<E' 'Open' '' 'More' 'E' ':: view hidden' 'h' ':: view main' one \
	':: popup m' ':: view hidden' ':: popup m' ':: view main' ':: popup m'
sleep 1
echo ':: close'
S
{ timeout 20 ntrm exec --window sh pop.sh >/dev/null 2>pop.err; echo $? >pop.st; } &
waitfile pop.st
check popup-hidden-view "0 0" "$(cat pop.st) $(grep -c -E 'CRITICAL|Sanitizer|runtime error' pop.err)"

# closed before its program has started
for i in 1 2 3 4 5; do timeout 10 ntrm exec --window sh -c 'echo ":: term run=\"sleep 5\""; echo ":: close"' >/dev/null 2>>early.err; done
check early-close 0 "$(grep -c -E 'CRITICAL|Sanitizer|runtime error' early.err)"

# `items list=': the same list again keeps the item under the cursor, another
# list starts afresh
cat >list.sh <<'S'
printf '%s\n' ':: items list=here <<E' a b c E
sleep 1.5
printf '%s\n' ':: items list=here <<E' new a b c E
S
relist() {  # NAME-OF-SECOND-LIST
	sed "3s/list=here/list=$1/" list.sh >list2.sh
	{ sh list2.sh; sleep 6; } | timeout 20 ntrm script --window >list.out 2>/dev/null &
	LP=$!
	win; key Down; sleep 2; key Return; wait $LP
	sed -n 2p list.out
}
check same-list-keeps-cursor b "$(relist here)"
check other-list-starts-over new "$(relist there)"

# `on-eof=close': the window goes with its writer
printf '%s\n' ':: window on-eof=close bg=#202040 fg=#ff8800' ':: set layout=bar gap=0' \
	':: item "x" id=x ellipsize=on' ':: item "" id=y' | { timeout 10 ntrm script --window >eof.out 2>eof.err; echo $? >eof.st; }
check on-eof-close "0 0" "$(cat eof.st) $(grep -c -E '^error|CRITICAL|Sanitizer|runtime error' eof.out eof.err | awk -F: '{ n += $2 } END { print n + 0 }')"

# a popup terminal has the size asked for in cells, and Esc closes it
if [ -z "$WL" ]; then
	rm -f popup.out
	timeout 10 ntrm term --popup --size=40x6c -e sh -c 'sleep 1; stty size >popup.out; sleep 30' >/dev/null 2>&1 &
	TP=$!
	win; waitfile popup.out
	check popup-cells "6 40" "$(cat popup.out)"
	key Escape; wait $TP
	check popup-escape 0 "$?"
fi

# Alt and a toolbar button's letter press it; a binding comes first
printf '%s\n' ':: item "Next" at=toolbar id=next' ':: item "Neat" at=toolbar id=neat' \
	':: bind alt-e emit name=bound' ':: item a' >alt.in
{ cat alt.in; sleep 5; } | timeout 10 ntrm script --window >alt.out 2>/dev/null &
TP=$!
win; key alt+e; key alt+n; key alt+a; sleep 0.5; wait $TP
check alt-letter "bound next neat " "$(awk '$1 == "emit" { printf "bound " } $1 == "click" { sub(/.* id=/, ""); sub(/ .*/, ""); printf "%s ", $0 }' alt.out)"

# the start menu shows a found file in fmz (a stand-in that notes its arguments)
mkdir -p fake; printf '#!/bin/sh\n[ "$1" = --bookmarks ] || echo "$*" >"%s/fmz.args"\n' "$PWD" >fake/fmz
chmod +x fake/fmz
PATH="$PWD/fake:$PATH" NTRM_SEARCH_CMD="echo $PWD/found-{}" timeout 15 ntrm menu start >/dev/null 2>start.err &
TP=$!
win; key z; key z; key q; key x; sleep 1.5; key Return; waitfile fmz.args; wait $TP
check start-reveals-file "--menu ntrm --select $PWD/found-zzqx" "$(cat fmz.args 2>/dev/null)"

# `narrow=drawer': in a narrow window the second pane is out of the way until
# asked for; it can be taken off the screen and put back
cat >drawer.sh <<'S'
printf '%s\n' ':: window size=360x400' ':: view a closes=window' one ':: view b closes=window' two \
	':: show a' ':: show b at=right narrow-below=520 narrow=drawer' ':: hide b' ':: show b at=right narrow-below=520 narrow=drawer'
sleep 6
S
drawer() {  # KEYS...
	{ sh drawer.sh | timeout 15 ntrm script --window >drawer.out 2>drawer.err; } &
	TP=$!
	win; sleep 1; for k; do key "$k"; sleep 0.5; done; wait $TP
	echo "$(grep -c -E 'CRITICAL|Sanitizer|runtime error' drawer.err) $(grep -E -o '(one|two)' drawer.out | head -n1)"
}
check drawer-folded "0 one" "$(drawer Return)"
check drawer-opened "0 two" "$(drawer Right Return)"
check drawer-escape "0 one" "$(drawer Right Escape Return)"

# `group=dirs': a link to a folder stays before a file that matches better, unless
# only the file has what was typed as it is
mkdir -p grp/target; : >grp/ab; : >grp/a-b; ln -s target grp/a-long-b
grouped() {
	{ { printf '%s\n' ":: set base=$PWD/grp files=on group=dirs" "$@"; sleep 4; } |
		timeout 15 ntrm script --window >grp.out 2>grp.err; } &
	TP=$!
	win; sleep 0.5; key a; key b; key Return; wait $TP
	sed -n 2p grp.out
}
check dirs-first-filtered a-long-b "$(grouped a-b a-long-b)"
check whole-before-dirs ab "$(grouped a-long-b ab)"

# ---- what a script asks of a Wayland desktop
if [ -n "$WL" ] && command -v wl-paste >/dev/null; then
	{ (printf ':: clip copy <<E\nfrom a script\nE\n:: item a\n'; sleep 4) | timeout 8 ntrm script >/dev/null 2>&1; } &
	TP=$!
	sleep 2.5; check wayland-clip-copy "from a script" "$(timeout 3 wl-paste 2>/dev/null)"
	wait $TP
	(printf ':: source windows\n'; sleep 2) | timeout 8 ntrm script >win.out 2>/dev/null
	check wayland-windows 0 "$(grep -c '^error' win.out)"
	pkill -x wl-copy 2>/dev/null
fi

# ---- the terminal
cat >inline.sh <<'S'
printf 'a\nb\nc\n' | ntrm menu >inline.out
echo $? >inline.st
for d in "$XDG_RUNTIME_DIR"/ntrm/*/; do stat -c %a "$d" "$d/key" 2>/dev/null; break; done | tr '\n' ' ' >perm.out
# a forged escape, as any file printed to the terminal could carry
printf '\033_ntrm;0000000000000000;x;%s\033\\' "$(printf ':: item pwn run="touch pwned"\n' | base64 -w0)"
sleep 0.5
echo done >forged.st
sleep 1
S
{ timeout 30 ntrm term -e sh inline.sh >term.log 2>&1; } &
TP=$!
win; sleep 2; key Down; key Down; key Return; waitfile inline.st
check inline-choice c "$(cat inline.out)"
check inline-status 0 "$(cat inline.st)"
waitfile forged.st
click 60 60
wait $TP
check forged-escape none "$([ -e pwned ] && echo ran || echo none)"
check registry-modes "700 600 " "$(cat perm.out)"
check registry-empty "" "$(find "$XDG_RUNTIME_DIR/ntrm" -mindepth 1 ! -name tty 2>/dev/null)"

# ---- a terminal that appears only when needed
# logging alone shows nothing; the full screen and a prompt do
timeout 20 ntrm term --lazy -e sh -c 'echo log; echo log >&2; sleep 1.5; touch quiet.done' >/dev/null 2>&1 &
TP=$!
sleep 1
if [ -z "$WL" ]; then
	check lazy-hidden "" "$(xdotool search --onlyvisible --class ntrm 2>/dev/null)"
fi
wait $TP
check lazy-exit "0 yes" "$? $([ -e quiet.done ] && echo yes)"
timeout 20 ntrm term --lazy -e sh -c 'printf "go? "; read a; echo "$a" >lazy.out' >/dev/null 2>&1 &
TP=$!
win; sleep 0.5; key y; key Return; waitfile lazy.out
check lazy-prompt y "$(cat lazy.out 2>/dev/null)"
wait $TP
timeout 20 ntrm term --lazy -e sh -c 'printf "\033[?1049h"; stty raw; dd bs=1 count=1 of=lazy.key 2>/dev/null' >/dev/null 2>&1 &
TP=$!
win; sleep 0.5; key k; waitfile lazy.key
check lazy-screen k "$(cat lazy.key 2>/dev/null)"
wait $TP

# ---- `$' in the start menu runs what was typed
rm -f typed.out
timeout 20 env NTRM_SEARCH_CMD=true ntrm menu start >/dev/null 2>&1 &
TP=$!
win; sleep 1; xdotool type --delay 30 '$ echo ran >typed.out'; sleep 0.3; key Return; waitfile typed.out
check start-shell ran "$(cat typed.out 2>/dev/null)"
wait $TP

# ---- a picture held for a program without a controlling terminal (Emacs)
check tty-not-a-tty 2 "$(ntrm show --tty=/etc/passwd x.png >/dev/null 2>&1; echo $?)"
cat >hold.sh <<'S'
t=$(tty)
setsid -w ntrm --inside --tty="$t"; in=$?
mkfifo moves
setsid ntrm show --hold --tty="$t" --pos=2,1 --size=20x5 "$0" <moves >/dev/null 2>hold.err &
p=$!
exec 3>moves
sleep 1; echo ':: window size=20x3 pos=4,2 clip=0,5' >&3
sleep 0.5; kill -0 $p; alive=$?
kill $p; wait $p
echo "$in $alive $(wc -c <hold.err | tr -d ' ')" >hold.out
S
timeout 20 ntrm term -e sh hold.sh >/dev/null 2>&1 &
TP=$!
waitfile hold.out
check show-hold "0 0 0" "$(cat hold.out 2>/dev/null)"
wait $TP

# ---- a key for an inline element, from outside of it
cat >keyed.sh <<'S'
# nothing shown: the program in the terminal gets nothing
ntrm key --pid="$PPID" ctrl-q; none=$?
printf 'one\ntwo\n:: bind ctrl-q emit quit\n:: set stay=on\n' | ntrm script --inline >keyed.ev &
sleep 1.5
ntrm key --pid="$PPID" ctrl-y; unbound=$?
ntrm key ctrl-y ctrl-q; bound=$?
sleep 0.3
ntrm key esc; esc=$?
wait
echo "$none $unbound $bound $esc $(grep -c 'name=quit' keyed.ev)" >keyed.out
S
timeout 20 ntrm term -e sh keyed.sh >/dev/null 2>&1 &
TP=$!
waitfile keyed.out
check key-command "1 1 0 0 1" "$(cat keyed.out 2>/dev/null)"
wait $TP
check key-usage "2 2 1" "$(ntrm key 2>/dev/null; echo $?) $(ntrm key --pid=x esc 2>/dev/null; echo $?) $(ntrm key --pid=1 esc; echo $?)"

# a choice in part is not what was typed; a key of a dialog answers with its line
cat >pick.sh <<'S'
eval "$(ntrm shell-lib)"
printf 'Folder\nFile\n' | nt_block 'ask p kind=pick free=typed'
nt_event; a="$ev_button $ev_vals"
printf 'sda\nsdb\n' | nt_block 'ask q kind=pick free=on keys="ctrl-u"'
nt_event; echo "$a, $ev_button $ev_vals" >pick.out
S
timeout 20 ntrm exec --window sh pick.sh >/dev/null 2>&1 &
TP=$!
win; sleep 0.5; key f; key i; key Return; sleep 0.7; key Down; key ctrl+u; waitfile pick.out
check pick-typed-key "ok fi, ctrl-u sdb" "$(cat pick.out 2>/dev/null)"
wait $TP

# a terminal lets go of the directory it was opened in; its program does not
if [ -z "$WL" ]; then
	mkdir -p busy
	(cd busy && exec timeout 20 ntrm term -e sh -c 'pwd >../busy.pwd; sleep 4') >/dev/null 2>&1 &
	TP=$!
	waitfile busy.pwd; sleep 0.7
	check term-leaves-directory "$T/busy /" "$(cat busy.pwd) $(readlink "/proc/$(pgrep -nx ntrm-ui)/cwd")"
	wait $TP
fi

# much content, sent beside the terminal stream, arrives whole and in order
cat >many.sh <<'S'
{ seq 3000; echo ':: bind ctrl-t emit last'; echo ':: set cursor=2999'; } | ntrm script --inline >many.ev &
sleep 2; ntrm key ctrl-t; sleep 0.3; ntrm key enter; sleep 0.5; cp many.ev many.out; ntrm key esc; wait
S
timeout 20 ntrm term -e sh many.sh >/dev/null 2>&1 &
TP=$!
waitfile many.out; sleep 0.2
check inline-many 2 "$(grep -c '^3000$' many.out)"
wait $TP

# the terminal has the colors of the theme, or its own; a theme's ntrm.css is read
mkdir -p "$HOME/.themes/tt/gtk-4.0"
printf '@define-color theme_base_color #123456;\n@define-color theme_text_color #fedcba;\n' >"$HOME/.themes/tt/gtk-4.0/gtk.css"
printf 'window { no-such-property: 1; }\n' >"$HOME/.themes/tt/gtk-4.0/ntrm.css"
cat >osc.sh <<'S'
stty raw -echo min 0 time 10
printf '\033]11;?\007'; r=$(dd bs=64 count=1 2>/dev/null)
printf '\033]10;?\007'; r="$r $(dd bs=64 count=1 2>/dev/null)"
stty sane; printf '%s\n' "$r" | grep -ao 'rgb:[0-9a-f/]*' | tr '\n' ' ' >"$1"
S
GTK_THEME=tt timeout 20 ntrm term -e sh osc.sh osc1.out >/dev/null 2>theme.err
check theme-colors "rgb:1212/3434/5656 rgb:fefe/dcdc/baba " "$(cat osc1.out)"
check theme-ntrm-css 1 "$(grep -c 'ntrm: theme: .*no-such-property' theme.err)"
GTK_THEME=tt timeout 20 ntrm term --background=#ffffff -e sh osc.sh osc2.out >/dev/null 2>&1
check own-background "rgb:ffff/ffff/ffff rgb:0000/0000/0000 " "$(cat osc2.out)"
GTK_THEME=no-such-theme timeout 20 ntrm term -e true >/dev/null 2>&1
check theme-missing 0 $?

# a search box that comes where a path bar was takes what is typed
(printf ':: window title=t\n:: set path=/tmp status=x\n:: bind f5 emit go\nalpha\nbeta\n'; sleep 3
 printf ':: set path=\n:: items list=b <<E\ngamma\ndelta\nE\n'; sleep 5) |
	timeout 20 ntrm script --window >path.out 2>/dev/null &
TP=$!
win; sleep 3.2
key e; key l; key Return
check typed-after-path 1 "$(grep -c delta path.out)"
wait $TP

# with report= the order and the layout are the script's: told, and not applied
(printf ':: window title=t\n:: set report=layout,sort columns="Name:0"\n:: bind f5 sort Name\n:: bind f6 layout-list\n'
 printf ':: items list=a layout=table sort=none <<E\nbb\naa\nE\n'; sleep 4) |
	timeout 20 ntrm script --window >own.out 2>/dev/null &
TP=$!
win; key F5; key F6; key Return
check own-order "sort bb layout accept bb" "$(sed 's/ .*//' own.out | grep -v closed | tr '\n' ' ' | sed 's/ $//')"
check own-names "name=Name name=list" "$(grep -o 'name=[A-Za-z:]*' own.out | tr '\n' ' ' | sed 's/ $//')"
wait $TP

# a menu's `sort COL:desc' starts with the last one, and turns round
(printf ':: window title=t\n:: bind f5 sort text:desc\na\nc\nb\n'; sleep 4) |
	timeout 20 ntrm script --window >desc.out 2>/dev/null &
TP=$!
win; key F5; key Home; key Return
wait $TP
check sort-desc c "$(sed -n 2p desc.out)"

# what has the typed text whole is before what has only its letters
cat >rank.sh <<'S'
eval "$(ntrm shell-lib)"
L='/work/smartgrid_security\nencfs /data/public\n/dev/sdc1\nsd_x_c\n'
printf "$L" | nt_block 'ask p kind=pick free=on'
nt_event; a=$ev_vals
printf "$L" | nt_block 'ask q kind=pick'
nt_event; echo "$a|$ev_vals" >rank.out
S
timeout 20 ntrm exec --window sh rank.sh >/dev/null 2>&1 &
TP=$!
win; sleep 0.5; key s; key d; key c; key Return; sleep 0.7; key s; key d; key c; key Down; key Up; key Return; waitfile rank.out
check pick-rank "/dev/sdc1|/dev/sdc1" "$(cat rank.out 2>/dev/null)"

# a mosaic: the arrows go by where the items are, not by their order
mosaic() {
	{ { printf '%s\n' ":: set layout=mosaic" ":: item c size=960x540 pos=960,0" ":: item a size=960x540 pos=0,0" \
		":: item d size=960x540 pos=960,540" ":: item b size=960x540 pos=0,540" ":: item bad size=9x at=toolbar"; sleep 4; } |
		timeout 15 ntrm script --window >mosaic.out 2>mosaic.err; } &
	TP=$!
	win; sleep 0.5
	for k; do key "$k"; sleep 0.1; done
	key Return; wait $TP
	tail -n 1 mosaic.out
}
check mosaic-down d "$(mosaic Down)"
check mosaic-left b "$(mosaic Down Left)"
check mosaic-home a "$(mosaic Down Home)"
check mosaic-bad-size "bad size" "$(sed -n 2p mosaic.out)"

# groups: by where the items are in them, and from one to another at its cursor
groups() {
	{ { printf '%s\n' ":: set layout=mosaic cursor=value:a" ":: group g size=100x50 cursor=b text=G pos=0,0 open=on" ":: group h size=100x50 cursor=d pos=0,0" \
		":: item a group=g size=50x50 pos=0,0" ":: item b group=g size=50x50 pos=50,0" ":: item c group=h size=50x50 pos=0,0" \
		":: item d group=h size=50x50 pos=50,0" ":: item out" ":: group bad size=5"; sleep 4; } |
		timeout 15 ntrm script --window >mosaic.out 2>mosaic.err; } &
	TP=$!
	win; sleep 0.5
	for k; do key "$k"; sleep 0.1; done
	key Return; wait $TP
	tail -n 1 mosaic.out
}
check groups-right b "$(groups Right)"
check groups-enter c "$(groups Right Right)"
check groups-back a "$(groups Right Right Right Left Left Left)"
check groups-bad "a group needs a name and a size" "$(sed -n 2p mosaic.out)"

# colors of its own reach all of a window; what matches is tinted, and only that
if [ -z "$WL" ] && command -v xwd >/dev/null && command -v python3 >/dev/null; then
	cat >px.py <<'S'
import struct, sys
d = sys.stdin.buffer.read()
h = struct.unpack(">25I", d[:100])
p = d[h[0] + 12 * h[19]:]
n = {}
for y in range(h[5]):
    for x in range(h[4]):
        o = y * h[12] + 4 * x
        c = (p[o + 2], p[o + 1], p[o])
        n[c] = n.get(c, 0) + 1
near = lambda c: sum(k for q, k in n.items() if max(abs(a - b) for a, b in zip(q, c)) < 4)
print("light" if near((250, 250, 250)) > 50 else "dark", "tint" if near((72, 72, 115)) > 100 else "none")
S
	printf 'README\nMakefile\nalready\n' | GTK_THEME=Adwaita timeout 30 ntrm menu --window \
		--nb=#101040 --nf=#e0e0ff --sb=#ffcc00 --sf=#000000 >/dev/null 2>&1 &
	TP=$!
	win
	check own-colors "dark none" "$(xwd -silent -id "$W" | python3 px.py)"
	xdotool type rea; sleep 0.5
	check highlight "dark tint" "$(xwd -silent -id "$W" | python3 px.py)"
	key BackSpace; key BackSpace; key BackSpace
	check highlight-gone "dark none" "$(xwd -silent -id "$W" | python3 px.py)"
	key Escape; wait $TP
fi

# a small file that unpacks to 1.2 GB is shown, in little memory
if [ -z "$WL" ] && command -v python3 >/dev/null; then
	python3 - >bomb.png <<'S'
import sys, zlib, struct
def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
n = 20000
z = zlib.compressobj()
d = b"".join(z.compress(bytes(1 + 3 * n)) for _ in range(n)) + z.flush()
sys.stdout.buffer.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", n, n, 8, 2, 0, 0, 0)) + chunk(b"IDAT", d) + chunk(b"IEND", b""))
S
	timeout 30 ntrm show --window bomb.png >/dev/null 2>&1 &
	TP=$!
	win; sleep 6
	peak=$(awk '/VmHWM/ { print int($2 / 1024) }' "/proc/$(pgrep -nx ntrm-ui)/status")
	check image-bomb small "$([ "${peak:-9999}" -lt 400 ] && echo small || echo "$peak MB")"
	kill $TP; wait $TP 2>/dev/null
fi
if command -v emacs >/dev/null; then
	cp "$ROOT/extras/plugins/emacs/ntrm-mode.el" .
	check emacs-compiles "0 0" "$(emacs -Q --batch -f batch-byte-compile ntrm-mode.el >elc.log 2>&1; echo "$? $(grep -c -E 'Warning|Error' elc.log)")"
fi

# ---- tmux
if command -v tmux >/dev/null; then
	printf 'set -g allow-passthrough on\nset -g status off\n' >tmux.conf
	cat >pane.sh <<'S'
printf 'x\ny\n' | ntrm menu >tmux.out 2>tmux.err
echo $? >tmux.st
S
	timeout 30 ntrm term -e tmux -L "ntrm-test-$$" -f tmux.conf new-session sh pane.sh >tmux.log 2>&1 &
	TP=$!
	win; sleep 2; key Down; key Return; waitfile tmux.st
	check tmux-inline "y 0" "$(cat tmux.out 2>/dev/null) $(cat tmux.st 2>/dev/null)"
	check tmux-inline-quiet "" "$(cat tmux.err 2>/dev/null)"
	tmux -L "ntrm-test-$$" kill-server 2>/dev/null
	wait $TP
	# a full cover asked for in the right pane stays out of the left one
	if [ -z "$WL" ]; then
		cat >split.sh <<'S'
tmux split-window -h 'printf "x\ny\n" | ntrm menu --mode=replace >split.out; echo $? >split.st'
sleep 30
S
		timeout 30 ntrm term -e tmux -L "ntrm-split-$$" -f tmux.conf new-session sh split.sh >split.log 2>&1 &
		TP=$!
		win; sleep 2
		# the second row, first left of the border, then right of it
		xdotool mousemove 100 87 click 1; sleep 0.7
		check tmux-pane-left "" "$(cat split.out 2>/dev/null)"
		xdotool mousemove 600 87 click 1; waitfile split.st
		check tmux-pane-cover "y 0" "$(cat split.out 2>/dev/null) $(cat split.st 2>/dev/null)"
		tmux -L "ntrm-split-$$" kill-server 2>/dev/null
		wait $TP
	fi
else
	echo "skip: tmux is not installed"
fi

[ $fails = 0 ] && echo "all tests passed" || echo "$fails test(s) failed"
[ $fails = 0 ]
