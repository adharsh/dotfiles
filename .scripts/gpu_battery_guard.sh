#!/bin/bash
# On battery, let the NVIDIA GPU sleep, and ask before ending what keeps it awake.
#
# An awake GPU draws power even doing nothing. Measured here on battery, idle (whole laptop, RAPL
# psys): 20.5 W with the GPU asleep, ~30 W with an idle CUDA program holding it awake, 39 W with
# nvitop reading it every second, and ~90 W with a CUDA job busy. A paused (SIGSTOP) CUDA program
# still holds it awake: only ending it lets the GPU sleep.
#
# Every 5 s this reads the charger and the GPU's power state from sysfs, neither of which wakes it.
#   Unplugged: nvitop is frozen, so its reads stop, and thawed when plugged in. Frozen with the
#     cgroup freezer (its terminal tab's scope, only if nothing but its shell and other nvitops are
#     in it), not stopped with SIGSTOP: a shell takes its terminal back from a stopped foreground
#     job and keeps it after SIGCONT.
#   Unplugged, and the GPU still awake 20 s on: asks nvidia-smi what uses it (it's awake, so asking
#     costs nothing). A popup lists GPU users except the display server and stt's temporary engines.
#     "End them" sends the listed processes SIGINT (Ctrl+C), SIGTERM 10 s later, then SIGKILL 10 s later.
#     "Keep running" (also Enter, Escape or closing it) leaves them, and they aren't asked about
#     again until the next unplug. Plugging in closes the popup.
# Log: journalctl --user -u gpu-battery-guard

set -u

POLL=${GPU_GUARD_POLL:-5}                 # seconds between checks
AWAKE_CHECKS=${GPU_GUARD_AWAKE_CHECKS:-4} # checks in a row on battery with the GPU awake before asking
DISPLAY_SERVERS='^(Xorg|Xwayland|gnome-shell|kwin_x11|kwin_wayland)$' # never offered for ending
ME=$(id -un)

log() { echo "$*"; }

# The GPUs' runtime power state files: display-class PCI devices bound to the nvidia driver.
STATUS_FILES=()
for dev in /sys/bus/pci/drivers/nvidia/0000:*; do
    [[ $(cat "$dev/class" 2>/dev/null) == 0x03* ]] && STATUS_FILES+=("$dev/power/runtime_status")
done
if [ ${#STATUS_FILES[@]} -eq 0 ]; then
    log "No NVIDIA GPU bound to the nvidia driver: nothing to watch."
    exit 0
fi

gpu_awake() {
    local file
    for file in "${STATUS_FILES[@]}"; do
        [ "$(cat "$file" 2>/dev/null)" != suspended ] && return 0
    done
    return 1
}

# On battery: the laptop has a Mains input (it follows the USB-C charger too) and it's offline.
on_battery() {
    local supply found=
    for supply in /sys/class/power_supply/*; do
        [ "$(cat "$supply/type" 2>/dev/null)" = Mains ] || continue
        found=1
        [ "$(cat "$supply/online" 2>/dev/null)" = 1 ] && return 1
    done
    [ -n "$found" ]
}

# /proc/PID/stat fields after "PID (comm) ": 1 is the state, 2 the parent, 20 the start time.
stat_field() { sed 's/.*) //' "/proc/$1/stat" 2>/dev/null | cut -d' ' -f"$2"; }
start_time() { stat_field "$1" 20; }

# nvitop processes of mine that hold the GPU open (an editor with a file called nvitop doesn't).
nvitop_pids() {
    local pid
    for pid in $(pgrep -u "$ME" -f nvitop); do
        tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null | grep -qE '(^|/)nvitop$' || continue
        [ -n "$(find "/proc/$pid/fd" -lname '/dev/nvidia*' -print -quit 2>/dev/null)" ] && echo "$pid"
    done
}

# The systemd unit of a process's cgroup, if nothing is in it but the process, the processes it
# runs under (a terminal tab's scope: its shell), and other nvitops (others): freezing that unit
# freezes only them.
own_unit() {
    local pid=$1 others=$2 cgroup allowed p
    cgroup=$(cut -d: -f3- "/proc/$pid/cgroup" 2>/dev/null) || return 1
    allowed=" $pid ${others//$'\n'/ } "
    p=$pid
    while p=$(stat_field "$p" 2) && [ -n "$p" ] && [ "$p" -gt 1 ]; do allowed+="$p "; done
    for p in $(cat "/sys/fs/cgroup$cgroup/cgroup.procs" 2>/dev/null); do
        [[ $allowed == *" $p "* ]] || return 1
    done
    basename "$cgroup"
}

freezer_state() { systemctl --user show -p FreezerState --value "$1" 2>/dev/null; }

declare -A SHARED_LOGGED # nvitop PIDs logged as not freezable, logged once
freeze_nvitop() {
    local pid unit pids
    pids=$(nvitop_pids)
    for pid in $pids; do
        if ! unit=$(own_unit "$pid" "$pids"); then
            if [ -z "${SHARED_LOGGED[$pid]:-}" ]; then
                log "nvitop $pid shares its cgroup with other programs, so it's left running (the GPU can't sleep)"
                SHARED_LOGGED[$pid]=1
            fi
            continue
        fi
        if [ "$(freezer_state "$unit")" = running ]; then
            systemctl --user freeze "$unit" && log "Froze nvitop $pid ($unit)"
        fi
    done
}

thaw_nvitop() {
    local pid unit pids
    pids=$(nvitop_pids)
    for pid in $pids; do
        unit=$(own_unit "$pid" "$pids") || continue
        if [ "$(freezer_state "$unit")" = frozen ]; then
            systemctl --user thaw "$unit" && log "Thawed nvitop $pid ($unit)"
        fi
    done
}

# What uses the GPU, but the display server: "PID<TAB>memory" lines. Only call it with the GPU awake.
gpu_users() {
    timeout 10 nvidia-smi -q -d PIDS 2>/dev/null | awk -F' : ' -v servers="$DISPLAY_SERVERS" '
        /^ +Process ID +:/ { pid = $2 }
        /^ +Name +:/ { n = split($2, path, "/"); name = path[n] }
        /^ +Used GPU Memory +:/ { if (name !~ servers) print pid "\t" $2 }'
}

# stt stops its engines when the job ends. Match the executables so other llama servers still show up.
stt_engine() {
    local exe="/proc/$1/exe" build="$HOME/workspace/stt/build"
    [[ $exe -ef "$build/transcribe-server" || $exe -ef "$build/llama-server" ]]
}

command_of() { # PID -> its command line, cut at 80 characters
    local command
    command=$(tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null)
    command=${command% }
    [ ${#command} -gt 80 ] && command="${command:0:79}…"
    echo "${command:-?}"
}

describe() { # PID memory -> its command line, PID, memory, and owner if not me
    local owner
    owner=$(stat -c %U "/proc/$1" 2>/dev/null)
    printf '%s  (PID %s, %s%s)' "$(command_of "$1")" "$1" "$2" "$([ "$owner" != "$ME" ] && echo ", ${owner}'s")"
}

# Runs a command with the X display's variables, read now: at login this starts before X does.
in_x() {
    local vars
    mapfile -t vars < <(systemctl --user show-environment | grep -E '^(DISPLAY|XAUTHORITY|DBUS_SESSION_BUS_ADDRESS)=')
    env "${vars[@]}" "$@"
}

notify() { in_x notify-send -a 'GPU on battery' "$@"; }

POPUP=     # the popup's PID while it's open
ASKED=()   # what it asks about: "PID:start time"
declare -A KEPT # "PID:start time" -> 1, for what I chose to keep, until plugged in

ask() { # text
    in_x zenity --question --no-markup --default-cancel --icon-name=battery-caution \
        --title 'GPU on battery' --ok-label 'End them' --cancel-label 'Keep running' --width 600 \
        --text "$1" 2>/dev/null &
    POPUP=$!
}

close_popup() {
    if [ -n "$POPUP" ]; then
        kill "$POPUP" 2>/dev/null
        wait "$POPUP" 2>/dev/null
        POPUP=
    fi
}

same_process() { [ "$(start_time "$1")" = "$2" ]; } # PID start time: not ended, and not reused

# Ends what was asked about, as Ctrl+C would, then harder; then says how it went.
end_asked() {
    local entry pid start signal ended=() failed=() alive=() still
    declare -A name
    for entry in "${ASKED[@]}"; do
        pid=${entry%%:*} start=${entry#*:}
        same_process "$pid" "$start" || continue
        name[$entry]="$(command_of "$pid") (PID $pid)"
        if kill -INT "$pid" 2>/dev/null; then
            alive+=("$entry")
        else
            failed+=("${name[$entry]}")
        fi
    done
    for signal in TERM KILL ''; do
        for _ in $(seq 20); do # up to 10 s
            still=()
            for entry in "${alive[@]}"; do
                same_process "${entry%%:*}" "${entry#*:}" && still+=("$entry") || ended+=("${name[$entry]}")
            done
            alive=("${still[@]}")
            [ ${#alive[@]} -eq 0 ] && break 2
            sleep 0.5
        done
        [ -n "$signal" ] || break
        for entry in "${alive[@]}"; do
            log "${name[$entry]} still running: SIG$signal"
            kill "-$signal" "${entry%%:*}" 2>/dev/null
        done
    done
    for entry in "${alive[@]}"; do failed+=("${name[$entry]}"); done
    log "Ended: ${ended[*]:-nothing}. Couldn't end: ${failed[*]:-nothing}."
    local body=
    [ ${#ended[@]} -gt 0 ] && body+="Ended:"$'\n'"$(printf '%s\n' "${ended[@]}")"
    [ ${#failed[@]} -gt 0 ] && body+="${body:+$'\n\n'}Couldn't end (not mine, or it won't stop):"$'\n'"$(printf '%s\n' "${failed[@]}")"
    [ -n "$body" ] && notify "GPU on battery" "$body"
}

cleanup() {
    close_popup
    thaw_nvitop
}
trap cleanup EXIT
trap 'exit 0' TERM INT

battery=unknown # what the last check found: yes, no
awake=0         # checks in a row with the GPU awake, on battery
next_ask=0      # $SECONDS from which to ask nvidia-smi again
while true; do
    if on_battery; then
        [ "$battery" = yes ] || log "On battery"
        battery=yes
        freeze_nvitop
        if gpu_awake; then awake=$((awake + 1)); else awake=0; fi

        if [ -n "$POPUP" ] && ! kill -0 "$POPUP" 2>/dev/null; then # answered
            wait "$POPUP"
            answer=$?
            POPUP=
            next_ask=$((SECONDS + 30))
            if [ "$answer" = 0 ]; then
                log "Answer: end them"
                end_asked
                awake=0
            elif [ "$answer" = 1 ]; then # Keep running, Enter, Escape, or closed
                log "Answer: keep them running"
                for entry in "${ASKED[@]}"; do KEPT[$entry]=1; done
            else # it didn't show (no display yet?): ask again later
                log "The popup failed (exit $answer); asking again in a minute"
                next_ask=$((SECONDS + 60))
            fi
        fi

        if [ -z "$POPUP" ] && [ "$awake" -ge "$AWAKE_CHECKS" ] && [ "$SECONDS" -ge "$next_ask" ]; then
            ASKED=()
            lines=()
            while IFS=$'\t' read -r pid memory; do
                [ -n "$pid" ] || continue
                stt_engine "$pid" && continue
                entry="$pid:$(start_time "$pid")"
                [ -n "${KEPT[$entry]:-}" ] && continue
                ASKED+=("$entry")
                lines+=("$(describe "$pid" "$memory")")
            done < <(gpu_users)
            if [ ${#ASKED[@]} -gt 0 ]; then
                log "Asking about: ${lines[*]}"
                ask "On battery, these keep the graphics chip awake, which runs the battery down faster:

$(printf '%s\n' "${lines[@]}")
End them? Each gets Ctrl+C, and if it doesn't stop, it's terminated, then killed (20 s at most).
Plugging in closes this and keeps them."
            else
                next_ask=$((SECONDS + 60)) # awake, but nothing to ask about: look again in a minute
            fi
        fi
    else
        if [ "$battery" != no ]; then # plugged in, or just started
            [ "$battery" = yes ] && log "Plugged in"
            [ -n "$POPUP" ] && log "Closed the popup: plugged in"
            close_popup
            KEPT=()
            thaw_nvitop
            awake=0
        fi
        battery=no
    fi
    sleep "$POLL"
done
