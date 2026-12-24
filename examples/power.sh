#!/bin/sh
exec ntrm script <<'EOF'
:: window size=300x260 float
:: set prompt=Power search=off
:: item Lock        icon=system-lock-screen run=slock
:: item Suspend     icon=system-suspend     run="systemctl suspend"
:: item Reboot      icon=system-reboot      run="systemctl reboot" confirm
:: item "Shut down" icon=system-shutdown    run="systemctl poweroff" confirm
EOF
