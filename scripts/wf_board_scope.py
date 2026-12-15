"""The board's scope rules. Pure: which repos the board holds and their keys,
which repo owns each backlog file, the board's language and its lanes. No file,
git or clock here: wf-board.sh collects, wf-board.py reads, this decides.
"""
import os
import re

LABEL_RANK = {"registry": 0, "workspace_key": 1, "related": 2, "dir": 3}


def assign_repos(repos, root):
    """Each repo found (possibly several times) -> one key, by label precedence:
    registry key, the repo's workspace.key, related_projects name, dir name.
    The root of a workspace with a registry is "workspace"."""
    by_real, order = {}, []
    for r in repos:
        cur = by_real.get(r["real"])
        if cur is None:
            cur = by_real[r["real"]] = dict(r, hints=[])
            order.append(r["real"])
        cur["hints"].extend(r.get("hints", []))
        cur["has_registry"] = cur.get("has_registry") or r.get("has_registry")
        cur["language"] = cur.get("language") or r.get("language") or ""
    out, used = [], set()
    for real in order:
        r = by_real[real]
        hints = sorted(r["hints"], key=lambda h: LABEL_RANK.get(h["source"], 9))
        key = hints[0]["value"] if hints else os.path.basename(real)
        if real == root and r.get("has_registry"):
            key = "workspace"
        base, n = key, 2
        while key in used:
            key, n = "%s-%d" % (base, n), n + 1
        used.add(key)
        out.append(dict(r, key=key))
    return out


def owner_files(files, repos, root):
    """One record per real file, with the repo that owns it. A file listed by a
    config wins over the same file found by convention; in a workspace,
    docs/backlog/<key>.md belongs to the repo with that key."""
    keys = {r["key"] for r in repos}
    key_of = {r["real"]: r["key"] for r in repos}
    rank = {"config": 0, "tech_debt_log": 1, "convention": 2}
    chosen = {}
    for f in sorted(files, key=lambda f: rank.get(f["source"], 3)):
        ident = f.get("fid") or f["real"]
        if ident in chosen:
            continue
        owner = key_of.get(f["found_in"], "")
        m = re.match(r"^%s/docs/backlog/([^/]+)\.md$" % re.escape(root), f["real"])
        if m and m.group(1) in keys:
            owner = m.group(1)
        chosen[ident] = dict(f, owner=owner)
    return list(chosen.values())


def primary_language(tag):
    """The lowercase primary subtag of a language tag: es-AR -> es; '' when there is none."""
    if not isinstance(tag, str):
        return ""
    return re.split(r"[-_]", tag.strip().lower(), maxsplit=1)[0]


def board_language(global_lang, repo_langs):
    """One language per board: the global setting, else most repos', else en.
    A tag like es-AR or ES_ar counts as its primary subtag, es."""
    global_lang = primary_language(global_lang)
    if global_lang:
        return global_lang
    counts = {}
    for l in map(primary_language, repo_langs):
        if l:
            counts[l] = counts.get(l, 0) + 1
    if not counts:
        return "en"
    best = max(counts.values())
    top = [l for l, c in counts.items() if c == best]
    return top[0] if len(top) == 1 else "en"


def lanes_of(config_lanes, items):
    """Configured lanes in order with clamped integer shares, then any other
    lane the items use. Colour classes go by position, never by lane name."""
    lanes, warn = [], []
    for k, v in (config_lanes or {}).items():
        try:
            share = max(0, min(100, int(round(float(v)))))
        except (TypeError, ValueError):
            share = None
        lanes.append({"key": str(k).strip().lower(), "share": share})   # items' lanes are lowercase
    shares = [l["share"] for l in lanes if l["share"] is not None]
    if shares and sum(shares) != 100:
        warn.append({"kind": "lanes_sum", "sum": sum(shares)})
    known = {l["key"] for l in lanes}
    for it in items:
        if it["lane"] and it["lane"] not in known:
            known.add(it["lane"])
            lanes.append({"key": it["lane"], "share": None})
    for i, l in enumerate(lanes):
        l["cls"] = i if i < 6 else None
    return lanes, warn
