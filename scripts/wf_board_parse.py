"""Backlog markdown -> entries. Pure: text in, dicts out; no file, no clock.

The two formats are specified in guides/backlog.md: the common format
(`### ID — title` plus `**Key:** value` field lines) and the checkbox format of
lab-notebook backlogs (`- [ ] **ID** ... ⛓ depende de: … · bloquea: …`).
Python 3.9: no `match`, no `X | None` at runtime.
"""
import re

ID = r"[A-Za-z][A-Za-z0-9]*-[0-9]+[A-Za-z0-9]*"
ID_AT_START = re.compile(r"^(%s)\b" % ID)
HEADING = re.compile(r"^###\s+(%s)\s+(?:—|–|-)\s+(.+?)\s*$" % ID)
SECTION = re.compile(r"^##\s+(.*?)\s*$")
DONE_SECTION = re.compile(r"^(done|closed|cerrad[oa]s?|hechos?|terminad[oa]s?)\b", re.I)
FIELD_LINE = re.compile(r"^\s*(?:-\s+)?\*\*[^*]+:\*\*")
FIELD = re.compile(r"\*\*([^*]+?):\*\*\s*(.*)")
CHECKBOX = re.compile(r"^- \[([ ~xX])\]\s+(.*)$")
BOLD_ID = re.compile(r"\*\*(%s)\*\*" % ID)
DATE = re.compile(r"\b(\d{4}-\d{2}-\d{2})\b")
FENCE = re.compile(r"^\s*(```|~~~)")
SOFT = re.compile(r"\((?:blanda|soft)\)", re.I)
NONE_WORDS = {"", "—", "–", "-", "none", "no", "nothing", "ninguna", "ninguno", "nada", "n/a"}


def strip_md(text):
    """Markdown emphasis and links removed, whitespace collapsed."""
    text = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", text)
    text = text.replace("**", "").replace("`", "")
    text = re.sub(r"(?<!\w)_([^_]+)_(?!\w)", r"\1", text)
    return re.sub(r"\s+", " ", text).strip()


def split_top(text, seps):
    """Split on any separator in `seps`, but never inside parentheses."""
    parts, depth, cur, i = [], 0, "", 0
    while i < len(text):
        ch = text[i]
        if ch == "(":
            depth += 1
        elif ch == ")" and depth:
            depth -= 1
        hit = next((s for s in seps if depth == 0 and text.startswith(s, i)), None)
        if hit:
            parts.append(cur)
            cur, i = "", i + len(hit)
            continue
        cur += ch
        i += 1
    parts.append(cur)
    return parts


def split_deps(text):
    """A dependency list -> [{"id", "soft", "settled"}] and outside-wait texts.

    `(blanda)`/`(soft)` before the list makes every id soft; after an id, that
    id. `✓`/`✗` after an id means settled (closed GO / NO-GO). Commas inside
    parentheses do not split. Text that is not an id is an outside wait.
    """
    deps, outside = [], []
    text = strip_md(text)
    all_soft = False
    lead = re.match(r"^\s*\((?:blanda|soft)\)\s*", text, re.I)
    if lead:
        all_soft, text = True, text[lead.end():]
    for part in split_top(text, [",", " · ", "·"]):
        part = part.strip()
        if part.lower() in NONE_WORDS:
            continue
        lead = re.match(r"^\((?:blanda|soft)\)\s*", part, re.I)
        soft = all_soft or bool(lead)
        if lead:
            part = part[lead.end():].strip()
        m = ID_AT_START.match(part)
        if not m:
            outside.append(part)
            continue
        rest = part[m.end():]
        head = re.split(r"\(", rest, maxsplit=1)[0]
        deps.append({
            "id": m.group(1),
            "soft": soft or bool(SOFT.search(rest)),
            "settled": "✓" in head or "✗" in head,
        })
    return deps, outside


def parse_chain(text):
    """`⛓ depende de: A · bloquea: B` -> (deps, outside, blocks, block_notes)."""
    m = re.search(r"⛓\s*(?:depende de|depends on)\s*:\s*(.*)", text, re.I)
    if not m:
        return [], [], [], []
    body = m.group(1)
    b = re.search(r"·\s*(?:bloquea|blocks)\s*:\s*(.*)$", body, re.I)
    dep_text, block_text = (body[:b.start()], b.group(1)) if b else (body, "")
    deps, outside = split_deps(dep_text)
    blocks, notes = split_deps(block_text)
    return deps, outside, blocks, notes


def parse_fields(lines):
    """Field lines -> {lowercase key: value}."""
    fields = {}
    for line in lines:
        line = re.sub(r"^\s*-\s+", "", line)
        for pair in split_top(line, [" · "]):
            m = FIELD.search(pair.strip())
            if m:
                fields[m.group(1).strip().lower()] = m.group(2).strip()
    return fields


def note_of(body):
    """The first paragraph of an entry's body, as plain text."""
    para = []
    for line in body:
        if not line.strip():
            if para:
                break
            continue
        if line.lstrip().startswith("#"):
            break
        para.append(line.strip())
    return strip_md(" ".join(para))[:600]


def _table_row(line):
    cells = [c.strip() for c in line.strip().strip("|").split("|")]
    if not cells or re.match(r"^[\s:|-]*$", line.strip().strip("|")):
        return None
    m = ID_AT_START.match(strip_md(cells[0]))
    if not m:
        return None
    title = re.sub(r"^\s*(?:—|–|-)\s*", "", strip_md(cells[0])[m.end():])
    date = next((d.group(1) for c in cells[1:] for d in [DATE.search(c)] if d), "")
    return {"id": m.group(1), "title": title, "closed": date}


def _checkbox_item(mark, lines, line_no, in_done):
    text = " ".join(l.strip() for l in lines)
    m = BOLD_ID.search(text)
    head = text[m.end():]
    head = re.sub(r"^\s*`[a-z]{1,8}`\s*", "", head)    # the kind tag: `gt`, `exp`
    title = strip_md(head.split("⛓")[0].replace("🧑", ""))
    title = re.split(r"(?<=[.;])\s+(?=[A-Z0-9¿*])", title, maxsplit=1)[0]   # first sentence
    deps, outside, blocks, block_notes = parse_chain(text)
    state = {" ": "open", "~": "doing", "x": "done", "X": "done"}[mark]
    return {
        "format": "checkbox",
        "id": m.group(1),
        "title": title[:140] + ("…" if len(title) > 140 else ""),
        "line": line_no,
        "check": "done" if in_done else state,
        "needs_user": "🧑" in text,
        "deps": deps,
        "outside": outside,
        "blocks": blocks,
        "block_notes": block_notes,
        "note": strip_md(text.split("⛓")[0])[:600],
        "fields": {},
        "in_done": in_done,
    }


def parse_backlog(text):
    """Markdown text -> {"entries": [...], "done_rows": [...], "known": bool}.

    `known` is False when the file has content but no entry in either format,
    so the caller can warn instead of showing an empty board silently.
    """
    lines = text.splitlines()
    entries, done_rows = [], []
    in_fence = in_comment = in_done = False
    cur = None          # the open common-format entry: (dict, body lines)
    box = None          # the open checkbox item: (mark, lines, line_no, in_done)

    def close_entry():
        nonlocal cur
        if cur:
            e, body = cur
            i = 0
            while i < len(body) and not body[i].strip() and i < 1:
                i += 1
            flines = []
            while i < len(body) and FIELD_LINE.match(body[i]):
                flines.append(body[i])
                i += 1
            e["fields"] = parse_fields(flines)
            e["deps"], e["outside"] = split_deps(e["fields"].get("depends on", ""))
            e["note"] = note_of(body[i:])
            entries.append(e)
            cur = None

    def close_box():
        nonlocal box
        if box:
            entries.append(_checkbox_item(*box))
            box = None

    for n, line in enumerate(lines, 1):
        if in_comment:
            in_comment = "-->" not in line
            continue
        if not in_fence and line.lstrip().startswith("<!--"):
            in_comment = "-->" not in line
            continue
        if FENCE.match(line):
            in_fence = not in_fence
            close_box()
            if cur:
                cur[1].append(line)
            continue
        if in_fence:
            if cur:
                cur[1].append(line)
            continue
        if box and (line.startswith("  ") and line.strip()):
            box[1].append(line)
            continue
        close_box()
        sec = SECTION.match(line)
        if sec and not line.startswith("###"):
            close_entry()
            in_done = bool(DONE_SECTION.match(sec.group(1)))
            continue
        head = HEADING.match(line)
        if head:
            close_entry()
            cur = ({"format": "common", "id": head.group(1), "title": strip_md(head.group(2)),
                    "line": n, "in_done": in_done}, [])
            continue
        if line.startswith("### "):
            close_entry()
            continue
        cb = CHECKBOX.match(line)
        is_box = bool(cb and BOLD_ID.search(cb.group(2)))
        if cur and in_done and (is_box or line.lstrip().startswith("|")):
            close_entry()       # under Done, a table row or a checkbox item is not an entry's body
        if cur:
            cur[1].append(line)
            continue
        if is_box:
            box = (cb.group(1), [cb.group(2)], n, in_done)
            continue
        if in_done and line.lstrip().startswith("|"):
            row = _table_row(line)
            if row:
                row["line"] = n
                done_rows.append(row)
    close_box()
    close_entry()
    known = bool(entries or done_rows) or not _looks_like_items(lines)
    return {"entries": entries, "done_rows": done_rows, "known": known}


def _looks_like_items(lines):
    """True when the file holds headings, list items or table rows outside the
    Done section that no format took: items written some other way. Prose, the
    page title and a commented example (an empty backlog) are not items."""
    in_comment = in_fence = in_done = False
    for line in lines:
        s = line.strip()
        if in_comment:
            in_comment = "-->" not in s
            continue
        if not in_fence and s.startswith("<!--"):
            in_comment = "-->" not in s
            continue
        if FENCE.match(line):
            in_fence = not in_fence
            continue
        sec = SECTION.match(line)
        if sec and not line.startswith("###"):
            in_done = bool(DONE_SECTION.match(sec.group(1)))
            continue
        if in_fence or in_done:
            continue
        if line.startswith("### ") or re.match(r"^\s*[-*] ", line) or s.startswith("|"):
            return True
    return False
