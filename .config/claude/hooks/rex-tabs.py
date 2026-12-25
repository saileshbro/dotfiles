#!/usr/bin/env python3
"""Keeps Rex tidy. Every tab carries the title of the Claude session in it, and a new Claude opens in its project's session.

SessionStart (startup): moves this tab to the Rex session named after the project, making that session if needed.
SessionStart and Stop:  names this tab after Claude's title.

It leaves alone: tabs with more than one pane, a Claude started by another Claude, folders that are not a project below
ROOTS, and tabs in SHARED. A tab is moved only when Claude starts, never later. Problems are silent on purpose.
"""
import glob
import json
import os
import pathlib
import subprocess
import sys

HOME = pathlib.Path.home()
ROOTS = [HOME / "Projects", HOME / "Research-papers"]
NAMES = {"rayu.ai": "rayu", "rayu-shop": "rayu", "nepali-cs-asr": "nepali-asr"}     # folder: Rex session, when they differ
SHARED = "cross-project"
CLAUDES = os.environ.get("REX_TABS_CLAUDES", str(HOME / ".claude" / "sessions"))


def run(*command):
    done = subprocess.run(command, capture_output=True, text=True, timeout=8)
    if done.returncode:
        raise RuntimeError(f"{command}: {done.stderr.strip()}")
    return done.stdout


def rex(*command):
    return json.loads(run("rex", *command, "--json"))


def parent(pid):
    ppid, _, name = run("ps", "-o", "ppid=,comm=", "-p", str(pid)).strip().partition(" ")
    return int(ppid), os.path.basename(name.strip())


def started_by_claude(pid):
    pid, _ = parent(pid)
    while pid > 1:
        above, name = parent(pid)
        if name == "claude":
            return True
        pid = above
    return False


def just_started():
    """At the very start Claude has not written its session file yet, so look for it above this hook."""
    pid = os.getppid()
    while pid > 1:
        above, name = parent(pid)
        if name == "claude":
            words = run("ps", "-o", "command=", "-p", str(pid)).split()
            return None if {"-p", "--print"} & set(words) else {"pid": pid}
        pid = above
    return None


def project(cwd):
    try:
        common = run("git", "-C", cwd, "rev-parse", "--path-format=absolute", "--git-common-dir").strip()
        folder = pathlib.Path(common).parent      # the main checkout, also from inside a worktree
    except RuntimeError:                          # not in git: the folder straight below the root
        root = next((r for r in ROOTS if r in pathlib.Path(cwd).parents), None)
        if not root:
            return None
        folder = root / pathlib.Path(cwd).relative_to(root).parts[0]
    return NAMES.get(folder.name, folder.name) if any(root in folder.parents for root in ROOTS) else None


def place(name, session, window, pid):
    """Move the window to the project's session. Returns the session it is in afterwards."""
    if session["label"] in (name, SHARED):
        return session["session_id"]
    there = next((s["session_id"] for s in rex("session", "ls")["sessions"] if s["label"] == name), None)
    alone = len(session["windows"]) == 1
    if there is None and alone:
        run("rex", "session", "rename", session["session_id"], name)
        return session["session_id"]
    starter = None
    if there is None:
        made = rex("new", name)
        there, starter = made["session_id"], made["initial_windows"][0]["window_id"]
    run("rex", "window", "move", "-s", session["session_id"], window, "--to", there, "--focus")
    if starter:
        run("rex", "window", "close", "-s", there, starter)
    if parent(parent(pid)[0])[1].lstrip("-") in ("zsh", "bash", "fish", "sh"):      # typed by hand, so the app follows the tab
        subprocess.run(["rex", "do", "session.select", f"session_id={there}"], capture_output=True, timeout=8)
    if alone and not rex("block", "ls", "-s", session["session_id"])["blocks"]:
        run("rex", "session", "kill", session["session_id"])
    return there


def main():
    event, block = json.load(sys.stdin), os.environ.get("REX_BLOCK")
    if not block:
        return
    me = next((c for f in glob.glob(f"{CLAUDES}/*.json") if (c := json.loads(pathlib.Path(f).read_text())).get("sessionId") == event["session_id"]), None)
    me = me or just_started()
    if not me or me.get("kind", "interactive") != "interactive" or started_by_claude(me["pid"]):
        return
    session = rex("session", "inspect", block)
    blocks = rex("block", "ls", "-s", session["session_id"])["blocks"]
    window = next(b["window_id"] for b in blocks if b["block_id"] == block)
    if sum(b["window_id"] == window for b in blocks) != 1:
        return
    where = session["session_id"]
    if event.get("hook_event_name") == "SessionStart" and event.get("source") == "startup":
        name = project(event["cwd"])
        if name:
            where = place(name, session, window, me["pid"])
            print(f'Rex groups tabs by project: this tab is in the session "{name}" and takes Claude\'s title by itself. Do not rename the Rex session.')
    title = me.get("name")
    if title and rex("window", "inspect", "-s", where, window).get("label") != title:
        run("rex", "window", "rename", "-s", where, window, title)


if __name__ == "__main__":
    try:
        main()
    except Exception as problem:
        if os.environ.get("REX_TABS_DEBUG"):
            raise
