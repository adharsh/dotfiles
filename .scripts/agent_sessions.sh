#!/bin/bash
# Collects the Claude Code and Antigravity CLI (agy) sessions for the i3 bar: this laptop's,
# and those on each ssh host listed in ~/.config/agent-sessions/hosts (one per line, # for
# comments). That file stays out of this public repo, as do any settings in
# ~/.config/agent-sessions/env.
# For each, $XDG_RUNTIME_DIR/agent-sessions/<host>.json (local.json for this laptop) holds
# its sessions (see poll), a few seconds old at most; .scripts/i3status_stt.sh draws them.
# Each host needs jq (and python3 to inspect agy's SQLite state). Run by the agent-sessions
# user service.
#
# A host gets one ssh connection that runs the poll loop there. Nothing is left behind: once
# the host sees the connection is gone, which can take it a minute or two, the loop's next
# write fails and it ends. When the connection drops, its sessions leave the bar and it's
# tried again a minute later, except while its ssh certificate has expired, since connecting
# then could start a browser login: that's left for you to do.

run="${XDG_RUNTIME_DIR:-/run/user/$UID}/agent-sessions"
hosts="$HOME/.config/agent-sessions/hosts"
# Prints the sessions as a line of JSON every 3 seconds, here or on a host.
#
# Claude Code: for each live session, its own file (which also says when its status last
# changed) and the title Claude gave it (its aiTitle, also its terminal's title), the last
# one in its log. Only sessions you work in count: a claude -p run, or another program's
# through the Agent SDK, is left out (their entrypoint starts with sdk, where a terminal's
# is cli; a file with no entrypoint, from an older Claude Code, counts). Which sessions are
# live comes from claude agents, which takes a fifth of a second of CPU, so it runs only when
# a session file comes or goes, and once a minute for one that crashed.
#
# Antigravity CLI (agy): each agy you work in: one with a terminal on its stdin, with its
# folder in /proc/<pid>/cwd, and, once you've sent it something, its conversation in the
# ~/.gemini/antigravity-cli/presence/<id>.lock it holds open. Left out:
# agy acp, agy -p, and an agy a program drives (research-feed's rf-daily runs feed it
# stream-json through a pipe; their claude -p calls are left out by entrypoint, as above),
# whose stdin isn't a terminal. Only the pids agy keeps a crashes/crash_<pid>_*.log for are
# looked at, which is cheap, so they're checked every tick (picking up /new or /resume right
# away), and a host where no agy runs costs nothing. Status comes from the
# conversation's SQLite steps table and, with .scripts/agy_title.sh as agy's "title" command
# (in ~/.gemini/antigravity-cli/settings.json), from what it caches: agy's agent_state
# (which also flags permission prompts and questions as "reviewing") and the title it gave the
# window, which the bar looks for when you two-finger tap the session. Without that, the title
# comes from annotations/<id>.pbtxt or conversation_summaries.db. An agy you haven't sent
# anything yet has no conversation: it waits for you, with its folder for a title, as
# agy_title.sh titles its window until then, and none of those files are read for it.
# On an ssh host there's no copy of this repo, so for the tap to find an agy's window there,
# copy agy_title.sh over and set it as agy's "title" command there, as initialize.sh does here.
#
# A session in one of your Slurm jobs has its files (~/.claude/sessions/<pid>.json or
# ~/.gemini/antigravity-cli/crashes/crash_<pid>_*.log) in the shared home, but runs on the
# job's node, which this node can't see, so that node is asked over ssh: the cluster lets you
# in while your job runs there. Which nodes those are, squeue tells, but only when a file
# comes that no session owns and that hasn't been looked for, so Slurm is barely asked. A
# node with no sessions is dropped; one that doesn't answer keeps its sessions for 3 more
# tries.
read -r -d '' poll <<'EOF'
PATH="$HOME/.local/bin:$PATH"
tab=$(printf '\t')

# scan_agy: puts in $agy_found an "agy<TAB>pid<TAB>id<TAB>-<TAB>start<TAB>cwd" line for each agy
# here that you work in (see above), id being its conversation's, or empty before it has one,
# and start when it started, in seconds since 1970. Kept as text too, to send to a Slurm node
# (see agents).
agy_scan=$(cat <<'AGY_EOF'
agy_ok='' agy_no=''  # " pid:start " of each agy found to be yours, or not (checked once each)
scan_agy() {
    agy_found=''
    [ -n "$btime" ] || while read -r key value; do
        [ "$key" = btime ] && btime=$value && break
    done </proc/stat
    # agy writes crashes/crash_<pid>_<id>.log when it starts and deletes it when it ends, so
    # only those pids are looked at, with no ps over every process: a login node where no agy
    # runs costs nothing here. A pid left by a crash is skipped, unless it's an agy again.
    for f in "$HOME"/.gemini/antigravity-cli/crashes/crash_*_*.log; do
        [ -e "$f" ] || continue
        pid=${f##*/crash_}
        pid=${pid%%_*}
        p=/proc/$pid
        { read -r stat <"$p/stat"; } 2>/dev/null || continue
        case $stat in "$pid (agy) "*) ;; *) continue ;; esac
        # The fields after its name: the 20th is when it started, in 1/100 s after boot
        set -- ${stat##*) }
        key="$pid:${20}"
        case $agy_no in *" $key "*) continue ;; esac
        case $agy_ok in
            *" $key "*) ;;
            *)
                if case $(readlink "$p/fd/0" 2>/dev/null) in /dev/pts/* | /dev/tty*) true ;; *) false ;; esac &&
                    tr '\n\0' ' \n' <"$p/cmdline" 2>/dev/null | awk '
                        NR == 2 && $0 == "acp" { exit 1 }
                        NR > 1 && ($0 == "-p" || $0 == "--print" || $0 == "--prompt" || $0 ~ /^--(print|prompt)=/) { exit 1 }
                    '; then
                    agy_ok="$agy_ok $key "
                else
                    agy_no="$agy_no $key "
                    continue
                fi
                ;;
        esac
        # Its folder and its open files, in one readlink (one per file would cost 30 times
        # more), for the conversation it has open now, which /new or /resume changes
        found=$(readlink "$p/cwd" "$p"/fd/* 2>/dev/null | awk -v pid="$pid" -v start=$((btime + ${20} / 100)) '
            NR == 1 { cwd = $0 }
            /\/\.gemini\/antigravity-cli\/presence\/[0-9a-f-]+\.lock$/ { n = split($0, part, "/"); id = part[n]; sub(/\.lock$/, "", id) }
            END { if (NR) printf "agy\t%s\t%s\t-\t%s\t%s\n", pid, id, start, cwd }')
        [ -n "$found" ] && agy_found="$agy_found$found
"
    done
}
AGY_EOF
)
eval "$agy_scan"

# agents [NODE]: tab-separated live sessions here (Claude Code's only; scan_agy finds agy's
# every tick) or on a Slurm compute NODE (both, in one ssh call)
agents() {
    if [ -z "$1" ]; then
        command -v claude >/dev/null 2>&1 || return 0
        out=$(claude agents --json 2>/dev/null) || return 0
        printf '%s\n' "$out" | jq -r '.[] | "claude\t\(.pid)\t\(.sessionId)\t-"' 2>/dev/null
    else
        node=$1
        out=$({ printf '%s\n' "$agy_scan"; cat <<'REMOTE_EOF'
PATH="$HOME/.local/bin:$PATH"
if command -v claude >/dev/null 2>&1; then
    c=$(claude agents --json 2>/dev/null | tr '\n' ' ')
    [ -n "$c" ] && printf 'C\t%s\n' "$c"
fi
scan_agy
printf '%s' "$agy_found"
REMOTE_EOF
        } | timeout 20 ssh -T -o BatchMode=yes -o ConnectTimeout=5 "$node" sh -s) || return
        printf '%s\n' "$out" | awk -F'\t' -v OFS='\t' -v node="$node" '$1 == "agy" { $4 = node; print }'
        printf '%s\n' "$out" | awk '/^C\t/ { sub(/^C\t/, ""); print }' |
            jq -r --arg node "$node" '.[] | "claude\t\(.pid)\t\(.sessionId)\t\($node)"' 2>/dev/null
    fi
}

# ask: puts in $live the claude sessions here and all sessions on $nodes ("node:missed tries")
ask() {
    prev=$live live=$(agents) kept=
    for entry in $nodes; do
        node=${entry%:*} misses=${entry##*:}
        if out=$(agents "$node"); then
            [ -z "$out" ] || kept="$kept $node:0" live="$live
$out"
        elif [ "$misses" -lt 3 ]; then
            kept="$kept $node:$((misses + 1))" live="$live
$(printf '%s\n' "$prev" | awk -F'\t' -v node="$node" '$4 == node')"
        fi
    done
    nodes=$kept
}

# unowned: session/crash files that no known live session owns
unowned() {
    for f in $files; do
        case $f in
            *.json)
                printf '%s\n' "$live" | grep -q "^claude${tab}${f%.json}${tab}" || echo "$f"
                ;;
            crash_*_*.log)
                pid=${f#crash_}
                pid=${pid%%_*}
                printf '%s\n%s\n' "$local_agy" "$live" | grep -q "^agy${tab}${pid}${tab}" || echo "$f"
                ;;
        esac
    done
}

# agy_reader: turns "pid<TAB>cid<TAB>start<TAB>cwd" lines on stdin into one JSON object per line
agy_reader='
import json, os, re, sqlite3, sys, time
from urllib.parse import unquote

home = os.path.expanduser("~")
agy_dir = os.path.join(home, ".gemini", "antigravity-cli")
cache_dir = os.path.join(os.environ.get("XDG_CACHE_HOME") or os.path.join(home, ".cache"), "agy-sessions")
now = time.time()

def unescape_pbtxt(s):
    out = bytearray()
    i, n = 0, len(s)
    while i < n:
        if s[i] == "\\" and i + 1 < n:
            nxt = s[i + 1]
            if nxt in "01234567":
                m = re.match(r"[0-7]{1,3}", s[i + 1:])
                out.append(int(m.group(0), 8) & 0xFF)
                i += 1 + len(m.group(0))
                continue
            esc = {"n": b" ", "r": b" ", "t": b" ", "\"": b"\"", "\x27": b"\x27", "\\": b"\\"}.get(nxt)
            out.extend(esc if esc is not None else nxt.encode("utf-8"))
            i += 2
        else:
            out.extend(s[i].encode("utf-8"))
            i += 1
    return out.decode("utf-8", errors="replace").strip()

def read_pbtxt_title(cid):
    p = os.path.join(agy_dir, "annotations", f"{cid}.pbtxt")
    try:
        with open(p, "r", encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError:
        return ""
    m = re.search(r"(?:^|\n)\s*title\s*:\s*\"((?:[^\"\\]|\\.)*)\"", text)
    return unescape_pbtxt(m.group(1)) if m else ""

def read_summary(cid):
    p = os.path.join(agy_dir, "conversation_summaries.db")
    if not os.path.exists(p):
        return "", ""
    try:
        con = sqlite3.connect(f"file:{p}?mode=ro", uri=True, timeout=0.5)
        try:
            row = con.execute(
                "SELECT title, workspace_uris FROM conversation_summaries WHERE conversation_id = ?",
                (cid,),
            ).fetchone()
        finally:
            con.close()
    except sqlite3.Error:
        return "", ""
    if not row:
        return "", ""
    title, uris = (row[0] or "").strip(), row[1] or ""
    cwd = ""
    try:
        arr = json.loads(uris)
        if arr and isinstance(arr[0], str) and arr[0].startswith("file://"):
            cwd = unquote(arr[0][7:])
    except Exception:
        pass
    return title, cwd

def transcript_has_tools(cid, step_idx):
    p = os.path.join(agy_dir, "brain", cid, ".system_generated", "logs", "transcript.jsonl")
    try:
        with open(p, "rb") as f:
            f.seek(0, os.SEEK_END)
            f.seek(max(0, f.tell() - 65536))
            chunk = f.read().decode("utf-8", errors="replace")
    except OSError:
        return False
    for line in reversed(chunk.splitlines()):
        line = line.strip()
        if not line:
            continue
        try:
            d = json.loads(line)
        except Exception:
            return False
        return d.get("step_index") == step_idx and bool(d.get("tool_calls"))
    return False

for line in sys.stdin:
    parts = line.rstrip("\n").split("\t", 3)
    if len(parts) < 3:
        continue
    try:
        pid = int(parts[0])
        cid = parts[1]
        start_sec = float(parts[2] or 0)
        cwd = parts[3] if len(parts) > 3 else ""
    except ValueError:
        continue
    if not re.fullmatch(r"[0-9a-f-]{1,64}", cid):
        continue

    cache = {}
    cp = os.path.join(cache_dir, f"{cid}.json")
    try:
        with open(cp, "r", encoding="utf-8") as f:
            cache = json.load(f)
    except Exception:
        cache = {}

    cache_updated = float(cache.get("updatedAt") or 0)
    cache_live = cache_updated > 0 and cache_updated >= start_sec - 2
    agent_state = (cache.get("agentState") or "") if cache_live else ""

    # The window title is what agy_title.sh last printed, and cached: when that cache is from this
    # process, it is the title, so the bar finds the window by it (see focus_session)
    title = ((cache.get("title") or "").strip() if cache_live else "") or read_pbtxt_title(cid)

    if not title or not cwd:
        s_title, s_cwd = read_summary(cid)
        if not title:
            title = s_title
        if not cwd:
            cwd = ((cache.get("cwd") or "") if cache_live else "") or s_cwd

    db_path = os.path.join(agy_dir, "conversations", f"{cid}.db")
    db_mtime = 0.0
    for suffix in ("", "-wal"):
        try:
            db_mtime = max(db_mtime, os.path.getmtime(db_path + suffix))
        except OSError:
            pass

    n_steps, waiting, active, last, db_ok = 0, False, False, None, True
    if os.path.exists(db_path):
        try:
            con = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=0.5)
            try:
                n_steps = con.execute("SELECT count(*) FROM steps").fetchone()[0]
                waiting = con.execute("SELECT 1 FROM steps WHERE status IN (5, 9) LIMIT 1").fetchone() is not None
                active = con.execute("SELECT 1 FROM steps WHERE status IN (1, 2, 8) LIMIT 1").fetchone() is not None
                last = con.execute("SELECT idx, step_type, status FROM steps ORDER BY idx DESC LIMIT 1").fetchone()
            finally:
                con.close()
        except sqlite3.Error:
            db_ok = False

    cache_fresh = cache_live and (cache_updated >= db_mtime - 3)

    if not db_ok:
        status, fresh = ("busy", False) if (cache_live and agent_state in ("working", "tool_use")) else ("idle", False)
    elif n_steps == 0:
        status, fresh = ("busy", False) if (cache_fresh and agent_state in ("working", "tool_use")) else ("idle", True)
    elif waiting:
        status, fresh = "idle", False
    elif active:
        status, fresh = ("idle", False) if (cache_fresh and agent_state in ("reviewing", "authenticating")) else ("busy", False)
    elif cache_fresh and agent_state in ("working", "tool_use"):
        status, fresh = "busy", False
    elif cache_fresh and agent_state in ("idle", "reviewing", "error", "authenticating"):
        status, fresh = "idle", False
    elif last and last[1] == 15 and last[2] == 3 and not transcript_has_tools(cid, last[0]):
        status, fresh = "idle", False
    elif last and (last[2] in (6, 7) or last[1] == 17):
        status, fresh = "idle", False
    elif now - db_mtime < 5:
        status, fresh = "busy", False
    else:
        status, fresh = "idle", False

    print(json.dumps({
        "tool": "agy",
        "pid": pid,
        "sessionId": cid,
        "cwd": cwd or None,
        "status": status,
        "fresh": fresh,
        "title": title or None,
    }, separators=(",", ":")))
'

seen='' checked=0 nodes='' live='' searched='' agy_sig='' agy_changed=0 agy_ran=0 agy_out='' input='' out=''
cache="${XDG_CACHE_HOME:-$HOME/.cache}/agy-sessions" agy_dir="$HOME/.gemini/antigravity-cli"
while :; do
    now=$(date +%s)
    scan_agy
    local_agy=$agy_found
    files=$(ls ~/.claude/sessions ~/.gemini/antigravity-cli/crashes 2>/dev/null)
    if [ "$files" != "$seen" ] || [ $((now - checked)) -ge 60 ]; then
        ask
        if command -v squeue >/dev/null && unowned | grep -qvxF "$searched"; then
            nodes=$(timeout 20 squeue -h -u "$(id -un)" -t RUNNING -o %N | paste -sd, |
                xargs -r scontrol show hostnames | sort -u | sed 's/$/:0/')
            ask
        fi
        searched=$(unowned) seen=$files checked=$now
        agy_ok='' agy_no=''  # check them again, now and then, so the lists stay short
    fi
    # agy_reader starts Python, which costs ten times what the rest of a tick does, so it runs
    # only when a file it reads has changed, for 10 seconds after (it calls a session working
    # if its conversation was written in the last 5), and once a minute anyway
    agy_all=$(printf '%s\n%s\n' "$local_agy" "$live" | awk -F'\t' '$1 == "agy" && $3 != "" { print $2 "\t" $3 "\t" $5 "\t" $6 }')
    if [ -z "$agy_all" ] || ! command -v python3 >/dev/null 2>&1; then
        agy_sig='' agy_out=''
    else
        paths=$agy_dir/conversation_summaries.db-wal
        for id in $(printf '%s\n' "$agy_all" | cut -f2); do
            paths="$paths $cache/$id.json $agy_dir/annotations/$id.pbtxt $agy_dir/conversations/$id.db"
            paths="$paths $agy_dir/conversations/$id.db-wal $agy_dir/brain/$id/.system_generated/logs/transcript.jsonl"
        done
        sig="$agy_all
$(stat -c '%n %.6Y %s' $paths 2>/dev/null)"
        [ "$sig" = "$agy_sig" ] || agy_sig=$sig agy_changed=$now
        if [ $((now - agy_changed)) -le 10 ] || [ $((now - agy_ran)) -ge 60 ]; then
            agy_out=$(printf '%s\n' "$agy_all" | python3 -c "$agy_reader") agy_ran=$now
        fi
    fi
    # jq takes as long as all the rest, so it runs only when what it reads has changed
    new_input=$(
        printf '%s\n' "$live" | while IFS="$tab" read -r kind pid id _; do
            [ "$kind" = claude ] && [ -n "$id" ] || continue
            cat ~/.claude/sessions/"$pid".json 2>/dev/null; echo
            tac ~/.claude/projects/*/"$id".jsonl 2>/dev/null | grep -m1 '"type":"ai-title"'
        done
        printf '%s\n' "$agy_out"
        printf '%s\n%s\n' "$local_agy" "$live"  # for each agy with no conversation yet
    )
    if [ "$new_input" != "$input" ] || [ -z "$out" ]; then
        input=$new_input
        out=$(printf '%s\n' "$input" | jq -ncR '
            # An agy you have not sent anything yet, from its scan_agy line: an id no
            # conversation has, and its folder for its title, as agy_title.sh gives its window
            def new_agy:
                split("\t") | select(length >= 6 and .[0] == "agy" and .[2] == "")
                | {tool: "agy", pid: (.[1] | tonumber? // null), sessionId: "0-\(.[1])-\(.[4])",
                   cwd: .[5], status: "idle", fresh: true,
                   title: (.[5] | split("/") | map(select(. != "")) | last)};
            [inputs | fromjson? // new_agy] | group_by(.sessionId)
            | map(add | select(.pid and (.entrypoint // "cli" | tostring | startswith("sdk") | not)))
        ') || exit
    fi
    printf '%s\n' "$out" || exit
    sleep 3
done
EOF

refresh_bar() { pkill -USR1 -x i3status; }

# follow NAME COMMAND...: keep NAME.json up to date with the poll lines COMMAND prints
follow() {
    local name=$1 line; shift
    "$@" | while read -r line; do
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

follow_host() {
    while :; do
        cert_expired "$1" ||
            follow "$1" ssh -n -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 "$1" "$poll"
        sleep 60
    done
}

mkdir -p "$run"
rm -f "$run"/*.json
trap 'trap - TERM INT; rm -f "$run"/*.json; refresh_bar; kill 0' TERM INT

follow local sh -c "$poll" &
while read -r host; do
    follow_host "$host" &
done < <(grep -vE '^\s*(#|$)' "$hosts" 2>/dev/null)
wait
