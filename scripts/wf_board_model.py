"""The board's rules. Pure: parsed backlogs, ticket states and the scope in, the
board model out. No file, git or clock here: wf-board.py reads, this decides.

Columns: classify, decide, ready, blocked, doing, parked, done.
"""
import re

from wf_board_scope import board_language, lanes_of

STATUS = {"to decide": "decide", "ready": "ready", "blocked": "blocked",
          "in progress": "doing", "parked": "parked", "done": "done"}
OPEN_COLS = ("classify", "decide", "ready", "blocked", "doing", "parked")
HORIZONS = ("now", "next", "later")
NO_NEED = {"", "—", "–", "-", "no", "none", "n/a"}


def norm_status(value):
    return re.sub(r"[\s_-]+", " ", (value or "").strip().lower())


def clean_title(line, ticket):
    """A ticket's title from its first heading, without the stage's prefix."""
    t = re.sub(r"^#+\s*", "", line or "").strip()
    t = re.sub(r"^(Refinement|Quick|Implementation plan)\s*(?:—|–|-)\s*", "", t, flags=re.I)
    t = re.sub(r"^%s\s*(?:—|–|-|:)\s*" % re.escape(ticket), "", t)
    return t


PLANNING = ("", "refine", "analyze", "review-plan")


def blocking(dep):
    """A dependency that holds its item back: neither soft nor settled."""
    return not dep["soft"] and not dep["settled"]


def merge_branch_facts(records):
    """What the git of every repo that lists a ticket says, together. A repo
    that is not a git repo (exists None) cannot hold the branch and does not
    vote. The branch exists if any repo has it, and the first of those that can
    tell whether it is merged decides; it is gone when every repo that votes
    lacks it. The repo that decides owns the ticket. Facts: True, False, None."""
    have = [r for r in records if r.get("exists") is True]
    if have:
        r = next((r for r in have if r.get("ancestor") is not None), have[0])
        return {"repo": r["repo"], "exists": True, "ancestor": r.get("ancestor"),
                "tip_is_base": r.get("tip_is_base")}
    voters = [r for r in records if r.get("exists") is False]
    owner = (voters or records or [{"repo": ""}])[0]["repo"]
    return {"repo": owner, "exists": False if voters else None,
            "ancestor": None, "tip_is_base": None}


def ticket_finished(state, git):
    """(finished, unknown): Done when the tracker says merged or deployed, at
    retro, when its branch is gone, or merged into the base. A branch with no
    commits of its own is an ancestor of the base too: so a ticket still
    planning is never merged, and one in implement not while its tip is the
    base's. unknown: a branch is recorded and git could not tell."""
    tr = state.get("tracker") or {}
    if not isinstance(tr, dict):
        tr = {}
    stage = state.get("stage") or ""
    if tr.get("merged") or tr.get("deployed") or stage == "retro":
        return True, False
    if not state.get("branch"):
        return False, False
    if git.get("exists") is False:
        return True, False
    if git.get("exists") is None or git.get("ancestor") is None:
        return False, True
    if stage in PLANNING or (stage == "implement" and git.get("tip_is_base")):
        return False, False
    return bool(git["ancestor"]), False


def _common_item(e, f):
    fl = e.get("fields", {})
    status = norm_status(fl.get("status"))
    col = STATUS.get(status)
    missing = []
    if e["in_done"]:
        col = "done"
    elif not status:
        missing.append("status")
    elif not col:
        missing.append("status")
    horizon = (fl.get("horizon") or "").strip().lower()
    if horizon not in HORIZONS:
        if col in ("decide", "ready", "blocked", "doing") or (not col and not e["in_done"]):
            missing.append("horizon")
        horizon = ""
    if missing and col != "done":
        col = "classify"
    need = (fl.get("needs you") or fl.get("needs") or "").strip()
    deps, outside = list(e.get("deps", [])), list(e.get("outside", []))
    repos = [r.strip() for r in re.split(r"[,·]", fl.get("repos", "")) if r.strip()]
    extra = {k: v for k, v in fl.items() if k not in
             ("status", "horizon", "lane", "depends on", "needs you", "needs", "repos")}
    return {
        "col": col, "missing": missing, "bad_status": fl.get("status") if status and not STATUS.get(status) else "",
        "horizon": horizon, "lane": (fl.get("lane") or f.get("lane") or "").strip().lower(),
        "needs_user": need.lower() not in NO_NEED, "needs_text": need if need.lower() not in NO_NEED else "",
        "deps": deps, "outside": outside, "repos": repos or [f["owner"]],
        "closed": fl.get("closed", ""), "extra": extra,
    }


def _check_item(e, f):
    col = {"doing": "doing", "done": "done"}.get(e["check"], "open")
    return {
        "col": col, "missing": [], "bad_status": "", "horizon": "", "lane": (f.get("lane") or "").lower(),
        "needs_user": e["needs_user"], "needs_text": "", "deps": list(e["deps"]),
        "outside": list(e["outside"]), "repos": [f["owner"]], "closed": "", "extra": {},
    }


def _sccs(nodes, edges):
    """Strongly connected components, iteratively (Tarjan): cycles never loop."""
    index, low, on, stack, out, counter = {}, {}, set(), [], [], [0]
    for start in nodes:
        if start in index:
            continue
        work = [(start, iter(edges.get(start, ())))]
        index[start] = low[start] = counter[0]; counter[0] += 1
        stack.append(start); on.add(start)
        while work:
            v, it = work[-1]
            nxt = next(it, None)
            if nxt is not None:
                if nxt not in index:
                    index[nxt] = low[nxt] = counter[0]; counter[0] += 1
                    stack.append(nxt); on.add(nxt)
                    work.append((nxt, iter(edges.get(nxt, ()))))
                elif nxt in on:
                    low[v] = min(low[v], index[nxt])
                continue
            work.pop()
            if work:
                low[work[-1][0]] = min(low[work[-1][0]], low[v])
            if low[v] == index[v]:
                comp = []
                while True:
                    w = stack.pop(); on.discard(w); comp.append(w)
                    if w == v:
                        break
                out.append(comp)
    return out


def build_model(scope, files, tickets):
    """scope: root, project, generated_at, global_language, repos, lanes.
    files: owner_files() records, each with "parsed" (parse_backlog) or "error".
    tickets: {repo, id, state, title, src, git: merge_branch_facts()}."""
    warnings = list(scope.get("warnings", []))
    items, first = [], {}
    for f in files:
        p = f.get("parsed")
        if not p:
            continue
        for e in p["entries"]:
            fl = e.get("fields", {})
            if e["format"] == "common":
                base = _common_item(e, f)
            else:
                base = _check_item(e, f)
            it = dict(base, id=e["id"], title=e["title"], note=e.get("note", ""),
                      format=e["format"], src="%s:%d" % (f["path"], e["line"]),
                      blocks=e.get("blocks", []), block_notes=e.get("block_notes", []))
            items.append(it)
        for row in p["done_rows"]:
            items.append({"id": row["id"], "title": row["title"], "col": "done", "missing": [],
                          "bad_status": "", "horizon": "", "lane": (f.get("lane") or "").lower(),
                          "needs_user": False, "needs_text": "", "deps": [], "outside": [],
                          "repos": [f["owner"]], "closed": row["closed"], "extra": {}, "note": "",
                          "format": "table", "src": "%s:%d" % (f["path"], row["line"]),
                          "blocks": [], "block_notes": []})

    # Duplicates: the first is the graph node; every copy is tagged.
    dups = {}
    for it in items:
        if it["id"] in first:
            dups.setdefault(it["id"], [first[it["id"]]["src"]]).append(it["src"])
            it["dup"] = True
            first[it["id"]]["dup"] = True
        else:
            first[it["id"]] = it
    for i, srcs in dups.items():
        warnings.append({"kind": "duplicate", "id": i, "sources": srcs})
    for it in items:
        if it["bad_status"]:
            warnings.append({"kind": "bad_status", "id": it["id"], "value": it["bad_status"]})

    # Reverse edges: "X bloquea Y" means Y waits on X. Hard wins over soft.
    for it in items:
        for b in it["blocks"]:
            tgt = first.get(b["id"])
            if tgt is None:
                warnings.append({"kind": "not_found", "id": it["id"], "dep": b["id"]})
                continue
            tgt["deps"].append({"id": it["id"], "soft": b["soft"], "settled": False})
    for it in items:
        merged = {}
        for d in it["deps"]:
            cur = merged.get(d["id"])
            if cur is None:
                merged[d["id"]] = dict(d)
            else:
                cur["soft"] = cur["soft"] and d["soft"]
                cur["settled"] = cur["settled"] or d["settled"]
        it["deps"] = list(merged.values())

    # Tickets: attach to the item with the same id, else a card of their own.
    for t in tickets:
        st = t.get("state") or {}
        finished, unknown = ticket_finished(st, t.get("git") or {})
        if unknown:
            warnings.append({"kind": "git_unknown", "repo": t["repo"], "ticket": t["id"]})
        info = {"stage": st.get("stage", ""), "branch": st.get("branch", ""),
                "updated": st.get("updated_at") or st.get("started_at") or "", "finished": finished}
        host = first.get(t["id"])
        if host is not None:
            host["ticket"] = info
            continue
        it = {"id": t["id"], "title": t.get("title") or st.get("branch") or t["id"],
              "col": "done" if finished else "doing", "missing": [], "bad_status": "",
              "horizon": "", "lane": "", "needs_user": False, "needs_text": "", "deps": [],
              "outside": [], "repos": [t["repo"]], "closed": (info["updated"] or "")[:10] if finished else "",
              "extra": {}, "note": "", "format": "ticket", "src": t.get("src", ""),
              "blocks": [], "block_notes": [], "ticket": info}
        items.append(it)
        first[t["id"]] = it

    open_ids = {i for i, it in first.items() if it["col"] != "done"}
    for it in items:
        it.setdefault("dup", False)
        it.setdefault("ticket", None)
        for d in it["deps"]:
            d["state"] = "missing" if d["id"] not in first else ("open" if d["id"] in open_ids else "closed")
        it["waits"] = [d["id"] for d in it["deps"] if blocking(d) and d["state"] == "open"]
        it["not_found"] = [d["id"] for d in it["deps"] if d["state"] == "missing" and not d["settled"]]
        if it["col"] == "open":     # checkbox [ ]: its own rule, guides/backlog.md
            it["col"] = "blocked" if (it["waits"] or it["outside"]) else "ready"
        for i in it["not_found"]:
            warnings.append({"kind": "not_found", "id": it["id"], "dep": i})

    # Cycles and transitive unblocks, over the open graph.
    edges = {i: [d["id"] for d in first[i]["deps"] if blocking(d) and d["id"] in open_ids]
             for i in open_ids}
    for comp in _sccs(sorted(open_ids), edges):
        if len(comp) > 1 or comp[0] in edges.get(comp[0], []):
            for i in comp:
                first[i]["cycle"] = True
            warnings.append({"kind": "cycle", "ids": sorted(comp)})
    dependents = {}
    for i, it in first.items():
        for d in it["deps"]:
            if blocking(d) and d["id"] in first:
                dependents.setdefault(d["id"], []).append(i)
    for it in items:
        it.setdefault("cycle", False)
        seen, todo = set(), [it["id"]]
        while todo:
            for n in dependents.get(todo.pop(), []):
                if n not in seen and n in open_ids and n != it["id"]:
                    seen.add(n); todo.append(n)
        it["unblocks"] = sorted(seen) if it["col"] != "done" else []

    lanes, lw = lanes_of(scope.get("lanes"), items)
    warnings.extend(lw)
    done = sorted([it for it in items if it["col"] == "done"], key=lambda it: it["closed"] or "",
                  reverse=True)
    rest = [it for it in items if it["col"] != "done"]
    items = rest + done
    counts = {c: sum(1 for it in items if it["col"] == c) for c in OPEN_COLS + ("done",)}
    counts["open"] = sum(counts[c] for c in OPEN_COLS)
    counts["needs_user"] = sum(1 for it in rest if it["needs_user"])
    for it in items:
        for k in ("blocks", "bad_status"):
            it.pop(k, None)
    return {
        "generated_at": scope.get("generated_at", ""),
        "language": board_language(scope.get("global_language"),
                                   [r.get("language") for r in scope.get("repos", [])]),
        "project": scope.get("project", ""), "root": scope.get("root", ""),
        "repos": [r["key"] for r in scope.get("repos", [])],
        "lanes": lanes, "items": items, "counts": counts, "warnings": warnings,
    }
