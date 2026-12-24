#!/bin/sh
# A two-pane menu from the protocol alone: what `ntrm menu start' is made of.
# Commands in `run=', `search-run=' and menu entries are split into words as
# protocol lines are (double quotes only) and started without a shell.
exec ntrm script <<'END'
:: window size=600x420
:: menu power <<P
lock	Lock	icon=system-lock-screen run="loginctl lock-session"
off	Shut down	icon=system-shutdown confirm=on run="systemctl poweroff"
P
:: view main layout=list search=fuzzy search-at=bottom placeholder="Search" closes=window history=example
:: set search-command="find . -maxdepth 3 -iname *{}*" search-run="xdg-open {}"
:: item "Text editor" when=idle run="xterm -e vi"
:: item "Calculator" when=search run="xterm -e bc"
:: item "All apps" at=footer run="ntrm menu apps"
:: view side layout=list search=off closes=window type-to=main
:: item "Home folder" run="xdg-open ."
:: item "Lock" at=footer menu=power run="loginctl lock-session"
:: show main
:: show side at=right size=38 narrow-below=480
END
