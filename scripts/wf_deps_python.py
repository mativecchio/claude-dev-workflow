"""The Python reader of /wf-deps: names and pins from the project's files, versions and
vulnerabilities from PyPI. A project with a package index of its own is not looked up:
its private names would reach a public server."""
import glob
import json
import os
import re
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor

import wf_deps_model as M
import wf_deps_pyrules as P
from wf_deps_io import Failed, read
from wf_deps_lock import in_workspace

PYPI = os.environ.get("WF_DEPS_PYPI", "https://pypi.org/pypi")
USER_CONFIG = ("~/.pip/pip.conf", "~/.config/pip/pip.conf", "~/Library/Application Support/pip/pip.conf",
               "/etc/pip.conf", "~/.config/uv/uv.toml",
               "$XDG_CONFIG_HOME/pip/pip.conf", "$XDG_CONFIG_HOME/uv/uv.toml", "$PIP_CONFIG_FILE")
INDEX_ENV = ("PIP_INDEX_URL", "PIP_EXTRA_INDEX_URL", "UV_INDEX", "UV_DEFAULT_INDEX", "UV_INDEX_URL", "UV_EXTRA_INDEX_URL")


def pypi(path):
    try:
        with urllib.request.urlopen("%s/%s/json" % (PYPI, path), timeout=30) as r:
            return json.load(r)
    except (urllib.error.URLError, ValueError, OSError):
        return None


def venvs(here):
    return [os.path.dirname(c) for pattern in ("*", ".*") for c in glob.glob(os.path.join(here, pattern, "pyvenv.cfg"))]


def uv_root(here):
    """The uv workspace a folder without a lock file of its own is a member of, or None."""
    root = os.path.dirname(here)
    while not os.path.isfile(os.path.join(here, "uv.lock")) and root != os.path.dirname(root):
        body = P.section(read(os.path.join(root, "pyproject.toml")), "tool.uv.workspace")
        members, out = ([p for m in re.finditer(r"^%s\s*=\s*(?=\[)" % key, body, re.M) for p in P.strings(body, m.end())]
                        for key in ("members", "exclude"))
        rel = os.path.relpath(here, root).replace(os.sep, "/")
        if members and in_workspace(rel, members + ["!" + x for x in out]):
            return root
        root = os.path.dirname(root)
    return None


def venv_versions(here):
    found = {}
    for venv in venvs(here):
        for info in glob.glob(os.path.join(venv, "lib", "python*", "site-packages", "*.dist-info")):
            name, _, ver = os.path.basename(info)[:-len(".dist-info")].partition("-")
            found[P.normal_name(name)] = ver
    return found


def requirement_files(here):
    return sorted(glob.glob(os.path.join(here, "requirements*.txt"))
                  + glob.glob(os.path.join(here, "requirements", "*.txt")))


def requirement_texts(here, unit):
    """(kind, text) of every requirements file and of what they include, once each."""
    files = requirement_files(here)
    limits = {os.path.realpath(os.path.join(os.path.dirname(f), x)) for f in files for k, x in P.includes(read(f)) if k == "c"}
    todo, seen, out = [("c" if os.path.realpath(f) in limits else "r", f) for f in files], set(), []
    while todo:
        kind, path = todo.pop(0)
        path = os.path.realpath(path)
        if path in seen:
            continue
        seen.add(path)
        if not os.path.isfile(path):
            unit["errors"].append("%s is included and was not found" % os.path.basename(path))
            continue
        text = read(path)
        out.append((kind, text))
        todo += [("c" if kind == "c" else k, os.path.join(os.path.dirname(path), f)) for k, f in P.includes(text)]
    return out


def python(here, _manager, unit, _docker):
    project = read(os.path.join(here, "pyproject.toml"))
    root = uv_root(here)
    if root and os.path.isfile(os.path.join(root, "uv.lock")):
        unit["lockfile"] = os.path.relpath(os.path.join(root, "uv.lock"), here)
    shared = read(os.path.join(root, "pyproject.toml")) if root else ""
    lock = read(os.path.join(here, unit["lockfile"])) if unit["lockfile"] else ""
    texts = requirement_texts(here, unit)
    unit["runtime"] = {"python": (re.findall(r'^(?:requires-python|python)\s*=\s*"([^"]+)"', project, re.M) or [None])[0],
                       "file": read(os.path.join(here, ".python-version")).strip() or None}
    configs = [os.path.expanduser(os.path.expandvars(f)) for f in USER_CONFIG] + [os.path.join(here, "uv.toml")]
    configs += [os.path.join(v, "pip.conf") for v in venvs(here)] + ([os.path.join(root, "uv.toml")] if root else [])
    if (any(P.own_index(t) for t in [t for _, t in texts] + [project, shared, lock] + [read(f) for f in configs])
            or any(os.environ.get(k) and P.private_urls(os.environ[k]) for k in INDEX_ENV)):
        raise Failed("the project or this machine uses its own package index: the names are not sent to PyPI")

    direct, limits, outside = P.pyproject_requirements(project), {}, set()
    direct.update({n: "" for n in P.local_sources(shared) if n in direct})
    for kind, text in texts:
        for r in filter(None, map(P.requirement, P.requirement_lines(text))):
            into = limits if kind == "c" else direct
            into[r[0]] = r[1] if r[1] is not None else into.get(r[0])
        outside |= set(filter(None, map(P.outside_index, P.requirement_lines(text)))) if kind == "r" else set()
    said = P.declares(project)
    if not direct and not outside and (said == "dynamic" or not said):
        elsewhere = [f for f in ("setup.py", "setup.cfg") if os.path.isfile(os.path.join(here, f))]
        raise Failed("no dependency found in the files read%s: audit it by hand" % (
            ", they may be in %s" % " or ".join(elsewhere) if elsewhere else ", its pyproject.toml calls them dynamic"
            if said else ""))
    unit["direct"] = len(direct) + len(outside)
    unit["skipped"] = sorted([n for n, v in direct.items() if v == ""] + list(outside))
    direct = {n: v for n, v in direct.items() if v != ""}
    locked, installed = P.locked_versions(lock), venv_versions(here)
    pinned = {n: locked.get(n) or v or limits.get(n) for n, v in direct.items()}
    current = {n: v or installed.get(n) for n, v in pinned.items()}

    def look(name):
        about = pypi(name)
        return about, pypi("%s/%s" % (name, current[name])) if about and current[name] else None

    with ThreadPoolExecutor(8) as pool:
        answers = dict(zip(direct, pool.map(look, direct)))
    vulns, checked = [], 0
    for name, (about, exact) in answers.items():
        if not about:
            unit["errors"].append("%s: not found on PyPI, or it did not answer" % name)
            continue
        flags = [] if pinned[name] else ["unpinned"]
        if exact:
            checked += 1
            vulns += M.pypi_audit(name, exact.get("vulnerabilities") or [], current[name])
        else:
            unit["errors"].append("%s: vulnerabilities unknown, its installed version is %s" % (
                name, "not on PyPI" if current[name] else "not fixed anywhere"))
        latest = about["info"]["version"]
        if M.gap(current[name], latest) != "none" or flags:
            releases = [v for v, files in (about.get("releases") or {}).items()
                        if files and not all(f.get("yanked") for f in files)]
            unit["outdated"].append(M.dep(
                name, current[name], latest, M.best_compatible(current[name], releases, latest), False, flags,
                latest_engines=about["info"].get("requires_python")))
    unit["scope"] = "direct dependencies only, %d of %d checked" % (checked, len(direct))
    if vulns or checked == len(direct) and (direct or not unit["skipped"]):      # some checked is not "none found"
        unit["vulnerabilities"] = M.order(vulns)
