"""Finds the sessions of your coding agents, for the i3 bar: Claude Code, Antigravity CLI (agy)
and Codex. With a number, prints them every so many seconds, as a line of JSON:

  tool    claude, agy or codex
  id      the session's, or one made up from its process until it has one
  folder  the name of the folder it's in
  window  what its window's title calls it, or null if that can't tell it apart yet
  name    its name, or null
  state   working, turn (yours) or unknown
  new     whether it's still waiting for its first prompt

.scripts/agent_sessions.sh runs it here and on your ssh hosts, and .scripts/i3status_stt.sh
draws what it prints. A host needs nothing but python3: the program is sent to it.

It stays running and remembers what it found, so a check only looks at the few files that tell
whether something changed. That's what keeps it light on a login node that others use too.

What counts is a session you work in: one with a terminal, not claude -p, agy -p, codex exec or
another program's. Each agent says on disk what it's doing:

  Claude Code  ~/.claude/sessions/<pid>.json has it all.
  agy          Has its conversation's presence/<id>.lock open. Its state and title are what
               .scripts/agy_title.sh last wrote to ~/.cache/agy-sessions/<id>.json, so a host
               needs a copy of that script as agy's "title" command, as initialize.sh sets up
               here. Without it, the state is unknown.
  Codex        A terminal only shows its session. A server that all of them share (codex
               app-server) runs it, and has its log open and a lock, made when it was loaded.
               Nothing says which terminal shows which, so they're matched by folder, the last
               loaded first. That's right, but for a minute after you close one or type /new:
               until the server lets go of the old session, it can stand in for a new one. While
               Codex waits for you to approve something, only its window's title says so, so
               i3status_stt.sh looks at that. (The server would tell too, but asking it sends
               analytics and can change the name it goes by online.)

A session in one of your Slurm jobs has its files in the shared home, but runs on the job's
node, so that node is asked which agents run there, over ssh, which the cluster allows while
your job runs: when an agent or a session started or ended anywhere, and once a minute if it
has any.
"""
import calendar
import functools
import glob
import json
import os
import re
import subprocess
import sys
import time

HOME = os.path.expanduser("~")
CLAUDE = f"{HOME}/.claude/sessions"
AGY = f"{HOME}/.gemini/antigravity-cli"
AGY_STATES = os.path.join(os.environ.get("XDG_CACHE_HOME") or f"{HOME}/.cache", "agy-sessions")
CODEX = os.environ.get("CODEX_HOME") or f"{HOME}/.codex"
# Arguments that make them something other than a session you work in
NOT_SESSIONS = {
    "agy": {"acp", "-p", "--print", "--prompt"},
    "codex": set("exec e review login logout mcp mcp-server plugin remote-control completion update doctor sandbox "
                 "debug apply a queue archive unarchive delete cloud exec-server features help app-server".split()),
}
# Runs this program from its text on stdin, so a host needs no copy of it
RUN = "python3 -I -c 'import sys; source = sys.stdin.read(); exec(source)'"


def read_json(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def modified(path):
    try:
        return os.stat(path).st_mtime
    except OSError:
        return 0


# Processes

def start_of(pid):
    """When a process started, in 1/100 s since boot, or None if it's gone. With its pid, that
    tells it from a later process with the same pid."""
    try:
        with open(f"/proc/{pid}/stat") as f:
            return int(f.read().rpartition(")")[2].split()[19])
    except (OSError, IndexError):
        return None


def open_files(pid):
    for fd in glob.glob(f"/proc/{pid}/fd/*"):
        try:
            yield os.readlink(fd)
        except OSError:
            pass


def agent_processes():
    """Your agy and Codex processes that count, as (tool, pid, start). Codex's server does too."""
    found = []
    for pid in filter(str.isdigit, os.listdir("/proc")):
        try:
            if os.stat(f"/proc/{pid}").st_uid != os.getuid():
                continue
            with open(f"/proc/{pid}/comm") as f:
                tool = f.read().strip()
            if tool not in NOT_SESSIONS:
                continue
            with open(f"/proc/{pid}/cmdline") as f:
                arguments = f.read().split("\0")[1:]
            if tool == "codex" and "app-server" in arguments and any(a.startswith("unix://") for a in arguments):
                tool = "codex server"
            elif (NOT_SESSIONS[tool].intersection(a.partition("=")[0] for a in arguments)
                  or not os.readlink(f"/proc/{pid}/fd/0").startswith(("/dev/pts/", "/dev/tty"))):
                continue
            found.append((tool, int(pid), start_of(pid)))
        except OSError:
            pass
    return found


def find(processes):
    """What runs on this machine, for sessions() to make sense of, here or where it was asked from"""
    found = {"claude": [], "agy": [], "codex": [], "codex files": []}
    for path in glob.glob(f"{CLAUDE}/*.json"):
        start = start_of(os.path.basename(path)[:-5])
        if start and str(start) == str(read_json(path).get("procStart", start)):
            found["claude"].append(path)
    with open("/proc/stat") as f:
        boot = int(re.search(r"^btime (\d+)", f.read(), re.M).group(1))
    for tool, pid, start in processes:
        if start_of(pid) != start:
            continue
        if tool != "codex server":
            try:
                found[tool].append({"pid": pid, "start": boot + start / 100, "cwd": os.readlink(f"/proc/{pid}/cwd")})
            except OSError:
                continue
        if tool == "agy":
            locks = [f for f in open_files(pid) if f.startswith(f"{AGY}/presence/")]
            found["agy"][-1]["id"] = os.path.basename(locks[-1]).partition(".")[0] if locks else None
        else:
            found["codex files"] += [(pid, f) for f in open_files(pid)
                                     if re.search(r"/rollout-[^/]*\.jsonl$|/thread-writer-locks/[^/.]+\.lock$", f)]
    return found


# Sessions

def session(tool, id, folder, window, name, state, new=False):
    return {"tool": tool, "id": id, "folder": os.path.basename(folder) or folder, "window": window, "name": name,
            "state": state, "new": new}


def stand_in(process):
    """The id of a session that has none yet, as it waits for its first prompt"""
    return f"0-{process['pid']}-{int(process['start'])}"


def claude_session(path):
    s = read_json(path)
    if not s.get("sessionId") or str(s.get("entrypoint", "cli")).startswith("sdk"):
        return None
    # Until it has a title, or you /rename it, its name is one Claude made up
    name = s.get("name") if s.get("nameSource") in ("user", "auto") else None
    new = s.get("statusUpdatedAt", 0) - s.get("startedAt", 0) < 10000
    state = "working" if s.get("status") == "busy" else "turn"
    return session("claude", s["sessionId"], s.get("cwd") or "?", name, name, state, new)


def agy_session(process):
    folder = process["cwd"]
    if not process["id"]:
        return session("agy", stand_in(process), folder, os.path.basename(folder), None, "turn", new=True)
    s = read_json(f"{AGY_STATES}/{process['id']}.json")
    name = s.get("title") or None
    if s.get("updatedAt", 0) < process["start"] - 2:  # not from this process
        state = "unknown"
    else:
        state = "working" if s.get("agentState") in ("working", "tool_use") else "turn"
    return session("agy", process["id"], folder, name, name, state)


class CodexLog:
    """A Codex session's log, read on from where it was last read"""
    LINE = re.compile(rb'\{"timestamp":"([^".]+)[^"]*",(?:"ordinal":\d+,)?'
                      rb'"type":"(\w+)","payload":\{(?:"type":"(\w+)")?')

    def __init__(self, path):
        self.path, self.position = path, 0
        self.yours, self.folders = False, []  # the folder it started in, and the one it's in now
        self.new = "_" not in os.path.basename(path)  # else it goes on from another file
        self.working_since = None

    def read(self):
        if modified(self.path) and os.path.getsize(self.path) > self.position:
            with open(self.path, "rb") as f:
                f.seek(self.position)
                for line in f:
                    if not line.endswith(b"\n"):
                        break  # still being written
                    self.position += len(line)
                    self.read_line(line)
        return self

    def read_line(self, line):
        match = self.LINE.match(line)
        if not match:
            return
        at, kind, event = (part and part.decode() for part in match.groups())
        if kind == "session_meta" and not self.folders:
            meta = json.loads(line)["payload"]
            # Not one Codex started itself, like a subagent or the review of an approval
            source = meta.get("source")
            self.yours = (meta.get("thread_source") in (None, "user")
                          and not isinstance(source, dict) and source != "exec")
            self.folders = [meta.get("cwd") or "?"] * 2
        elif kind == "turn_context" and self.folders:
            self.folders[1] = json.loads(line)["payload"].get("cwd") or self.folders[1]
        elif event == "task_started":
            self.new = False
            self.working_since = calendar.timegm(time.strptime(at, "%Y-%m-%dT%H:%M:%S"))
        elif event in ("task_complete", "turn_aborted"):
            self.working_since = None


codex_log = functools.lru_cache(maxsize=200)(CodexLog)


@functools.lru_cache(maxsize=200)
def saved_log(id, loaded):
    """The log of a session that was resumed: the server only opens it at its next message"""
    return max(glob.glob(f"{CODEX}/sessions/*/*/*/rollout-*-{id}*.jsonl"), key=os.path.basename, default="")


@functools.lru_cache(maxsize=1)
def codex_names(changed):
    names = {}
    try:
        with open(f"{CODEX}/session_index.jsonl", encoding="utf-8") as f:
            for line in f:
                entry = json.loads(line)
                names[entry["id"]] = " ".join((entry["thread_name"] or "").split())
    except (OSError, ValueError, KeyError):
        pass
    return names


def codex_window(name, folder):
    """What Codex calls a session in its window's title: its name, or until it has one, its project,
    which is the git repository it's in, or the folder. Either is cut if it's long."""
    title, most = name, 48
    if not name:
        root = folder
        while root != "/" and not (os.path.isfile(f"{root}/.git") or os.path.exists(f"{root}/.git/HEAD")):
            root = os.path.dirname(root) or "/"
        title, most = os.path.basename(root) or os.path.basename(folder) or folder, 24
    return title if len(title) <= most else title[:most - 3] + "..."


def codex_sessions(terminals, files):
    by_id = {}
    for pid, path in files:
        # <id>.lock, or rollout-<time, 19 characters>-<id>.jsonl, or, continued in another file, -<id>_<another>
        id = os.path.basename(path).removeprefix("rollout-")
        id = id[:36] if path.endswith(".lock") else id[20:56]
        s = by_id.setdefault(id, {"id": id, "pid": pid, "loaded": 0, "log": ""})
        if path.endswith(".lock"):
            s["loaded"] = modified(path)
        else:
            s["log"] = max(s["log"], path, key=os.path.basename)
    waiting = []
    for s in by_id.values():
        path = s["log"] or saved_log(s["id"], s["loaded"])
        if path and codex_log(path).read().yours:
            waiting.append({**s, "log": codex_log(path)})
    waiting.sort(key=lambda s: s["loaded"], reverse=True)

    # A terminal with files open itself runs alone (codex --no-daemon): its session is its own
    alone = {pid for pid, _ in files}
    shown = {}
    def fits_itself(s, t): return s["pid"] == t["pid"]
    def fits_folder(s, t): return t["pid"] not in alone and t["cwd"] in s["log"].folders
    # codex resume can show a session from another folder: in a terminal open when it was loaded
    def fits_time(s, t): return t["pid"] not in alone and t["start"] <= s["loaded"] + 1
    for fits in (fits_itself, fits_folder, fits_time):
        for s in list(waiting):
            free = [t for t in terminals if t["pid"] not in shown and fits(s, t)]
            if free:
                shown[max(free, key=lambda t: (t["start"] <= s["loaded"] + 1, t["start"]))["pid"]] = s
                waiting.remove(s)

    for t in terminals:
        s = shown.get(t["pid"])
        if not s:
            yield session("codex", stand_in(t), t["cwd"], codex_window(None, t["cwd"]), None, "turn", new=True)
            continue
        log, name = s["log"], codex_names(modified(f"{CODEX}/session_index.jsonl")).get(s["id"])
        # A turn that started before the session was loaded was cut off, say by a crash
        working = log.working_since is not None and log.working_since >= s["loaded"] - 5
        yield session("codex", s["id"], log.folders[1], codex_window(name, log.folders[1]), name,
                      "working" if working else "turn", log.new)


def sessions(found):
    yield from map(claude_session, found["claude"])
    yield from map(agy_session, found["agy"])
    yield from codex_sessions(found["codex"], found["codex files"])


# Slurm

def job_nodes(known):
    """The nodes your Slurm jobs run on: none without Slurm, or those known if it's too busy to say"""
    command = 'squeue -h -u "$(id -un)" -t RUNNING -o %N | paste -sd, | xargs -r scontrol show hostnames'
    try:
        return subprocess.run(command, shell=True, capture_output=True, text=True, timeout=20).stdout.split()
    except subprocess.TimeoutExpired:
        return list(known)


def ask(node):
    """What find() finds on a node, or None if it doesn't answer"""
    try:
        answer = subprocess.run(["ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", node, f"{RUN} find"],
                                input=source, capture_output=True, text=True, timeout=20)
        return json.loads(answer.stdout)
    except (subprocess.TimeoutExpired, ValueError):
        return None


def starts_and_ends():
    """Changes when an agent or a session starts or ends, on any machine with this home. Only the
    time of each folder is looked at: what's in Codex's can pile up, to half a million on one host."""
    folders = [f"{AGY}/log", f"{AGY}/crashes", f"{AGY}/presence", f"{CODEX}/thread-writer-locks",
               *glob.glob(f"{CODEX}/tmp/arg0*")]
    return sorted(glob.glob(f"{CLAUDE}/*.json")), [modified(f) for f in folders]


def poll(seconds):
    seen, looked, processes = None, 0, []
    nodes, ask_at, retry = {}, 0, 20  # nodes: what was last found on each, or None before it answers
    while True:
        now = time.monotonic()
        changed = starts_and_ends()
        if changed != seen or now - looked > 300:  # now and then anyway, in case one was missed
            seen, looked, processes = changed, now, agent_processes()
            nodes = {node: nodes.get(node) for node in job_nodes(nodes)}
            ask_at, retry = now, 20
        if nodes and now >= ask_at:
            answers = {node: ask(node) for node in nodes}
            if None in answers.values():
                # A busy node may not let you in: while your job runs, it keeps what it had, and
                # is asked again, ever later
                answers = {node: answers.get(node) or nodes[node] for node in job_nodes(nodes) if node in nodes}
                ask_at, retry = now + retry, min(retry * 2, 300)
            else:
                ask_at, retry = now + 60, 20
            nodes = {node: found for node, found in answers.items() if found is None or any(found.values())}
        everything = [find(processes), *filter(None, nodes.values())]
        print(json.dumps([s for found in everything for s in sessions(found) if s]), flush=True)
        time.sleep(seconds)


if sys.argv[1] == "find":
    print(json.dumps(find(agent_processes())))
else:
    try:
        poll(float(sys.argv[1]))
    except BrokenPipeError:  # what it prints to is gone
        os._exit(0)
