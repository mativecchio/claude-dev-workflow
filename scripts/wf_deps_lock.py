"""Pure rules of /wf-deps for Node: what package.json, the lock files and
pnpm-workspace.yaml say. Text in, names and versions out."""
import re

GROUPS = ("dependencies", "devDependencies", "optionalDependencies")


def unquote(text):
    return text.strip().strip("'\"")


def yaml_block(text, key):
    """The lines under a top-level `key:` of a YAML file, without comments."""
    m = re.search(r"^%s:[ \t]*(.*)\n?((?:(?:[ \t#-].*)?(?:\n|\Z))*)" % re.escape(key), text, re.M)
    lines = ([m.group(1)] + m.group(2).split("\n")) if m else []
    return [x for x in (re.sub(r"(^|\s)#.*$", "", line).rstrip() for line in lines) if x.strip()]


def yaml_list(text, key):
    out = []
    for line in yaml_block(text, key):
        body = line.strip()
        out += body.strip("[]").split(",") if body.startswith("[") else [body[1:]] if body.startswith("-") else []
    return [unquote(x) for x in out if unquote(x)]


def yaml_keys(text, key):
    found = (re.match(r"""^\s+("[^"]+"|'[^']+'|[^\s:][^:]*):""", line) for line in yaml_block(text, key))
    return [unquote(m.group(1)) for m in found if m]


def bare(name):
    """`@scope/pkg@1.2.3(peer@1)` → `@scope/pkg`."""
    return re.sub(r"(?<=.)@.*$", "", name.strip())


def patched_name(text):
    """The package of a patch: pnpm's key or file (`@s__p@1.0.0.patch`), or patch-package's
    file (`@s+p+1.0.0.patch`)."""
    text = re.sub(r"\.patch$", "", text).split("++")[-1]      # a++b: b, installed inside a
    if "+" in text and "@" not in text[1:]:
        return "/".join(text.split("+")[:2 if text.startswith("@") else 1])
    return bare(text.replace("__", "/", 1) if text.startswith("@") and "/" not in text else text)


def override_names(tree):
    """Every package an `overrides` object names, nested ones and `a>b` selectors included."""
    names = set()
    for key, value in tree.items():
        if key != ".":
            names.add(bare(re.split(r"(?<=[^\s@])>(?=[^=])", key)[-1]))
        if isinstance(value, dict):
            names |= override_names(value)
    return names


def in_workspace(folder, patterns):
    """Whether a folder, relative to the root, is one of the workspace's members."""
    def hit(pattern):
        parts = re.split(r"(\*\*/|/\*\*$|\*\*|\*)", re.sub(r"^\./|/$", "", pattern))
        rule = {"**/": "(?:.*/)?", "/**": "(?:/.*)?", "**": ".*", "*": "[^/]*"}
        return re.match("".join(rule.get(p, re.escape(p)) for p in parts) + r"\Z", folder)
    return (any(hit(p) for p in patterns if not p.startswith("!"))
            and not any(hit(p[1:]) for p in patterns if p.startswith("!")))


def registry_name(name, spec):
    """The name to ask the registry for, or None when the dependency is not from one."""
    spec = (spec or "").strip()
    if spec.startswith("npm:"):
        return bare(spec[4:])
    if re.match(r"^(file|link|portal|workspace|git|git\+\w+|https?|ssh|github|gitlab|bitbucket|gist):", spec) \
            or re.match(r"^[\w.-]+@[\w.-]+:", spec) or re.match(r"^(\.{0,2}/|~/|[\w.-]+/[\w.-]+(#.*)?$)", spec):
        return None
    return name


def row(name, spec, version, dev, member, locked=True):
    return {"name": name, "spec": spec, "version": version, "dev": dev, "member": member, "locked": locked,
            "registry": registry_name(name, spec)}


def pnpm_rows(text):
    """The direct dependencies of every importer of a pnpm-lock.yaml. Empty for a format
    older than 6, which the caller must not read as "no dependencies"."""
    out, importer, group, entry = [], ".", None, None
    body = re.search(r"^importers:\n((?:[ \t].*\n|\n)*)", text, re.M)
    pad = "    " if body else ""
    for line in (body.group(1) if body else text).splitlines():
        if not line.strip():
            continue
        if body and re.match(r"^  \S", line):
            importer, group = unquote(line.strip().rstrip(":")), None
            continue
        if re.match(pad + r"\S", line):
            group = line.strip().rstrip(":")
        elif group in GROUPS and re.match(pad + r"  \S.*:$", line):
            entry = {"name": unquote(line.strip()[:-1])}
        elif group in GROUPS and entry and re.match(pad + r"    (specifier|version):", line):
            field, _, value = line.strip().partition(":")
            entry[field] = unquote(value)
            if field == "version":
                version = value.split("(")[0].strip().strip("'\"")
                alias = re.match(r"^/?(@?[^@:]+)@(\d.*)$", version)
                r = row(entry["name"], entry.get("specifier"), alias.group(2) if alias else version,
                        group == "devDependencies", importer)
                if alias and r["registry"]:
                    r["registry"] = alias.group(1)
                if not re.match(r"^\d", r["version"]):
                    r["registry"] = None         # link:, file:, a tarball or a git commit
                out.append(r)
    return out


def npm_rows(manifests, lock, installed):
    """The direct dependencies of each manifest ({folder: package.json}, "" the root). The
    version comes from the lock file, else from `installed(folder, name)`, else is None."""
    packages, old = lock.get("packages") or {}, lock.get("dependencies") or {}
    siblings = {pkg.get("name") for pkg in manifests.values()}
    out = []
    for folder, pkg in manifests.items():
        for group in GROUPS:
            for name, spec in (pkg.get(group) or {}).items():
                own = (folder + "/" if folder else "") + "node_modules/" + name
                found = packages.get(own) or packages.get("node_modules/" + name) or old.get(name) or {}
                r = row(name, spec, found.get("version") or installed(folder, name), group == "devDependencies",
                        folder or ".", bool(found.get("version")))
                if found.get("link") or name in siblings and not found:
                    r["registry"] = None
                out.append(r)
    return out


def merge(rows):
    """One row per package and version, with the members that use it."""
    out = {}
    for r in rows:
        version = r["version"] or ("range", r["spec"])
        m = out.setdefault((r["name"], version, r["registry"]), dict(r, members=[]))
        m["dev"] = m["dev"] and r["dev"]
        m["members"].append(r["member"])
    return list(out.values())
