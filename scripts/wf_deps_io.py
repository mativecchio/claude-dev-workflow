"""What the /wf-deps modules share to look at a project: files, folders and the tools
that answer in JSON. Nothing here writes."""
import json
import os
import subprocess

SKIP = {"node_modules", "vendor", "Pods", "venv", "site-packages", "dist", "build", "target", "__pycache__"}


class Failed(Exception):
    pass


def run_json(cmd, cwd, stdin=None, env=None):
    """The JSON a tool printed. These tools exit non-zero when they find something, so
    the output decides, not the code."""
    try:
        p = subprocess.run(cmd, cwd=cwd, input=stdin or b"", capture_output=True, timeout=300,
                           env=dict(os.environ, **(env or {})))
    except FileNotFoundError:
        raise Failed("%s is not installed" % cmd[0])
    except subprocess.TimeoutExpired:
        raise Failed("%s timed out" % " ".join(cmd[:2]))
    out, err = (b.decode("utf-8", "replace").strip() for b in (p.stdout, p.stderr))
    try:
        data = json.loads(out) if out else ({} if p.returncode == 0 else None)
    except ValueError:
        data = None
    if data is None:
        why = (err or out or "no output").splitlines()
        raise Failed("%s: %s" % (" ".join(cmd[:2]), why[0][:200]))
    if isinstance(data, dict) and data.get("error"):
        e = data["error"]
        raise Failed("%s: %s" % (" ".join(cmd[:2]), str(e.get("summary") or e.get("message") or e.get("code")
                                                        if isinstance(e, dict) else e)[:200]))
    return data


def read(path, limit=None):
    """The text of a file; "" when it cannot be read or is over `limit` bytes."""
    try:
        if limit and os.path.getsize(path) > limit:
            return ""
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def read_json(path):
    try:
        data = json.loads(read(path))
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def linked_worktree(path):
    return "/worktrees/" in read(os.path.join(path, ".git")) if os.path.isfile(os.path.join(path, ".git")) else False


def walk(root):
    """os.walk without installed code, hidden folders, virtualenvs or linked worktrees
    (the same project again)."""
    for here, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d not in SKIP and not d.startswith(".")
                         and not os.path.exists(os.path.join(here, d, "pyvenv.cfg"))
                         and not linked_worktree(os.path.join(here, d)))
        yield here, files
