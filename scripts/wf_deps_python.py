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

PYPI = os.environ.get("WF_DEPS_PYPI", "https://pypi.org/pypi")
USER_CONFIG = ("~/.pip/pip.conf", "~/.config/pip/pip.conf", "~/Library/Application Support/pip/pip.conf",
               "/etc/pip.conf", "~/.config/uv/uv.toml")
INDEX_ENV = ("PIP_INDEX_URL", "PIP_EXTRA_INDEX_URL", "UV_INDEX", "UV_DEFAULT_INDEX", "UV_INDEX_URL", "UV_EXTRA_INDEX_URL")


def pypi(path):
    try:
        with urllib.request.urlopen("%s/%s/json" % (PYPI, path), timeout=30) as r:
            return json.load(r)
    except (urllib.error.URLError, ValueError, OSError):
        return None


def venv_versions(here):
    found = {}
    for cfg in glob.glob(os.path.join(here, "*", "pyvenv.cfg")) + glob.glob(os.path.join(here, ".*", "pyvenv.cfg")):
        for info in glob.glob(os.path.join(os.path.dirname(cfg), "lib", "python*", "site-packages", "*.dist-info")):
            name, _, ver = os.path.basename(info)[:-len(".dist-info")].partition("-")
            found[P.normal_name(name)] = ver
    return found


def requirement_files(here):
    return sorted(glob.glob(os.path.join(here, "requirements*.txt"))
                  + glob.glob(os.path.join(here, "requirements", "*.txt")))


def requirement_texts(here, unit):
    """(kind, text) of every requirements file and of what they include, once each."""
    todo, seen, out = [("r", f) for f in requirement_files(here)], set(), []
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


def own_index(texts, env=os.environ):
    return (any(P.PRIVATE.search(t) for t in texts)
            or any(env.get(k) and "//pypi.org/" not in env[k] for k in INDEX_ENV))


def python(here, _manager, unit, _docker):
    project = read(os.path.join(here, "pyproject.toml"))
    lock = read(os.path.join(here, "uv.lock")) or read(os.path.join(here, "poetry.lock"))
    texts = requirement_texts(here, unit)
    unit["runtime"] = {"python": (re.findall(r'^(?:requires-python|python)\s*=\s*"([^"]+)"', project, re.M) or [None])[0],
                       "file": read(os.path.join(here, ".python-version")).strip() or None}
    configs = [read(os.path.expanduser(f)) for f in USER_CONFIG + (os.environ.get("PIP_CONFIG_FILE") or "",) if f]
    if own_index([t for _, t in texts] + [project, lock, read(os.path.join(here, "uv.toml"))] + configs):
        raise Failed("the project or this machine uses its own package index: the names are not sent to PyPI")

    direct, limits = P.pyproject_requirements(project), {}
    for kind, text in texts:
        for r in filter(None, map(P.requirement, P.requirement_lines(text))):
            into = limits if kind == "c" else direct
            into[r[0]] = r[1] if r[1] is not None else into.get(r[0])
    if not direct and os.path.isfile(os.path.join(here, "setup.py")):
        raise Failed("its dependencies are in setup.py, which is not read: audit it by hand")
    unit["direct"] = len(direct)
    unit["skipped"] = sorted(n for n, v in direct.items() if v == "")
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
            vulns += M.pypi_audit(name, exact.get("vulnerabilities") or [])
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
    if vulns or checked == len(direct):          # none found among some checked is not "none"
        unit["vulnerabilities"] = M.order(vulns)
