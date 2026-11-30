#!/bin/bash
# Lay out i3 workspace 1 at login from .config/i3/workspace-1.json, then start what fills it:
#   1. the xpad notes, tabbed together
#   2. the USB phone (scrcpy) below the alarm clock's list of alarms, tabbed with one note of its own,
#      beside a Brave window with the to-do tabs
#   3. a terminal on the tmux session ws1: flashcard-browser above day-planner on the left, and
#      research-feed's app (uv run rf serve, http://127.0.0.1:8780) on the right
# Brave's tabs come from ~/.config/workspace-1/brave-tabs (one URL per line, # for comments), which stays
# out of this public repo. Without that file there is no Brave window.
# Like workspace 8, the layout's empty slots go in first and each window fills its slot when it opens,
# found by class (and notes by window role), not by a title that changes (the phone's is its model); only
# the alarm list's slot uses its title, which is fixed. Run once at login from the i3 config.

config="${XDG_CONFIG_HOME:-$HOME/.config}"
session=ws1

# xpad opens a window for each note that isn't hidden, with the note's info file name as its window role.
# If xpad is already running, its windows are open already and won't come back to fill slots.
shown=()
if ! pgrep -xu "$UID" xpad >/dev/null; then
    mapfile -t shown < <(cd "$config/xpad" 2>/dev/null && grep -lx 'hidden 0' info-* 2>/dev/null)
fi

urls=()
[ -r "$config/workspace-1/brave-tabs" ] && mapfile -t urls < <(grep -Ev '^[[:space:]]*(#|$)' "$config/workspace-1/brave-tabs")

# Fit the layout file to the windows that will come: a slot for one note (window role ^info-...$) stays
# only if that note is shown, the notes tab's slot is repeated once for each other shown note, and Brave's
# slot goes without tabs to open, as does a container left empty. jq doesn't read the file's // comments,
# which i3 allows.
layout=$(mktemp --suffix=.json)
grep -v '^[[:space:]]*//' "$HOME/dotfiles/.config/i3/workspace-1.json" | jq --argjson brave "${#urls[@]}" '
    def role: .swallows[0].window_role // "" | ltrimstr("^") | rtrimstr("$");
    def own_note: .swallows[0].class == "^xpad$" and (role | startswith("info-"));
    [.. | objects | select(.swallows and own_note) | role] as $own
    | ($ARGS.positional - $own | length) as $notes
    | def fill:
        if .swallows then
            if own_note then select(role | IN($ARGS.positional[]))
            elif .swallows[0].class == "^xpad$" then range($notes) as $_ | .
            elif .swallows[0].class == "^Brave-browser$" and $brave == 0 then empty
            else . end
        else .nodes |= [.[] | fill] | select(.nodes != []) end;
      fill' --args "${shown[@]}" >"$layout"
i3-msg "workspace 1; append_layout $layout" >/dev/null
rm -f "$layout"

# Ids of workspace 1's slots still waiting for a window of this class. i3 drops a slot's match when a
# window fills it; an empty slot has a window too, i3's own placeholder, so .window doesn't tell.
empty_slots() {
    i3-msg -t get_tree | jq --arg class "$1" '.nodes[].nodes[].nodes[] | select(.type == "workspace" and .name == "1")
        | .. | objects | select(any(.swallows[]?; .class == $class)) | .id'
}

# Wait up to $2 seconds for the slots of class $1 to fill
wait_filled() {
    for ((i = 0; i < $2 * 2; i++)); do
        [ -z "$(empty_slots "$1")" ] && return
        sleep 0.5
    done
    return 1
}

# The same, then close any slot left, so a later window of that class (a new Brave window, say) doesn't
# get pulled into workspace 1
fill_or_close() {
    wait_filled "$@" && return
    for id in $(empty_slots "$1"); do i3-msg "[con_id=$id] kill" >/dev/null; done
}

[ ${#shown[@]} -gt 0 ] && xpad &

# The phone's slot waits for it to be plugged in, however late.
# The same adb as scrcpy's, since a different adb version restarts the adb server.
("$HOME/.scrcpy/adb" wait-for-usb-device && exec "$HOME/bin/scrcpy") &

# Brave before tmux: day-planner opens its page with xdg-open, which adds a tab to the open Brave
# window. Started first, that window could take Brave's slot instead of the to-do tabs.
if [ ${#urls[@]} -gt 0 ]; then
    "$HOME/bin/brave" --profile-directory=Default --new-window "${urls[@]}" &
    fill_or_close '^Brave-browser$' 30
fi

# The notes before the alarm clock's list, which shares a tab container with one of them
fill_or_close '^xpad$' 20

# The alarm clock's list of alarms, above the phone. dex starts the applet hidden (its autostart entry),
# and its show_alarms_list action opens the list, or closes it if open, so it's sent only while closed.
# By gdbus, since gapplication action refuses names with _ in them; the call returns only once the list
# is open, so it isn't waited on. The list opens after the notes, so that its tab, not the note's, is the
# one in front, and before the terminal, which waits up to 10 s for it, so that the terminal's tab is in
# front. Its slot waits for it however late, like the phone's (opening it from the tray icon fills it too).
alarms_open() {
    i3-msg -t get_tree | jq -e 'any(.. | .window_properties? // empty; .class == "Alarm-clock-applet" and .title == "Alarms")' >/dev/null
}
if gdbus wait --session --timeout 10 io.github.alarm-clock-applet >/dev/null 2>&1 && ! alarms_open; then
    gdbus call --session --dest io.github.alarm-clock-applet --object-path /io/github/alarm_clock_applet \
        --method org.gtk.Actions.Activate show_alarms_list '[]' '{}' >/dev/null 2>&1 &
    wait_filled '^Alarm-clock-applet$' 10
fi

# Commands typed into interactive shells, as by hand: the shell stays when one stops, and
# .bashrc puts fnm's node and npm on the PATH, which i3's environment doesn't have
if ! tmux has-session -t "=$session" 2>/dev/null; then
    left=$(tmux new-session -d -s "$session" -c "$HOME/workspace/flashcard-browser" -P -F '#{pane_id}')
    rf=$(tmux split-window -h -t "$left" -c "$HOME/workspace/research-feed" -P -F '#{pane_id}')
    # -d keeps rf's pane the active one
    planner=$(tmux split-window -d -v -t "$left" -c "$HOME/workspace/day-planner" -P -F '#{pane_id}')
    tmux send-keys -t "$left" 'npm run dev' Enter
    tmux send-keys -t "$planner" 'day-planner' Enter
    tmux send-keys -t "$rf" 'uv run rf serve' Enter
fi
gnome-terminal --role=workspace-1 -- tmux attach -t "=$session"
