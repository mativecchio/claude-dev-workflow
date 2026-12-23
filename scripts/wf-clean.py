#!/usr/bin/env python3
"""The worktrees tickets left behind: which are merged, which need a look, which are in use.

Usage:
  wf-clean.sh [list] [--json] [ticket]     every worktree of this repo but the main checkout, and the
                                           merged ticket branches that have none
  wf-clean.sh remove <id>@<token>...       the rows with nothing pending: worktree, remote and local branch
  wf-clean.sh remove --doubtful [--discard <path>]... [--delete-branch] <id>@<token>
                                           one row to look at; its branch stays unless --delete-branch
  wf-clean.sh keep-file [--replace] <id> <path>
                                           copies a file at risk to the main checkout
  wf-clean.sh hint                         one line when merged worktrees are left, or nothing

Run it from any checkout of the repo. The list changes nothing, but for fetching the base and the commits
it has to compare. Merges are asked to gh or glab; without an answer, to git, which does not see a squash:
that row stays to be looked at. remove judges each row again and skips it when its token, which --json
gives, is not the same; it never touches a row in use and forces nothing. Exit: 0; 1 when git does not
answer or something was not removed; 2 for a usage error or outside a git repo; 3 (keep-file) when the main
checkout has another version and --replace was not given.
"""
import argparse, json, signal, sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))  # python3 -I leaves the script's folder out
import wf_clean_files as files
import wf_clean_git as git
import wf_clean_look as look_at
import wf_clean_remove as removal
import wf_clean_rules as rules

TITLES = ((rules.SAFE, "Merged, nothing pending"), (rules.DOUBTFUL, "To look at"), (rules.IN_USE, "In use"))


def goes(f):
    """What a yes takes away, and what it leaves."""
    remote, local = rules.fate(f)
    there = "%s/%s" % (f.get("remote"), f.get("remote_name"))
    gone = ["the worktree"] * bool(f["path"]) + [there] * remote + [f["branch"]] * local
    stays = [there] * bool(f.get("remote_tip") and not remote) + [f["branch"]] * bool(f.get("tip") and not local)
    text = ", ".join(gone) or "nothing"
    if stays:
        text += "; it keeps " + ", ".join(stays)
    if f.get("lost"):
        text += " (deleting that too would lose %d commits, and %d already undone)" % tuple(f["lost"])
    return text


def show(rows, notes):
    if not any(f["class"] != rules.IN_USE for f in rows):
        print("No worktrees to clean.")
    for cls, title in TITLES:
        group = [f for f in rows if f["class"] == cls]
        if group:
            print("\n%s (%d)" % (title, len(group)))
        for f in group:
            where = (f["branch"] or "no branch") + (" (detached)" if f.get("detached") else "")
            where += ", its folder is gone" if f.get("prunable") and not f.get("broken") else ""
            print("  %s\n      %s: %s" % (f["id"], where, "; ".join(text for _, text in f["reasons"])))
            if cls != rules.IN_USE:
                print("      a yes removes: " + goes(f))
            if f.get("ignored") and cls != rules.IN_USE:
                names = f["ignored"]
                print("      ignored by git: " + ", ".join(names[:5]) + (" and %d more" % (len(names) - 5) if len(names) > 5 else ""))
            if f.get("closed_sessions") and cls != rules.IN_USE:
                print("      closed sessions started there, which need that folder to be resumed: " + ", ".join(f["closed_sessions"]))
    for text in notes:
        print("\nNote: " + text)


def remove(look, a):
    """One line per row. The rows were approved on a table: each is looked at again right before."""
    failed = False
    for wanted, _, approved in (r.rpartition("@") for r in a.rows):
        said, bad = remove_one(look, a, wanted, approved)
        failed = failed or bad
        print("%s: %s" % (wanted, said), flush=True)
    for text in look.notes:
        print("\nNote: " + text)
    return 1 if failed else 0


def remove_one(look, a, wanted, approved):
    """(what to say, whether something was left)."""
    try:
        f = look.find(wanted)
        if not f:
            if wanted.startswith("branch:") and wanted[len("branch:"):] in look.branches:
                return "skipped, a worktree has that branch now: look again", True
            ticket = wanted.split("/")[0].lower()
            left = [r["id"] for r in look.loose() if r["ticket"].lower() == ticket]
            return ("skipped: the worktree is gone, look again at %s" % ", ".join(left), True) if left else ("already gone", False)
        why = "; ".join(text for _, text in f["reasons"])
        if f["class"] == rules.IN_USE:
            return "skipped, in use: " + why, True
        if f["token"] != approved:
            return "skipped, it changed since the table. Now: %s, %s" % (f["class"], why), True
        if f["class"] == rules.DOUBTFUL and not a.doubtful:
            return "skipped, it needs its own yes (--doubtful): " + why, True
        if f.get("error"):  # what it would lose is not known in full, so nobody could approve it
            return "skipped, it could not be read in full, try again: " + why, True
        missing = [p for p in rules.given_up(f) if p not in a.discard]
        if missing:
            return "skipped, nobody gave up %s (--discard)" % ", ".join(missing), True
        if a.delete_branch and f.get("long_lived"):
            return "skipped, %s is a long-lived branch and is never deleted" % f["branch"], True
        done, left = removal.row(look.repo, f, a.delete_branch)
    except git.Failed as e:
        return "not finished: %s" % e, True
    remote, local = rules.fate(f, a.delete_branch)
    stays = ["%s at %s" % (f["branch"], f["tip"][:12])] * bool(f.get("tip") and not local)
    stays += ["%s/%s" % (f.get("remote"), f.get("remote_name"))] * bool(f.get("remote_tip") and not remote and not f.get("targets_unknown"))
    kept = "; kept " + ", ".join(stays) if stays else ""
    word = "removed " + ", ".join(done) if done else "nothing removed"
    return word + kept + ("; NOT removed: " + "; ".join(left) if left else ""), bool(left)


def keep_file(look, a):
    look.refresh()
    wt = next((w for w in look.linked if a.id in (look.id_of(look.named(w)), w["path"])), None)
    try:
        if not wt or wt["prunable"]:
            raise files.Refused("no worktree with that id")
        risk = look.of_worktree(wt).get("at_risk") or []
        if a.path not in [r[0] for r in risk]:
            raise files.Refused("not one of the files at risk there")
        saved = files.keep(look.repo, wt["path"], a.path, a.replace)
    except files.Exists:
        print("exists: the main checkout has another %s; --replace saves that one and replaces it" % a.path)
        return 3
    except (files.Refused, OSError, git.Failed) as e:
        print("wf-clean: %s was not copied: %s" % (a.path, getattr(e, "strerror", None) or e), file=sys.stderr)
        return 1
    print("copied %s to the main checkout" % a.path + ("; the one it replaced is in %s" % saved if saved else ""))
    return 0


class Late(BaseException):
    """Not an Exception: nothing on the way may take it for a failed command and go on."""


def hint():
    """For /wf: from what is on disk, in 3 s at most, and silent about anything that goes wrong."""
    def late(*_):
        raise Late
    signal.signal(signal.SIGALRM, late)
    signal.alarm(3)
    try:
        n = look_at.merged_on_disk(git.Repo(git.run(["bash", str(git.LIB), "main-root"])[1].strip()))
        if n:
            print("🧹 %d merged worktree%s left: /wf-clean" % (n, "" if n == 1 else "s"))
    except (Exception, Late):
        pass
    return 0


def arguments(argv):
    command = argv.pop(0) if argv and argv[0] in ("list", "remove", "keep-file", "hint") else "list"
    ap = argparse.ArgumentParser(prog="wf-clean.sh", usage=__doc__.split("Usage:\n")[1].split("\n\nRun")[0].strip(), allow_abbrev=False)
    if command == "list":
        ap.add_argument("ticket", nargs="?", default="")
        ap.add_argument("--json", action="store_true")
    elif command == "remove":
        ap.add_argument("rows", nargs="+")
        ap.add_argument("--doubtful", action="store_true")
        ap.add_argument("--discard", action="append", default=[])
        ap.add_argument("--delete-branch", action="store_true")
    elif command == "keep-file":
        ap.add_argument("--replace", action="store_true")
        ap.add_argument("id")
        ap.add_argument("path")
    a = ap.parse_args(argv)
    a.command = command
    if command == "remove":
        if any(not r.rpartition("@")[0] for r in a.rows):
            ap.error("each row is <id>@<token>")
        if a.doubtful and len(a.rows) > 1:
            ap.error("--doubtful takes one row")
        if (a.discard or a.delete_branch) and not a.doubtful:
            ap.error("--discard and --delete-branch go with --doubtful")
    return a


def main():
    sys.stdout.reconfigure(errors="backslashreplace")
    a = arguments(sys.argv[1:])
    if a.command == "hint":
        return hint()
    code, root, _ = git.run(["bash", str(git.LIB), "main-root"])
    if code or git.run(["git", "rev-parse", "--git-dir"])[0]:
        print("wf-clean: not in a git repo", file=sys.stderr)
        return 2
    try:
        look = look_at.Look(git.Repo(root.strip()), on_disk=a.command == "keep-file")
        if a.command == "keep-file":
            return keep_file(look, a)
        if a.command == "remove":
            return remove(look, a)
        rows = look.rows(a.ticket)
    except git.Failed as e:
        print("wf-clean: %s" % e, file=sys.stderr)
        return 1
    if a.json:
        for f in rows:
            f["removes"], f["give_up"] = goes(f), rules.given_up(f)
        print(json.dumps({"rows": rows, "notes": look.notes}, indent=1))
    else:
        show(rows, look.notes)
    return 0


if __name__ == "__main__":
    sys.exit(main())
