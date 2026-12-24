#!/usr/bin/env -S ntrm exec sh
# Mark several entries with Tab, Enter to take them. The list shows the files
# of the current directory, whatever characters their names hold.
eval "$(ntrm shell-lib)"

echo ':: set prompt=Files multi status="%m marked of %t"'
for f in *; do [ -e "$f" ] && printf '%s\n' "$f"; done | nt_items

while nt_event; do
    case $ev in
    accept)
        printf '%s\n' "$ev_vals" | while IFS= read -r f; do
            ls -ld -- "$f"
        done >&2
        exit 0 ;;
    abort|closed) exit 1 ;;
    esac
done
