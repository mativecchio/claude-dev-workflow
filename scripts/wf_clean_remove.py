"""Takes away one row of /wf-clean that the user approved: the worktree, then its remote branch, then
the local one. Nothing is forced: every deletion is one that git itself refuses when the target
moved after it was looked at. An interrupted run is found again by what it leaves behind: a marker
in the worktree's git dir, and branch.<name>.wf-clean with the commit approved."""
import os
import shlex
from pathlib import Path

import wf_clean_git as git
import wf_clean_rules as rules

LOCAL, REMOTE = "refs/heads/%s", "refs/remotes/%s/%s"


def _stop(step):
    """For the tests: a run cut right after a step."""
    if os.environ.get("WF_CLEAN_STOP_AFTER") == step:
        raise SystemExit(130)


def row(repo, f, everything=False):
    """(what was removed, what was not and why). f was judged just now."""
    remote, local = rules.fate(f, everything)
    done, left = [], []
    key = "branch.%s.wf-clean" % f["branch"]
    if local:
        repo.git("config", key, f["tip"])
    _stop("mark")
    if f["path"]:
        why = _worktree(repo, f)
        if why:
            if local and any(w["path"] == f["path"] for w in repo.worktrees()):
                repo.try_git("config", "--unset-all", key)
            return done, ["the worktree: " + why]
        done.append("the worktree")
    _stop("worktree")
    there = "%s/%s" % (f.get("remote"), f.get("remote_name"))
    if remote:
        why = _remote_branch(repo, f)
        (left if why else done).append("%s: %s" % (there, why) if why else there)
    elif local and f.get("remote") and (f.get("remote_tip") is None or f["remote_tip"] and f.get("targets_unknown")):
        why = "%s did not answer" % f["remote"] if f["remote_tip"] is None else "cannot tell whether a PR goes into it"
        left.append("%s: %s; to delete it: %s" % (there, why, _by_hand(f)))
    _stop("remote")
    if local:
        why = _local_branch(repo, f)
        (left if why else done).append("%s: %s" % (f["branch"], why) if why else f["branch"])
    return done, left


def _worktree(repo, f):
    """Why git did not remove it, or ""."""
    path = f["path"]
    admin = repo.cut.get(path) or repo.admin_dir(path)
    if not admin:
        return "its git dir was not found"
    marker = admin / git.MARKER
    try:
        if f.get("interrupted"):  # what is missing comes back first, never over a file that is there
            if path in repo.cut:
                with open(os.path.join(path, ".git"), "x") as out:
                    out.write("gitdir: %s\n" % admin)
            repo.try_git("-C", path, "checkout-index", "--all", "--quiet", timeout=None)
        marker.write_text(f["head"] + "\n")
        # Without the -c, git deletes untracked files in silence when the config hides them. No
        # timeout: killed halfway, it leaves half a worktree.
        code, _, err = git.run(["git", "-c", "status.showUntrackedFiles=all", "worktree", "remove", path], repo.root, timeout=None)
    except (OSError, git.Failed) as e:
        code, err = 1, str(e)
    if code:
        try:
            whole = not repo.git("-C", path, "ls-files", "--deleted", timeout=30)
        except git.Failed:
            whole = False
        if whole:
            marker.unlink(missing_ok=True)
        if os.path.lexists(path) and not repo.admin_dir(path):  # it drops its record even when a file resists
            return "git forgot it, but could not delete all of it: delete the folder %s by hand (%s)" % (path, git.one_line(err))
        return git.one_line(err)
    parent = Path(path).parent
    if parent.parent.name == ".worktrees":
        try:
            parent.rmdir()
        except OSError:  # another repo's worktree is in it
            pass
    return ""


def _push(f):
    name = LOCAL % f["remote_name"]
    # Despite its name it only adds a condition: refused if the branch is not at that commit any more.
    return ["git", "push", "--force-with-lease=%s:%s" % (name, f["remote_tip"]), f["remote"], ":" + name]


def _by_hand(f):
    if f.get("remote_tip"):
        return shlex.join(_push(f))
    return shlex.join(["git", "push", f["remote"], "--delete", f["remote_name"]])


def _remote_branch(repo, f):
    """Why it is still there, or ""."""
    try:
        code, _, err = git.run(_push(f), repo.root, timeout=60)
        why = "" if not code else git.one_line(err)
    except git.Failed as e:
        why = str(e)
    if why:
        try:
            now = repo.remote_tips(f["remote"]).get(f["remote_name"], "")
        except git.Failed:
            now = None
        if now == "":
            why = ""  # deleted by someone else, or the answer was lost
        elif now and now != f["remote_tip"]:
            return "someone pushed to it, kept"
        else:
            return "%s; to delete it: %s" % (why, _by_hand(f))
    return why


def _local_branch(repo, f):
    """Why it is still there, or ""."""
    name = LOCAL % f["branch"]
    try:
        used = repo.git("for-each-ref", "--format=%(worktreepath)", name).strip()
        if used:
            return "kept, checked out in %s" % used
        repo.git("update-ref", "-d", name, f["tip"])
    except git.Failed as e:
        if repo.tip(name):
            return "kept: %s" % e
    repo.try_git("config", "--remove-section", "branch.%s" % f["branch"])
    # The copy of a remote branch that is gone would hold the name; one with other commits stays.
    copy = REMOTE % (f["remote"], f["remote_name"])
    old = repo.tip(copy)
    try:
        if old and repo.anc(old, f["tip"]) and repo.remote_tips(f["remote"]).get(f["remote_name"], "") == "":
            repo.try_git("update-ref", "-d", copy, old)
    except git.Failed:
        pass
    return ""
