#!/bin/bash
#
# Validates install.sh against a sandbox HOME. It never touches the real ~/.claude.
#
# Usage:  ./tests/test-install.sh
#
# Covers the failure modes that motivated Phase 0 of the harness migration
# (docs/plan-harness-migration.md): orphaned commands, a global config that
# never received repo_path, and the CLAUDE.md block that stayed frozen.
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SB="$(mktemp -d)"
PASS=0; FAIL=0
ok()   { echo "  ✅ $1"; PASS=$((PASS+1)); }
bad()  { echo "  ❌ $1"; FAIL=$((FAIL+1)); }
check(){ if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }

# The suite runs from work branches and worktrees, which install.sh refuses
# without --force (CASE 9 tests that guard on its own sandbox).
export WF_INSTALL_FORCE=1
# repo_path names the main checkout, also when the suite runs from a worktree.
COMMON="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
GITDIR="$(git -C "$REPO" rev-parse --path-format=absolute --git-dir 2>/dev/null)"
MAIN_REPO="$REPO"
[ -n "$COMMON" ] && [ "$COMMON" != "$GITDIR" ] && MAIN_REPO="${COMMON%/.git}"

echo "═══ CASE 1 — clean install ═══"
HOME="$SB" "$REPO/install.sh" >/dev/null 2>&1 || echo "  (install returned $?)"
C="$SB/.claude"
NCMD=$(ls "$REPO"/commands/wf*.md | wc -l | tr -d ' ')   # derived: parallel branches add commands
check "commands installed ($NCMD)"         "[ \$(ls $C/commands/wf*.md | wc -l) -eq $NCMD ]"
check "board modules installed"          "[ -f $C/scripts/wf_board_model.py ] && [ -f $C/scripts/wf_board_scope.py ] && [ -f $C/scripts/wf_board_parse.py ] && [ -f $C/scripts/wf_board_tickets.py ] && [ -x $C/scripts/wf-board.py ]"
check "the installed wf-deps finds its modules" "python3 -I -B $C/scripts/wf-deps.py --help"
check "the /wf-deps row in CLAUDE.md"     "grep -q '/wf-deps' $C/CLAUDE.md"
check "the installed wf-sessions finds its Python" "HOME=$SB bash $C/scripts/wf-sessions.sh"
check "the /wf-sessions row in CLAUDE.md" "grep -q '/wf-sessions' $C/CLAUDE.md"
check "the installed wf-clean finds its modules" "HOME=$SB bash $C/scripts/wf-clean.sh --help"
check "the /wf-clean row in CLAUDE.md"    "grep -q '/wf-clean' $C/CLAUDE.md"
check "the rule after a merge in CLAUDE.md" "grep -q '^### After merging a ticket' $C/CLAUDE.md && grep -q '^## After a merge' $C/commands/wf-clean.md"
check "templates installed"               "[ -f $C/workflow/templates/wf-board.html ] && [ -f $C/workflow/templates/backlog.md ]"
check "the /wf-board row in CLAUDE.md"        "grep -q '/wf-board' $C/CLAUDE.md"
mkdir -p "$SB/proj"; printf '### P-1 — One\n\n**Status:** ready · **Horizon:** now\n' > "$SB/proj/BACKLOG.md"
check "the installed board finds its template and writes the page" \
  "P=\"\$(HOME=$SB bash $C/scripts/wf-board.sh --no-open $SB/proj 2>/dev/null | tail -1)\"; case \"\$P\" in $C/workflow/boards/proj-*.html) grep -q P-1 \"\$P\" ;; *) false ;; esac"
check "backlog guide installed"          "[ -s $C/workflow/guides/backlog.md ]"
check "documentation guide installed"    "[ -s $C/workflow/guides/documentation.md ]"
check "wf-commit.md installed"           "[ -f $C/commands/wf-commit.md ]"
check "wf-deploy.md installed"           "[ -f $C/commands/wf-deploy.md ]"
check "review rounds guide installed"    "[ -s $C/workflow/guides/review-rounds.md ]"
check "wf-review.sh installed, executable" "[ -x $C/scripts/wf-review.sh ]"
check "CLAUDE.md starts the review rounds" "grep -q 'guides/review-rounds.md' $C/CLAUDE.md"
check "spec comparison guide and script installed" "[ -s $C/workflow/guides/spec-comparison.md ] && [ -x $C/scripts/wf-compare.sh ]"
check "CLAUDE.md compares the spec before a merge" "grep -q 'guides/spec-comparison.md' $C/CLAUDE.md"
check "responsibilities guide installed" "[ -s $C/workflow/guides/responsibilities.md ]"
check "improvements.md created"          "[ -s $C/workflow/improvements.md ]"
check "repo_path written"                "[ \"\$(jq -r .repo_path $C/workflow/config.json)\" = \"$MAIN_REPO\" ]"
check "telemetry hook copied"            "[ -x $C/hooks/wf-telemetry.sh ]"
check "hooks registered in settings"     "[ \$(jq '[.hooks[][].hooks[].command] | map(select(contains(\"wf-telemetry\"))) | length' $C/settings.json) -eq 4 ]"
check "wf-shape registered on PostToolUse" "[ \$(jq '[.hooks.PostToolUse[].hooks[].command] | map(select(contains(\"wf-shape\"))) | length' $C/settings.json) -eq 1 ]"
check "wf-ready registered on Stop"     "[ \$(jq '[.hooks.Stop[].hooks[].command] | map(select(contains(\"wf-ready\"))) | length' $C/settings.json) -eq 1 ]"
check "wf-ready registered on Notification" "[ \$(jq '[.hooks.Notification[].hooks[].command] | map(select(contains(\"wf-ready\"))) | length' $C/settings.json) -eq 1 ]"
check "wf-merge-check copied"            "[ -x $C/hooks/wf-merge-check.sh ] && [ -f $C/scripts/wf-merge-rules.sh ]"
check "wf-merge-check on PreToolUse, Bash only" "[ \$(jq '[.hooks.PreToolUse[] | select(.matcher == \"Bash\") | .hooks[].command] | map(select(contains(\"wf-merge-check\"))) | length' $C/settings.json) -eq 1 ]"
check "wf-merge-check on PostToolUse, Bash only" "[ \$(jq '[.hooks.PostToolUse[] | select(.matcher == \"Bash\") | .hooks[].command] | map(select(contains(\"wf-merge-check\"))) | length' $C/settings.json) -eq 1 ]"
check "CLAUDE.md lists wf-deploy"        "grep -q 'wf-deploy' $C/CLAUDE.md"
check "CLAUDE.md lists wf-init"          "grep -q 'wf-init' $C/CLAUDE.md"

echo "═══ CASE 2 — --check after a clean install ═══"
OUT="$(HOME="$SB" "$REPO/install.sh" --check 2>&1)"; RC=$?
check "--check exits 0"                  "[ $RC -eq 0 ]"
check "--check reports no divergences"   "echo \"\$OUT\" | grep -q 'No divergences'"

echo "═══ CASE 3 — preexisting global config WITHOUT repo_path (the real case) ═══"
echo '{"preferences":{"language":"es"},"my_key":42}' > "$C/workflow/config.json"
HOME="$SB" "$REPO/install.sh" >/dev/null 2>&1
check "repo_path was merged"             "[ \"\$(jq -r .repo_path $C/workflow/config.json)\" = \"$MAIN_REPO\" ]"
check "preexisting keys preserved"       "[ \$(jq -r .my_key $C/workflow/config.json) -eq 42 ]"

echo "═══ CASE 4 — CLAUDE.md with an old block + the user's own content ═══"
cat > "$C/CLAUDE.md" << 'EOD'
# My personal notes
This is my own content that must NOT be touched.

<!-- claude-workflow -->
## Dev Workflow System
| `/wf-refine` | old |
<!-- /claude-workflow -->

## Another section of mine
This must survive too.
EOD
HOME="$SB" "$REPO/install.sh" >/dev/null 2>&1
check "preceding content preserved"      "grep -q 'my own content that must NOT be touched' $C/CLAUDE.md"
check "following content preserved"      "grep -q 'This must survive too' $C/CLAUDE.md"
check "block regenerated (wf-deploy)"    "grep -q 'wf-deploy' $C/CLAUDE.md"
check "no duplicated block"              "[ \$(grep -c '^<!-- claude-workflow -->' $C/CLAUDE.md) -eq 1 ]"
check "single closing marker"            "[ \$(grep -c '^<!-- /claude-workflow -->' $C/CLAUDE.md) -eq 1 ]"

echo "═══ CASE 5 — settings.json with third-party hooks ═══"
jq '.hooks.Stop += [{"hooks":[{"type":"command","command":"afplay /System/Library/Sounds/Ping.aiff"}]}]' \
   "$C/settings.json" > "$C/s.tmp" && mv "$C/s.tmp" "$C/settings.json"
HOME="$SB" "$REPO/install.sh" >/dev/null 2>&1
check "third-party hook preserved"       "grep -q 'afplay' $C/settings.json"
check "telemetry not duplicated"         "[ \$(jq '[.hooks[][].hooks[].command] | map(select(contains(\"wf-telemetry\"))) | length' $C/settings.json) -eq 4 ]"
check "wf-merge-check not duplicated"    "[ \$(jq '[.hooks[][].hooks[].command] | map(select(contains(\"wf-merge-check\"))) | length' $C/settings.json) -eq 2 ]"

echo "═══ CASE 6 — --check detects orphans and divergences ═══"
echo "# command with no origin in the repo" > "$C/commands/wf-invented.md"
echo "modified" >> "$C/commands/wf-test.md"
echo "<!-- modified -->" >> "$C/workflow/templates/wf-board.html"
OUT="$(HOME="$SB" "$REPO/install.sh" --check 2>&1)"; RC=$?
check "--check exits 1"                  "[ $RC -eq 1 ]"
check "detects the orphan"               "echo \"\$OUT\" | grep -q 'orphan.*wf-invented'"
check "detects the divergent file"       "echo \"\$OUT\" | grep -q 'differs: wf-test.md'"
check "detects a changed page template"   "echo \"\$OUT\" | grep -q 'wf-board.html'"

echo "═══ CASE 7 — versioning ═══"
rm -f "$C/commands/wf-invented.md"
HOME="$SB" "$REPO/install.sh" >/dev/null 2>&1
V="$(cat "$REPO/VERSION" | tr -d '[:space:]')"
check "installed_version stamped"        "[ \"\$(jq -r '.installed_version' $C/workflow/config.json)\" = \"$V\" ]"
check "installed_commit stamped"         "[ \"\$(jq -r '.installed_commit' $C/workflow/config.json)\" = \"$(git -C "$REPO" rev-parse HEAD)\" ]"
check "dead 'preferences' key removed"   "[ \"\$(jq -r '.preferences // \"gone\"' $C/workflow/config.json)\" = \"gone\" ]"
check "dead 'projects' key removed"      "[ \"\$(jq -r '.projects // \"gone\"' $C/workflow/config.json)\" = \"gone\" ]"
check "SessionStart hook not registered" "! jq -e '.hooks.SessionStart' $C/settings.json >/dev/null 2>&1"
check "stale wf-version.sh hook removed"  "[ ! -f $C/hooks/wf-version.sh ]"
check "--check reports the version"      "HOME=$SB $REPO/install.sh --check 2>&1 | grep -q 'version: repo $V'"

# Upgrade path from 0.5.1, which did register a SessionStart hook: reinstalling
# has to remove it, not leave it firing forever against a deleted script.
jq '.hooks.SessionStart = [{"hooks":[{"type":"command","command":"'"$C"'/hooks/wf-version.sh"}]}]' \
   "$C/settings.json" > "$C/s.tmp" && mv "$C/s.tmp" "$C/settings.json"
touch "$C/hooks/wf-version.sh"
HOME="$SB" "$REPO/install.sh" >/dev/null 2>&1
check "upgrade strips the old SessionStart" "! jq -e '.hooks.SessionStart' $C/settings.json >/dev/null 2>&1"
check "upgrade deletes the old hook file"   "[ ! -f $C/hooks/wf-version.sh ]"

# The same reinstall must not disturb a SessionStart hook the user owns.
jq '.hooks.SessionStart = [{"hooks":[{"type":"command","command":"my-own-thing"}]}]' \
   "$C/settings.json" > "$C/s.tmp" && mv "$C/s.tmp" "$C/settings.json"
HOME="$SB" "$REPO/install.sh" >/dev/null 2>&1
check "third-party SessionStart survives"   "grep -q 'my-own-thing' $C/settings.json"

echo "═══ CASE 8 — a machine without jq ═══"
# The one machine that most needs a clear diagnosis is the one missing jq.
# --check used to abort there with no message and exit 127, because the version
# lookup failed under `set -e`.
BIN="$(mktemp -d)"
for t in bash cat tr find basename diff git sed grep wc mktemp mv rm ls dirname sort comm awk; do
  p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$BIN/$t"
done
HOME="$SB" "$REPO/install.sh" >/dev/null 2>&1
OUT="$(PATH="$BIN" HOME="$SB" "$REPO/install.sh" --check 2>&1)"; RC=$?
check "--check without jq doesn't abort"  "[ $RC -ne 127 ]"
check "--check without jq explains why"   "echo \"\$OUT\" | grep -q 'jq is not installed'"
check "--check without jq: no false drift" "! echo \"\$OUT\" | grep -q 'installed version does not match'"
rm -rf "$BIN"

echo "═══ CASE 9 — installing from anything but main ═══"
# A git sandbox holding this working tree (uncommitted edits included), with
# main as its branch and a local origin/main ref. Physical path, so the
# worktree case compares against what git reports.
G="$(cd "$(mktemp -d)" && pwd -P)"
R="$G/repo"; mkdir -p "$R"
(cd "$REPO" && git ls-files -co --exclude-standard -z | xargs -0 tar cf -) | (cd "$R" && tar xf -)
gq() { git -C "$R" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@" >/dev/null 2>&1; }
gq init -q -b main; gq add -A; gq commit -q -m base
gq update-ref refs/remotes/origin/main HEAD
# One fresh HOME per run: whether anything was written is the assertion.
inst() { local h="$G/home$1"; shift; mkdir -p "$h"; HOME="$h" "$@" </dev/null; }

OUT="$(inst 1 env -u WF_INSTALL_FORCE "$R/install.sh" 2>&1)"; RC=$?
check "on main = origin/main: installs"        "[ $RC -eq 0 ]"
check "on main = origin/main: no warning"      "! echo \"\$OUT\" | grep -q 'Not installing from main'"
check "main checkout: repo_path is the repo"   "[ \"\$(jq -r .repo_path $G/home1/.claude/workflow/config.json)\" = \"$R\" ]"

gq checkout -q -b feature-x
OUT="$(inst 2 env -u WF_INSTALL_FORCE "$R/install.sh" 2>&1)"; RC=$?
check "branch, no terminal: exits 2"           "[ $RC -eq 2 ]"
check "branch: names the branch"               "echo \"\$OUT\" | grep -q 'on feature-x, not main'"
check "branch: names the way past it"          "echo \"\$OUT\" | grep -q -- '--force or WF_INSTALL_FORCE=1'"
check "branch: nothing installed"              "[ ! -e $G/home2/.claude/workflow/config.json ] && [ ! -e $G/home2/.claude/CLAUDE.md ]"

OUT="$(inst 3 env -u WF_INSTALL_FORCE "$R/install.sh" --force 2>&1)"; RC=$?
check "branch + --force: installs"             "[ $RC -eq 0 ] && [ -s $G/home3/.claude/workflow/config.json ]"
OUT="$(inst 4 env WF_INSTALL_FORCE=1 "$R/install.sh" 2>&1)"; RC=$?
check "branch + WF_INSTALL_FORCE=1: installs"  "[ $RC -eq 0 ] && [ -s $G/home4/.claude/workflow/config.json ]"
OUT="$(inst 3 env -u WF_INSTALL_FORCE "$R/install.sh" --check 2>&1)"; RC=$?
check "branch + --check: not blocked"          "[ $RC -ne 2 ] && ! echo \"\$OUT\" | grep -q 'Not installing from main'"

gq checkout -q main
echo "local only" > "$R/LOCAL-ONLY"; gq add LOCAL-ONLY; gq commit -q -m unpushed
OUT="$(inst 5 env -u WF_INSTALL_FORCE "$R/install.sh" 2>&1)"; RC=$?
check "main ahead of origin/main: exits 2"     "[ $RC -eq 2 ]"
check "main ahead: says what is unpushed"      "echo \"\$OUT\" | grep -q '1 commit(s) that are not in origin/main'"
gq reset -q --hard origin/main

# main behind origin/main: what only origin has would be dropped.
gq commit -q --allow-empty -m upstream; gq update-ref refs/remotes/origin/main HEAD; gq reset -q --hard HEAD~1
OUT="$(inst 8 env -u WF_INSTALL_FORCE "$R/install.sh" 2>&1)"; RC=$?
check "main behind origin/main: exits 2"       "[ $RC -eq 2 ] && echo \"\$OUT\" | grep -q '1 commit(s) behind origin/main'"
gq reset -q --hard origin/main

gq checkout -q --detach HEAD
OUT="$(inst 9 env -u WF_INSTALL_FORCE "$R/install.sh" 2>&1)"; RC=$?
check "detached HEAD: exits 2"                 "[ $RC -eq 2 ] && echo \"\$OUT\" | grep -q 'on a detached HEAD, not main'"
gq checkout -q main

gq update-ref -d refs/remotes/origin/main
OUT="$(inst 10 env -u WF_INSTALL_FORCE "$R/install.sh" 2>&1)"; RC=$?
check "main with no origin/main ref: installs" "[ $RC -eq 0 ] && ! echo \"\$OUT\" | grep -q 'Not installing from main'"
gq update-ref refs/remotes/origin/main HEAD

gq checkout -q feature-x
OUT="$(inst 11 env -u WF_INSTALL_FORCE "$R/install.sh" --force --check 2>&1)"; RC=$?
check "--force --check: only checks"           "[ $RC -ne 2 ] && echo \"\$OUT\" | grep -q 'Comparing repo vs installed' && [ ! -e $G/home11/.claude/workflow/config.json ]"

# The prompt, through a pseudo-terminal. The pause lets the answer arrive
# before script(1) passes on the end of input.
if script -q /dev/null true </dev/null >/dev/null 2>&1; then
  tty_inst() { local h="$G/home$1"; mkdir -p "$h"; (sleep 1; printf '%s\n' "$2"; sleep 1) |
    HOME="$h" script -q /dev/null env -u WF_INSTALL_FORCE "$R/install.sh" 2>&1 | tr -d '\r'; }
  OUT="$(tty_inst 12 y)"
  check "terminal, answer y: installs"         "echo \"\$OUT\" | grep -q 'Install anyway' && [ -s $G/home12/.claude/workflow/config.json ]"
  OUT="$(tty_inst 13 n)"
  check "terminal, answer n: nothing installed" "echo \"\$OUT\" | grep -q 'Nothing installed' && [ ! -e $G/home13/.claude/workflow/config.json ]"
else
  echo "  (script(1) unavailable: terminal prompt not exercised)"
fi
gq checkout -q main

# A copy unpacked inside another repository is not a checkout of its own:
# the outer repository's branch must not block it.
O="$G/outer"; mkdir -p "$O"; git -C "$O" init -q -b feat
cp -R "$R" "$O/claude-workflow"; rm -rf "$O/claude-workflow/.git"
mkdir -p "$G/home14/.claude/workflow"; echo '{"installed_commit":"old"}' > "$G/home14/.claude/workflow/config.json"
OUT="$(inst 14 env -u WF_INSTALL_FORCE "$O/claude-workflow/install.sh" 2>&1)"; RC=$?
check "copy inside another repo: installs"     "[ $RC -eq 0 ] && ! echo \"\$OUT\" | grep -q 'Not installing from main'"
check "a copy records no commit, and drops an old one" "jq -e '.installed_version and (has(\"installed_commit\") | not)' $G/home14/.claude/workflow/config.json"

echo "═══ CASE 10 — repo_path from a worktree ═══"
W="$G/wt/claude-workflow"
gq worktree add -q -b ticket-x "$W" main
OUT="$(inst 6 env -u WF_INSTALL_FORCE "$W/install.sh" --force 2>&1)"; RC=$?
check "worktree install succeeds"              "[ $RC -eq 0 ]"
check "repo_path is the main checkout"         "[ \"\$(jq -r .repo_path $G/home6/.claude/workflow/config.json)\" = \"$R\" ]"
check "files still come from the worktree"     "echo \"\$OUT\" | grep -q 'Installing claude-workflow from $W'"
OUT="$(inst 7 env -u WF_INSTALL_FORCE "$W/install.sh" 2>&1)"; RC=$?
check "worktree on its branch: warned, exits 2" "[ $RC -eq 2 ] && echo \"\$OUT\" | grep -q 'on ticket-x, not main'"
check "worktree: names the main checkout"     "echo \"\$OUT\" | grep -q '→ $R/install.sh'"

echo "═══ CASE 11 — wf-update ═══"
# The repo sits on a work branch with uncommitted work; its origin is ahead.
gq checkout -q main; git clone -q --bare "$R" "$G/origin.git"; gq remote add origin "$G/origin.git"
H="$G/home20"; IC="$H/.claude"
inst 20 "$R/install.sh" >/dev/null 2>&1
echo "one" >> "$R/guides/checks.md"; echo 99.0.0 > "$R/VERSION"; gq commit -q -am one; gq push -q origin main
gq checkout -q -B work HEAD~1; echo dirty > "$R/dirty.txt"
upd() { OUT="$(inst 20 env -u WF_INSTALL_FORCE bash "$IC/scripts/wf-update.sh" "$@" 2>&1)"; RC=$?; }
upd
check "installs origin/main from a work branch" "[ $RC -eq 0 ] && [ \"\$(tail -1 $IC/workflow/guides/checks.md)\" = one ]"
check "says what it updates, and only that"     "[ \"\$(echo \"\$OUT\" | grep -cE '^  (new|updated|CONFLICT)')\" = 1 ] && echo \"\$OUT\" | grep -q 'updated  guides/checks.md'"
check "the checkout keeps its branch and work"  "[ \"\$(git -C $R branch --show-current)\" = work ] && [ -f $R/dirty.txt ]"
check "no worktree is left behind"              "[ \"\$(git -C $R worktree list | grep -c detached)\" = 0 ]"
check "repo_path is still the main checkout"    "[ \"\$(jq -r .repo_path $IC/workflow/config.json)\" = \"$R\" ]"
check "installed_commit is the one of main"     "[ \"\$(jq -r .installed_commit $IC/workflow/config.json)\" = \"$(git -C "$R" rev-parse main)\" ]"
jq -n --argjson n "$(date +%s)" '{last_fetch:$n}' > "$IC/workflow/.version-check"   # no background fetch
OUT="$(inst 20 bash "$IC/scripts/wf-lib.sh" version-notice 2>&1)"
check "no notice after it, with the checkout behind" "[ -z \"\$OUT\" ]"
upd; check "again: no file changes"             "[ $RC -eq 0 ] && echo \"\$OUT\" | grep -q 'no file changes'"
NEW="$(git -C "$R" -c user.name=t -c user.email=t@t commit-tree 'main^{tree}' -p main~1 -m rewritten)"
gq push -f origin "$NEW:refs/heads/main"
upd; check "main rewritten on origin: followed" "[ $RC -eq 0 ] && [ \"\$(jq -r .installed_commit $IC/workflow/config.json)\" = \"$NEW\" ]"
RU="$(dirname "$R")/$(basename "$R" | tr '[:lower:]' '[:upper:]')"
if [ -d "$RU" ]; then   # macOS: the same folder in another case
  jq --arg p "$RU" '.repo_path = $p' "$IC/workflow/config.json" > "$G/s" && mv "$G/s" "$IC/workflow/config.json"
  upd; check "repo_path in another case: accepted" "[ $RC -eq 0 ]"
  inst 21 "$RU/install.sh" >/dev/null 2>&1
  check "installed from a path in another case: commit recorded" "jq -e .installed_commit $G/home21/.claude/workflow/config.json"
fi
# Every folder with a file wf-update installs is one the update notice watches.
eval "$(sed -n '/^target() {/,/^}/p' "$REPO/scripts/wf-update.sh")"
SHIPPED="$(sed -n 's/^  local shipped="\(.*\)"$/\1/p' "$REPO/scripts/wf-lib.sh")"
unwatched() {   # a function: bash 3.2 cannot read a `case` inside $( )
  local p
  while IFS= read -r p; do
    [ -n "$(target "$p")" ] || continue
    case " $SHIPPED " in *" ${p%%/*} "*) ;; *) echo "$p" ;; esac
  done
}
MISSED="$(git -C "$REPO" ls-files | unwatched)"
check "the update notice watches all that is installed" "[ -n \"$SHIPPED\" ] && [ -z \"$MISSED\" ]"
echo "by hand" >> "$IC/commands/wf.md"; rm "$IC/commands/wf-jira.md"
upd
check "a file edited by hand: exit 3, named"    "[ $RC -eq 3 ] && echo \"\$OUT\" | grep -q 'CONFLICT commands/wf.md'"
check "a conflict installs nothing"             "[ ! -f $IC/commands/wf-jira.md ] && grep -q 'by hand' $IC/commands/wf.md"
upd --replace
check "--replace: installed"                    "[ $RC -eq 0 ] && [ -f $IC/commands/wf-jira.md ] && ! grep -q 'by hand' $IC/commands/wf.md"
check "--replace: the old file is saved"        "grep -q 'by hand' $IC/workflow/backups/update-*/commands/wf.md"
sed -i.bak 's/^### Improving the system$/### Mine/' "$IC/CLAUDE.md"; echo "outside" >> "$IC/CLAUDE.md"
upd; check "the section of CLAUDE.md edited: exit 3" "[ $RC -eq 3 ] && echo \"\$OUT\" | grep -q 'CONFLICT the section of CLAUDE.md'"
upd --replace; check "text outside the section stays" "[ $RC -eq 0 ] && grep -q '^outside' $IC/CLAUDE.md && ! grep -q '^### Mine' $IC/CLAUDE.md"
sed -i.bak 's/^<!-- claude-workflow -->$/<!-- claude-workflow --> /; s/^### Improving the system$/### Mine/' "$IC/CLAUDE.md"
upd; check "a section with an inexact marker: exit 3" "[ $RC -eq 3 ] && grep -q '^### Mine' $IC/CLAUDE.md"
upd --replace
echo mine > "$IC/commands/wf-mine.md"
upd; check "a command main does not have: told, kept, exit 0" "[ $RC -eq 0 ] && echo \"\$OUT\" | grep -q 'wf-mine.md' && [ -f $IC/commands/wf-mine.md ]"
rm "$IC/commands/wf-mine.md"
jq 'del(.hooks)' "$IC/settings.json" > "$G/s" && mv "$G/s" "$IC/settings.json"
upd; check "hooks lost from settings.json come back" "[ $RC -eq 0 ] && grep -q wf-session-guard.sh $IC/settings.json"
upd; check "settings.json unchanged: not mentioned" "[ $RC -eq 0 ] && ! echo \"\$OUT\" | grep -q 'settings.json'"
jq '.statusLine.padding = 2' "$IC/settings.json" > "$G/s" && mv "$G/s" "$IC/settings.json"
upd; check "settings.json rewritten: told and saved" "[ $RC -eq 0 ] && echo \"\$OUT\" | grep -q 'updated  settings.json' && grep -lq padding $IC/workflow/backups/update-*/settings.json"
N="$(ls -d "$IC"/workflow/backups/update-* | wc -l)"; upd
check "nothing to save: no folder left behind" "[ $RC -eq 0 ] && [ \"\$(ls -d $IC/workflow/backups/update-* | wc -l)\" = \"$N\" ]"
mkdir "$G/bin"; printf '#!/bin/sh\nexit 1\n' > "$G/bin/chmod"; chmod +x "$G/bin/chmod"
jq '.installed_commit = "before"' "$IC/workflow/config.json" > "$G/s" && mv "$G/s" "$IC/workflow/config.json"
echo "by hand 2" >> "$IC/commands/wf.md"; PATH="$G/bin:$PATH" upd --replace
AT="$(echo "$OUT" | sed -n 's/^Previous versions saved in //p')"
check "a failed install: exit 1, says where the copies are" "[ $RC -eq 1 ] && grep -q 'by hand 2' '$AT/commands/wf.md' && [ -f '$AT/settings.json' ]"
check "a failed install is not recorded as done" "[ \"\$(jq -r .installed_commit $IC/workflow/config.json)\" = before ]"
upd
git -C "$R" show main~1:guides/checks.md > "$IC/workflow/guides/checks.md"
mkdir "$G/gone"; OUT="$(cd "$G/gone" && rmdir "$G/gone" && inst 20 bash "$IC/scripts/wf-update.sh" 2>&1)"; RC=$?
check "from a folder that is gone: no false conflict" "[ $RC -eq 0 ] && ! echo \"\$OUT\" | grep -q CONFLICT"
git clone -q --separate-git-dir "$G/sep.git" "$G/origin.git" "$G/sep"
jq --arg p "$G/sep" '.repo_path = $p' "$IC/workflow/config.json" > "$G/s" && mv "$G/s" "$IC/workflow/config.json"
upd; check "a separate git dir: repo_path is kept" "[ $RC -eq 0 ] && [ \"\$(jq -r .repo_path $IC/workflow/config.json)\" = \"$G/sep\" ]"
# A copy without its own .git, inside another repository that even has an origin/main.
git clone -q "$G/origin.git" "$G/outer2"; mkdir "$G/outer2/copy"; cp "$R/install.sh" "$R/VERSION" "$G/outer2/copy/"
jq --arg p "$G/outer2/copy" '.repo_path = $p' "$IC/workflow/config.json" > "$G/s" && mv "$G/s" "$IC/workflow/config.json"
upd; check "a copy inside another repository: exit 1" "git -C $G/outer2 rev-parse -q --verify origin/main && [ $RC -eq 1 ] && echo \"\$OUT\" | grep -q 'not the top of a git checkout'"
jq --arg p "$R" '.repo_path = $p' "$IC/workflow/config.json" > "$G/s" && mv "$G/s" "$IC/workflow/config.json"
gq checkout -q -B unmerged main; echo "unmerged" >> "$R/hooks/wf-ready.sh"; gq commit -q -am unmerged
cp "$R/hooks/wf-ready.sh" "$IC/hooks/"
upd; check "a file from a branch not merged: exit 3" "[ $RC -eq 3 ] && echo \"\$OUT\" | grep -q 'CONFLICT hooks/wf-ready.sh'"
gq remote set-url origin "$G/nowhere.git"
upd --replace; check "no fetch: exit 1, nothing installed" "[ $RC -eq 1 ] && grep -q '^unmerged' $IC/hooks/wf-ready.sh"
rm -rf "$G"

echo ""
echo "═══════════════════════════"
echo "  ✅ $PASS   ❌ $FAIL"
rm -rf "$SB"
[ "$FAIL" -eq 0 ]
