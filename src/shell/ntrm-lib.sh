# ntrm shell library (POSIX sh). Use:  eval "$(ntrm shell-lib)"
#
#   nt_quote STRING   print STRING as a quoted value
#   nt_block CMD      print `:: CMD <<SENT', stdin, SENT (random SENT)
#   nt_items          stdin as items, whatever the lines hold
#   nt_event          read one event: ev, ev_n, ev_vals, ev_button, ev_name...
#   nt_toggle_bidi    turn right-to-left reordering of this terminal on or off;
#                     the state is kept in NT_BIDI (on or off)
#
# A window (or inline element) that stays while its content changes:
#   nt_start [OPTIONS]  run `ntrm script'; commands go to fd 3, events come
#                       from fd 4. Sets NT_DIR, NT_PID and NT_AUX (a FIFO other
#                       processes may write single commands to)
#   nt_cmd WORD...      send `:: WORD...' (quote values with nt_quote)
#   nt_stop             close it
#   NT_BIN              the ntrm program to run

nt_nl='
'

nt_quote() {
	printf '"%s"\n' "$(printf '%s' "$1" | tr '\n' ' ' | sed 's/\\/\\\\/g; s/"/\\"/g')"
}

nt_block() {
	nt_d=$(cat; echo .)
	nt_d=${nt_d%.}
	while :; do
		nt_s=NT$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
		printf '%s\n' "$nt_d" | grep -qxF "$nt_s" || break
	done
	printf ':: %s <<%s\n' "$1" "$nt_s"
	if [ -n "$nt_d" ]; then
		printf '%s' "$nt_d"
		case $nt_d in *"$nt_nl") ;; *) echo ;; esac
	fi
	printf '%s\n' "$nt_s"
}

nt_items() {
	nt_block items
}

NT_BIN=${NT_BIN:-ntrm}

nt_start() {
	NT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/ntrm.XXXXXX") || return 1
	NT_AUX=$NT_DIR/aux
	mkfifo "$NT_DIR/in" "$NT_DIR/out" "$NT_AUX" || return 1
	export NT_DIR NT_AUX
	"$NT_BIN" script --aux="$NT_AUX" "$@" < "$NT_DIR/in" > "$NT_DIR/out" &
	NT_PID=$!
	# in this order: each open waits for the other end
	exec 3> "$NT_DIR/in" 4< "$NT_DIR/out"
	# a window closed under us must not kill the script with SIGPIPE
	trap '' PIPE
}

nt_cmd() {
	printf ':: %s\n' "$*" >&3
}

nt_stop() {
	[ -n "$NT_PID" ] || return 0
	printf ':: close\n' >&3 2>/dev/null
	exec 3>&- 4<&-
	nt_i=0
	while kill -0 "$NT_PID" 2>/dev/null && [ "$nt_i" -lt 20 ]; do
		sleep 0.05
		nt_i=$((nt_i + 1))
	done
	kill "$NT_PID" 2>/dev/null
	NT_PID=
	rm -rf -- "$NT_DIR"
}

nt_event() {
	IFS= read -r nt_h || return 1
	ev=${nt_h%% *}
	nt_r=${nt_h#* }
	ev_n=${nt_r%% *}
	case $ev_n in ''|*[!0-9]*) return 1 ;; esac
	case $nt_r in *' '*) nt_r=${nt_r#* } ;; *) nt_r= ;; esac
	ev_view= ev_key= ev_query= ev_id= ev_button= ev_name= ev_entry=
	ev_from= ev_target= ev_action= ev_kind= ev_mode= ev_line= ev_at=
	while [ -n "$nt_r" ]; do
		nt_k=${nt_r%%=*}
		nt_r=${nt_r#*=}
		case $nt_r in
		'"'*)
			nt_r=${nt_r#?}
			nt_v=
			while [ -n "$nt_r" ]; do
				nt_t=${nt_r#?}
				nt_c=${nt_r%"$nt_t"}
				nt_r=$nt_t
				case $nt_c in
				'"') break ;;
				\\)
					nt_t=${nt_r#?}
					nt_c=${nt_r%"$nt_t"}
					nt_r=$nt_t ;;
				esac
				nt_v=$nt_v$nt_c
			done ;;
		*)
			nt_v=${nt_r%% *}
			case $nt_r in *' '*) nt_r=" ${nt_r#* }" ;; *) nt_r= ;; esac ;;
		esac
		nt_r=${nt_r# }
		case $nt_k in
		view|key|query|id|button|name|entry|from|target|action|kind|mode|line|at)
			eval "ev_$nt_k=\$nt_v" ;;
		esac
	done
	ev_vals=
	nt_i=0
	while [ "$nt_i" -lt "$ev_n" ]; do
		IFS= read -r nt_v || return 1
		if [ "$nt_i" -eq 0 ]; then ev_vals=$nt_v; else ev_vals=$ev_vals$nt_nl$nt_v; fi
		nt_i=$((nt_i + 1))
	done
}

# The terminal cannot be asked, so this shell remembers: source the library in
# your startup file. Without NT_BIDI, the init file says how terminals start
nt_toggle_bidi() {
	"${NT_BIN:-ntrm}" --inside || {
		echo 'nt_toggle_bidi: not in an ntrm terminal' >&2
		return 1
	}
	if [ -z "${NT_BIDI-}" ]; then
		NT_BIDI=off
		! grep -Eqs '^:: term (.* )?bidi=on( |$)' \
			"${XDG_CONFIG_HOME:-$HOME/.config}/ntrm/init" || NT_BIDI=on
	fi
	if [ "$NT_BIDI" = on ]; then nt_b=off; else nt_b=on; fi
	printf ':: term bidi=%s\n:: close\n' "$nt_b" |
		"${NT_BIN:-ntrm}" script --size=9x1 >/dev/null || return
	NT_BIDI=$nt_b
}
