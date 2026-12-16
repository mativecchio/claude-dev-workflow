#!/bin/bash
#
# Validates wf-deps.py against temporary projects, with fake npm, pnpm and docker on
# PATH and a local folder standing in for PyPI. No network and no real project.
#
# Usage:  ./tests/test-deps.sh   (PYTHON=/usr/bin/python3 to pin the interpreter)

REPO="$(cd "$(dirname "$0")/.." && pwd)"
PY="${PYTHON:-python3}"
SB="$(mktemp -d)"; cd "$SB" || exit 1; SB="$(pwd -P)"
PASS=0; FAIL=0
ok()  { echo "  ✅ $1"; PASS=$((PASS+1)); }
bad() { echo "  ❌ $1 — got: '$3', expected: '$2'"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
deps() { PATH="$SB/bin:$PATH" WF_DEPS_PYPI="file://$SB/pypi" "$PY" -I -B "$REPO/scripts/wf-deps.py" "$@"; }
q()   { jq -r "$1" "$SB/out.json"; }

echo "═══ wf-deps: pure rules ═══"
OUT="$("$PY" -I -B - "$REPO/scripts" <<'PYEOF' 2>&1
import sys
sys.path.insert(0, sys.argv[1])
import wf_deps_model as M, wf_deps_lock as L, wf_deps_pyrules as P
def is_(got, want): assert got == want, (got, want)
for a, b, want in (("1.2.3", "1.2.4", "patch"), ("1.2.3", "1.3.0", "minor"), ("1.2.3", "2.0.0", "major"),
                   ("0.2.3", "0.3.0", "major"), ("0.2.3", "0.2.4", "patch"), ("0.0.3", "0.0.4", "major"),
                   ("v8.1.0", "v8.1.0", "none"), ("2.0.0", "1.9.0", "none"), ("dev-master 1a", "1.0.0", "unknown"),
                   (None, "1.0.0", "unknown"), ("5.0.0.93", "5.1.0.95", "minor")):
    is_(M.gap(a, b), want)
is_(M.best_compatible("1.2.0", ["1.10.0", "1.9.0", "2.0.0", "1.11.0-rc.1"]), "1.10.0")
is_(M.best_compatible("1.2.0", ["1.3.0", "1.3.1"], "1.3.0"), "1.3.0")
is_(M.newest("8.0.0-rc.1", ["7.1.0", "8.0.0-rc.1"]), "7.1.0")
is_(M.framework_owned("react", {"react-native", "react"}), True)
is_(M.framework_owned("react", {"react", "vite"}), False)
is_(M.fixing(">=1.1.13 <2 || >=2.0.3"), "2.0.3")
is_(M.fixing(">=1.1.13 <2 || >=2.0.3", "1.1.5"), "1.1.13")
is_(M.fixing("3.2.25, 4.2.11, 5.0.3", "4.2.10"), "4.2.11")
is_(M.fixing("<0.0.0", "1.0.0"), None)
is_([M.gap("4.8.0.74", "4.8.0.76"), M.gap("1.0", "1.0.post1"), M.gap("1.2.3", "1.2.3.0")], ["patch", "patch", "none"])
v = M.pypi_audit("django", [{"id": "PYSEC-1", "aliases": ["CVE-1"], "fixed_in": ["4.2.11", "5.0.3"]},
                            {"id": "GHSA-1", "aliases": ["CVE-1"], "fixed_in": ["4.2.11"]}], "4.2.10")
is_([(g["count"], g["fixed"], g["severity"]) for g in M.by_package(v)], [(1, "4.2.11", "unknown")])
is_(P.requirement("torch[cuda]==2.2.0 ; python_version > '3.9'  # gpu"), ("torch", "2.2.0"))
is_(P.requirement("Py_Yaml>=6"), ("py-yaml", None))
is_(P.requirement("-r base.txt"), None)
is_(P.requirement("mine @ git+https://x/y"), ("mine", ""))
is_(P.requirement("foo==1.0 --hash=sha256:aa"), ("foo", "1.0"))
is_([P.requirement(x) for x in P.requirement_lines("foo==1.0 \\\n    --hash=sha256:aa\nbar\n")], [("foo", "1.0"), ("bar", None)])
is_(P.pyproject_requirements("""[project]
name = "x"
keywords = ["video"]
classifiers = [
  "License :: MIT",
]
dependencies = ["uvicorn[standard]>=0.1", "httpx==0.27.0"]  # inline
[project.optional-dependencies]
dev = ["pytest"]
[dependency-groups]
lint = ["ruff", {include-group = "dev"}]
docs = [
  "mkdocs[i18n]",  # a ] in a comment
  "sphinx",
]
"""), {"uvicorn": None, "httpx": "0.27.0", "pytest": None, "ruff": None, "mkdocs": None, "sphinx": None})
is_(P.pyproject_requirements('[tool.poetry.dependencies]\npython = "^3.9"\nhttpx = "^0.1"\nown = {path = "../own"}\n'),
    {"httpx": None, "own": ""})
for text in ("--extra-index-url https://a.test", "-i https://a.test", '[tool.uv]\nextra-index-url = ["https://a.test"]',
             '[[tool.uv.index]]', 'source = { registry = "https://a.test/simple" }', "[global]\nindex-url = https://a.test",
             "[[tool.pdm.source]]", "extra-index-url = https://pypi.org/simple https://a.test", "extra-index-url =\n  https://a.test"):
    assert P.own_index(text), text
for text in ("--index-url https://pypi.org/simple", 'source = { registry = "https://pypi.org/simple" }', "flask==1"):
    assert not P.own_index(text), text
is_([L.patched_name(x) for x in ("a++b+1.0.0.patch", "@s+p++@t+q+1.0.0.patch")], ["b", "@t/q"])
is_(P.pyproject_requirements("""[project]
name = "Mine"
dependencies = ["acme-billing", "forked", "flask"]
optional-dependencies.all = ["mine[dev]"]
[tool.uv.sources]
acme-billing = { workspace = true }
[tool.uv.sources.forked]
git = "https://x"
"""), {"acme-billing": "", "forked": "", "flask": None})
is_(P.pyproject_requirements("""[tool.poetry.dependencies]
flask = "2.0.0"
[tool.poetry.dependencies.celery]
version = "^5.2"
extras = ["redis"]
[tool.poetry.group.dev.dependencies.own]
path = "../own"
"""), {"flask": "2.0.0", "celery": None, "own": ""})
is_([P.outside_index(x) for x in ("git+https://x/fork.git#egg=f", "-e ../own", "-e .", "flask==1", "-r a.txt", "# c", "./w/a.whl")],
    ["git+https://x/fork.git#egg=f", "../own", None, None, None, None, "./w/a.whl"])
is_([P.declares(x) for x in ("[tool.ruff]\n", '[project]\ndynamic = ["version", "dependencies"]\n', "[project]\ndependencies = []\n")],
    [None, "dynamic", "listed"])
is_([L.patched_name(x) for x in ("@acme/ui@1.0.0", "@acme__ui@1.0.0.patch", "@acme+ui+1.0.0.patch", "x+1.0.0.patch", "x@1.0.0.patch")],
    ["@acme/ui", "@acme/ui", "@acme/ui", "x", "x"])
is_(L.override_names({"a@^1": "2", "b>c@1": "2", "d": {".": "1", "@s/e": "2"}}), {"a", "c", "d", "@s/e"})
is_([L.in_workspace(f, ["packages/*", "!packages/old", "apps/**"]) for f in
     ("packages/a", "packages/a/b", "packages/old", "apps/x/y", "tools/deploy")], [True, False, False, True, False])
is_([L.registry_name("n", x) for x in ("^1", "file:../n", "workspace:*", "git+ssh://x", "me/repo", "npm:@s/real@^1", "catalog:", "git@github.com:me/x.git")],
    ["n", None, None, None, None, "@s/real", "n", None])
SETTINGS = "packages:\n  - 'a/*'  # x\n- b\n\noverrides:\n  '@s/p': 1\n# pins\n  q: 2\npatchedDependencies:\n  'z@1': patches/z.patch\n"
is_((L.yaml_list(SETTINGS, "packages"), L.yaml_keys(SETTINGS, "overrides"), L.yaml_keys(SETTINGS, "patchedDependencies")),
    (["a/*", "b"], ["@s/p", "q"], ["z@1"]))
V6 = "lockfileVersion: '6.0'\n\ndependencies:\n  ms:\n    specifier: ^2.0.0\n    version: 2.0.0\n\npackages:\n"
is_([(x["name"], x["version"]) for x in L.pnpm_rows(V6)], [("ms", "2.0.0")])
is_(L.pnpm_rows("lockfileVersion: 5.4\n\nspecifiers:\n  ms: ^2\n\ndependencies:\n  ms: 2.0.0\n"), [])
for report in ({}, {"message": "x"}):
    for read in (M.npm_audit, M.composer_audit):
        try: read(report)
        except ValueError: continue
        raise AssertionError("an unknown report was read as clean")
is_(M.composer_audit({"advisories": []}), [])
is_(L.bare("@s/p@1.2.3(x@1)"), "@s/p")
v = M.npm_audit({"advisories": {"1": {"module_name": "ws", "findings": [{"paths": [
    ".>lib@1.0.0>react-native@0.84.0>ws@1.0.0", ".>react-native@0.84.0>ws@1.0.0"]}]}}})
is_(v[0]["via"], ["react-native"])
v = M.npm_audit({"advisories": {"1": {"module_name": "ws", "findings": [{"paths": [".>ws@7.0.0", ".>lib@1.0.0>ws@7.0.0"]}]}}})
is_(v[0]["via"], ["lib", "ws"])
v = M.npm_audit({"advisories": {"1": {"module_name": "qs", "findings": [{"paths": [".>lib@1.0.0>axios@0.1.0>qs@1", ".>axios@1.0.0>qs@1"]}]}}})
is_(v[0]["via"], ["axios", "lib"])
v = M.composer_audit({"advisories": {"a/b": [{"title": "t", "affectedVersions": "<2"}]}}, {"a/b"})
is_((v[0]["via"], v[0]["fix"]), (["a/b"], "a version outside <2"))
v = M.npm_audit({"vulnerabilities": {
    "deep": {"isDirect": False, "effects": ["mid"], "fixAvailable": True, "via": [{"title": "t", "severity": "high"}]},
    "mid": {"isDirect": False, "effects": ["top"], "via": ["deep"]},
    "top": {"isDirect": True, "effects": [], "via": ["mid"]}}})
is_([(x["package"], x["via"], x["fix"]) for x in v], [("deep", ["top"], "a lock file refresh")])
PYEOF
)"; RC=$?
eq "versions, requirements and audit formats" "0" "$RC"; [ "$RC" -eq 0 ] || echo "$OUT"

# --- fakes ------------------------------------------------------------------
mkdir -p bin
cat > bin/pnpm <<'EOF'
#!/bin/sh
[ "$npm_config_ignore_pnpmfile" = true ] || touch ran-project-code
[ "$1" = audit ] && echo '{"advisories":{"1":{"module_name":"qs","severity":"high","title":"t","url":"u","patched_versions":">=6.15.0","findings":[{"paths":[".>axios>qs"]}]}}}'
exit 1
EOF
cat > bin/npm <<'EOF'
#!/bin/sh
case "$1 $2" in
  "audit --json") [ -f BROKEN ] && { echo '{"error":{"code":"EAUDIT","summary":"registry down"}}'; exit 1; }; echo '{"vulnerabilities":{}}' ;;
  "view mix@^5.0.0") echo '["5.0.1","5.0.9"]' ;;
  "view mix@latest") echo '{"version":"6.0.0","versions":["5.0.9","6.0.0"]}' ;;
  "view old@latest") echo '{"version":"1.0.0","versions":["1.0.0"],"deprecated":"use new"}' ;;
  "view lodash@latest") echo '{"version":"4.18.1","versions":["3.10.1","4.17.20","4.18.1"]}' ;;
  "view lodash@^4.0.0") echo '"4.18.1"' ;;
  "view lodash@^3.0.0") echo '"3.10.1"' ;;
  "view react@latest") echo '{"version":"19.3.1","versions":["19.2.3","19.3.1"]}' ;;
  "view "*) echo "$2" >> "$WF_TEST_ASKED"; echo '{"version":"1.2.0","versions":["1.0.0","1.1.0","1.2.0"]}' ;;
esac
EOF
cat > bin/docker <<'EOF'
#!/bin/sh
[ -n "$WF_TEST_NO_ROWS" ] && { cat >/dev/null; case "$*" in *" audit "*) echo '{"advisories":[]}' ;; *) echo '[]' ;; esac; exit; }
tar tf - | sort | tr '\n' ' ' > "$WF_TEST_SENT"
case "$*" in
  *" audit "*) echo '{"advisories":{"laravel/framework":[{"title":"t","severity":"medium","link":"u"}]}}' ;;
  *--minor-only*) echo '{"locked":[{"name":"laravel/framework","version":"v8.1.0","latest":"v8.2.0"}]}' ;;
  *" outdated "*) echo '{"locked":[{"name":"laravel/framework","version":"v8.1.0","latest":"v13.0.0"}]}' ;;
esac
EOF
chmod +x bin/*; export WF_TEST_SENT="$SB/sent" WF_TEST_ASKED="$SB/asked"
export HOME="$SB/home"; mkdir -p "$HOME"; unset PIP_INDEX_URL PIP_EXTRA_INDEX_URL PIP_CONFIG_FILE UV_INDEX UV_DEFAULT_INDEX UV_INDEX_URL UV_EXTRA_INDEX_URL

echo "═══ wf-deps: node ═══"
mkdir -p w/app/patches w/app/src w/app/node_modules/{x,react,react-native,stripe,axios,ghost} w/nolock w/broken w/empty
echo '{"dependencies":{"react":"1","react-native":"1","stripe":"1","axios":"1","ghost":"1"}}' > w/app/package.json
touch w/app/patches/stripe+1.0.0.patch w/app/src/a.test.ts; ln -s nowhere.json w/app/src/broken.json
{ printf "lockfileVersion: '9.0'\n\nimporters:\n\n  .:\n    dependencies:\n"
  for d in react:19.2.3 react-native:1.0.0 stripe:1.0.0 axios:1.0.0 ghost:1.2.0; do
    printf "      %s:\n        specifier: ^1\n        version: %s(peer@1.0.0)\n" "${d%%:*}" "${d##*:}"; done
  printf "\npackages:\n"; } > w/app/pnpm-lock.yaml
echo 'import "react"; import "react-native"; import "stripe"; import "axios"' > w/app/src/a.ts
echo '{"dependencies":{"nested":"1"}}' > w/app/node_modules/x/package.json
echo '{"devDependencies":{"mix":"^5.0.0"}}' > w/nolock/package.json
echo '{"dependencies":{"mix":"^5.0.0"}}' > w/broken/package.json; touch w/broken/BROKEN
echo '{"packages":{"node_modules/mix":{"version":"5.0.1"}}}' > w/broken/package-lock.json
echo '{"name":"i18n"}' > w/empty/package.json
BEFORE="$(find w | sort; find w -type f -exec cksum {} + | sort)"
deps --json w > out.json
eq "one unit per manifest with dependencies, none in node_modules" "app broken nolock" "$(q '[.[].unit] | sort | join(" ")')"
app='.[] | select(.unit=="app")'
eq "a plain minor is safe" "safe" "$(q "$app | .outdated[] | select(.name==\"axios\") | .tier")"
eq "a patched package needs care" "care patched" "$(q "$app | .outdated[] | select(.name==\"stripe\") | \"\(.tier) \(.flags[0])\"")"
eq "React belongs to React Native" "care framework" "$(q "$app | .outdated[] | select(.name==\"react\") | \"\(.tier) \(.flags[0])\"")"
eq "a vulnerability names the direct dependency" "qs axios" "$(q "$app | .vulnerabilities[0] | \"\(.package) \(.via[0])\"")"
eq "a name no file mentions is a candidate to remove" "ghost" "$(q "$app | .unreferenced | join(\" \")")"
eq "test files are counted" "1" "$(q "$app | .test_files")"
eq "no lock file: the version its range allows" "mix 5.0.9 6.0.0 unlocked" \
  "$(q '.[] | select(.unit=="nolock") | .outdated[0] | "\(.name) \(.current) \(.latest) \(.flags[0])"')"
eq "no lock file: vulnerabilities unknown, not zero" "null" "$(q '.[] | select(.unit=="nolock") | .vulnerabilities')"
eq "a failed audit: unknown, with its reason" "null audit: npm audit: registry down" \
  "$(q '.[] | select(.unit=="broken") | "\(.vulnerabilities) \(.errors[0])"')"
eq "the lock file gives the version when nothing is installed" "5.0.1" "$(q '.[] | select(.unit=="broken") | .outdated[0].current')"
eq "pnpm does not run the project's pnpmfile, nothing is written, a broken link does no harm" "$BEFORE" "$(find w | sort; find w -type f -exec cksum {} + | sort)"

echo "═══ wf-deps: workspaces and odd node projects ═══"
mkdir -p m/packages/a m/packages/b m/tools/deploy m/bad m/local
echo '{"workspaces":["packages/*"],"dependencies":{"old":"1"}}' > m/package.json
echo '{"dependencies":{"lodash":"^4.0.0"}}' > m/packages/a/package.json
echo '{"dependencies":{"lodash":"^3.0.0","a":"file:../a"}}' > m/packages/b/package.json
echo '{"packages":{"node_modules/lodash":{"version":"4.17.20"},"packages/b/node_modules/lodash":{"version":"3.10.1"},"node_modules/old":{"version":"1.0.0"}}}' > m/package-lock.json
echo '{"dependencies":{"mix":"^5.0.0"}}' > m/tools/deploy/package.json
echo '{"dependencies":' > m/bad/package.json
echo '{"dependencies":{"utils":"file:../utils","lib":"github:me/lib"}}' > m/local/package.json
rm -f asked; deps --json m > out.json; root='.[] | select(.unit==".")'
eq "a folder outside the workspace globs is a project of its own" ". bad local tools/deploy" "$(q '[.[].unit] | sort | join(" ")')"
eq "members on different versions: a row each, with who uses it" "3.10.1 packages/b,4.17.20 packages/a" \
  "$(q "$root | [.outdated[] | select(.name==\"lodash\") | \"\(.current) \(.members[0])\"] | sort | join(\",\")")"
eq "a deprecated package is listed on its latest version too" "deprecated use new" \
  "$(q "$root | .outdated[] | select(.name==\"old\") | \"\(.flags[0]) \(.replacement)\"")"
eq "a package.json that does not parse is reported" "null package.json is not valid JSON" "$(q '.[] | select(.unit=="bad") | "\(.outdated) \(.errors[0])"')"
eq "local and git dependencies are listed, never looked up" "2 " "$(q '.[] | select(.unit=="local") | .skipped | length') $(cat asked 2>/dev/null)"
deps --json m/packages/a > out.json
eq "a member asked for on its own points at its workspace" "null true" "$(q '.[0] | "\(.outdated) \(.errors[0] | contains("audit that folder"))"')"

mkdir -p n/packages/a n/packages/build n/packages/ui shrink bun sub/mod
echo '{"workspaces":["packages/*"]}' > n/package.json; (cd n && git init -q && printf 'node_modules\n' > .gitignore)
echo '{"dependencies":{"lodash":"^4.0.0","ui":"*"}}' > n/packages/a/package.json
echo '{"dependencies":{"lodash":"^3.0.0"}}' > n/packages/build/package.json; echo '{"name":"ui"}' > n/packages/ui/package.json
rm -f asked; deps --json n > out.json
eq "no lock file: each member's range, a member called build, no lookup of a sibling" "3.10.1 packages/build | ui (*) | " \
  "$(q '.[0] | [.outdated[] | "\(.current) \(.members | join(","))"] + .skipped | join(" | ")') | $(cat asked 2>/dev/null)"
echo '{"dependencies":{"mix":"^5.0.0","react-native":"1"}}' > shrink/package.json
echo '{"packages":{"node_modules/mix":{"version":"5.0.1"},"node_modules/react-native":{"version":"1.0.0"}}}' > shrink/npm-shrinkwrap.json
deps --json shrink > out.json
eq "npm-shrinkwrap.json is a lock file" "npm-shrinkwrap.json [] 5.0.1" "$(q '.[0] | "\(.lockfile) \(.vulnerabilities) \(.outdated[] | select(.name=="mix") | .current)"')"
eq "React Native not installed: nothing is safe, and it says why" "0 true" \
  "$(q '.[0] | "\([.outdated[] | select(.tier=="safe")] | length) \(.errors[0] | contains("not installed"))"')"
echo '{"dependencies":{"mix":"^5.0.0"}}' > bun/package.json; touch bun/bun.lock
deps --json bun > out.json; eq "bun is reported as not read" "null bun" "$(q '.[0] | "\(.outdated) \(.manager)"')"
echo '{"dependencies":{"mix":"^5.0.0"}}' > sub/mod/package.json; echo 'gitdir: /x/.git/worktrees/copy/modules/mod' > sub/mod/.git
deps --json sub > out.json; eq "a submodule of a worktree is audited" "mod" "$(q '.[].unit')"

echo "═══ wf-deps: php, python and the rest ═══"
mkdir -p p y g
echo '{"require":{"php":"^8.1","laravel/framework":"^8.0"}}' > p/composer.json; echo '{}' > p/composer.lock; echo secret > p/auth.json
deps --json --docker p > out.json
if command -v php >/dev/null 2>&1; then echo "  (skipped: this machine has PHP, so Composer runs on it)"; else
eq "Composer in Docker: compatible and latest" "v8.2.0 v13.0.0 major" "$(q '.[0].outdated[0] | "\(.compatible) \(.latest) \(.gap)"')"
eq "its vulnerabilities, with npm's severity names" "moderate" "$(q '.[0].vulnerabilities[0].severity')"
eq "only the manifest and the lock file are sent" "composer.json composer.lock " "$(cat sent)"
WF_TEST_NO_ROWS=1 deps --json --docker p > out.json
eq "Composer with nothing to show is a clean result" "[] []" "$(q '.[0] | "\(.outdated) \(.vulnerabilities)"')"
deps --json p > out.json
eq "without PHP nor --docker: unknown, and how to fix it" "null true" "$(q '.[0] | "\(.outdated) \(.errors[0] | contains("--docker"))"')"
fi
mkdir -p pypi/fast/1.0.0 pypi/loose
echo '{"info":{"version":"1.1.0"},"releases":{"1.0.0":[{}],"1.1.0":[{}]}}' > pypi/fast/json
echo '{"vulnerabilities":[{"id":"PYSEC-1","summary":"s","fixed_in":["1.0.1"]}]}' > pypi/fast/1.0.0/json
echo '{"info":{"version":"3.0.0"},"releases":{}}' > pypi/loose/json
printf 'fast==1.0.0\nloose>=2\n' > y/requirements.txt
deps --json y > out.json
eq "a pinned package: gap and vulnerability" "safe 1.1.0 PYSEC" "$(q '.[0] | "\(.outdated[0].tier) \(.outdated[0].compatible) \(if .vulnerabilities[0].fixed=="1.0.1" then "PYSEC" else "" end)"')"
eq "an unpinned one: flagged, its vulnerabilities unknown" "unpinned true" \
  "$(q '.[0] | "\(.outdated[1].flags[0]) \(.errors[0] | contains("loose: vulnerabilities unknown"))"')"
eq "some checked and none vulnerable is not zero" "null 1 of 2" "$(printf 'loose>=2\nsafe==1.0.0\n' > y/requirements.txt; mkdir -p pypi/safe/1.0.0
  echo '{"info":{"version":"1.0.0"},"releases":{}}' > pypi/safe/json; echo '{"vulnerabilities":[]}' > pypi/safe/1.0.0/json
  deps --json y > out.json; q '.[0] | "\(.vulnerabilities) \(.scope | capture("(?<n>[0-9]+ of [0-9]+)").n)"')"
mkdir -p r/requirements s v; echo '-r ../extra.in' > r/requirements/base.txt; echo 'fast==1.0.0' > r/extra.in; touch s/setup.py v/Pipfile
deps --json r > out.json; eq "requirements/ and what it includes" "1 fast" "$(q '"\(length) \(.[0].outdated[0].name)"')"
deps --json s v > out.json; eq "setup.py and Pipfile are reported, not skipped" "setuptools pipenv" "$(q '[.[].ecosystem] | join(" ")')"
mkdir -p u/packages/api c/requirements tool; printf '[tool.uv.workspace]\nmembers = ["packages/*"]\n' > u/pyproject.toml
printf '[project]\nname = "api"\ndependencies = ["fast>=1"]\n' > u/packages/api/pyproject.toml
printf '[[package]]\nname = "fast"\nversion = "1.0.0"\nsource = { registry = "https://pypi.org/simple" }\n' > u/uv.lock
deps --json u > out.json; eq "a uv member takes its versions from the root's lock" "../../uv.lock 1.0.0 0" "$(q '.[0] | "\(.lockfile) \(.outdated[0].current) \(.outdated[0].flags | length)"')"
printf -- '-c constraints.txt\nfast\n' > c/requirements/base.txt; printf 'fast==1.0.0\nloose==3.0.0\n' > c/requirements/constraints.txt
deps --json c > out.json; eq "constraints fix versions and add no dependency" "1 1.0.0" "$(q '.[0] | "\(.direct) \(.outdated[0].current)"')"
echo '[tool.ruff]' > tool/pyproject.toml; touch tool/Pipfile
deps --json tool > out.json; eq "a pyproject that only configures tools is no audit" "pipenv null" "$(q '.[] | "\(.ecosystem) \(.vulnerabilities)"')"
printf 'fast==1.0.0\r\n' | iconv -f UTF-8 -t UTF-16 > y/requirements.txt; deps --json y > out.json
eq "a UTF-16 requirements file" "1" "$(q '.[0].direct')"
echo 'fast==1.0.0' > y/requirements.txt; mkdir -p y/.venv; touch y/.venv/pyvenv.cfg
printf '[global]\nextra-index-url = https://a.test\n' > y/.venv/pip.conf; deps --json y > out.json
eq "the virtualenv's own index counts" "null" "$(q '.[0].outdated')"; rm -rf y/.venv
PIP_EXTRA_INDEX_URL="https://pypi.org/simple https://a.test" deps --json y > out.json
eq "so does the one in the environment" "null" "$(q '.[0].outdated')"
printf -- '--extra-index-url https://pypi.acme.test\nfast==1.0.0\n' > y/requirements.txt; deps --json y > out.json
eq "a private index: nothing is looked up on PyPI" "null" "$(q '.[0].outdated')"
touch g/go.mod; deps --json g > out.json
eq "an ecosystem with no reader is reported, not skipped" "go null" "$(q '.[0] | "\(.ecosystem) \(.outdated)"')"

echo "═══ wf-deps: worktrees and usage ═══"
mkdir -p t/main t/copy; cp w/nolock/package.json t/main/; cp w/nolock/package.json t/copy/
echo "gitdir: /x/.git/worktrees/copy" > t/copy/.git; deps --json t > out.json
eq "a linked worktree is the same project: skipped" "main" "$(q '[.[].unit] | join(" ")')"
deps --json t/copy > out.json; eq "unless it is the one asked for" "1" "$(q length)"
deps w | grep -q 'vulnerabilities: UNKNOWN'; eq "the summary says UNKNOWN" "0" "$?"
mkdir none; deps none >/dev/null 2>&1; eq "no manifest: exit 1" "1" "$?"
deps --nope >/dev/null 2>&1; eq "unknown option: exit 2" "2" "$?"
eq "no __pycache__ next to the scripts" "" "$(ls -d "$REPO/scripts/__pycache__" 2>/dev/null)"

echo "═══════════════════════════"
echo "  ✅ $PASS   ❌ $FAIL"
cd /; rm -rf "$SB"
[ "$FAIL" -eq 0 ]
