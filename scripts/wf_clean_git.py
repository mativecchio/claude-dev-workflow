"""What git says about the worktrees and branches of one repo, for /wf-clean. Facts only:
wf_clean_rules.py decides. Nothing here writes, but for the objects a fetch brings:
wf_clean_remove.py does."""
import os
import re
import signal
import subprocess
from pathlib import Path

LIB = Path(__file__).resolve().parent / "wf-lib.sh"
MARKER = "wf-clean"  # in a worktree's git dir: its removal began, at that commit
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
    if "GIT_SSH_COMMAND" not in env and cmd[0] == "git" and cmd[1] in ("fetch", "ls-remote", "push"):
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
        self.root, self.cut = root, {}  # cut: {worktree whose .git is gone, its removal halfway: its git dir}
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

    def only_in(self, branch, copy, shas, *without):
        """Commits reachable from shas and from no other branch, tag or remote branch. copy, the
        remote branch that would go with this one."""
        shas = [s for s in shas if s]
        apart = ["--exclude=" + copy] if copy else []
        out = self.git("rev-list", "--count", "--ignore-missing", *shas, "--not", "--exclude=" + branch, "--branches",
                       "--tags", *apart, "--remotes", *[s for s in without if s], timeout=30) if shas else "0"
        return int(out)

    # -- worktrees and branches ----------------------------------------------

    def branches(self):
        text = self.git("for-each-ref", "--format=%(objectname) %(refname)", "refs/heads")
        return {ref[len("refs/heads/"):]: sha for sha, ref in (line.split(" ", 1) for line in text.splitlines())}

    def marked(self):
        """Branches whose removal was approved and did not end, still at the commit approved."""
        now, found = self.branches(), {}
        for entry in self.try_git("config", "-z", "--get-regexp", r"^branch\..*\.wf-clean$").split("\0"):
            key, _, sha = entry.partition("\n")
            name = key[len("branch."):-len(".wf-clean")]
            if sha and now.get(name) == sha:
                found[name] = sha
        return found

    def common(self):
        return Path(self.git("rev-parse", "--path-format=absolute", "--git-common-dir").strip())

    def admin_dir(self, path):
        """The git dir of a worktree, found from the main checkout: its own .git may be gone."""
        for f in self.common().glob("worktrees/*/gitdir"):
            if os.path.normpath(f.parent / f.read_text().strip()) == os.path.normpath(os.path.join(path, ".git")):
                return f.parent
        return None

    def at(self, path, *args, **kw):
        """git run in a worktree, also in one whose .git an interrupted removal took."""
        cut = self.cut.get(path)
        where = ["--git-dir=%s" % cut, "--work-tree=%s" % path] if cut else []
        return self.git("-C", path, *where, *args, **kw)

    @staticmethod
    def mark_of(admin):
        try:
            return (admin / MARKER).read_text().strip()
        except (OSError, AttributeError):
            return ""

    def worktrees(self):
        """[{path, head, branch, locked, prunable}] of the linked ones; the first is the main checkout.
        One whose removal was cut short after its .git went is read through its git dir."""
        found = []
        for block in self.git("worktree", "list", "--porcelain").split("\n\n"):
            d = dict((line.split(" ", 1) + [""])[:2] for line in block.splitlines() if line)
            if d.get("worktree"):
                found.append({"path": d["worktree"], "head": d.get("HEAD", ""), "branch": d.get("branch", "")[len("refs/heads/"):],
                              "locked": "locked" in d, "prunable": "prunable" in d})
        for wt in found[1:]:
            if wt["prunable"] and os.path.isdir(wt["path"]) and not os.path.lexists(os.path.join(wt["path"], ".git")):
                admin = self.admin_dir(wt["path"])
                if admin and self.mark_of(admin) == wt["head"]:
                    self.cut[wt["path"]], wt["prunable"] = admin, False
        return found[1:]

    def inspect(self, wt):
        """The facts of one worktree's own state. A status that fails is told apart from the
        other reads: without it nobody knows whether there is work in there."""
        path, f = wt["path"], {}
        if wt["prunable"]:
            return {"broken": os.path.lexists(path)}
        try:
            status = self.at(path, "--no-optional-locks", "status", "--porcelain", "-z", "--no-renames",
                              "--untracked-files=all", "--ignore-submodules=none", timeout=30)
        except Failed as e:
            return {"status_error": str(e)}
        changes = [entry for entry in status.split("\0") if entry]
        try:
            gitdir = Path(self.at(path, "rev-parse", "--absolute-git-dir").strip())
            # Half removed by us: what is missing was committed, and nothing else changed.
            f["interrupted"] = self.mark_of(gitdir) == wt["head"] and all(c.startswith(" D") for c in changes)
        except (Failed, OSError) as e:
            f["error"] = str(e)
        f["changes"] = 0 if f.get("interrupted") else len(changes)
        if "error" in f:
            return f
        try:
            f["midway"] = next((text for name, text in MIDWAY if (gitdir / name).exists()), "")
            f["installing"] = bool(self.lib("install-running", path))
            tracked = self.at(path, "ls-files", "-v", "-z", timeout=30).split("\0")
            f["hidden"] = [self.stamp(path, e[2:]) for e in tracked
                           if e and (e[0].islower() or e[0] == "S" and os.path.lexists(os.path.join(path, e[2:])))]
            links = [e.split("\t", 1)[1] for e in self.at(path, "ls-files", "-s", "-z", timeout=30).split("\0")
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
