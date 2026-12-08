#!/usr/bin/env python3
"""Notify when a Print selection (maim -s) gets cancelled, and by which key or button, so I
know to take the screenshot again. Escape pressed on purpose stays quiet. Run by the
print-cancel-watch user service.

Usually it's a modifier (Alt for Alt+N, Alt+g) pressed while the selection is still open:
touchpad drag lock holds the button for a moment after the finger lifts.

Sleeps until i3's log says a selection opened. While maim runs, it notes key and button
presses in memory, and drops them when maim exits without cancelling."""

import os
import re
import subprocess
import threading
import time
from pathlib import Path

SESSION_LOG = Path.home() / "log_xsessionrc.txt"  # i3's output, see .xsessionrc


def output(*command, env=None):
    return subprocess.run(command, capture_output=True, text=True, env=env).stdout


def x_env():
    """The X display's variables, read now: at boot this starts before X does."""
    lines = output("systemctl", "--user", "show-environment").splitlines()
    pairs = (line.split("=", 1) for line in lines if "=" in line)
    return {**os.environ, **{k: v for k, v in pairs if k in ("DISPLAY", "XAUTHORITY")}}


class Selection:
    def __init__(self):
        self.start = time.monotonic()
        self.presses = []  # (seconds, "key" or "button", code, device id)
        self.env = x_env()
        self.xinput = subprocess.Popen(["stdbuf", "-oL", "xinput", "test-xi2", "--root"],
                                       stdout=subprocess.PIPE, text=True, env=self.env)
        self.reader = threading.Thread(target=self.read, daemon=True)
        self.reader.start()

    def read(self):
        kind = device = None
        for line in self.xinput.stdout:
            if m := re.match(r"EVENT type \d+ \((\w+)\)", line):
                kind = {"RawKeyPress": "key", "RawButtonPress": "button"}.get(m[1])
            elif m := re.match(r"\s+device: \d+ \((\d+)\)", line):
                device = m[1]
            elif kind and (m := re.match(r"\s+detail: (\d+)", line)):
                self.presses.append((time.monotonic() - self.start, kind, m[1], device))

    def stop(self):
        self.xinput.terminate()
        self.reader.join(1)
        self.xinput.wait()

    def cancelled_by(self, ended):
        """Like "key 64 (Alt_L) from <keyboard>": the last key or right-click before maim
        logged the cancel (20-40 ms before, as seen), else the first one after."""
        cancels = [p for p in self.presses if p[1] == "key" or p[2] == "3"]  # other buttons don't
        if not cancels:
            return "nothing seen"
        before = [p for p in cancels if p[0] <= ended]
        _, kind, code, device = before[-1] if before else cancels[0]
        devices = {m[2]: re.sub(r"^\W+", "", m[1]).strip() for m in
                   re.finditer(r"(.*?)\s+id=(\d+)", output("xinput", "list", "--short", env=self.env))}
        if kind == "key":
            keys = dict(re.findall(r"keycode +(\d+) = (\S+)", output("xmodmap", "-pke", env=self.env)))
            code = f"{code} ({keys.get(code)})"
        return f"{kind} {code} from {devices.get(device, device)}"


def main():
    current = None

    def drop_when_done(selection):
        """The screenshot worked if maim is gone and the log shows no cancel."""
        nonlocal current
        while current is selection:
            time.sleep(0.3)
            if not output("pgrep", "-x", "maim"):
                time.sleep(0.5)
                if current is selection:
                    current = None
                    selection.stop()

    tail = subprocess.Popen(["tail", "-n0", "-F", SESSION_LOG], stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, text=True, errors="replace")
    for line in tail.stdout:
        # slop says this each time a selection opens. With a compositor running it wouldn't,
        # and this would quietly stop noticing.
        if line.startswith("Failed to detect a compositor"):
            if current:
                current.stop()
            current = Selection()
            threading.Thread(target=drop_when_done, args=(current,), daemon=True).start()
        elif line.startswith("Selection was cancelled") and current:
            selection, current = current, None
            ended = time.monotonic() - selection.start
            time.sleep(0.15)  # xinput's last lines
            selection.stop()
            how = selection.cancelled_by(ended)
            if "(Escape)" not in how or "XTEST" in how:  # xcape's Escape (Ctrl tapped) is XTEST
                subprocess.run(["notify-send", "Screenshot cancelled", how])


main()
