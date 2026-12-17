"""What the /wf-deps modules share to look at a project: files, folders and the tools
that answer in JSON. Nothing here writes."""
import json
import os
import re
import subprocess

SKIP = {"node_modules", "Pods", "venv", "site-packages", "__pycache__"}
OUTPUT = {"vendor", "dist", "build", "target"}       # usually generated, sometimes a real folder
MANIFESTS = ("package.json", "composer.json", "pyproject.toml")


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
        with open(path, "rb") as f:
            data = f.read()
        code = "utf-16" if data[:2] in (b"\xff\xfe", b"\xfe\xff") else "utf-8-sig"
        return data.decode(code, "replace").replace("\r\n", "\n")
    except OSError:
        return ""


def read_json(path):
    try:
        data = json.loads(read(path))
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def linked_worktree(path):
    """Not a submodule of one, whose .git names .../worktrees/<name>/modules/<sub>."""
    git = os.path.join(path, ".git")
    return os.path.isfile(git) and bool(re.search(r"/worktrees/[^/\n]+/?\s*$", read(git)))


def generated(path):
    """Whether a folder called build, dist... is output: it has no manifest, or git ignores it."""
    if not any(os.path.isfile(os.path.join(path, m)) for m in MANIFESTS):
        return True
    try:
        return subprocess.run(["git", "-C", os.path.dirname(path), "check-ignore", "-q", path],
                              stdin=subprocess.DEVNULL, capture_output=True).returncode != 1
    except OSError:
        return True


def walk(root):
    """os.walk without installed code, hidden folders, virtualenvs or linked worktrees
    (the same project again)."""
    for here, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d not in SKIP and not d.startswith(".")
                         and not (d in OUTPUT and generated(os.path.join(here, d)))
                         and not os.path.exists(os.path.join(here, d, "pyvenv.cfg"))
                         and not linked_worktree(os.path.join(here, d)))
        yield here, files
