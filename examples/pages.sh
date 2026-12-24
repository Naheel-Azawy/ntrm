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
