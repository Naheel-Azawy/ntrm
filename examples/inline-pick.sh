#!/usr/bin/env -S ntrm exec sh
# Run inside an ntrm terminal (or tmux in one): the menu appears below the
# prompt. One choice, then a confirmation.
eval "$(ntrm shell-lib)"

echo ':: set prompt=Signal header="Send which signal to this shell?"'
printf 'HUP\nUSR1\nWINCH\n' | nt_items

sig=
while nt_event; do
    case $ev in
    accept)
        sig=$ev_vals
        echo ":: ask sure kind=confirm text=$(nt_quote "Send $sig?") ok=Send" ;;
    answer)
        # (to stderr: stdout belongs to the protocol)
        [ "$ev_button" = ok ] && echo "would send $sig" >&2
        exit 0 ;;
    abort|closed) exit 1 ;;
    esac
done
