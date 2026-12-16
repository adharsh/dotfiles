#!/usr/bin/env bash
# Custom terminal window title script for the Antigravity CLI (agy).
# initialize.sh makes it the "title" command in ~/.gemini/antigravity-cli/settings.json:
#   "title": { "type": "command", "command": "/home/<you>/dotfiles/.scripts/agy_title.sh" }
# agy reads that setting when it starts, and runs this with a line of JSON on stdin each time
# its state changes.
#
# Prints "▲ <title>" (or "▲ <folder>" before a conversation has a title) so the terminal
# window — and tmux panes, via .tmux.conf's set-titles — carry the session's title like
# Claude Code's "✳ <title>". .scripts/i3status_stt.sh strips the leading mark to detect
# when you're looking at a session's window (stopping its blinking) and to focus it on
# right click.
#
# Also caches the latest agent_state and the title it printed in ~/.cache/agy-sessions/<id>.json
# (under $HOME so Slurm compute nodes share it with the login node). That's where
# .scripts/agent_sessions.py gets a session's state, also during permission prompts or
# questions ("reviewing"), and the exact text of the window's title, which the bar looks for when you
# two-finger tap the session. agy runs this only when something changes, not on a timer.

cache="${XDG_CACHE_HOME:-$HOME/.cache}/agy-sessions"
command -v jq >/dev/null 2>&1 || exit 0

now=$(printf '%(%s)T' -1)
{
    IFS= read -r id
    IFS= read -r label
    IFS= read -r record
} < <(
    jq -rc --argjson now "$now" '
        def clean: if . == null then "" else tostring | gsub("[\\r\\n]+"; " ") | sub("^ +"; "") | sub(" +$"; "") end;
        (.conversation_id // .conversationId | clean) as $id |
        (.agent_state // .agentState | clean) as $state |
        (.conversation_title // .conversationTitle | clean) as $title |
        (.workspace.current_dir // .cwd | clean) as $cwd |
        (if $title != "" then $title else ($cwd | split("/") | map(select(. != "")) | last // "") end) as $display |
        (
            $id,
            $display,
            ({conversationId: $id, agentState: $state, title: $display, cwd: $cwd, updatedAt: $now} | tojson)
        )
    ' 2>/dev/null
)

if [[ $id =~ ^[0-9a-f-]{1,64}$ && -n $record ]]; then
    mkdir -p "$cache" 2>/dev/null
    tmp="$cache/.$id.$$.tmp"
    if printf '%s\n' "$record" >"$tmp" 2>/dev/null; then
        mv -f "$tmp" "$cache/$id.json" 2>/dev/null || rm -f "$tmp"
    else
        rm -f "$tmp"
    fi
fi

if [ -n "$label" ]; then
    printf '▲ %s\n' "$label"
else
    printf '▲ agy\n'
fi
