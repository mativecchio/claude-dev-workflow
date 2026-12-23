"""The rules of /wf-clean: whether a branch is merged, and whether its worktree is safe,
doubtful or in use. Pure: facts in, decisions out. No git, file, clock or network here;
`anc(a, b)` (is a in b's history; None when it cannot be told) comes as an argument.
"""
import fnmatch
import hashlib
import json
import re

SAFE, DOUBTFUL, IN_USE = "safe", "doubtful", "in-use"
LONG_LIVED = {"main", "master", "develop", "staging", "production", "qa"}
OWN = ("commit", "cherry-pick", "am", "revert", "rebase")


def own_commits(reflog, tip, on_line, names, anc):
    """Whether a branch whose tip is in the base ever had commits of its own: True, False, or
    None when it cannot be told. reflog is [(sha, message)] oldest first; on_line, whether the
    tip is on the base's first-parent line; names, the remote copies of this same branch."""
    first = reflog[0] if reflog else ("", "")
    made = re.match(r"branch: Created from (.*)", first[1])
    # A checkout of somebody else's pushed branch starts at its tip and still has commits.
    if made and first[0] == tip and made[1] not in names:
        return False
    if not on_line:
        return True
    for sha, message in reflog[1:] if made else []:
        onto = re.search(r" onto ([0-9a-f]{7,})$", message)
        if onto and sha.startswith(onto[1]):  # rebased with nothing of its own: it is the base
            continue
        if re.match(r"(%s)\b|pull\b.*\(finish\)" % "|".join(OWN), message) and anc(sha, tip) and anc(sha, first[0]) is False:
            return True
    return False if made else None


def merged_by_git(in_base, in_local, own):
    """What git alone says -> (state, code, text). in_base: the tip is in the base that proves a
    merge; in_local: only in a local base that has not been pushed."""
    if in_base is None:
        return "unknown", "no-base", "the base branch was not found"
    if not in_base:
        if in_local:
            return "no", "local-only", "merged locally, not pushed"
        return "no", "not-merged", "not merged"
    if own is None:
        return "unknown", "cannot-tell", "cannot tell whether it ever had commits of its own"
    return ("merged", "merged", "merged") if own else ("not-started", "not-started", "not started: no commits of its own")


def not_strangers(prs, tip):
    """Without a fork's PRs, whose branch may just share the name, unless at this very commit."""
    return [p for p in prs if not p["fork"] or p["head"] == tip]


def match_pr(prs, tip, base, reached, anc, parent, count):
    """What the branch's PRs say -> ((state, code, text) or None to ask git, the PR that confirms,
    a note for when git does not confirm either). An open PR wins whatever its target; a merged
    one counts only when it reached the base; a closed one says no unless git knows better."""
    prs = not_strangers(prs, tip)
    for p in prs:
        if p["state"] == "open":
            return ("no", "pr-open", "PR #%s is open" % p["number"]), None, None
    note = None
    for p in (p for p in prs if p["state"] == "merged"):
        if p["target"] != base and not (p["merge"] and reached(p["merge"])):
            note = note or ("pr-elsewhere", "PR #%s was merged into %s, not %s" % (p["number"], p["target"], base))
            continue
        before = p["merge"] and parent(p["merge"])
        # A reused name can start at the fork point, which is in the old PR's head too: hence `before`.
        behind = before and anc(tip, p["head"]) and anc(tip, before) is False
        if tip == p["head"] or behind:
            return ("merged", "merged", "merged, PR #%s" % p["number"]), p, None
        n = count(tip, p["head"])
        note = note or ("later-commits", "%s after PR #%s" % ("%d commits" % n if n else "it changed", p["number"]))
    for p in prs:
        if p["state"] == "closed":
            note = note or ("pr-closed", "PR #%s was closed without merging" % p["number"])
    return None, None, note


def decide_merge(by_pr, note, by_git):
    """The PRs' answer, else git's; the note explains why a PR did not confirm it."""
    if by_pr:
        return by_pr
    if note and by_git[0] != "merged":
        return ("no",) + note
    return by_git


def same(a, b, ignore_case):
    return a.lower() == b.lower() if ignore_case else a == b


def long_lived(branch, base, deploy, remote_head, ignore_case=False):
    """Branches nobody deletes after a merge."""
    model, protected = deploy.get("branch_model"), deploy.get("protected")
    names = [*LONG_LIVED, base, remote_head, *(model.values() if isinstance(model, dict) else []),
             *(protected if isinstance(protected, list) else [protected])]
    if any(isinstance(n, str) and n and same(n, branch, ignore_case) for n in names):
        return True
    pattern = deploy.get("release_branch_pattern")
    if not isinstance(pattern, str) or not pattern:
        return False
    glob = re.sub(r"\{[^}]*\}", "*", re.sub(r"([\[?*])", r"[\1]", pattern))
    return fnmatch.fnmatchcase(branch.lower(), glob.lower()) if ignore_case else fnmatch.fnmatchcase(branch, glob)


def ticket_of(branch, folder, states, pattern, ignore_case=False):
    """(ticket, whether the branch is known to be a ticket's). states is {ticket: recorded branch};
    folder, the name under .worktrees/ the worktree is filed in, or ""."""
    filed = next((t for t in states if folder and t.lower() == folder.lower()), "")
    if branch:
        owner = next((t for t, b in states.items() if b and same(b, branch, ignore_case)), "")
        if filed and same(states[filed], branch, ignore_case):  # slices of one feature share the branch
            return filed, True
        if owner or filed:
            return owner or filed, True
        key = re.search(pattern, branch)
        if key:
            return key[0], True
    return filed or folder, False


def python_pattern(pattern):
    """A ticket_pattern as grep -E reads it, for re: its classes are the difference."""
    for name, chars in (("upper", "A-Z"), ("lower", "a-z"), ("alpha", "A-Za-z"), ("digit", "0-9"), ("alnum", "A-Za-z0-9")):
        pattern = pattern.replace("[:%s:]" % name, chars)
    return pattern


def _some(paths):
    return ", ".join(paths[:3]) + (" and %d more" % (len(paths) - 3) if len(paths) > 3 else "")


def classify(f):
    """(class, [(code, text)]) of one row's facts. Every reason of the strongest class is
    given, not only the first: a yes to a doubtful row has to answer all of them."""
    use, doubt = [], []
    if f.get("here"):
        use.append(("session", "this session is in it"))
    if f.get("sessions"):
        use.append(("session", "open session: %s" % _some(f["sessions"])))
    if f.get("session_doubt"):
        use.append(("session-unknown", "cannot tell whether a session is open in it: %s" % f["session_doubt"]))
    if f.get("status_error"):
        use.append(("status-unknown", "cannot tell whether it has changes: %s" % f["status_error"]))
    if f.get("worktrees_inside"):
        use.append(("worktree-inside", "holds another worktree: %s" % _some(f["worktrees_inside"])))
    if f.get("changes"):
        use.append(("changes", "%d uncommitted or untracked" % f["changes"]))
    if f.get("orphans"):
        use.append(("orphans", "%d commits on no branch; create one to keep them" % f["orphans"]))
    if f.get("midway"):
        use.append(("midway", "%s halfway" % f["midway"]))
    if f.get("installing"):
        use.append(("installing", "an install is running"))
    if f.get("locked"):
        use.append(("locked", "locked"))
    if f.get("submodules"):
        use.append(("submodules", "has submodules"))
    if f.get("broken"):
        use.append(("broken", "git lost track of it and its folder is still there"))

    if f.get("error"):
        doubt.append(("error", "could not be read: %s" % f["error"]))
    if f.get("long_lived"):
        doubt.append(("long-lived", "%s is a long-lived branch" % f["branch"]))
    elif f.get("branch") and not f.get("is_ticket"):
        doubt.append(("no-ticket", "its branch is no ticket's"))
    if f.get("hidden"):
        doubt.append(("hidden", "git was told to ignore changes in %s" % _some([h[0] for h in f["hidden"]])))
    state, code, text = f["merge"]
    if state != "merged":
        doubt.append((code, text))
    if f.get("remote_extra"):
        n = f["remote_extra"]
        doubt.append(("remote-extra", "%s has commits that are not here" % f["remote"] if n < 0
                      else "%s has %d commits more" % (f["remote"], n)))
    if f.get("remote_unknown"):
        doubt.append(("remote-unknown", "%s did not answer: it may have commits that are not here" % f["remote"]))
    if f.get("targeted_by"):
        doubt.append(("targeted", "open PRs into it: %s" % _some(["#%s" % n for n in f["targeted_by"]])))
    if f.get("nested"):
        doubt.append(("nested", "another repository inside: %s" % _some(f["nested"])))
    if f.get("at_risk"):
        doubt.append(("at-risk", "not the same as in the main checkout: %s" % _some([r[0] for r in f["at_risk"]])))
    if use:
        return IN_USE, use
    return (DOUBTFUL, doubt) if doubt else (SAFE, [(code, text)])


def fate(f, everything=False):
    """(whether its remote branch goes, whether its local one does) with the worktree. Only a merged
    ticket's branch, unless the user also gave up the branch (everything). A long-lived one, or one
    in use in another checkout, never goes."""
    if not f.get("branch") or f.get("long_lived") or f.get("elsewhere"):
        return False, False
    if not everything and not (f["merge"][0] == "merged" and f.get("is_ticket")):
        return False, False
    held = f.get("remote_extra") or f.get("targeted_by") or f.get("targets_unknown")
    return bool(f.get("remote_tip")) and (everything or not held), bool(f.get("tip"))


def given_up(f):
    """What a doubtful row loses with its worktree and is nowhere else: each needs its own yes."""
    return [h[0] for h in f.get("hidden") or []] + [r[0] for r in f.get("at_risk") or []] + list(f.get("nested") or [])


def token(f, cls, reasons):
    """12 digits over what the row was judged on: a different one means it changed since. Codes
    and not texts, so the same answer from git or from the PR gives the same token."""
    seen = [cls, sorted({c for c, _ in reasons}), f.get("branch"), f.get("head"), f.get("tip"), f.get("remote_tip"),
            fate(f), f.get("lost"), f.get("hidden") or [], f.get("at_risk") or [], f.get("nested") or [], sorted(map(str, f.get("targeted_by") or []))]
    return hashlib.sha256(json.dumps(seen).encode()).hexdigest()[:12]
