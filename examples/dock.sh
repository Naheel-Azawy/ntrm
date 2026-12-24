#!/bin/sh
exec ntrm script <<'EOF'
:: window dock=bottom size=480x56 opacity=0.9
:: set layout=bar icon-size=40
:: item "" id=term  icon=utilities-terminal  run=ntrm    tip=Terminal at=center
:: item "" id=web   icon=firefox             run=firefox tip=Firefox  at=center
:: item "" id=files icon=system-file-manager run=fmz     tip=Files    at=center
EOF
