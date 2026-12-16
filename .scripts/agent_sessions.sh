#!/bin/bash
# Keeps the sessions of your coding agents for the i3 bar: this laptop's, and those on each ssh
# host listed in ~/.config/agent-sessions/hosts (one per line, # for comments). That file stays
# out of this public repo, as do any settings in ~/.config/agent-sessions/env.
# .scripts/agent_sessions.py finds them. This runs it here and, over ssh, on each host, keeps
# what it prints in $XDG_RUNTIME_DIR/agent-sessions/<host>.json (local.json for this laptop),
# and tells the bar, .scripts/i3status_stt.sh, when that changes. Run by the agent-sessions user
# service.
#
# A host needs only python3. It gets one ssh connection, and nothing is left behind there: once
# the host sees the connection is gone, which can take it a minute or two, the program ends at
# its next print. When the connection drops, the host's sessions leave the bar and it's tried
# again a minute later, except while its ssh certificate has expired, since connecting then
# could start a browser login: that's left for you to do.

run="${XDG_RUNTIME_DIR:-/run/user/$UID}/agent-sessions"
hosts="$HOME/.config/agent-sessions/hosts"
finder="$(dirname "$0")/agent_sessions.py"
# Runs the finder from its text on stdin; add how many seconds between checks: 3 here, and 10 on
# a host, whose login node others use too
find="python3 -I -c 'import sys; source = sys.stdin.read(); exec(source)'"

refresh_bar() { pkill -USR1 -x i3status; }

# follow NAME COMMAND...: keep NAME.json up to date with the lines the finder prints, run by COMMAND
follow() {
    local name=$1 line; shift
    "$@" <"$finder" | while read -r line; do
        [ "$line" = "$(cat "$run/$name.json" 2>/dev/null)" ] && continue
        printf '%s\n' "$line" >"$run/.$name.json" && mv "$run/.$name.json" "$run/$name.json"
        refresh_bar
    done
    rm -f "$run/$name.json"
    refresh_bar
}

# cert_expired HOST: whether HOST's ssh certificate has under 5 minutes left, or can't be read.
# ssh -G runs the ssh config's Match exec commands; if one of them logs in, put what stops it
# in the env file.
cert_expired() {
    local cert expiry
    cert=$(ssh -G "$1" 2>/dev/null | awk '$1 == "certificatefile" { print $2; exit }')
    [ -n "$cert" ] || return 1  # it doesn't use one
    expiry=$(ssh-keygen -L -f "${cert/#\~/$HOME}" 2>/dev/null | sed -n 's/^ *Valid: from .* to //p')
    [ -z "$expiry" ] || (($(date -d "$expiry" +%s) < $(date +%s) + 300))
}

follow_here() {
    while :; do
        follow local sh -c "exec $find 3"
        sleep 60
    done
}

follow_host() {
    while :; do
        cert_expired "$1" ||
            follow "$1" ssh -T -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 "$1" "$find 10"
        sleep 60
    done
}

mkdir -p "$run"
rm -f "$run"/*.json
trap 'trap - TERM INT; rm -f "$run"/*.json; refresh_bar; kill 0' TERM INT

follow_here &
while read -r host; do
    follow_host "$host" &
done < <(grep -vE '^\s*(#|$)' "$hosts" 2>/dev/null)
wait
