#!/usr/bin/env python3
"""The Python edge of /wf-board: read the manifest wf-board.sh collected and the
files it names, hand them to the pure parser and rules, print the result.

Usage:
  wf-board.py model <manifest.json>                 the board model, as JSON, on stdout
  wf-board.py render <manifest.json> <template>     the page, on stdout

Run as `python3 -I -B`: -I drops this file's folder from sys.path, so it is put
back explicitly; -B writes no __pycache__ into the installed scripts folder.
Python 3.9: no `match`, no `X | None` at runtime.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from wf_board_model import build_model, clean_title  # noqa: E402
from wf_board_parse import parse_backlog              # noqa: E402
from wf_board_scope import assign_repos, owner_files  # noqa: E402
from wf_board_tickets import merge_branch_facts       # noqa: E402


def read_text(path):
    """A file's text, UTF-8 with bad bytes replaced; None when it cannot be read."""
    try:
        with open(path, "rb") as fh:
            return fh.read().decode("utf-8", errors="replace")
    except OSError:
        return None


def file_id(path):
    """The same file reached by two paths has one id: device and inode."""
    try:
        st = os.stat(path)
    except OSError:
        return ""
    return "%d:%d" % (st.st_dev, st.st_ino)


def shown_path(path, root):
    """A path as the board shows it: relative to the project root when under it."""
    if root and (path == root or path.startswith(root.rstrip("/") + "/")):
        return os.path.relpath(path, root)
    home = os.path.expanduser("~")
    return "~" + path[len(home):] if path.startswith(home + "/") else path


def load_files(manifest, repos, warnings):
    root = os.path.realpath(manifest.get("root", ""))
    files = []
    for f in manifest.get("files", []):
        real = os.path.realpath(f["path"])
        files.append(dict(f, real=real, fid=file_id(real),
                          found_in=os.path.realpath(f.get("found_in", ""))))
    out = []
    for f in owner_files(files, repos, root):
        f["path"] = shown_path(f["real"], root)
        text = read_text(f["real"]) if os.path.isfile(f["real"]) else None
        if text is None:
            kind = "missing" if not os.path.exists(f["real"]) else "unreadable"
            warnings.append({"kind": kind, "file": f["path"], "repo": f["owner"]})
            continue
        f["parsed"] = parse_backlog(text)
        if not f["parsed"]["known"]:
            warnings.append({"kind": "unknown_format", "file": f["path"], "repo": f["owner"]})
        out.append(f)
    return out


def ticket_title(folder, ticket_id):
    """First heading of the ticket's refinement or quick note; "" when none."""
    for name in ("refinement-summary.md", "quick.md"):
        text = read_text(os.path.join(folder, name))
        if not text:
            continue
        for line in text.splitlines():
            if line.startswith("# "):
                return clean_title(line, ticket_id)
    return ""


def load_tickets(manifest, key_of, warnings):
    """One ticket per state file. A tickets folder shared by several repos
    (specs_root) is listed once per repo: those records carry what each repo's
    git says, and merge_branch_facts decides what they say together."""
    root = os.path.realpath(manifest.get("root", ""))
    groups, order = {}, []
    for t in manifest.get("tickets", []):
        real = os.path.realpath(t["state"])
        if real not in groups:
            groups[real] = []
            order.append(real)
        groups[real].append(dict(t, repo=key_of.get(os.path.realpath(t.get("repo", "")), "")))
    out = []
    for real in order:
        folder = os.path.dirname(real)
        tid = os.path.basename(folder)
        try:
            state = json.loads(read_text(real) or "")
            if not isinstance(state, dict):
                raise ValueError("not an object")
        except ValueError:
            warnings.append({"kind": "bad_state", "file": shown_path(real, root), "id": tid})
            continue
        git = merge_branch_facts(groups[real])
        out.append({"repo": git.pop("repo"), "id": tid, "state": state,
                    "title": ticket_title(folder, tid), "git": git, "src": shown_path(real, root)})
    return out


def model_of(manifest):
    warnings = list(manifest.get("warnings", []))
    found = []
    for r in manifest.get("repos", []):
        found.append(dict(r, real=os.path.realpath(r["path"])))
    repos = assign_repos(found, os.path.realpath(manifest.get("root", "")))
    key_of = {r["real"]: r["key"] for r in repos}
    files = load_files(manifest, repos, warnings)
    tickets = load_tickets(manifest, key_of, warnings)
    scope = {
        "root": manifest.get("root", ""), "project": manifest.get("project", ""),
        "generated_at": manifest.get("generated_at", ""),
        "global_language": manifest.get("global_language", ""),
        "repos": repos, "lanes": manifest.get("lanes") or {}, "warnings": warnings,
    }
    return build_model(scope, files, tickets)


PLACEHOLDER = "__WF_BOARD_DATA__"


def to_script_json(model):
    """The model as JSON safe inside <script type="application/json">: no `<`,
    `>` or `&` that could close the element, no line separators JS rejects."""
    text = json.dumps(model, ensure_ascii=False, separators=(",", ":"))
    for ch, esc in (("<", "\\u003c"), (">", "\\u003e"), ("&", "\\u0026"),
                    ("\u2028", "\\u2028"), ("\u2029", "\\u2029")):
        text = text.replace(ch, esc)
    return text


def render(template, model):
    """The page: the template with the model in its one data slot. None when the
    template does not hold exactly one, so a broken template never writes a page."""
    if template is None or template.count(PLACEHOLDER) != 1:
        return None
    return template.replace(PLACEHOLDER, to_script_json(model))


USAGE = ("Usage: wf-board.py model <manifest.json>\n"
         "       wf-board.py render <model.json> <template.html>\n")


def write_utf8(text):
    """stdout as UTF-8 whatever the locale: -I ignores PYTHONIOENCODING, and the page says utf-8."""
    sys.stdout.flush()
    sys.stdout.buffer.write(text.encode("utf-8"))
    sys.stdout.buffer.flush()


def main(argv):
    if not ((len(argv) == 3 and argv[1] == "model") or (len(argv) == 4 and argv[1] == "render")):
        sys.stderr.write(USAGE)
        return 2
    text = read_text(argv[2])
    try:
        data = json.loads(text or "")
    except ValueError:
        sys.stderr.write("wf-board.py: not valid JSON: %s\n" % argv[2])
        return 1
    if argv[1] == "model":
        write_utf8(json.dumps(model_of(data), ensure_ascii=False, indent=1) + "\n")
        return 0
    # render takes the model the terminal already reported, so the page cannot disagree with it
    page = render(read_text(argv[3]), data)
    if page is None:
        sys.stderr.write("wf-board.py: the template is missing or does not hold exactly one %s: %s\n"
                         % (PLACEHOLDER, argv[3]))
        return 1
    write_utf8(page)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
