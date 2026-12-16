#!/usr/bin/env bash
# i3status, with stt's dot at the left of it: orange while stt records, one dot for a
# dictation and two for a meeting (only shapes, no words, so you can tell them apart and
# people watching a shared screen can't), blue while it transcribes or analyzes a meeting,
# and nothing otherwise.
# Each is in full color for its first second, so you see it start, then dims, so it doesn't
# catch the eye on a shared screen. Being at the left, it never moves the rest of the bar.
# Next, a bell blinking red while the day planner rings a timer, an alarm or a block's end, with
# what it's for ("🔔 Order dinner", see planner_mark), for when you can't hear it, and before
# that, steady yellow, what it rings soon ("⏳ Lunch in 8m", see planner_warn); click either to
# go to the planner.
# After those come the Claude Code, Antigravity and Codex sessions (see agent_marks); click
# one to stop its blinking, or two-finger tap it (right click) to go to its window, and again
# to go back (see read_clicks).
# The i3 config's status_command runs this instead of i3status.
#
# stt writes $XDG_RUNTIME_DIR/stt/<kind>.pid while it records and <pid>.busy while it
# works, each holding the pid, and sends i3status SIGUSR1 when one comes or goes, so the
# dot follows at once. The dimming waits for i3status's next second.

run="${XDG_RUNTIME_DIR:-/run/user/$UID}/stt"
agent_run="${XDG_RUNTIME_DIR:-/run/user/$UID}/agent-sessions"
clicked="$agent_run/clicked"  # a file per session whose blinking a click stopped
bright_us=1000000

# mark GLOB BRIGHT DIM [TEXT]: TEXT (a dot if not given) if a file matching GLOB holds a
# live pid, in BRIGHT for bright_us after the newest of them was written, then in DIM
mark() {
    local file pid written newest=0 color=$3
    for file in "$run"/$1; do
        [ -f "$file" ] || continue
        { pid=$(<"$file"); } 2>/dev/null  # quiet if it went just now
        kill -0 "$pid" 2>/dev/null || continue  # left by a process that's gone
        written=$(stat -c %.6Y "$file" 2>/dev/null) || continue
        written=${written/[.,]/}
        ((written > newest)) && newest=$written
    done
    ((newest)) || return 0
    ((${EPOCHREALTIME/[.,]/} - newest < bright_us)) && color=$2
    printf '{"name":"stt","full_text":"%s","color":"%s"},' "${4:-●}" "$color"
}

blink=1 flipped=0  # so the first line shows it

# planner_mark: a bell on red, blinking to a dark red with the agents' blink, then what rings,
# while the day planner rings something you haven't answered: its server writes
# $XDG_RUNTIME_DIR/day-planner/ringing-<pid>, holding its pid, and label-<pid>, what rings
# ("Order dinner", "Focus: time’s up"), for as long as that lasts, and sends i3status SIGUSR1
# when it starts, changes and stops.
planner_run="${XDG_RUNTIME_DIR:-/run/user/$UID}/day-planner"
planner_mark() {
    local file pid label
    for file in "$planner_run"/ringing-*; do
        [ -f "$file" ] || continue
        { pid=$(<"$file"); } 2>/dev/null
        kill -0 "$pid" 2>/dev/null || continue  # left by a planner that's gone
        label=
        { label=$(<"$planner_run/label-$pid"); } 2>/dev/null
        # One line, cut short so it can't crowd the bar, then made safe for JSON
        label=${label//[[:cntrl:]]/ }
        ((${#label} > 40)) && label="${label:0:39}…"
        label=${label//\\/\\\\}
        label=${label//\"/\\\"}
        # The bell is a colour emoji, which ignores "color": the blink is its background
        printf '{"name":"planner","full_text":" 🔔 %s","color":"#ffffff","background":"%s"},' "${label:+$label }" "$( ((blink)) && echo '#e0281e' || echo '#4a1310')"
        return 0
    done
}

# planner_warn: what the day planner rings soon, steady yellow, counting down ("⏳ Lunch in 8m",
# "Focus ends in 3m"). Its server writes $XDG_RUNTIME_DIR/day-planner/warning-<pid>, a line per
# warning: when it rings, in seconds since 1970, a tab, and what for; from its warning (10 minutes
# before, or halfway for a short one) until it rings, sending i3status SIGUSR1 when that changes.
planner_warn() {
    local file pid at label left text=
    for file in "$planner_run"/warning-*; do
        [ -f "$file" ] || continue
        pid=${file##*-}
        kill -0 "$pid" 2>/dev/null || continue  # left by a planner that's gone
        while IFS=$'\t' read -r at label; do
            [[ $at =~ ^[0-9]+$ ]] || continue
            left=$((at - EPOCHSECONDS))
            ((left > 0)) || continue
            label=${label//[[:cntrl:]]/ }
            ((${#label} > 30)) && label="${label:0:29}…"
            text+="${text:+ · }$label in $(((left + 59) / 60))m"
        done <"$file" 2>/dev/null
    done
    [ -n "$text" ] || return 0
    text=${text//\\/\\\\}
    text=${text//\"/\\\"}
    printf '{"name":"planner","instance":"warn","full_text":" ⏳ %s","color":"#e8b730"},' "$text"
}

# focus_planner: the planner's window, titled by its page ("Day Planner", or "Time’s up · Day
# Planner" while it rings) and then the browser's name
focus_planner() {
    i3-msg -q '[title="^(.* · )?Day Planner( - [^-]+)?$"] focus' </dev/null >/dev/null 2>&1
}

# titled($title): in jq, for a session: whether that's the title of a window showing it. That's
# what .scripts/agent_sessions.py says its window is called, after a mark (Claude Code's ✳,
# .scripts/agy_title.sh's ▲, Codex's spinner while it works). Codex adds " | <project>", and
# "[ ! ] Action Required | " in front while it waits for you to approve something or answer a
# question, the ! blinking to a dot.
titled='def titled($title): .window as $window | $window != null and ($title
    | test("^([^ -~]+ ){0,2}(\\[ [!.] \\] Action Required \\| )?\\Q\($window)\\E( \\| [^|]*)?$"));'

# agent_marks: puts in $agents the Claude Code (✻), Antigravity CLI (▲) and Codex (■) sessions
# that .scripts/agent_sessions.sh collects: its glyph and the folder for each, after its host
# if it's not this laptop. Where that leaves two the same, each also gets its name, cut at a
# word to 20 characters, so the bar stays short. Green while the agent works, and coral when
# it's your turn, blinking to a dim coral, so you can still read it, until it works again or
# you've seen it: clicked it, or had its window focused. A session still waiting for its first
# prompt is your turn too, but steady, since you just started it. Grey if it can't tell.
agent_marks() {
    local files=("$agent_run"/*.json) now=$((${EPOCHREALTIME/[.,]/} / 1000)) state id seen text
    local -A color=([working]='#3fa66b' [turn]='#ff7a59' [dim]='#92432f' [unknown]='#6b6b6b')
    agents=
    # The blink flips about once a second: at most once per i3status line. The planner's bell
    # blinks with it, so it flips even when there are no sessions.
    ((now - flipped >= 700)) && ((blink = !blink, flipped = now))
    [ -f "${files[0]}" ] || return 0
    local focused asking=
    focused=$(xdotool getactivewindow getwindowname 2>/dev/null)
    # A Codex session that asks you something counts as working, so that comes from its window
    grep -qs '"tool": "codex"[^}]*"working"' "${files[@]}" &&
        asking=$(xdotool search --name '\[ [!.] \] Action Required \| ' getwindowname %@ 2>/dev/null)
    # A line per session: its state, its id, whether you've seen it, and its text as a JSON
    # string. Each file is a line of JSON; one that isn't is skipped, as is a session whose id
    # isn't a plain one, since a host sends it and the id becomes a file name in $clicked.
    while read -r state id seen text; do
        if [ "$state" = working ]; then
            [ -e "$clicked/$id" ] && rm -f "$clicked/$id"  # so its next turn blinks again
        elif [ "$state" = turn ]; then
            [ "$seen" = true ] && [ ! -e "$clicked/$id" ] && touch "$clicked/$id"  # like a click
            ((blink)) && [ ! -e "$clicked/$id" ] && state=dim
        fi
        agents+="{\"name\":\"agent\",\"instance\":\"$id\",\"full_text\":$text,\"color\":\"${color[$state]}\"},"
    done < <(jq -nrR --arg focused "$focused" --arg asking "$asking" "$titled"'
        [inputs | (fromjson? // [])[]? | objects | select(.id | strings | test("^[0-9a-f-]{1,64}$"))
            | .host = (input_filename | split("/") | last | rtrimstr(".json") | if . == "local" then "" else . + ":" end)
            | .label = "\({claude: "✻", agy: "▲", codex: "■"}[.tool]) \(.host)\(.folder)"]
        | group_by(.label) | map(if length > 1 then map(.label += (.name // "" | if . == "" then "" else " · " +
            if length <= 20 then . elif .[20:21] == " " then .[:20] + "…" else .[:20] | sub(" [^ ]*$"; "") + "…" end
            end)) else . end) | add // []
        | sort_by(.host, {claude: 0, agy: 1, codex: 2}[.tool])[]
        | if .tool == "codex" and .state == "working" and any(titled($asking | split("\n")[]); .) then .state = "turn" else . end
        | "\(.state) \(.id) \(.new or titled($focused)) \(.label | tojson)"
    ' "${files[@]}" 2>/dev/null)
}

# i3bar sends a line of JSON on stdin for each click, since the header asks for them. A click
# on a session stops its blinking, at once, and leaves you where you are, except a two-finger
# tap (right click), which also takes you to its window, or back where you were if you're
# already there (see focus_session).
read_clicks() {
    local line id jumped_to  # the session focus_session last took you to
    while read -r line; do
        [[ $line == *'"name":"planner"'* ]] && { focus_planner; continue; }
        [[ $line == *'"name":"agent"'* && $line =~ \"instance\":\"([0-9a-f-]+)\" ]] || continue
        id=${BASH_REMATCH[1]}
        touch "$clicked/$id"
        pkill -USR1 -x i3status
        [[ $line =~ \"button\":3[,}] ]] && focus_session "$id"
    done
}

# focus_session ID: focuses the window showing session ID, if there is one on this laptop: the
# one with its title (see titled). That's a terminal here, or one ssh'd into the session's
# host. Nothing reads stdin here, which is i3bar's clicks. If that window is already focused, it
# goes back to the window you jumped from, so a second tap undoes the first, but only if your
# last jump was to this session. An i3 mark holds the window you left (its _ hides it from
# titles, and it goes if the window closes), and read_clicks's $jumped_to the session.
focus_session() {
    local session con
    session=$(jq -c --arg id "$1" '.[]? | select(.id == $id)' \
        "$agent_run"/*.json </dev/null 2>/dev/null | head -n1)
    [ -n "$session" ] || return 0
    # Its window's id, or "here" if one showing it is focused, or nothing, as when it has no
    # title yet, so its window can't be told apart
    con=$(i3-msg -t get_tree </dev/null | jq -r --argjson session "$session" "$titled"'
        [.. | objects | select(.window) | select((.name // "") as $title | $session | titled($title))]
        | if any(.focused) then "here" else .[0].id // empty end')
    if [ "$con" = here ]; then
        [ "$jumped_to" = "$1" ] && i3-msg -q '[con_mark="^_agent_back$"] focus' </dev/null >/dev/null 2>&1
    elif [ -n "$con" ]; then
        i3-msg -q "mark --add _agent_back; [con_id=$con] focus" </dev/null
        jumped_to=$1
    fi
}
mkdir -p "$clicked"
read_clicks <&0 &

i3status "$@" </dev/null | {
    # The header, asking for clicks, and the opening bracket
    read -r line && printf '%s\n' "${line%\}},\"click_events\":true}" || exit
    read -r line && printf '%s\n' "$line" || exit
    # Then a status line per second, each "[...]" or ",[...]": the dots go first in it.
    while read -r line; do
        agent_marks  # not in $( ), which would forget the blink
        marks="$(mark meeting.pid '#e8913a' '#905a24' ●●)$(mark dictate.pid '#e8913a' '#905a24')$(mark '*.busy' '#5f87d7' '#4765a1')$(planner_mark)$(planner_warn)$agents"
        printf '%s\n' "${line%%\[*}[$marks${line#*\[}" || exit
    done
}
