"""The board's rules for wf tickets. Pure: ticket states and the facts git gave
in, a column and a card out. No file, git or clock here: wf-board.sh asks git,
wf-board.py reads the states, this decides.
"""


def branch_state(record):
    """One repo's facts about a ticket's branch -> merged, open, empty, gone or
    unknown. A branch is merged when it is an ancestor of the base and its tip
    is off the base's first-parent line: it came in through a merge. An
    ancestor on that line has no commits of its own (cut and never committed
    to, or left behind while the base moved on): empty, not merged."""
    exists = record.get("exists")
    if exists is False:
        return "gone"
    if exists is None or record.get("ancestor") is None:
        return "unknown"
    if not record["ancestor"]:
        return "open"
    return "empty" if record.get("first_parent") else "merged"


def merge_branch_facts(records):
    """What the git of every repo that lists a ticket says, together. A repo
    that is not a git repo cannot hold the branch and does not vote. Where the
    branch exists: open anywhere -> open; else unknown anywhere -> unknown; else
    merged somewhere -> merged; else empty. It is gone when every repo that
    votes lacks it. The repo that decides owns the ticket.
    -> {"repo", "exists": True/False/None, "merged": True/False/None}."""
    states = [(branch_state(r), r) for r in records if r.get("exists") is not None]
    have = [(s, r) for s, r in states if s != "gone"]
    if have:
        for want, merged in (("open", False), ("unknown", None), ("merged", True), ("empty", False)):
            hit = next((r for s, r in have if s == want), None)
            if hit is not None:
                return {"repo": hit["repo"], "exists": True, "merged": merged}
    voters = [r for s, r in states if s == "gone"]
    owner = (voters or records or [{"repo": ""}])[0]["repo"]
    return {"repo": owner, "exists": False if voters else None, "merged": None}


def ticket_finished(state, git):
    """(finished, unknown): Done when the tracker says merged or deployed, at
    retro, when its branch is gone, or merged into the base. unknown: a branch
    is recorded and git could not tell; the ticket stays where it is."""
    tr = state.get("tracker") or {}
    if not isinstance(tr, dict):
        tr = {}
    if tr.get("merged") or tr.get("deployed") or state.get("stage") == "retro":
        return True, False
    if not state.get("branch"):
        return False, False
    if git.get("exists") is False:
        return True, False
    if git.get("exists") is None or git.get("merged") is None:
        return False, True
    return bool(git["merged"]), False


def attach_tickets(tickets, first, warnings):
    """Each ticket goes onto the item with its id, else onto a card of its own,
    returned. A second ticket with an id already holding one is a duplicate: a
    warning, and a card of its own tagged as such."""
    cards = []
    for t in tickets:
        st = t.get("state") or {}
        finished, unknown = ticket_finished(st, t.get("git") or {})
        if unknown:
            warnings.append({"kind": "git_unknown", "repo": t["repo"], "ticket": t["id"]})
        info = {"stage": st.get("stage", ""), "branch": st.get("branch", ""),
                "updated": st.get("updated_at") or st.get("started_at") or "", "finished": finished,
                "src": t.get("src", "")}
        host = first.get(t["id"])
        if host is not None and not host.get("ticket"):
            host["ticket"] = info
            continue
        card = {"id": t["id"], "title": t.get("title") or st.get("branch") or t["id"],
                "col": "done" if finished else "doing", "missing": [], "bad_status": "",
                "horizon": "", "lane": "", "needs_user": False, "needs_text": "", "deps": [],
                "outside": [], "repos": [t["repo"]],
                "closed": (info["updated"] or "")[:10] if finished else "",
                "extra": {}, "note": "", "format": "ticket", "src": t.get("src", ""),
                "blocks": [], "block_notes": [], "ticket": info}
        if host is not None:
            warnings.append({"kind": "duplicate", "id": t["id"],
                             "sources": [host["ticket"].get("src") or host["src"], card["src"]]})
            host["dup"] = card["dup"] = True
        else:
            first[t["id"]] = card
        cards.append(card)
    return cards
