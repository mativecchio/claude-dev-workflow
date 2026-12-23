#!/usr/bin/env python3
"""The worktrees tickets left behind: which are merged, which need a look, which are in use.

Usage:
  wf-clean.sh [list] [--json] [ticket]     every worktree of this repo but the main checkout, and the
                                           merged ticket branches that have none

Run it from any checkout of the repo. It lists and changes nothing, but for fetching the base and the
commits it has to compare. Merges are asked to gh or glab; without an answer, to git, which does not see
a squash: that row stays to be looked at. Exit: 0; 1 when git does not answer; 2 for a usage error or outside a
git repo.
"""
import argparse, json, os, re, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))  # python3 -I leaves the script's folder out
import wf_clean_files as files
import wf_clean_git as git
import wf_clean_host as host
import wf_clean_rules as rules
import wf_sessions_open as sessions

KEY = "[A-Z][A-Z0-9]+-[0-9]+"
TITLES = ((rules.SAFE, "Merged, nothing pending"), (rules.DOUBTFUL, "To look at"), (rules.IN_USE, "In use"))


def as_json(text, kind):
    try:
        data = json.loads(text)
    except ValueError:
        data = None
    return data if isinstance(data, kind) else kind()


def holds(folder, path):
    """Whether path is folder or inside it, by device and inode: links and letter case do not
    matter. By its text when either is gone."""
    try:
        want = os.stat(folder)
        for p in (Path(path), *Path(path).parents):
            if os.path.exists(p):
                st = os.stat(p)
                if (st.st_dev, st.st_ino) == (want.st_dev, want.st_ino):
                    return True
        return False
    except OSError:
        return (os.path.normpath(path) + os.sep).startswith(os.path.normpath(folder) + os.sep)


class Look:
    """One look at the repo: what every row shares is read once."""

    def __init__(self, repo):
        self.repo, self.notes, self.tips = repo, [], {}
        cfg = as_json(repo.lib("config", "."), dict)
        self.deploy = cfg.get("deploy") if isinstance(cfg.get("deploy"), dict) else {}
        copied = (cfg.get("worktree") or {}).get("copy") if isinstance(cfg.get("worktree"), dict) else None
        self.copied = [c for c in copied if isinstance(c, str)] if isinstance(copied, list) else []
        self.pattern = rules.python_pattern(str(cfg.get("ticket_pattern") or KEY))
        try:
            re.compile(self.pattern)
        except re.error:
            self.pattern = KEY
        self.states, self.silent = {}, set()
        for f in sorted(Path(repo.lib("tickets-root") or repo.root).glob("*/state.json")):
            branch = as_json(f.read_text(errors="replace"), dict).get("branch") if os.access(f, os.R_OK) else ""
            self.states[f.parent.name] = branch if isinstance(branch, str) else ""
        self._base()
        ready = cfg.get("ready") if isinstance(cfg.get("ready"), dict) else {}
        self.home = self.base_remote or repo.lib("remote-of")
        self.tool = host.tool_for(repo.try_git("remote", "get-url", self.home), ready.get("code_host")) if self.home else ""
        if self.tool and self.home in self.silent:  # the same server: it would only wait again
            self.tool = ""
            self.note("decided from git only, which does not see a squash: %s did not answer" % self.home)
        elif not self.tool:
            self.note("the code host is not one gh or glab answers for: decided from git only, which does not see a squash")
        self.owners = repo.owners()
        self.linked = repo.worktrees()
        self.branches = repo.branches()
        self.main_branch = repo.try_git("branch", "--show-current").strip()
        self.open, self.doubt = sessions.open_folders()

    def note(self, text):
        if text not in self.notes:
            self.notes.append(text)

    def _base(self):
        """The ref that proves a merge: the remote's base when there is one, since a merge nobody
        pushed is only here."""
        remote = self.repo.lib("remote-of")
        if self.on_remote(remote, "") is None:  # one short question first: the fetch waits much longer
            err = "could not reach %s" % remote
        else:
            try:
                err = git.run(["bash", str(git.LIB), "base-start"], self.repo.root, timeout=60)[2]
            except git.Failed as e:
                err = "⚠ %s" % e
        # base-start also warns of a local base that went its own way: no matter here.
        stale = next((line for line in err.splitlines() if re.search("could not reach|may be newer|did not answer", line)), "")
        if stale:
            self.note("the base may be stale: " + stale.strip("⚠ "))
        refs = self.repo.lib("base-refs").split()
        remote = [r for r in refs if r.startswith("refs/remotes/")]
        self.proof = (remote or refs or [""])[0]
        self.local = [r for r in refs if r != self.proof]
        self.base_remote = self.proof.split("/")[2] if remote else ""
        self.base = self.proof.split("/", 3 if remote else 2)[-1]
        self.line = self.repo.first_parent_line(self.proof) if self.proof else set()

    def on_remote(self, remote, branch):
        """The branch's tip on its remote now, "" when it is not there, None without an answer."""
        if not remote:
            return ""
        if remote not in self.tips:
            try:
                self.tips[remote] = self.repo.remote_tips(remote)
            except git.Failed as e:
                self.tips[remote] = None
                if isinstance(e, git.NoAnswer):
                    self.silent.add(remote)
                self.note("%s did not answer, so its branches were not looked at: %s" % (remote, e))
        return None if self.tips[remote] is None else self.tips[remote].get(branch, "")

    def ask_host(self, question, *args):
        """The host's answer, or None. A host that fails once is not asked again."""
        if not self.tool:
            return None
        try:
            return question(self.tool, *args, self.repo.root)
        except git.Failed as e:
            self.tool = ""
            self.note("decided from git only, which does not see a squash: %s" % e)
            return None

    def merge_of(self, branch, tip, remote, theirs):
        """(state, code, text), and the PR that confirms it. theirs: the branch's name on the remote."""
        repo, tool = self.repo, self.tool
        prs = self.ask_host(host.prs_of, theirs, self.owners) or []
        for p in prs:
            if p["state"] == "merged" and p["head"] and p["head"] != tip and not repo.has(p["head"]):
                repo.fetch(self.home, host.pull_ref(tool, p["number"]))
        if not tip:  # a branch deleted here: its last merged PR says where it ended
            tip = next((p["head"] for p in prs if p["state"] == "merged" and p["head"]), "")
        by_pr, hit, note = rules.match_pr(prs, tip, self.base, lambda sha: repo.anc(sha, self.proof), repo.anc, repo.parent, repo.count)
        in_base = bool(tip and repo.anc(tip, self.proof)) if self.proof else None
        own = None
        if in_base and not by_pr:
            copy = "%s/%s" % (remote, theirs)  # git writes it in full when it picks the remote itself
            own = rules.own_commits(repo.reflog(branch), tip, tip in self.line, (copy, "refs/remotes/" + copy), repo.anc)
        in_local = bool(tip) and any(repo.anc(tip, r) for r in self.local)
        return rules.decide_merge(by_pr, note, rules.merged_by_git(in_base, in_local, own)), hit

    # -- rows ---------------------------------------------------------------

    def named(self, wt):
        """Whose worktree it is, without looking inside."""
        path = Path(wt["path"])
        filed = path.parent.name if path.parent.parent.name == ".worktrees" else ""
        ticket, known = rules.ticket_of(wt["branch"], filed, self.states, self.pattern, self.repo.ignore_case)
        return {"path": wt["path"], "id": "%s/%s" % (filed, path.name) if filed else wt["path"], "ticket": ticket, "is_ticket": known}

    def of_worktree(self, wt):
        path, repo, f = wt["path"], self.repo, self.named(wt)
        f.update({
             "head": wt["head"], "branch": wt["branch"], "detached": not wt["branch"], "locked": wt["locked"], "prunable": wt["prunable"],
             "sessions": [name for folder, name, tickets in self.open
                          if holds(path, folder) or tickets & {f["ticket"].lower(), Path(path).parent.name.lower()}], "session_doubt": self.doubt,
             "here": holds(path, os.getcwd()),
             "worktrees_inside": [o["path"] for o in self.linked if o is not wt and holds(path, o["path"])]})
        if f["detached"]:
            f["branch"] = self.states.get(f["ticket"], "")
            f["is_ticket"] = bool(f["branch"])
        f.update(repo.inspect(wt))
        if not wt["prunable"] and "status_error" not in f:
            try:
                f["ignored"] = files.ignored(repo, path)
                f["nested"], envs = files.inside(path, f["ignored"], {os.path.realpath(o["path"]) for o in self.linked})
                f["at_risk"] = files.at_risk(repo, path, self.copied, envs)
            except git.Failed as e:
                f["error"] = str(e)
        f["closed_sessions"] = sessions.launched_from(path)
        return f

    def of_branch(self, ticket, branch):
        return {"path": "", "id": "branch:" + branch, "ticket": ticket, "is_ticket": True, "head": "", "branch": branch}

    def judge(self, f):
        """Adds what the host and the remote say, the class and the token."""
        repo, branch, f["merge"] = self.repo, f["branch"], ("unknown", "not-asked", "not looked at")
        # Commits on no branch may turn out to be a PR's: that alone does not settle it here.
        if rules.classify(dict(f, orphans=0))[0] != rules.IN_USE:
            if not branch:
                f["merge"] = ("unknown", "detached", "on no branch, and its ticket records none")
            else:
                try:
                    self.judge_branch(f)
                except git.Failed as e:  # the other rows go on
                    f.update(error=str(e), merge=("unknown", "error", "could not be compared"))
        cls, reasons = rules.classify(f)
        f.update({"class": cls, "reasons": reasons, "token": rules.token(f, cls, reasons)})
        return f

    def judge_branch(self, f):
        repo, branch = self.repo, f["branch"]
        f.update(remote="", long_lived=False)
        f["remote"] = repo.lib("remote-of", branch)
        f["tip"] = self.branches.get(branch, "")
        head = repo.remote_head(f["remote"]) if f["remote"] else ""
        stays = lambda name: rules.long_lived(name, self.base, self.deploy, head, repo.ignore_case)
        f["long_lived"] = stays(branch)
        follows, itself = repo.upstream(branch)
        theirs = follows if itself and not stays(follows) else branch
        tip = f["tip"] or f["head"]
        f["merge"], hit = self.merge_of(branch, f["tip"], f["remote"], theirs)
        if f.get("detached"):
            in_pr = hit and repo.anc(f["head"], hit["head"])
            if in_pr:
                f["orphans"] = 0
            if f["merge"][0] == "merged" and not in_pr and not repo.anc(f["head"], self.proof):
                f["merge"] = ("no", "detached-ahead", "its commit is not in what was merged")
        f["remote_tip"] = there = self.on_remote(f["remote"], theirs)
        f["remote_unknown"] = there is None
        f["remote_extra"] = self.extra(f["remote"], theirs, tip, hit)
        names = [theirs]
        if follows != theirs and not stays(follows):  # maybe pushed under that name: doubts, never proof
            names.append(follows)
            f["remote_extra"] = f["remote_extra"] or self.extra(f["remote"], follows, tip, hit)
            prs = self.ask_host(host.prs_of, follows, self.owners) or []
            active = [p["number"] for p in rules.not_strangers(prs, tip) if p["state"] == "open"]
            if active and f["merge"][0] == "merged":
                f["merge"] = ("no", "pr-open", "PR #%s is open, from %s" % (active[0], follows))
        if f["merge"][0] == "merged":
            there = [n for n in names if self.on_remote(f["remote"], n)]
            f["targeted_by"] = sorted({n for name in there for n in self.ask_host(host.open_into, name) or []})

    def extra(self, remote, name, tip, hit):
        """How many commits the remote's branch has that are nowhere here; -1 when it cannot be told."""
        repo, there = self.repo, self.on_remote(remote, name)
        if not there or there == tip:
            return 0
        if not repo.has(there):
            repo.fetch(remote, "refs/heads/" + name)
        seen = [s for s in (tip, self.proof, hit and hit["head"]) if s and repo.tip(s)]
        n = repo.count(there, *seen) if repo.has(there) else None
        return -1 if n is None else n

    def rows(self, ticket=""):
        """Every row, or a ticket's: worktrees first, then the merged branches without one."""
        mine = lambda t: not ticket or t.lower() == ticket.lower()
        with ThreadPoolExecutor(4) as pool:
            found = list(pool.map(self.of_worktree, [w for w in self.linked if mine(self.named(w)["ticket"])]))
        ids = [f["id"] for f in found]
        for f in found:
            if ids.count(f["id"]) > 1:
                f["id"] = f["path"]
        # A detached worktree speaks for its ticket's branch: it is not a row of its own too.
        taken = {w["branch"] for w in self.linked} | {f["branch"] for f in found} | {self.main_branch}
        loose = [self.of_branch(t, b) for t, b in self.states.items() if mine(t) and b in self.branches and b not in taken]
        todo = found + loose
        # The first one goes alone: if the host does not answer, the rest are not asked.
        judged = [self.judge(f) for f in todo[:1]]
        with ThreadPoolExecutor(4) as pool:
            judged += pool.map(self.judge, todo[1:])
        order = [cls for cls, _ in TITLES]
        judged = [f for f in judged if f["path"] or f["merge"][0] == "merged" and not f["long_lived"]]
        return sorted(judged, key=lambda f: (order.index(f["class"]), not f["path"], f["id"]))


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
            if f.get("ignored") and cls != rules.IN_USE:
                names = f["ignored"]
                print("      ignored by git: " + ", ".join(names[:5]) + (" and %d more" % (len(names) - 5) if len(names) > 5 else ""))
            if f.get("closed_sessions") and cls != rules.IN_USE:
                print("      closed sessions started there, which need that folder to be resumed: " + ", ".join(f["closed_sessions"]))
    for text in notes:
        print("\nNote: " + text)


def main():
    sys.stdout.reconfigure(errors="backslashreplace")
    args = sys.argv[1:]
    if args and args[0] == "list":
        args.pop(0)
    ap = argparse.ArgumentParser(prog="wf-clean.sh", usage=__doc__.split("Usage:\n")[1].split("\n\nRun")[0].strip())
    ap.add_argument("ticket", nargs="?", default="")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(args)
    code, root, _ = git.run(["bash", str(git.LIB), "main-root"])
    if code or git.run(["git", "rev-parse", "--git-dir"])[0]:
        print("wf-clean: not in a git repo", file=sys.stderr)
        return 2
    try:
        look = Look(git.Repo(root.strip()))
        rows = look.rows(a.ticket)
    except git.Failed as e:
        print("wf-clean: %s" % e, file=sys.stderr)
        return 1
    if a.json:
        print(json.dumps({"rows": rows, "notes": look.notes}, indent=1))
    else:
        show(rows, look.notes)
    return 0


if __name__ == "__main__":
    sys.exit(main())
