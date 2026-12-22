#!/usr/bin/env python3
"""Claude Code sessions by project, and reopening the ones closed together.

Usage:
  wf-sessions.sh [list] [project]                 sessions of the last 7 days; * marks the last mass close
  wf-sessions.sh restore [--dry-run] [--at "<from>..<to>"] [--app iterm|terminal] [project]
                                                  reopen the last mass close, or what is left of the one
                                                  between those times, as a previous run printed them.
                                                  iTerm2 when installed: a window per project, a tab per
                                                  session. Else Terminal: a window per session

Reads only what Claude Code writes, and keeps no state. On exit it appends to the
session's transcript, so sessions closed together have close mtimes: a mass close is the
latest group of two or more, each within 60 s of the next. A reopened session leaves its
group (its mtime moves), so what is left may be one alone or far apart: --at takes it by
the times of the whole close instead of grouping again.
None of this is a documented format: whatever cannot be read degrades, never fails.

Environment (tests): WF_SESSIONS_OSASCRIPT replaces osascript, WF_SESSIONS_PAUSE the
seconds between batches (15), WF_SESSIONS_WAIT how long Claude may take to start after that (45),
WF_SESSIONS_ITERM where iTerm2 is looked for.
"""
import argparse, calendar, json, os, re, shlex, subprocess, sys, time
from pathlib import Path

HERE = Path(__file__).resolve().parent
CLAUDE = Path.home() / ".claude"
GAP, DAYS = 60, 7
STAMP = "%Y-%m-%d %H:%M:%S"
# Arguments, not text pasted in the source: nothing to quote for AppleScript.
TERMINAL = """on run argv
tell application "Terminal"
do script (item 1 of argv)
end tell
end run"""
# A tab in the window whose id is given, or a new window when there is none or it was closed: iTerm2
# still finds a closed one, with no tabs, and the command would be lost. Returns the window's id.
ITERM = """on run argv
tell application id "com.googlecode.iterm2"
set w to missing value
if item 2 of argv is not "" then
try
set w to window id ((item 2 of argv) as integer)
if (count of tabs of w) is 0 then set w to missing value
on error
set w to missing value
end try
end if
if w is missing value then
set w to (create window with default profile)
set t to current tab of w
else
tell w to set t to (create tab with default profile)
end if
tell current session of t to write text (item 1 of argv)
return id of w
end tell
end run"""


def out(*cmd, cwd=None, env=None):
    try:
        return subprocess.run(cmd, cwd=cwd, env=env and {**os.environ, **env}, capture_output=True, text=True, errors="replace").stdout.strip()
    except OSError:
        return ""


def running():
    """Ids of the sessions open now. A crash leaves its file behind, and its pid may be another
    process by now, another claude included: the start time (UTC) tells, else the name."""
    ids = set()
    for f in (CLAUDE / "sessions").glob("*.json"):
        try:
            d = json.loads(f.read_text())
            ps = out("ps", "-o", "lstart=,comm=", "-p", str(int(d["pid"])), env={"TZ": "UTC", "LC_ALL": "C"}).split(None, 5)
            start = str(d.get("procStart", "")).split()
            # Off macOS procStart may not be a date.
            if len(ps) > 5 and (start == ps[:5] if len(start) == 5 else os.path.basename(ps[5]) == "claude"):
                ids.add(d["sessionId"])
        except (OSError, ValueError, KeyError, TypeError):
            pass
    return ids


def resumed():
    """{id: whether it started} of the claude processes told to resume one. One that has not is
    stopped before it wrote its <pid>.json, by macOS asking for access to its folder for example.
    The file's content does not count, only that it is not older than the process: a crash leaves
    files behind, and pids come back. With no such folder at all, everything has started."""
    folder, found = CLAUDE / "sessions", {}
    for line in out("ps", "-Axo", "pid=,lstart=,command=", env={"TZ": "UTC", "LC_ALL": "C"}).splitlines():
        m = re.match(r"\s*(\d+)\s+(\S+ +\S+ +\d+ +\S+ +\d+)\s+(?:\S*node\s(?:.*?\s)?)?(?:\S*/)?claude\s(?:.*?\s)?--resume[ =](\S+)", line)
        if m:
            try:
                start = calendar.timegm(time.strptime(m[2]))
                found[m[3]] = not folder.is_dir() or (folder / f"{m[1]}.json").stat().st_mtime >= start
            except (OSError, ValueError):
                found[m[3]] = False
    return found


def not_started(batch):
    """({id: label} of the batch not started after the wait, the ids of those that are stuck)."""
    end = time.time() + float(os.environ.get("WF_SESSIONS_WAIT", 45))
    while batch:
        live, procs = running(), resumed()
        batch = {i: label for i, label in batch.items() if i not in live and not procs.get(i)}
        if time.time() >= end:
            return batch, {i for i in batch if i in procs}
        time.sleep(1)
    return {}, set()


def project_of(cwd, cache={}):
    if cwd not in cache:
        root = out("bash", str(HERE / "wf-lib.sh"), "project-root", cwd=cwd) if os.path.isdir(cwd) else ""
        cache[cwd] = "~" if root == str(Path.home()) else os.path.basename(root or cwd) or "?"
    return cache[cwd]


def standing(cwd, launch):
    """The folder that says the project: the last one, or when it is gone, for it and then for the
    launch one: a worktree's main checkout, or the repo a deleted subfolder was in. Never home."""
    if os.path.isdir(cwd):
        return cwd
    home = str(Path.home())
    paths = [re.sub(r"/\.claude/worktrees/.*", "", re.sub(r"/\.worktrees/[^/]+/([^/]+).*", r"/\1", p))
             for p in (cwd, launch) if p and p != home]
    for path in paths:
        folder = next(str(f) for f in (Path(path), *Path(path).parents) if os.path.isdir(f) or f == f.parent)
        repo = folder if folder == path else out("git", "-C", folder, "rev-parse", "--show-toplevel")
        if repo and os.path.realpath(repo) != os.path.realpath(home):  # home may be a repo (dotfiles)
            return folder
    return paths[-1] if paths else cwd


def closed_together(group):
    """claude -p writes a transcript with nobody closing it, so it takes two others to make a
    close. One that ended that way still belongs to it: the user may have closed it later."""
    return sum(not s["headless_end"] for s in group) > 1


def read(path, mtime):
    """One session, or None when it is not an interactive one (claude -p, the SDK)."""
    s = {"id": path.stem, "mtime": mtime, "launch": "", "cwd": ""}
    names, entries = {}, []
    with open(path, errors="replace") as f:
        for line in f:
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if not isinstance(d, dict):
                continue
            if d.get("entrypoint"):
                entries.append(d["entrypoint"])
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
    if entries and "cli" not in entries:  # one `claude -p --resume` does not make it headless
        return None
    s["headless_end"] = bool(entries) and entries[-1].startswith("sdk")
    name = names.get("customTitle") or names.get("aiTitle") or names.get("lastPrompt") or path.stem[:8]
    s["title"] = re.sub(r"[\x00-\x1f\x7f\s]+", " ", name).strip()[:60]
    s["project"] = project_of(standing(s["cwd"], s["launch"]))
    return s


def load(at=None):
    """(recent sessions, the mass close among them or before them), newest first.
    With at, (from, to), the close is every session between both."""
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
        if found or s["live"]:
            continue
        if at:
            if at[0] <= mtime < at[1] + 1:
                group.append(s)
            found = mtime < at[0]
        elif not group or group[-1]["mtime"] - mtime <= GAP:
            group.append(s)
        elif closed_together(group):
            found = True
        else:
            group = [s]
    return recent, group if at or closed_together(group) else []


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


def iterm_installed():
    fixed = os.environ.get("WF_SESSIONS_ITERM")
    return any(os.path.isdir(p) for p in ([fixed] if fixed else ["/Applications/iTerm.app", Path.home() / "Applications/iTerm.app"]))


def restore(project, dry, at, app):
    group = load(at)[1]
    chosen = pick(group, project)
    if not chosen:
        print("Nothing to restore" + (f" for {project}." if project and group else ": no sessions closed together."))
        return 1
    iterm = app == "iterm" or not app and iterm_installed()
    if iterm:  # each window fills before the next one
        order = list(dict.fromkeys(s["project"] for s in chosen))
        chosen = sorted(chosen, key=lambda s: order.index(s["project"]))
    windows, where = {}, "iTerm2" if iterm else "Terminal"
    ends = at or (group[-1]["mtime"], group[0]["mtime"])
    closed = "..".join(time.strftime(STAMP, time.localtime(t)) for t in ends)
    print(f'Closed together: {len(group)} sessions, {len(chosen)} to reopen in {where} (--at "{closed}")')
    failed = room = 0
    procs = {} if dry else resumed()  # what an earlier run left stuck goes first
    batch, late, stuck = {s["id"]: f"{s['project']} · {s['title']}" for s in chosen if procs.get(s["id"]) is False}, {}, set()
    opened, idle = set(), 0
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
            if batch:
                time.sleep(float(os.environ.get("WF_SESSIONS_PAUSE", 15)))
                missing, stuck = not_started(batch)
                # One an earlier run left stuck, and gone since: it is opened below as any other.
                late.update((i, missing[i]) for i in missing if i in opened or i in stuck)
                idle = idle + len(opened & set(missing)) if len(missing) == len(batch) else 0
                batch = {}
                # What holds a stuck one would hold the rest, and then all would start at once. So
                # would two in a row that never began: slow shells, or no claude at all.
                if stuck or idle > 1:
                    break
            room = int(out("bash", str(HERE / "wf-resources.sh"), "workers") or 1)
        if s["id"] in late:
            continue
        procs = resumed()
        if s["id"] in running() or s["id"] in procs:  # opened by hand, or by another restore
            if not procs.get(s["id"], True):
                batch[s["id"]] = label
            print(f"  - {label}: already open")
            continue
        room -= 1
        script = [ITERM, command, windows.get(s["project"], "")] if iterm else [TERMINAL, command]
        r = subprocess.run([os.environ.get("WF_SESSIONS_OSASCRIPT", "osascript"), "-e", *script],
                           capture_output=True, text=True)
        if iterm and r.returncode == 0:
            windows[s["project"]] = r.stdout.strip()
        if r.returncode == 0:
            batch[s["id"]] = label
            opened.add(s["id"])
        failed += r.returncode != 0
        print(f"  {'✓' if r.returncode == 0 else '✗'} {label}" + (f": {r.stderr.strip()}" if r.returncode else ""), flush=True)
    late.update(not_started(batch)[0])
    for label in late.values():
        print(f"  ? {label}: opened, but Claude has not started. Look at its tab, and for a macOS dialog asking for access to its folder")
    failed += len(late)
    if len(chosen) < len(group) or failed:
        print(f'The rest of this close, later: wf-sessions.sh restore --at "{closed}" [project]')
    return 1 if failed else 0


def period(text):
    start, end = (time.mktime(time.strptime(t.strip(), STAMP)) for t in text.split(".."))
    return start, end


def main():
    args = sys.argv[1:]
    mode = args.pop(0) if args and args[0] in ("list", "restore") else "list"
    ap = argparse.ArgumentParser(prog="wf-sessions.sh", usage=__doc__.split("Usage:\n")[1].split("\n\nReads")[0].strip())
    ap.add_argument("project", nargs="?")
    if mode == "restore":
        ap.add_argument("--dry-run", action="store_true")
        ap.add_argument("--at", type=period)
        ap.add_argument("--app", choices=("iterm", "terminal"))
    a = ap.parse_args(args)
    return restore(a.project, a.dry_run, a.at, a.app) if mode == "restore" else show(a.project)


if __name__ == "__main__":
    sys.exit(main())
