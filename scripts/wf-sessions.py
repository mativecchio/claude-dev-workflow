#!/usr/bin/env python3
"""Claude Code sessions by project, and reopening the ones closed together.

Usage:
  wf-sessions.sh [list] [project]                 sessions of the last 7 days; * marks the last mass close
  wf-sessions.sh restore [--dry-run] [--at "YYYY-MM-DD HH:MM:SS"] [project]
                                                  reopen the last mass close, or the one that ended at --at

Reads only what Claude Code writes, and keeps no state. On exit it appends to the
session's transcript, so sessions closed together have close mtimes: a mass close is the
latest group of two or more, each within 60 s of the next. A reopened session leaves its
group (its mtime moves), so what is left of a close may be a single one: --at finds it.
None of this is a documented format: whatever cannot be read degrades, never fails.

Environment (tests): WF_SESSIONS_OSASCRIPT replaces osascript, WF_SESSIONS_PAUSE the
seconds between batches (15).
"""
import argparse, json, os, re, shlex, subprocess, sys, time
from pathlib import Path

HERE = Path(__file__).resolve().parent
CLAUDE = Path.home() / ".claude"
GAP, DAYS = 60, 7
STAMP = "%Y-%m-%d %H:%M:%S"
# Arguments, not text pasted in the source: nothing to quote for AppleScript.
OPEN = """on run argv
tell application "Terminal"
do script (item 1 of argv)
end tell
end run"""


def out(*cmd, cwd=None):
    try:
        return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, errors="replace").stdout.strip()
    except OSError:
        return ""


def running():
    """Ids of the sessions open now. The process is checked: a crash leaves its file behind."""
    ids = set()
    for f in (CLAUDE / "sessions").glob("*.json"):
        try:
            d = json.loads(f.read_text())
            if "claude" in out("ps", "-o", "command=", "-p", str(int(d["pid"]))):
                ids.add(d["sessionId"])
        except (OSError, ValueError, KeyError, TypeError):
            pass
    return ids


def project_of(cwd, cache={}):
    if cwd not in cache:
        root = out("bash", str(HERE / "wf-lib.sh"), "project-root", cwd=cwd) if os.path.isdir(cwd) else ""
        cache[cwd] = "~" if root == str(Path.home()) else os.path.basename(root or cwd) or "?"
    return cache[cwd]


def read(path, mtime):
    """One session, or None when it is not an interactive one (claude -p, the SDK)."""
    s = {"id": path.stem, "mtime": mtime, "launch": "", "cwd": ""}
    names = {}
    with open(path, errors="replace") as f:
        for line in f:
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if not isinstance(d, dict):
                continue
            if d.get("entrypoint", "cli") != "cli":
                return None
            cwd = d.get("cwd")
            if isinstance(cwd, str) and cwd:
                s["cwd"] = cwd
                # `claude --resume` finds a session only from the folder it was launched in,
                # the one its transcript's folder is named after; not always the last cwd.
                if re.sub("[^A-Za-z0-9]", "-", cwd) == path.parent.name:
                    s["launch"] = cwd
            for key in ("customTitle", "aiTitle", "lastPrompt"):
                if isinstance(d.get(key), str) and d[key].strip():
                    names[key] = d[key]
    name = names.get("customTitle") or names.get("aiTitle") or names.get("lastPrompt") or path.stem[:8]
    s["title"] = re.sub(r"[\x00-\x1f\x7f\s]+", " ", name).strip()[:60]
    s["project"] = project_of(s["cwd"])
    return s


def load(at=None):
    """(recent sessions, the mass close among them or before them), newest first."""
    files = []
    for p in (CLAUDE / "projects").glob("*/*.jsonl"):
        try:
            files.append((p.stat().st_mtime, p))
        except OSError:
            pass
    live, recent, group, found = running(), [], [], False
    since = time.time() - DAYS * 86400
    for mtime, p in sorted(files, reverse=True):
        if found and mtime < since:
            break
        try:
            s = read(p, mtime)
        except OSError:
            continue
        if not s:
            continue
        s["live"] = s["id"] in live
        if mtime >= since:
            recent.append(s)
        if found or s["live"] or (at and mtime >= at + 1):
            continue
        last = group[-1]["mtime"] if group else (at + 1 if at else mtime)
        if last - mtime <= GAP:
            group.append(s)
        elif at or len(group) > 1:
            found = True
        else:
            group = [s]
    return recent, group if at or len(group) > 1 else []


def pick(sessions, project):
    if not project:
        return sessions
    want = project.lower()
    exact = [s for s in sessions if s["project"].lower() == want]
    return exact or [s for s in sessions if want in s["project"].lower()]


def show(project):
    recent, group = load()
    marked = {s["id"] for s in group}
    rows = pick(recent + [s for s in group if s not in recent], project)
    if not rows:
        print("No sessions found.")
    for name in dict.fromkeys(s["project"] for s in rows):
        print(name)
        for s in (r for r in rows if r["project"] == name):
            dirty = out("git", "--no-optional-locks", "-C", s["cwd"], "status", "--porcelain") if s["cwd"] else ""
            notes = ["open now"] * s["live"] + [f"{len(dirty.splitlines())} uncommitted"] * bool(dirty)
            when = time.strftime("%Y-%m-%d %H:%M", time.localtime(s["mtime"]))
            print(f"  {'*' if s['id'] in marked else ' '} {when}  {s['title']}" + (f"  ({', '.join(notes)})" if notes else ""))
    if marked:
        print(f"\n* closed together at {time.strftime(STAMP, time.localtime(group[0]['mtime']))}: wf-sessions.sh restore")


def restore(project, dry, at):
    group = load(at)[1]
    chosen = pick(group, project)
    if not chosen:
        print("Nothing to restore" + (f" for {project}." if project and group else ": no sessions closed together."))
        return 1
    closed = time.strftime(STAMP, time.localtime(group[0]["mtime"]))
    print(f"Closed together at {closed}: {len(group)} sessions, {len(chosen)} to reopen")
    failed = opened = 0
    room = 0
    for s in chosen:
        label = f"{s['project']} · {s['title']}"
        if not os.path.isdir(s["launch"]):
            print(f"  ✗ {label}: its launch folder is {'gone: ' + s['launch'] if s['launch'] else 'unknown'} (id {s['id']})")
            failed += 1
            continue
        # Claude Code replaces any tab title with its own (the ticket), so the project shows as
        # the folder Terminal puts before it, which only a prompt, or this function, refreshes.
        command = (f"cd {shlex.quote(s['launch'])} && {{ update_terminal_cwd 2>/dev/null; "
                   f"claude --resume {shlex.quote(s['id'])}; }}")
        if dry:
            print(f"  {label}\n      {command}")
            continue
        if room == 0:  # a batch as big as the machine allows now, then a pause to let it settle
            if opened:
                time.sleep(float(os.environ.get("WF_SESSIONS_PAUSE", 15)))
            room = int(out("bash", str(HERE / "wf-resources.sh"), "workers") or 1)
        room -= 1
        r = subprocess.run([os.environ.get("WF_SESSIONS_OSASCRIPT", "osascript"), "-e", OPEN, command],
                           capture_output=True, text=True)
        opened += r.returncode == 0
        failed += r.returncode != 0
        print(f"  {'✓' if r.returncode == 0 else '✗'} {label}" + (f": {r.stderr.strip()}" if r.returncode else ""), flush=True)
    if len(chosen) < len(group) or failed:
        print(f'The rest of this close, later: wf-sessions.sh restore --at "{closed}" [project]')
    return 1 if failed else 0


def main():
    args = sys.argv[1:]
    mode = args.pop(0) if args and args[0] in ("list", "restore") else "list"
    ap = argparse.ArgumentParser(prog="wf-sessions.sh", usage=__doc__.split("Usage:\n")[1].split("\n\nReads")[0].strip())
    ap.add_argument("project", nargs="?")
    if mode == "restore":
        ap.add_argument("--dry-run", action="store_true")
        ap.add_argument("--at", type=lambda t: time.mktime(time.strptime(t, STAMP)))
    a = ap.parse_args(args)
    return restore(a.project, a.dry_run, a.at) if mode == "restore" else show(a.project)


if __name__ == "__main__":
    sys.exit(main())
