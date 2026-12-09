#!/bin/sh
# $mod+p: Day Planner's Parked thoughts, from anywhere, and back.
#
# Pressed anywhere: to workspace 1, the planner focused, the cursor at the end
# of Parked thoughts. Pressed again while typing there: saved, the page back
# to its top, and back to the workspace you came from (staying on 1 if you
# started there). The planner's server decides which, by whether you're
# typing in them (day-planner's /__now/thoughts-key).

PLANNER=http://127.0.0.1:5173
FROM="${XDG_RUNTIME_DIR:-/tmp}/day-planner-thoughts-from"

here=$(i3-msg -t get_workspaces | jq -r '.[] | select(.focused) | .name')
[ "$here" = 1 ] && on1=true || on1=false
answer=$(curl -s -m 2 -X POST -H 'Content-Type: application/json' -d "{\"here\":$on1}" "$PLANNER/__now/thoughts-key")

case "$answer" in
  *'"open":false'*)
    notify-send -t 3000 'Parked thoughts' 'Day Planner isn’t open.' ;;
  *'"back":true'*)
    from=$(cat "$FROM" 2>/dev/null)
    rm -f "$FROM"
    [ -n "$from" ] && [ "$from" != 1 ] && i3-msg -q workspace "$from" ;;
  *'"back":false'*)
    printf '%s\n' "$here" > "$FROM"
    i3-msg -q workspace 1
    i3-msg -q '[title="Day Planner"] focus' ;;
  *)
    notify-send -t 3000 'Parked thoughts' 'Day Planner isn’t running.' ;;
esac
