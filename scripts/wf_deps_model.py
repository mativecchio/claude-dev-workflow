"""Pure rules of /wf-deps: what a tool printed in, normalised facts out. No file,
process or network here: wf-deps.py collects, this decides."""
import re

from wf_deps_lock import bare

SEVERITIES = ("critical", "high", "unknown", "moderate", "low")     # unknown may be as bad: checked early


def version(text):
    """(major, minor, patch, fourth, post) of a stable version, or None (ranges, branches,
    pre-releases)."""
    m = re.match(r"^[v=]?(\d+(?:\.\d+)*)(?:\.post(\d+))?(?:\+\S+)?$", (text or "").strip())
    if not m:
        return None
    return tuple(([int(p) for p in m.group(1).split(".")] + [0, 0, 0])[:4]) + (int(m.group(2) or 0),)


def gap(current, latest):
    """How far `latest` is: none, patch, minor, major or unknown. Below 1.0 semver
    promises nothing between minors, nor below 0.1 between patches: both are major."""
    a, b = version(current), version(latest)
    if not a or not b:
        return "unknown"
    if b <= a:
        return "none"
    if a[0] != b[0]:
        return "major"
    if a[1] != b[1]:
        return "major" if a[0] == 0 else "minor"
    return "major" if a[:2] == (0, 0) else "patch"


def newest(latest, versions):
    """The version to call latest: the registry's own, or the newest stable one when
    that is a pre-release."""
    stable = [v for v in versions if version(v)]
    return latest if version(latest) or not stable else max(stable, key=version)


def best_compatible(current, versions, latest=None):
    """The newest stable version that is only a patch or minor away, or None. Nothing
    above `latest`: the maintainers have not promoted it."""
    top = version(latest)
    fits = [v for v in versions if gap(current, v) in ("patch", "minor") and not (top and version(v) > top)]
    return max(fits, key=version) if fits else None


def framework_owned(name, direct):
    """React Native and Expo fix the versions of React and of their own packages: those
    move with the framework, never alone."""
    if not {"react-native", "expo"} & set(direct):
        return False
    return (name in ("react", "react-dom", "react-test-renderer", "@types/react")
            or name.startswith(("@react-native/", "expo-", "@expo/")))


def tier(dep):
    """A first sort, from facts only. `blocked` is never decided here: it needs a
    reason read in the code or the release notes."""
    if dep["gap"] in ("major", "unknown") or dep["flags"]:
        return "care"
    return "safe"


def dep(name, current, latest, compatible, dev=False, flags=(), **extra):
    d = {"name": name, "current": current, "latest": latest, "compatible": compatible, "dev": dev,
         "gap": gap(current, latest), "flags": sorted(flags)}
    d.update(extra)
    d["tier"] = tier(d)
    return d


def severity(text):
    text = (text or "").lower()
    text = {"medium": "moderate", "info": "low"}.get(text, text)
    return text if text in SEVERITIES else "unknown"


def vuln(package, level, title, url, fixed=None, via=None, fix=None, found=()):
    return {"package": package, "severity": severity(level), "title": title or "",
            "url": url or "", "fixed": fixed, "fix": fix, "via": sorted(set(via or [])),
            "found": sorted({f for f in found if f})}


def brought_by(path, heads):
    """The direct dependencies to move for a path of pnpm's report. A peer puts
    react-native under every library that asks for it, so the last direct dependency on
    the way counts, when it is the same version; without versions, it and the first do."""
    inner = [n for n in path[1:-1] if n in heads]
    if not inner:
        return [bare(path[0])]
    return [bare(inner[-1])] if "@" in inner[-1][1:] else [bare(path[0]), bare(inner[-1])]


def npm_audit(data):
    """npm's report (`vulnerabilities`) or pnpm's (`advisories`). Raises ValueError on
    anything else: an unread report must not look like a clean one."""
    out = []
    if isinstance(data.get("advisories"), dict):
        for a in data["advisories"].values():
            paths = [[re.sub(r"\(.*$", "", n).strip() for n in p.split(">")[1:]]
                     for f in a.get("findings", []) for p in f.get("paths", [])]
            via = [d for p in paths if p for d in brought_by(p, {q[0] for q in paths if q})]
            out.append(vuln(a.get("module_name"), a.get("severity"), a.get("title"), a.get("url"),
                            a.get("patched_versions"), via, found=[f.get("version") for f in a.get("findings", [])]))
    elif isinstance(data.get("vulnerabilities"), dict):
        found = data["vulnerabilities"]

        def directs(name, seen):
            if name in seen or name not in found:
                return []
            seen.add(name)
            here = [name] if found[name].get("isDirect") else []
            return here + [d for e in found[name].get("effects", []) for d in directs(e, seen)]

        def remedy(v):
            fix = v.get("fixAvailable")
            if isinstance(fix, dict):
                return "%s@%s%s" % (fix.get("name"), fix.get("version"), " (major)" if fix.get("isSemVerMajor") else "")
            return "a lock file refresh" if fix else None

        for name, v in found.items():
            for cause in v.get("via", []):
                if isinstance(cause, dict):      # a string names another entry, listed on its own
                    out.append(vuln(name, cause.get("severity"), cause.get("title"), cause.get("url"),
                                    None, directs(name, set()), remedy(v)))
    else:
        raise ValueError("unknown audit format")
    return order(out)


def composer_audit(data, direct=()):
    if "advisories" not in data:
        raise ValueError("unknown audit format")
    found = data["advisories"] or {}             # composer prints [] when there are none
    return order([vuln(name, a.get("severity"), a.get("title"), a.get("link"), None,
                       [name] if name in direct else [],
                       "a version outside %s" % a["affectedVersions"] if a.get("affectedVersions") else "not stated")
                  for name, items in found.items()
                  for a in (items.values() if isinstance(items, dict) else items)])


def pypi_audit(name, entries, current=None):
    """One finding per flaw: PyPI lists the same one under its PYSEC and GHSA ids."""
    out, seen = [], set()
    for e in entries:
        ids = {e.get("id")} | set(e.get("aliases") or [])
        if not e.get("withdrawn") and not ids & seen:
            out.append(vuln(name, None, e.get("summary") or e.get("id"), e.get("link"),
                            ", ".join(e.get("fixed_in") or []) or None, [name], found=[current]))
        if not e.get("withdrawn"):
            seen |= ids
    return out


def order(vulns):
    return sorted(vulns, key=lambda v: (SEVERITIES.index(v["severity"]), v["package"] or ""))


def by_package(vulns):
    """One entry per vulnerable package, keeping the worst severity, its title, every
    direct dependency that brings it in and the version that fixes them all: None when
    one of them has no known fix."""
    groups = {}
    for v in order(vulns):
        g = groups.setdefault(v["package"], {"package": v["package"], "severity": v["severity"],
                                             "title": v["title"], "count": 0, "via": set(), "fixed": [], "fix": v["fix"]})
        g["count"] += 1
        g["via"] |= set(v["via"])
        g["fixed"] += [fixing(v["fixed"], f) for f in v["found"] or [None]]
    return [dict(g, via=sorted(g["via"]), fixed=None if None in g["fixed"] else max(g["fixed"], key=version))
            for g in groups.values()]


def fixing(text, current=None):
    """The nearest version that fixes `current`, of a text with one per release line; the
    highest when `current` is not known. None when there is no fix (`<0.0.0`)."""
    found = [v for v in re.findall(r"(?<![<\d.])\d+(?:\.\d+)+", text or "") if version(v)]
    above = [v for v in found if version(current) and version(v) > version(current)]
    return min(above, key=version) if above else max(found, key=version) if found else None
