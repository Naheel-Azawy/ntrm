#!/usr/bin/env -S ntrm exec --window sh
echo ':: window dock=top size=100%x24'
echo ':: set layout=bar'

clock() {
    while :; do
        echo ":: item \"$(date '+%a %d %H:%M')\" id=clock at=right"
        sleep 20
    done
}

battery() {
    while :; do
        b=$(cat /sys/class/power_supply/BAT0/capacity)
        if [ "$b" -lt 15 ]; then c=warn; else c=ok; fi
        echo ":: item \"bat $b%\" id=bat at=right class=$c"
        sleep 60
    done
}

desktops() {                     # desktop names are assumed to be valid ids
    bspc subscribe report | while read -r _; do
        f=$(bspc query -D -d focused --names)
        for d in $(bspc query -D --names); do
            if [ "$d" = "$f" ]; then c=focused; else c=normal; fi
            echo ":: item $d id=d$d at=left class=$c"
        done
    done
}

clock & battery & desktops &

# a click on a desktop item switches to it
while read -r ev n rest; do
    i=0; while [ "$i" -lt "$n" ]; do read -r v; i=$((i + 1)); done
    [ "$ev" = click ] && bspc desktop -f "$v"
done
