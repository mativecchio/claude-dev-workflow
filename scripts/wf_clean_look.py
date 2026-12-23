"""One look at a repo for /wf-clean: gathers what git, the code host, the sessions and the files
say of each worktree, and has wf_clean_rules.py judge it. It changes nothing."""
import json
import os
import re
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import wf_clean_files as files
import wf_clean_git as git
import wf_clean_host as host
import wf_clean_rules as rules
import wf_sessions_open as sessions

KEY = "[A-Z][A-Z0-9]+-[0-9]+"
ORDER = (rules.SAFE, rules.DOUBTFUL, rules.IN_USE)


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
    """One look at the repo: what every row shares is read once. on_disk: without asking anyone, for
    what needs no verdict."""

    def __init__(self, repo, on_disk=False):
        self.repo, self.notes, self.tips = repo, [], {}
        self.silent = set()
        self._config()
        if on_disk:
            return
        self._base()
        ready = self.cfg.get("ready") if isinstance(self.cfg.get("ready"), dict) else {}
        self.home = self.base_remote or repo.lib("remote-of")
        self.tool = host.tool_for(repo.try_git("remote", "get-url", self.home), ready.get("code_host")) if self.home else ""
        if self.tool and self.home in self.silent:  # the same server: it would only wait again
            self.tool = ""
            self.note("decided from git only, which does not see a squash: %s did not answer" % self.home)
        elif not self.tool:
            self.note("the code host is not one gh or glab answers for: decided from git only, which does not see a squash")
        self.owners = repo.owners()
        self.refresh()

    def _config(self):
        self.cfg = cfg = as_json(self.repo.lib("config", "."), dict)
        self.deploy = cfg.get("deploy") if isinstance(cfg.get("deploy"), dict) else {}
        copied = (cfg.get("worktree") or {}).get("copy") if isinstance(cfg.get("worktree"), dict) else None
        self.copied = [c for c in copied if isinstance(c, str)] if isinstance(copied, list) else []
        self.pattern = rules.python_pattern(str(cfg.get("ticket_pattern") or KEY))
        try:
            re.compile(self.pattern)
        except re.error:
            self.pattern = KEY
        self.states = {}
        for f in sorted(Path(self.repo.lib("tickets-root") or self.repo.root).glob("*/state.json")):
            branch = as_json(f.read_text(errors="replace"), dict).get("branch") if os.access(f, os.R_OK) else ""
            self.states[f.parent.name] = branch if isinstance(branch, str) else ""

    def refresh(self):
        """What may change between one row's removal and the next."""
        repo = self.repo
        self.linked = repo.worktrees()
        self.branches, self.marks = repo.branches(), repo.marked()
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

    def of_branch(self, ticket, branch, known=True):
        return {"path": "", "id": "branch:" + branch, "ticket": ticket, "is_ticket": known, "marked": branch in self.marks, "head": "", "branch": branch}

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
        f["elsewhere"] = branch == self.main_branch or any(w["branch"] == branch and w["path"] != f["path"] for w in self.linked)
        f["remote"] = repo.lib("remote-of", branch)
        f["tip"] = self.branches.get(branch, "")
        head = repo.remote_head(f["remote"]) if f["remote"] else ""
        stays = lambda name: rules.long_lived(name, self.base, self.deploy, head, repo.ignore_case)
        f["long_lived"] = stays(branch)
        follows, itself = repo.upstream(branch)
        theirs = follows if itself and not stays(follows) else branch
        f["remote_name"], tip = theirs, f["tip"] or f["head"]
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
            into = [self.ask_host(host.open_into, name) for name in there]
            f["targeted_by"] = sorted({n for found in into for n in found or []})
            f["targets_unknown"] = None in into
        if rules.fate(f) != (bool(f["remote_tip"]), bool(f["tip"])) and not f["long_lived"]:
            self.count_lost(f, hit)

    def count_lost(self, f, hit):
        """What deleting the branch too would lose: [commits nowhere else, those already undone here]."""
        copy = "%s/%s" % (f["remote"], f["remote_name"]) if f["remote"] else ""
        without = [s for s in (self.proof, hit and hit["head"]) if s and self.repo.tip(s)]
        ends = [f["tip"], f["remote_tip"] if f["remote_tip"] and self.repo.has(f["remote_tip"]) else ""]
        now = self.repo.only_in(f["branch"], copy, ends, *without)
        ever = self.repo.only_in(f["branch"], copy, ends + [sha for sha, _ in self.repo.reflog(f["branch"])], *without)
        f["lost"] = [now, ever - now]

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

    def id_of(self, named):
        """Its id, or its path when two worktrees would share the id."""
        return named["path"] if sum(self.named(w)["id"] == named["id"] for w in self.linked) > 1 else named["id"]

    def loose(self):
        """The branches with no worktree: the tickets', and those whose removal did not end."""
        # A detached worktree speaks for its ticket's branch: it is not a row of its own too.
        taken = {w["branch"] for w in self.linked} | {self.main_branch}
        taken |= {self.states.get(self.named(w)["ticket"], "") for w in self.linked if not w["branch"]}
        found = {b: self.of_branch(t, b) for t, b in self.states.items() if b in self.branches and b not in taken}
        for b in self.marks:
            if b not in taken and b not in found:
                ticket, known = rules.ticket_of(b, "", self.states, self.pattern, self.repo.ignore_case)
                found[b] = self.of_branch(ticket, b, known)
        return list(found.values())

    @staticmethod
    def shown(f):
        return bool(f["path"]) or (f["merge"][0] == "merged" or f["marked"]) and not f["long_lived"]

    def find(self, wanted):
        """One row as it is now, by its id or its path; None when there is none. Also a branch that
        would not be listed any more: whoever approved it has to be told, not that it is gone."""
        self.refresh()
        for wt in self.linked:
            if wanted in (self.id_of(self.named(wt)), wt["path"]):
                f = self.of_worktree(wt)
                f["id"] = wanted
                return self.judge(f)
        for f in self.loose():
            if f["id"] == wanted:
                return self.judge(f)
        return None

    def rows(self, ticket=""):
        """Every row, or a ticket's: worktrees first, then the merged branches without one."""
        mine = lambda t: not ticket or t.lower() == ticket.lower()
        with ThreadPoolExecutor(4) as pool:
            found = list(pool.map(self.of_worktree, [w for w in self.linked if mine(self.named(w)["ticket"])]))
        for f in found:
            f["id"] = self.id_of(f)
        todo = found + [f for f in self.loose() if mine(f["ticket"])]
        # The first one goes alone: if the host does not answer, the rest are not asked.
        judged = [self.judge(f) for f in todo[:1]]
        with ThreadPoolExecutor(4) as pool:
            judged += pool.map(self.judge, todo[1:])
        judged = [f for f in judged if self.shown(f)]
        return sorted(judged, key=lambda f: (ORDER.index(f["class"]), not f["path"], f["id"]))


def merged_on_disk(repo):
    """How many worktrees hold a merged ticket branch, by what is on disk: no network, no sessions."""
    look = Look(repo, on_disk=True)
    refs = repo.lib("base-refs").split()
    remote = next((r for r in refs if r.startswith("refs/remotes/")), "")
    proof = remote or refs[0]
    base, line = proof.split("/", 3 if remote else 2)[-1], repo.first_parent_line(proof)
    n = 0
    for wt in repo.worktrees():
        branch = wt["branch"]
        if not branch or not look.named(wt)["is_ticket"] or rules.long_lived(branch, base, look.deploy, "", repo.ignore_case):
            continue
        in_base = repo.anc(wt["head"], proof)
        there = remote.split("/")[2] + "/" + branch if remote else ""
        own = in_base and rules.own_commits(repo.reflog(branch), wt["head"], wt["head"] in line, (there, "refs/remotes/" + there), repo.anc)
        n += rules.merged_by_git(in_base, False, own)[0] == "merged"
    return n
