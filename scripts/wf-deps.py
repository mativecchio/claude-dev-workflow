#!/usr/bin/env python3
"""wf-deps — the facts /wf-deps reasons from: for every manifest under a folder,
which dependencies are behind, how far, which have known vulnerabilities, and what
makes an update risky (local patches, native code, peers, no lock file, few tests).

Read-only: it never installs, never writes in a project and never runs project code.
It does ask the project's own package registry about its packages.

Usage:
  wf-deps.py [--json] [--docker] [dir...]     (default: the current directory)

  --docker   run Composer in the composer:2 image when the host has no PHP; only
             composer.json and composer.lock are copied in

Whatever could not be read is listed under `errors`, and its `vulnerabilities` or
`outdated` is null: unknown, never "none".

Exit: 0 facts printed, 1 no manifest found, 2 usage.
"""
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wf_deps_model as M  # noqa: E402
from wf_deps_io import Failed, read, walk  # noqa: E402
from wf_deps_lock import GROUPS  # noqa: E402
from wf_deps_node import LOCKS as NODE_LOCKS, MANAGERS, manifests, node  # noqa: E402
from wf_deps_php import php  # noqa: E402
from wf_deps_pyrules import declares  # noqa: E402
from wf_deps_python import python, requirement_files  # noqa: E402

OTHERS = {"go.mod": "go", "Cargo.toml": "cargo", "Gemfile": "bundler", "pubspec.yaml": "pub",
          "pom.xml": "maven", "Pipfile": "pipenv"}
READERS = {"node": node, "php": php, "python": python}
TEST_FILE = re.compile(r"(\.(test|spec)\.[cm]?[jt]sx?|Test\.php|_test\.(py|go))$|^test_.*\.py$")
LOCKS = {"node": NODE_LOCKS, "php": ("composer.lock",),
         "python": ("uv.lock", "poetry.lock")}


def find_units(root):
    """(folder, ecosystem, manager) of each manifest. A workspace member is covered by
    the folder that holds its lock file, unless it is the folder asked for."""
    units, members = [], set()
    for here, files in walk(root):
        if "package.json" in files or "pnpm-workspace.yaml" in files:
            covered = manifests(here)
            members |= {os.path.join(here, m) for m in covered if m}
            manager = next((m for f, m in MANAGERS.items() if f in files), "npm")
            broken = "package.json" in files and not covered[""] and read(os.path.join(here, "package.json")).strip() != "{}"
            if here not in members and (broken or any(p.get(g) for p in covered.values() for g in GROUPS)):
                units.append((here, "node", manager))
        if "composer.json" in files:
            units.append((here, "php", "composer"))
        inside = os.path.basename(here) == "requirements" and here != root      # read with its parent
        listed = "pyproject.toml" in files and declares(read(os.path.join(here, "pyproject.toml")))
        if listed or requirement_files(here) and not inside:
            units.append((here, "python", "uv" if "uv.lock" in files else "poetry" if "poetry.lock" in files else "pip"))
        elif "setup.py" in files:
            units.append((here, "setuptools", None))
        units += [(here, kind, None) for f, kind in OTHERS.items() if f in files]
    return units


def count_tests(root):
    return sum(1 for _, files in walk(root) for f in files if TEST_FILE.search(f))


def audit(root, here, ecosystem, manager, docker):
    unit = {"path": here, "unit": os.path.relpath(here, root), "ecosystem": ecosystem, "manager": manager,
            "lockfile": next((f for f in LOCKS.get(ecosystem, ()) if os.path.isfile(os.path.join(here, f))), None),
            "test_files": count_tests(here), "outdated": [], "vulnerabilities": None, "errors": []}
    if ecosystem not in READERS:
        unit["outdated"] = None
        unit["errors"].append("%s is not read yet: audit it by hand" % ecosystem)
        return unit
    try:
        READERS[ecosystem](here, manager, unit, docker)
        unit["outdated"].sort(key=lambda d: (d["tier"] != "safe", d["name"]))
    except Failed as e:
        unit["outdated"] = None
        unit["errors"].append(str(e))
    except Exception as e:                       # one odd project must not take the others' facts with it
        unit["outdated"] = unit["vulnerabilities"] = None
        unit["errors"].append("the reader failed: %s: %s" % (type(e).__name__, e))
    return unit


def show(unit):
    print("## %s (%s, %s)" % (unit["path"], unit["ecosystem"], unit["manager"] or "no reader"))
    print("direct: %s | test files: %d | lock: %s | runtime: %s" % (
        unit.get("direct", "?"), unit["test_files"], unit["lockfile"] or "NONE", json.dumps(unit.get("runtime"))))
    for key in ("patched", "overrides", "skipped", "unreferenced"):
        if unit.get(key):
            print("%s: %s" % (key, ", ".join(unit[key])))
    v = unit["vulnerabilities"]
    if v is None:
        print("vulnerabilities: UNKNOWN%s" % (" (%s)" % unit["scope"] if unit.get("scope") else ""))
    else:
        print("vulnerabilities: %d%s" % (len(v), " (%s)" % unit["scope"] if unit.get("scope") else ""))
        for g in M.by_package(v):
            print("  [%s] %s x%d | via %s | fix: %s | %s" % (
                g["severity"], g["package"], g["count"], ", ".join(g["via"]) or "?",
                g["fixed"] or g["fix"] or "none known", g["title"]))
    if unit["outdated"] is None:
        print("outdated: UNKNOWN")
    else:
        print("outdated: %d" % len(unit["outdated"]))
        for d in unit["outdated"]:
            print("  %s %s%s: %s → compatible %s, latest %s (%s)%s" % (
                d["tier"], d["name"], " [dev]" if d["dev"] else "", d["current"] or "?", d["compatible"] or "-",
                d["latest"], d["gap"], " {%s}" % ", ".join(d["flags"]) if d["flags"] else ""))
    for e in unit["errors"]:
        print("⚠ %s" % e)
    print()


def main(argv):
    flags = [a for a in argv if a.startswith("-")]
    roots = [os.path.abspath(a) for a in argv if not a.startswith("-")] or [os.getcwd()]
    if "-h" in flags or "--help" in flags:
        print(__doc__)
        return 0
    bad = [f for f in flags if f not in ("--json", "--docker")] + [r for r in roots if not os.path.isdir(r)]
    if bad:
        sys.stderr.write("wf-deps: unknown option or not a folder: %s\n" % ", ".join(bad))
        return 2
    units = [audit(root, *found, docker="--docker" in flags) for root in roots for found in find_units(root)]
    if "--json" in flags:
        print(json.dumps(units, indent=1))
    else:
        for unit in units:
            show(unit)
    if not units:
        sys.stderr.write("wf-deps: no dependency manifest under %s\n" % ", ".join(roots))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
