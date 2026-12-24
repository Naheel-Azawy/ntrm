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
