#!/usr/bin/env -S ntrm exec sh
# A menu that stays open and redraws itself: type and press Enter to add a
# line, Enter on a line to remove it, Escape to leave. Nothing is saved.
eval "$(ntrm shell-lib)"

list=$(printf 'water the plants\nwrite the report')

draw() {
    echo ':: clear'
    [ -n "$list" ] && printf '%s\n' "$list" | nt_items
}

echo ':: set prompt=Todo stay empty="Nothing left" header="Enter: add typed text, or remove the line"'
echo ':: set search=substring'
draw

while nt_event; do
    case $ev in
    accept)
        if [ -n "$ev_query" ] && [ "$ev_vals" = "$ev_query" ]; then
            list=${list:+$list$nt_nl}$ev_query      # nothing matched: add it
        else
            list=$(printf '%s\n' "$list" | grep -vxF -- "$ev_vals")
        fi
        echo ':: set query=""'
        draw ;;
    abort|closed) exit 0 ;;
    esac
done
