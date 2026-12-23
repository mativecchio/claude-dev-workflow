"""The pull or merge requests of a branch, asked to gh or glab and given in one shape:
{number, state: open|merged|closed, head, target, merge, fork}; fork, from a repo that is none of
the user's remotes. For /wf-clean."""
import json
import re

from wf_clean_git import Failed, one_line, run

GH = "number,state,headRefOid,isCrossRepository,baseRefName,mergeCommit,headRepositoryOwner"
LOGIN = re.compile(r"\b401\b|auth login|not logged|authentication|bad credentials", re.I)


class NoLogin(Failed):
    pass


def tool_for(url, configured=""):
    """The CLI of a remote's host, or "" when neither its name nor glab's own config says which it is."""
    for kind, tool in (("github", "gh"), ("gitlab", "glab")):
        if configured == kind:
            return tool
    host = re.split("[/:]", re.sub(r"^([a-z+]+://)?([^/@]*@)?", "", url))[0].lower()
    if "github" in host:
        return "gh"
    return "glab" if "gitlab" in host or host and _glab_knows(host) else ""


def _glab_knows(host):
    """A self-hosted GitLab seldom has it in its name, but glab was set up for it. No network."""
    try:
        code, out, _ = run(["glab", "config", "get", "api_host", "--host", host], timeout=5)
    except Failed:
        return False
    return code == 0 and bool(out.strip())


def _ask(cmd, cwd):
    code, out, err = run(cmd, cwd, timeout=15)
    try:
        data = json.loads(out) if out.strip() else None
    except ValueError:
        data = None
    if code == 0 and isinstance(data, list):
        return data
    why = one_line(err or out)
    if code == 4 or LOGIN.search(err or out):
        raise NoLogin("%s is not logged in: run `%s auth login`" % (cmd[0], cmd[0]))
    raise Failed("%s: %s" % (cmd[0], why))


def _from_gh(p, owners):
    owner = str((p.get("headRepositoryOwner") or {}).get("login")).lower()
    return {"number": p["number"], "state": p["state"].lower(), "head": p.get("headRefOid") or "",
            "target": p.get("baseRefName") or "", "merge": (p.get("mergeCommit") or {}).get("oid") or "",
            "fork": bool(p.get("isCrossRepository")) and owner not in owners}


def _from_glab(p, owners):
    state = {"opened": "open", "locked": "open"}.get(p["state"], p["state"])
    # Squash and merge leaves both; the merge commit is the one that is in the target.
    return {"number": p["iid"], "state": state, "head": p.get("sha") or "", "target": p.get("target_branch") or "",
            "merge": p.get("merge_commit_sha") or p.get("squash_commit_sha") or "",
            # It does not say whose the fork is: an open one is taken as the user's, which holds the row back.
            "fork": state != "open" and p.get("source_project_id") != p.get("target_project_id")}


def _shaped(tool, data, owners=()):
    try:
        return [(_from_gh if tool == "gh" else _from_glab)(p, owners) for p in data]
    except (KeyError, TypeError, AttributeError):
        raise Failed("%s: an answer in a shape this does not know" % tool)


def prs_of(tool, branch, owners, cwd):
    """Every PR whose source is a branch of this name, forks included, newest first."""
    if tool == "gh":
        return _shaped(tool, _ask(["gh", "pr", "list", "--state", "all", "--head", branch, "--limit", "30", "--json", GH], cwd), owners)
    return _shaped(tool, _ask(["glab", "mr", "list", "--all", "--source-branch", branch, "-F", "json"], cwd), owners)


def open_into(tool, branch, cwd):
    """Numbers of the open PRs that have this branch as their target."""
    if tool == "gh":
        data = _ask(["gh", "pr", "list", "--state", "open", "--base", branch, "--limit", "30", "--json", GH], cwd)
    else:
        data = _ask(["glab", "mr", "list", "--target-branch", branch, "-F", "json"], cwd)
    return [p["number"] for p in _shaped(tool, data)]


def pull_ref(tool, number):
    """Where the host keeps the head of a PR, also after its branch is gone."""
    return ("refs/pull/%s/head" if tool == "gh" else "refs/merge-requests/%s/head") % number
