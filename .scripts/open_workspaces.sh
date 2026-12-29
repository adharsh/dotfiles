#!/bin/bash
# Reserve the leftmost terminal on every workspace except 1 before starting the apps.
# Each terminal has its own role so the windows can open in any order.

layout=$(mktemp --suffix=.json) || exit 1
trap 'rm -f "$layout"' EXIT
terminals=()
nvitop="${XDG_DATA_HOME:-$HOME/.local/share}/uv/tools/nvitop/bin/python"
for workspace in {2..10}; do
    if [ "$workspace" = 8 ]; then
        slots="$HOME/dotfiles/.config/i3/workspace-8.json"
        if [[ ! -x "$nvitop" ]]; then
            # Without the GPU layer, give System Monitor the whole tab.
            grep -v '^[[:space:]]*//' "$slots" | jq '.nodes[1] = .nodes[1].nodes[0]' >"$layout"
            slots=$layout
        fi
    else
        printf '{"swallows":[{"class":"^Gnome-terminal$","window_role":"^workspace-%s$"}]}\n' "$workspace" >"$layout"
        slots=$layout
    fi
    i3-msg -q "workspace $workspace; append_layout $slots"
    terminals+=(--window --role="workspace-$workspace")
done

# Show the usual workspaces while the apps start.
i3-msg -q 'workspace 2; workspace 1'

# If an autostart window got there first, swap our slot past each earlier sibling.
# This keeps the other windows in order, even when one of them is a tab group.
i3-msg -t get_tree | jq -r '
    .nodes[].nodes[].nodes[] | select(.type == "workspace" and .num >= 2 and .num <= 10)
    | "^workspace-\(.num)$" as $role
    | .nodes as $windows | $windows | to_entries[]
    | select(.key > 0 and any(.value | .. | objects; .swallows[0].window_role == $role))
    | .value.id as $slot | $windows[:.key] | reverse[]
    | "[con_id=\($slot)] swap container with con_id \(.id)"' |
    while read -r swap; do i3-msg -q "$swap"; done

gnome-terminal "${terminals[@]}" &
gnome-system-monitor -r &
# Use the wrapper in ~/bin even when uv's nvitop comes first on i3's PATH.
if [[ -x "$nvitop" ]]; then
    gnome-terminal --role=nvitop -- "$HOME/bin/nvitop" &
fi
"$HOME/dotfiles/.scripts/open_workspace_1.sh"

# A late terminal can select its own tab. Wait up to 10 seconds for the remaining
# slots on 8 and the tmux terminal on 1, even if one of the apps fails to start.
for ((i = 0; i < 40; i++)); do
    i3-msg -t get_tree | jq -e '
        .nodes[].nodes[].nodes[] | select(.type == "workspace" and (.num == 1 or .num == 8))
        | .num as $ws | .. | objects | .swallows[]?
        | select($ws == 8 or .window_role == "^workspace-1$")' >/dev/null || break
    sleep 0.25
done

# Leave the monitors selected for the first visit to 8. Restore 2 on the external
# display and finish on the planner tab on 1, with Brave as a fallback.
i3-msg -q '[workspace="^8$" class="^Gnome-system-monitor$"] focus' ||
    i3-msg -q '[workspace="^8$" window_role="^nvitop$"] focus'
i3-msg -q 'workspace 2; workspace 1'
i3-msg -q '[workspace="^1$" instance="^127[.]0[.]0[.]1$"] focus' ||
    i3-msg -q '[workspace="^1$" instance="^brave-browser$"] focus'
