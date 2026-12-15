"""The board's rules. Pure: parsed backlogs, ticket states and the scope in, the
board model out. No file, git or clock here: wf-board.py reads, this decides.

Columns: classify, decide, ready, blocked, doing, parked, done.
"""
import re

from wf_board_parse import NONE_WORDS
from wf_board_scope import board_language, lanes_of
from wf_board_tickets import attach_tickets

STATUS = {"to decide": "decide", "ready": "ready", "blocked": "blocked",
          "in progress": "doing", "parked": "parked", "done": "done"}
OPEN_COLS = ("classify", "decide", "ready", "blocked", "doing", "parked")
HORIZONS = ("now", "next", "later")


def norm_status(value):
    return re.sub(r"[\s_-]+", " ", (value or "").strip().lower())


def clean_title(line, ticket):
    """A ticket's title from its first heading, without the stage's prefix."""
    t = re.sub(r"^#+\s*", "", line or "").strip()
    t = re.sub(r"^(Refinement|Quick|Implementation plan)\s*(?:—|–|-)\s*", "", t, flags=re.I)
    t = re.sub(r"^%s\s*(?:—|–|-|:)\s*" % re.escape(ticket), "", t)
    return t


def blocking(dep):
    """A dependency that holds its item back: neither soft nor settled."""
    return not dep["soft"] and not dep["settled"]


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
             ("status", "horizon", "lane", "depends on", "needs you", "needs", "repos", "closed")}
    return {
        "col": col, "missing": missing, "bad_status": fl.get("status") if status and not STATUS.get(status) else "",
        "horizon": horizon, "lane": (fl.get("lane") or f.get("lane") or "").strip().lower(),
        "needs_user": need.lower() not in NONE_WORDS, "needs_text": need if need.lower() not in NONE_WORDS else "",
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


def items_of(files):
    """Every entry and Done-table row of the parsed files, as board items."""
    items = []
    for f in files:
        p = f.get("parsed")
        if not p:
            continue
        for e in p["entries"]:
            base = _common_item(e, f) if e["format"] == "common" else _check_item(e, f)
            items.append(dict(base, id=e["id"], title=e["title"], note=e.get("note", ""),
                              format=e["format"], src="%s:%d" % (f["path"], e["line"]),
                              blocks=e.get("blocks", []), block_notes=e.get("block_notes", [])))
        for row in p["done_rows"]:
            items.append({"id": row["id"], "title": row["title"], "col": "done", "missing": [],
                          "bad_status": "", "horizon": "", "lane": (f.get("lane") or "").lower(),
                          "needs_user": False, "needs_text": "", "deps": [], "outside": [],
                          "repos": [f["owner"]], "closed": row["closed"], "extra": {}, "note": "",
                          "format": "table", "src": "%s:%d" % (f["path"], row["line"]),
                          "blocks": [], "block_notes": []})
    return items


def find_duplicates(items, warnings):
    """id -> its first item, the graph's node. Every copy is tagged, and named in a warning."""
    first, dups = {}, {}
    for it in items:
        if it["id"] in first:
            dups.setdefault(it["id"], [first[it["id"]]["src"]]).append(it["src"])
            it["dup"] = first[it["id"]]["dup"] = True
        else:
            first[it["id"]] = it
    for i, srcs in dups.items():
        warnings.append({"kind": "duplicate", "id": i, "sources": srcs})
    return first


def resolve_deps(items, first, warnings):
    """Reverse edges ("X bloquea Y": Y waits on X), then one dependency per id:
    hard wins over soft, settled over open."""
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


def place(items, first, warnings):
    """Each dependency's state, what each item waits on, and the column of a
    checkbox [ ] item: Blocked while it waits, else Ready (guides/backlog.md)."""
    open_ids = {i for i, it in first.items() if it["col"] != "done"}
    for it in items:
        for d in it["deps"]:
            d["state"] = "missing" if d["id"] not in first else ("open" if d["id"] in open_ids else "closed")
        it["waits"] = [d["id"] for d in it["deps"] if blocking(d) and d["state"] == "open"]
        it["not_found"] = [d["id"] for d in it["deps"] if d["state"] == "missing" and not d["settled"]]
        if it["col"] == "open":
            it["col"] = "blocked" if (it["waits"] or it["outside"]) else "ready"
        for i in it["not_found"]:
            warnings.append({"kind": "not_found", "id": it["id"], "dep": i})
    return open_ids


def find_cycles(first, open_ids, warnings):
    """Cycles over the open items' blocking edges: each member flagged, one warning per cycle."""
    edges = {i: [d["id"] for d in first[i]["deps"] if blocking(d) and d["id"] in open_ids]
             for i in open_ids}
    for comp in _sccs(sorted(open_ids), edges):
        if len(comp) > 1 or comp[0] in edges.get(comp[0], []):
            for i in comp:
                first[i]["cycle"] = True
            warnings.append({"kind": "cycle", "ids": sorted(comp)})


def unblocks(items, first, open_ids):
    """What closing each open item frees, transitively, over open items and blocking edges."""
    dependents = {}
    for i, it in first.items():
        for d in it["deps"]:
            if blocking(d) and d["id"] in first:
                dependents.setdefault(d["id"], []).append(i)
    for it in items:
        seen, todo = set(), [it["id"]]
        while todo:
            for n in dependents.get(todo.pop(), []):
                if n not in seen and n in open_ids and n != it["id"]:
                    seen.add(n)
                    todo.append(n)
        it["unblocks"] = sorted(seen) if it["col"] != "done" else []


def counts_of(items):
    counts = {c: sum(1 for it in items if it["col"] == c) for c in OPEN_COLS + ("done",)}
    counts["open"] = sum(counts[c] for c in OPEN_COLS)
    counts["needs_user"] = sum(1 for it in items if it["needs_user"] and it["col"] != "done")
    return counts


def build_model(scope, files, tickets):
    """scope: root, project, generated_at, global_language, repos, lanes, warnings.
    files: owner_files() records, each with "parsed" (parse_backlog).
    tickets: {repo, id, state, title, src, git: merge_branch_facts()}."""
    warnings = list(scope.get("warnings", []))
    items = items_of(files)
    first = find_duplicates(items, warnings)
    for it in items:
        if it["bad_status"]:
            warnings.append({"kind": "bad_status", "id": it["id"], "value": it["bad_status"]})
    resolve_deps(items, first, warnings)
    items += attach_tickets(tickets, first, warnings)
    for it in items:
        it.setdefault("dup", False)
        it.setdefault("ticket", None)
        it.setdefault("cycle", False)
    open_ids = place(items, first, warnings)
    find_cycles(first, open_ids, warnings)
    unblocks(items, first, open_ids)
    lanes, lw = lanes_of(scope.get("lanes"), items)
    warnings.extend(lw)
    done = sorted([it for it in items if it["col"] == "done"], key=lambda it: it["closed"] or "",
                  reverse=True)
    items = [it for it in items if it["col"] != "done"] + done
    for it in items:
        for k in ("blocks", "bad_status"):
            it.pop(k, None)
    return {
        "generated_at": scope.get("generated_at", ""),
        "language": board_language(scope.get("global_language"),
                                   [r.get("language") for r in scope.get("repos", [])]),
        "project": scope.get("project", ""), "root": scope.get("root", ""),
        "repos": [r["key"] for r in scope.get("repos", [])],
        "lanes": lanes, "items": items, "counts": counts_of(items), "warnings": warnings,
    }
