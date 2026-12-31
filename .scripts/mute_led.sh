#!/bin/bash
# Follow the same default output as i3's XF86AudioMute binding.
set -eu
export LC_ALL=C
led=/sys/class/leds/platform::mute/brightness

sync_led() {
    local mute
    # An output can disappear while Bluetooth is reconnecting.
    mute=$(pactl get-sink-mute @DEFAULT_SINK@) || mute=
    if [[ $mute == 'Mute: yes' ]]; then
        echo 1 > "$led"
    else
        echo 0 > "$led"
    fi
}

# Writing zero detaches the kernel's built-in speaker trigger until reboot.
echo 0 > "$led"
stdbuf -oL pactl subscribe | {
    sync_led
    while IFS= read -r event; do
        case $event in
            *" on sink #"*|*" on server #"*) sync_led ;;
        esac
    done
}
