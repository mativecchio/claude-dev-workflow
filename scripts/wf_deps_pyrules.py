"""Pure rules of /wf-deps for Python: what requirements files, pyproject.toml and the
lock files say. By hand and not with tomllib, which needs Python 3.11."""
import re

PRIVATE = re.compile(
    r"""^\s*(?:-i|--(?:extra-)?index-url|--find-links|-f)[\s=]+(?!https://pypi\.org/)\S
      | ^\s*["']?(?:global\.)?(?:extra-)?index-url["']?\s*=\s*(?!["'\s]*https://pypi\.org/)\S
      | ^\[\[(?:tool\.uv\.)?index\]\] | ^\[\[tool\.poetry\.source\]\]
      | source\s*=\s*\{\s*registry\s*=\s*"(?!https://pypi\.org/)""", re.M | re.X)


def normal_name(name):
    return re.sub(r"[-_.]+", "-", name).lower()


def requirement(line):
    """(name, pinned version or None) of a requirement, or None for an option, a path or a
    comment. The version is "" when it comes from a URL or a folder, not from an index."""
    line = re.split(r"\s#|;|\s--?\w|\s*\\$", line.strip())[0].strip()
    m = re.match(r"^([A-Za-z0-9][A-Za-z0-9._-]*)\s*(?:\[[^\]]*\])?\s*((?:[(<>=!~@].*)?)$", line)
    if not m:
        return None
    if m.group(2).startswith("@"):
        return normal_name(m.group(1)), ""
    pin = re.match(r"^={2,3}\s*([^\s,*]+)$", m.group(2).strip("() "))
    return normal_name(m.group(1)), (pin.group(1) if pin else None)


def requirement_lines(text):
    return re.sub(r"\\\r?\n", " ", text).splitlines()


def includes(text):
    """(kind, file) of each `-r` and `-c` line."""
    return [("c" if k.lstrip("-").startswith("c") else "r", f) for k, f in
            re.findall(r"^\s*(-r|-c|--requirement|--constraint)[\s=]*(\S+)", text, re.M)]


def locked_versions(text):
    """name → version of a uv.lock or poetry.lock."""
    return {normal_name(n): v for n, v in
            re.findall(r'^\[\[package\]\]\s*\nname = "([^"]+)"\s*\nversion = "([^"]+)"', text, re.M)}


def section(text, name):
    m = re.search(r"^\[%s\][^\n]*\n(.*?)(?=^\[[\w\"\[]|\Z)" % re.escape(name), text, re.M | re.S)
    return m.group(1) if m else ""


def strings(text, start):
    """The strings of the TOML array that opens at `start`, not those in its tables."""
    out, depth, braces, i = [], 0, 0, start
    while i < len(text):
        c = text[i]
        if c in "\"'":
            end = text.find(c, i + 1)
            if end < 0:
                break
            if not braces:
                out.append(text[i + 1:end])
            i = end
        elif c == "#":
            i = text.find("\n", i)
            if i < 0:
                break
        elif c in "[]":
            depth += 1 if c == "[" else -1
            if not depth:
                break
        elif c in "{}":
            braces += 1 if c == "{" else -1
        i += 1
    return out


def pyproject_requirements(text):
    """name → pinned version, None, or "" (not from an index) of a PEP 621, uv or Poetry
    project's direct dependencies."""
    found = {}
    for head, key in (("project", r"(?:dependencies|optional-dependencies\.[\w\"-]+)"),
                      ("project.optional-dependencies", r"[\w\".-]+"), ("dependency-groups", r"[\w\".-]+"),
                      ("tool.uv", "dev-dependencies")):
        body = section(text, head)
        for m in re.finditer(r"^\s*%s\s*=\s*(?=\[)" % key, body, re.M):
            for r in filter(None, map(requirement, strings(body, m.end()))):
                found[r[0]] = r[1] if r[1] is not None else found.get(r[0])
    for head in re.findall(r"^\[(tool\.poetry\.(?:group\.[\w-]+\.)?(?:dev-)?dependencies)\]", text, re.M):
        for name, spec in re.findall(r"^([A-Za-z0-9][\w.-]*)\s*=\s*(.*)$", section(text, head), re.M):
            pin = re.match(r"""^["']={0,2}(\d[\w.]*)["']""", spec)
            local = re.search(r"\b(path|git|url)\s*=", spec)
            found[normal_name(name)] = "" if local else pin.group(1) if pin else None
    found.pop("python", None)
    return found
