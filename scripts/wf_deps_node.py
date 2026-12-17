"""The Node reader of /wf-deps: versions from the lock file, the rest from the registry
and from what is installed. `npm outdated` and `pnpm outdated` are not used: both leave
out what is not installed and merge the versions of a workspace's members."""
import glob
import json
import os
import re
from concurrent.futures import ThreadPoolExecutor

import wf_deps_lock as L
import wf_deps_model as M
from wf_deps_io import Failed, read, read_json, run_json, walk

MANAGERS = {"pnpm-lock.yaml": "pnpm", "yarn.lock": "yarn", "bun.lock": "bun", "bun.lockb": "bun",
            "npm-shrinkwrap.json": "npm", "package-lock.json": "npm"}
LOCKS = tuple(MANAGERS)
SOURCE = re.compile(r"\.([cm]?[jt]sx?|vue|svelte|json|ya?ml|s?css|html|sh|rb|gradle)$|^\.[\w.-]+rc$|^Podfile$")
# pnpm runs the project's .pnpmfile.cjs, and the pnpm version the project names, unless told not to.
SAFE_ENV = {"%s_%s" % (p, k): v for p in ("npm_config", "pnpm_config")
            for k, v in (("ignore_pnpmfile", "true"), ("manage_package_manager_versions", "false"))}


def workspace_patterns(here):
    listed = read_json(os.path.join(here, "package.json")).get("workspaces") or []
    listed = listed.get("packages") or [] if isinstance(listed, dict) else listed
    return listed + L.yaml_list(read(os.path.join(here, "pnpm-workspace.yaml")), "packages")


def has_lock(here):
    return any(os.path.isfile(os.path.join(here, f)) for f in LOCKS)


def outer_workspace(here):
    """The workspace root a folder without a lock file of its own is a member of, or None."""
    root = os.path.dirname(here)
    while not has_lock(here) and root != os.path.dirname(root):
        patterns = workspace_patterns(root)
        if patterns and L.in_workspace(os.path.relpath(here, root).replace(os.sep, "/"), patterns):
            return root
        root = os.path.dirname(root)
    return None


def manifests(here):
    """{folder: package.json} of the root ("") and of the members its lock file covers."""
    out, patterns = {"": read_json(os.path.join(here, "package.json"))}, workspace_patterns(here)
    for folder, files in walk(here) if patterns else ():
        rel = os.path.relpath(folder, here).replace(os.sep, "/")
        if rel != "." and "package.json" in files and L.in_workspace(rel, patterns) and not has_lock(folder):
            out[rel] = read_json(os.path.join(folder, "package.json"))
    return out


def npm_view(spec, cwd, *fields):
    """What the registry says of `name@range`: an object, a list when several versions
    fit, or None when it did not answer."""
    try:
        return run_json(["npm", "view", spec] + list(fields) + ["--json"], cwd)
    except Failed:
        return None


def about(name, cwd):
    data = npm_view(name + "@latest", cwd, "version", "versions", "engines", "peerDependencies", "deprecated")
    if isinstance(data, list):
        data = data[-1] if data else None
    return data if isinstance(data, dict) else None


def allowed_version(r, cwd):
    """The newest version the range of a dependency with no lock file allows."""
    spec = r["spec"].split("@")[-1] if r["spec"].startswith("npm:") else r["spec"]
    fits = npm_view("%s@%s" % (r["registry"], spec), cwd, "version")
    fits = [v for v in (fits if isinstance(fits, list) else [fits]) if isinstance(v, str) and M.version(v)]
    return max(fits, key=M.version) if fits else None


def installed_peers(folders):
    """package → who, among what is installed at the top level, constrains it."""
    peers = {}
    for base in folders:
        for f in glob.glob(os.path.join(base, "node_modules", "*", "package.json")) + \
                glob.glob(os.path.join(base, "node_modules", "@*", "*", "package.json")):
            pkg = read_json(f)
            for name, rng in (pkg.get("peerDependencies") or {}).items():
                peers.setdefault(name, set()).add("%s needs %s" % (pkg.get("name"), rng))
    return {name: sorted(who) for name, who in peers.items()}


def is_native(folders, name):
    bases = [os.path.join(f, "node_modules", name) for f in folders]
    return any(glob.glob(os.path.join(b, "*.podspec")) or glob.glob(os.path.join(b, "android", "build.gradle*"))
               for b in bases)


def unreferenced(here, folders, names):
    """Direct dependencies named in no source or config file: candidates only, since a
    tool can load a package by convention."""
    left = {}
    for n in names:
        tools = [read_json(os.path.join(f, "node_modules", n, "package.json")).get("bin") for f in folders]
        left[n] = re.compile("|".join([re.escape(n)] + [
            r"\b%s\b" % re.escape(b) for tool in tools if isinstance(tool, dict) for b in tool]))
    for folder, files in walk(here):
        for f in files:
            if not left or f in LOCKS or f == "composer.lock" or not SOURCE.search(f):
                continue
            text = read(os.path.join(folder, f), limit=1_000_000)
            if f == "package.json":              # its scripts and config count, its lists do not
                pkg = read_json(os.path.join(folder, f))
                text = json.dumps({k: v for k, v in pkg.items() if not k.lower().endswith("dependencies")})
            left = {n: use for n, use in left.items() if not use.search(text)}
    return sorted(n for n in left if not n.startswith("@types/"))


def direct_rows(here, manager, unit, packages):
    if manager == "pnpm":
        rows = L.pnpm_rows(read(os.path.join(here, "pnpm-lock.yaml")))
        if not rows and any(p.get(g) for p in packages.values() for g in L.GROUPS):
            raise Failed("this pnpm-lock.yaml format is not read: pnpm 8 or later writes one that is")
    else:
        def installed(folder, name):
            return next((v for v in (read_json(os.path.join(here, f, "node_modules", name, "package.json")).get("version")
                                     for f in (folder, "")) if v), None)
        rows = L.npm_rows(packages, read_json(os.path.join(here, unit["lockfile"] or "package-lock.json")), installed)
    rows = L.merge(rows)
    unit["direct"] = len({r["name"] for r in rows})
    unit["skipped"] = sorted({"%s (%s)" % (r["name"], r["spec"]) for r in rows if not r["registry"]})
    return [r for r in rows if r["registry"]]


def node(here, manager, unit, _docker):
    try:
        pkg = json.loads(read(os.path.join(here, "package.json")) or "{}")
    except ValueError:
        raise Failed("package.json is not valid JSON")
    outer = outer_workspace(here)
    if outer:
        raise Failed("it is a member of the workspace %s, whose lock file fixes its versions: audit that folder" % outer)
    unit["runtime"] = {"engines": pkg.get("engines"), "nvmrc": read(os.path.join(here, ".nvmrc")).strip() or None}
    if manager in ("yarn", "bun"):
        raise Failed("%s is not read yet: run its outdated and audit by hand" % manager)

    settings, extra = read(os.path.join(here, "pnpm-workspace.yaml")), pkg.get("pnpm") or {}
    patched = {L.patched_name(k) for k in list(extra.get("patchedDependencies") or {})
               + L.yaml_keys(settings, "patchedDependencies")
               + [os.path.basename(p) for p in glob.glob(os.path.join(here, "patches", "*.patch"))]}
    overrides = (L.override_names(extra.get("overrides") or {}) | L.override_names(pkg.get("overrides") or {})
                 | L.override_names(dict.fromkeys(L.yaml_keys(settings, "overrides"))))
    unit["patched"], unit["overrides"] = sorted(patched), sorted(overrides)

    if unit["lockfile"]:
        try:
            unit["vulnerabilities"] = M.npm_audit(run_json([manager, "audit", "--json"], here, env=SAFE_ENV))
        except (Failed, ValueError) as e:
            unit["errors"].append("audit: %s" % e)
    else:
        unit["errors"].append("audit: there is no lock file to audit")

    packages = manifests(here)
    folders = [os.path.join(here, f) if f else here for f in packages]
    rows = direct_rows(here, manager, unit, packages)
    names = {r["name"] for r in rows}
    absent = {n for n in names if not any(os.path.isdir(os.path.join(f, "node_modules", n)) for f in folders)}
    if absent:
        unit["errors"].append("%d of %d packages are not installed: whether they have native code and which peers "
                              "constrain them is unknown" % (len(absent), len(names)))
    mobile = {"react-native", "expo"} & names
    peers = installed_peers(folders)
    unit["unreferenced"] = [n for n in unreferenced(here, folders, names) if n not in peers]
    with ThreadPoolExecutor(8) as pool:
        asked = sorted({r["registry"] for r in rows})
        views = dict(zip(asked, pool.map(lambda n: about(n, here), asked)))
        loose = [r for r in rows if not r["version"]]
        for r, v in zip(loose, pool.map(lambda r: allowed_version(r, here), loose)):
            r["version"] = v
    unit["errors"] += ["%s: the registry did not answer" % n for n in asked if views[n] is None]
    for r in rows:
        view = views[r["registry"]]
        if view is None:
            continue
        versions = view.get("versions") or []
        versions = versions if isinstance(versions, list) else [versions]
        latest = M.newest(view.get("version"), versions)
        flags = [flag for flag, on in (
            ("patched", r["name"] in patched), ("override", r["name"] in overrides),
            ("deprecated", view.get("deprecated")), ("native", is_native(folders, r["name"])),
            ("framework", M.framework_owned(r["name"], names)), ("unlocked", not r["locked"]),
            ("not-installed", mobile and r["name"] in absent)) if on]
        if M.gap(r["version"], latest) == "none" and "deprecated" not in flags:
            continue
        unit["outdated"].append(M.dep(
            r["name"], r["version"], latest, M.best_compatible(r["version"], versions, latest), r["dev"], flags,
            members=r["members"], peers_on_it=peers.get(r["name"], []), latest_engines=view.get("engines"),
            latest_peers=view.get("peerDependencies"), replacement=view.get("deprecated")))
