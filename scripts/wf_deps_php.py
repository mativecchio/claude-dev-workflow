"""The PHP reader of /wf-deps: Composer itself, on the host or in its Docker image."""
import io
import os
import shutil
import tarfile

import wf_deps_model as M
from wf_deps_io import Failed, read_json, run_json


def php(here, _manager, unit, docker):
    pkg = read_json(os.path.join(here, "composer.json"))
    prod, dev = pkg.get("require") or {}, pkg.get("require-dev") or {}
    unit["runtime"] = {"php": prod.get("php"), "platform": ((pkg.get("config") or {}).get("platform") or {}).get("php")}
    unit["direct"] = len([n for n in list(prod) + list(dev) if "/" in n])
    if not unit["lockfile"]:
        raise Failed("there is no composer.lock to read")
    if shutil.which("php") and shutil.which("composer"):
        composer, files = ["composer"], None
    elif docker:                                 # through stdin: not every folder can be mounted
        buffer = io.BytesIO()
        with tarfile.open(fileobj=buffer, mode="w") as tar:
            for f in ("composer.json", "composer.lock"):
                tar.add(os.path.join(here, f), f)
        files = buffer.getvalue()
        composer = ["docker", "run", "--rm", "-i", "-e", "COMPOSER_ALLOW_SUPERUSER=1", "composer:2", "sh", "-c",
                    'tar xf - && exec composer "$@" </dev/null', "composer"]
    else:
        raise Failed("Composer needs PHP, which is not on this machine: run again with --docker")
    flags = ["--no-plugins", "--no-interaction", "--locked", "--format=json"]
    try:
        unit["vulnerabilities"] = M.composer_audit(run_json(composer + ["audit"] + flags, here, files), set(prod) | set(dev))
    except (Failed, ValueError) as e:
        unit["errors"].append("audit: %s" % e)
    outdated = composer + ["outdated", "--direct", "--ignore-platform-reqs"] + flags
    latest, minor = (run_json(outdated + extra, here, files) for extra in ([], ["--minor-only"]))
    rows = lambda data: (data.get("locked") or data.get("installed") or []) if data else []  # noqa: E731
    compatible = {r["name"]: r.get("latest") for r in rows(minor)}
    for r in rows(latest):
        near = compatible.get(r["name"])
        unit["outdated"].append(M.dep(
            r["name"], r.get("version"), r.get("latest"),
            near if M.gap(r.get("version"), near) in ("patch", "minor") else None, r["name"] in dev,
            ["deprecated"] if r.get("abandoned") else [], replacement=r.get("abandoned") or None))
