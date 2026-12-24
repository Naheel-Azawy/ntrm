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
