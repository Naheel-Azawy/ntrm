#!/usr/bin/env -S ntrm exec --window sh
echo ':: window size=1400x850 title=project'

echo ':: view tree'
echo ':: set files'
echo ':: source dir . watch'
echo ':: show tree'

echo ':: view edit layout=term'
echo ':: term run="nvim --listen /tmp/nv.sock"'
echo ':: show edit at=right size=72%'

echo ':: view log layout=term'
echo ':: term run="make watch"'
echo ':: show log at=down size=25%'

while read -r ev n rest; do
    i=0; while [ "$i" -lt "$n" ]; do read -r v; i=$((i + 1)); done
    [ "$ev" = accept ] && nvim --server /tmp/nv.sock --remote "$v"
done
