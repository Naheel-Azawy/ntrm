#!/usr/bin/env -S ntrm exec --window sh
eval "$(ntrm shell-lib)"
echo ':: set prompt=Clipboard run=off'
nt_items < "$HOME/.cache/cliphist"
nt_event && [ "$ev" = accept ] && printf '%s\n' "$ev_vals" | nt_block "clip copy"
