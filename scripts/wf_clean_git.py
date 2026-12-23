"""What git says about the worktrees and branches of one repo, for /wf-clean. Facts only:
wf_clean_rules.py decides. Nothing here writes, but for the objects a fetch brings."""
import os
import re
import signal
import subprocess
from pathlib import Path

LIB = Path(__file__).resolve().parent / "wf-lib.sh"
MIDWAY = (("rebase-merge", "a rebase"), ("rebase-apply", "a rebase"), ("MERGE_HEAD", "a merge"),
          ("CHERRY_PICK_HEAD", "a cherry-pick"), ("REVERT_HEAD", "a revert"), ("BISECT_LOG", "a bisect"),
          ("sequencer", "a cherry-pick or revert of several commits"))


class Failed(Exception):
    """A command that failed or did not answer; the text says why, in one line."""


class NoAnswer(Failed):
    """It did not end in time, which is never a "no"."""


def run(cmd, cwd=None, timeout=10):
    """(exit code, stdout, stderr), never waiting on a prompt. A timeout kills the whole group:
    git and gh leave children that hold the pipes."""
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GH_PROMPT_DISABLED="1", NO_COLOR="1", LC_ALL="C")
    env.pop("WF_TICKET", None)
    if "GIT_SSH_COMMAND" not in env and cmd[0] == "git" and cmd[1] in ("fetch", "ls-remote"):
        own = subprocess.run(["git", "config", "--get", "core.sshCommand"], cwd=cwd, capture_output=True)
        if not own.stdout.strip():
            env["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes"
    try:
        p = subprocess.Popen(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, start_new_session=True)
    except OSError as e:
        raise Failed("%s: %s" % (cmd[0], e.strerror))
    try:
        out, err = p.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
        p.wait()
        raise NoAnswer("%s did not answer in %d s" % (" ".join(cmd[:2]), timeout))
    return p.returncode, out.decode("utf-8", "surrogateescape"), err.decode("utf-8", "replace")


def one_line(text):
    return next((line.strip()[:200] for line in text.splitlines() if line.strip()), "no reason given")


class Repo:
    def __init__(self, root):
        self.root = root
        self.ignore_case = self.try_git("config", "--type=bool", "--get", "core.ignorecase").strip() == "true"

    def git(self, *args, cwd=None, timeout=10):
        code, out, err = run(["git", *args], cwd or self.root, timeout)
        if code:
            raise Failed(one_line(err))
        return out

    def try_git(self, *args, **kw):
        """Empty when git fails: for questions whose "no" is a failure."""
        try:
            return self.git(*args, **kw)
        except NoAnswer:
            raise
        except Failed:
            return ""

    def lib(self, *args, cwd=None, timeout=10):
        code, out, err = run(["bash", str(LIB), *args], cwd or self.root, timeout)
        return out.strip() if code == 0 else ""

    # -- history ------------------------------------------------------------

    def anc(self, a, b):
        """Whether a is in b's history; None when it cannot be told (a commit not on disk)."""
        try:
            code = run(["git", "merge-base", "--is-ancestor", a, b], self.root)[0]
        except Failed:
            return None
        return {0: True, 1: False}.get(code)

    def parent(self, sha):
        return self.try_git("rev-parse", "--verify", "-q", sha + "^1").strip()

    def count(self, tip, *without):
        """Commits in tip and in none of the others; None when it cannot be told."""
        try:
            return int(self.git("rev-list", "--count", tip, "--not", *without))
        except (Failed, ValueError):
            return None

    def has(self, sha):
        return bool(sha) and run(["git", "cat-file", "-e", sha + "^{commit}"], self.root)[0] == 0

    def tip(self, ref):
        return self.try_git("rev-parse", "--verify", "-q", ref + "^{commit}").strip()

    def reflog(self, branch):
        """[(sha, message)], oldest first."""
        text = self.try_git("reflog", "show", "--format=%H %gs", "refs/heads/" + branch, "--")
        return [tuple(line.split(" ", 1)) for line in reversed(text.splitlines()) if " " in line]

    def first_parent_line(self, ref):
        return set(self.try_git("rev-list", "--first-parent", ref, timeout=30).split())

    # -- remotes ------------------------------------------------------------

    def fetch(self, remote, ref):
        """Brings the objects only: an empty refmap, or git would also move the user's copy of the
        remote branch, and with it what --force-with-lease checks. has() tells whether it worked."""
        try:
            self.git("fetch", "-q", "--no-tags", "--no-write-fetch-head", "--refmap=", remote, ref, timeout=30)
        except Failed:
            pass

    def remote_tips(self, remote):
        """{branch: sha} on the remote now. Raises Failed when it does not answer."""
        text = self.git("ls-remote", "--heads", remote, timeout=10)
        return {ref[len("refs/heads/"):]: sha for sha, ref in (line.split("\t", 1) for line in text.splitlines() if "\t" in line)}

    def upstream(self, branch):
        """(the branch it follows on its remote, or its own name; whether that is this very branch
        before a local rename). One cut from origin/other follows other without being it."""
        ref = self.try_git("config", "--get", "branch.%s.merge" % branch).strip()
        if not ref.startswith("refs/heads/") or ref == "refs/heads/" + branch:
            return branch, True
        renamed = "renamed %s to " % ref
        return ref[len("refs/heads/"):], any(renamed in message for _, message in self.reflog(branch))

    def owners(self):
        """Whose repos the remotes are, from their URLs, in lower case."""
        urls = self.try_git("remote", "-v").splitlines()
        found = (re.search(r"[/:]([^/:\s]+)/[^/\s]+(?:\s|$)", u.split("\t", 1)[-1]) for u in urls)
        return {m[1].lower() for m in found if m}

    def remote_head(self, remote):
        return self.try_git("symbolic-ref", "-q", "--short", "refs/remotes/%s/HEAD" % remote).strip()[len(remote) + 1:]

    # -- worktrees and branches ----------------------------------------------

    def branches(self):
        text = self.git("for-each-ref", "--format=%(objectname) %(refname)", "refs/heads")
        return {ref[len("refs/heads/"):]: sha for sha, ref in (line.split(" ", 1) for line in text.splitlines())}

    def worktrees(self):
        """[{path, head, branch, locked, prunable}] of the linked ones; the first is the main checkout."""
        found = []
        for block in self.git("worktree", "list", "--porcelain").split("\n\n"):
            d = dict((line.split(" ", 1) + [""])[:2] for line in block.splitlines() if line)
            if d.get("worktree"):
                found.append({"path": d["worktree"], "head": d.get("HEAD", ""), "branch": d.get("branch", "")[len("refs/heads/"):],
                              "locked": "locked" in d, "prunable": "prunable" in d})
        return found[1:]

    def inspect(self, wt):
        """The facts of one worktree's own state. A status that fails is told apart from the
        other reads: without it nobody knows whether there is work in there."""
        path, f = wt["path"], {}
        if wt["prunable"]:
            return {"broken": os.path.lexists(path)}
        try:
            status = self.git("--no-optional-locks", "-C", path, "status", "--porcelain", "-z", "--no-renames",
                              "--untracked-files=all", "--ignore-submodules=none", timeout=30)
        except Failed as e:
            return {"status_error": str(e)}
        f["changes"] = sum(1 for entry in status.split("\0") if entry)
        try:
            gitdir = Path(self.git("-C", path, "rev-parse", "--absolute-git-dir").strip())
            f["midway"] = next((text for name, text in MIDWAY if (gitdir / name).exists()), "")
            f["installing"] = bool(self.lib("install-running", path))
            tracked = self.git("-C", path, "ls-files", "-v", "-z", timeout=30).split("\0")
            f["hidden"] = [self.stamp(path, e[2:]) for e in tracked
                           if e and (e[0].islower() or e[0] == "S" and os.path.lexists(os.path.join(path, e[2:])))]
            links = [e.split("\t", 1)[1] for e in self.git("-C", path, "ls-files", "-s", "-z", timeout=30).split("\0")
                     if e.startswith("160000 ")]
            f["submodules"] = (gitdir / "modules").is_dir() or any(os.path.lexists(os.path.join(path, p, ".git")) for p in links)
            if not wt["branch"]:
                f["orphans"] = int(self.git("rev-list", "--count", wt["head"], "--not", "--branches", "--tags", "--remotes"))
        except (Failed, OSError, ValueError) as e:
            f["error"] = str(e)
        return f

    @staticmethod
    def stamp(root, path):
        """[path, size, mtime], what tells that a file changed since it was looked at."""
        try:
            st = os.lstat(os.path.join(root, path))
            return [path, st.st_size, st.st_mtime_ns]
        except OSError:
            return [path, -1, -1]
