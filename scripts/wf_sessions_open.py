"""Which Claude Code sessions are open, where, and what a transcript says of a session.
Shared by wf-sessions.py and wf-clean.py. Reads only what Claude Code writes, none of it a
documented format: a reader that cannot tell says so instead of guessing."""
import calendar, json, os, re, subprocess, time
from pathlib import Path

CLAUDE = Path.home() / ".claude"
UTC = {"TZ": "UTC", "LC_ALL": "C"}


def out(*cmd, cwd=None, env=None, timeout=None):
    try:
        return subprocess.run(cmd, cwd=cwd, env=env and {**os.environ, **env}, capture_output=True, text=True,
                              errors="replace", timeout=timeout).stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        return ""


def running():
    """Ids of the sessions open now. A crash leaves its file behind, and its pid may be another
    process by now, another claude included: the start time (UTC) tells, else the name."""
    ids = set()
    for f in (CLAUDE / "sessions").glob("*.json"):
        try:
            d = json.loads(f.read_text())
            ps = out("ps", "-o", "lstart=,comm=", "-p", str(int(d["pid"])), env=UTC).split(None, 5)
            start = str(d.get("procStart", "")).split()
            # Off macOS procStart may not be a date.
            if len(ps) > 5 and (start == ps[:5] if len(start) == 5 else os.path.basename(ps[5]) == "claude"):
                ids.add(d["sessionId"])
        except (OSError, ValueError, KeyError, TypeError):
            pass
    return ids


def resumed():
    """{id: whether it started} of the claude processes running the command restore types, plus the
    flags an alias may add; not a prompt that names a session, nor claude -p. One that has not is
    stopped before it wrote its <pid>.json, by macOS asking for access to its folder for example.
    The file's content does not count, only that it is not older than the process: a crash leaves
    files behind, and pids come back. With no such folder at all, everything has started."""
    folder, found = CLAUDE / "sessions", {}
    for line in out("ps", "-Axo", "pid=,lstart=,command=", env=UTC).splitlines():
        m = re.match(r"\s*(\d+)\s+(\S+ +\S+ +\d+ +\S+ +\d+)\s+(?:\S*node )?(?:\S*/)?claude(?: --\S+)* --resume (\S+)\s*$", line)
        if m:
            try:
                start = calendar.timegm(time.strptime(m[2]))
                found[m[3]] = not folder.is_dir() or (folder / f"{m[1]}.json").stat().st_mtime >= start
            except (OSError, ValueError):
                found[m[3]] = False
    return found


def folder_name(path):
    """How Claude Code names the folder of the transcripts launched from path."""
    return re.sub("[^A-Za-z0-9]", "-", path)


def transcript(path, mtime):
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
                if folder_name(cwd) == path.parent.name:
                    s["launch"] = cwd
            for key in ("customTitle", "aiTitle", "lastPrompt"):
                if isinstance(d.get(key), str) and d[key].strip():
                    names[key] = d[key]
    if entries and "cli" not in entries:  # one `claude -p --resume` does not make it headless
        return None
    s["headless_end"] = bool(entries) and entries[-1].startswith("sdk")
    name = names.get("customTitle") or names.get("aiTitle") or names.get("lastPrompt") or path.stem[:8]
    s["title"] = re.sub(r"[\x00-\x1f\x7f\s]+", " ", name).strip()[:60]
    return s


def _launch_of(sid):
    for p in (CLAUDE / "projects").glob(f"*/{sid}.jsonl"):
        try:
            return (transcript(p, 0) or {}).get("launch", "")
        except OSError:
            pass
    return ""


def tickets_bound(sid, allowed=True):
    """The tickets, in lower case, wf-session-guard tied the session to or (allowed) the user allowed
    it, wherever it was launched."""
    try:
        d = json.loads((CLAUDE / "workflow/session-tickets" / f"{sid}.json").read_text())
        return {t.lower() for t in [d.get("ticket"), *((allowed and d.get("also")) or [])] if isinstance(t, str) and t}
    except (OSError, ValueError, AttributeError, TypeError):
        return set()


def open_folders(others=False):
    """([(folder, session name, its tickets)] of the sessions open now, why it could not be told or "").
    Unlike running(), a doubt counts as open: whoever asks is about to delete the folder. The session
    that asks counts by its folder alone: it cleans up its own ticket after leaving the worktree.
    With others, it is left out, and a ticket a session was only allowed does not count as its own."""
    me = os.environ.get("WF_SESSION_ID") or os.environ.get("CLAUDE_CODE_SESSION_ID")
    folder, found, doubt = CLAUDE / "sessions", [], ""
    if not folder.is_dir():
        return [], "no ~/.claude/sessions"
    procs = {}
    for line in out("ps", "-Axo", "pid=,lstart=", env=UTC, timeout=5).splitlines():
        pid, *start = line.split()
        procs[pid] = start
    if not procs:
        return [], "ps did not answer"
    try:
        files = [folder / n for n in os.listdir(folder) if n.endswith(".json")]
    except OSError:
        return [], "cannot read ~/.claude/sessions"
    for f in files:
        try:
            d = json.loads(f.read_text())
            pid, start = str(int(d["pid"])), str(d.get("procStart", "")).split()
        except FileNotFoundError:  # it ended meanwhile
            continue
        except (OSError, ValueError, KeyError, TypeError):
            if f.stem in procs or not f.stem.isdigit():
                doubt = f"cannot read the session file {f.name}"
            continue
        if pid not in procs or (len(start) == 5 and start != procs[pid]):
            continue
        if others and me and d.get("sessionId") == me:
            continue
        if isinstance(d.get("cwd"), str) and d["cwd"]:
            found.append((d["cwd"], str(d.get("name") or d.get("sessionId") or pid),
                          set() if me and d.get("sessionId") == me else tickets_bound(d.get("sessionId"), not others)))
        else:
            doubt = f"the session file {f.name} names no folder"
    for sid, started in resumed().items():
        if not started and not (others and sid == me):
            launch = _launch_of(sid)
            if launch:
                found.append((launch, sid, tickets_bound(sid, not others)))
            else:
                doubt = f"session {sid} is starting, its folder is unknown"
    return found, doubt


def working_on(ticket, path=""):
    """(names of the other open sessions tied to the ticket, or standing in path or inside it; why it
    could not be told or "")."""
    found, doubt = open_folders(others=True)
    here = os.path.realpath(path) if path else ""
    return sorted({name for folder, name, tickets in found if ticket.lower() in tickets
                   or here and (os.path.realpath(folder) + os.sep).startswith(here + os.sep)}), doubt


def launched_from(path):
    """Names of the closed interactive sessions launched from path or a folder inside it: `claude
    --resume` needs that folder. The transcripts' folder name is only a first filter, since
    `a-b` is also how `a/b` is written."""
    here, live, names = os.path.realpath(path), running(), []
    for spelled in {folder_name(path), folder_name(here)}:
        for p in (CLAUDE / "projects").glob(spelled + "*/*.jsonl"):
            try:
                s = transcript(p, p.stat().st_mtime)
            except OSError:
                continue
            if s and s["launch"] and s["id"] not in live:
                launch = os.path.realpath(s["launch"])
                if launch == here or launch.startswith(here + os.sep):
                    names.append(s["title"])
    return sorted(set(names))
