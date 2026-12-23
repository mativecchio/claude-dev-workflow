#!/bin/bash
#
# Validates wf-board.sh (the --json model, and the page it writes and opens), and
# through it wf-board.py, the pure wf_board_*.py modules and the page template, against
# temporary workspaces. It touches no real project.
#
# Usage:  ./tests/test-board.sh   (PYTHON=/usr/bin/python3 to pin the interpreter)

REPO="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO/scripts"
SB="$(mktemp -d)"; cd "$SB" || exit 1; SB="$(pwd -P)"
PASS=0; FAIL=0
ok()   { echo "  ✅ $1"; PASS=$((PASS+1)); }
bad()  { echo "  ❌ $1 — got: '$3', expected: '$2'"; FAIL=$((FAIL+1)); }
eq()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
has()  { if printf '%s' "$3" | grep -q -- "$2"; then ok "$1"; else bad "$1" "contains $2" "$3"; fi; }
g()    { git -c user.email=t@t.t -c user.name=t "$@"; }

# A python3 on PATH that is the one asked for (the 3.9 floor runs with /usr/bin/python3).
if [ -n "${PYTHON:-}" ]; then mkdir -p "$SB/bin"; ln -s "$PYTHON" "$SB/bin/python3"; PATH="$SB/bin:$PATH"; fi
export HOME="$SB/home"; mkdir -p "$HOME"          # no global language unless a test sets it
export WF_BOARD_NOW="2026-12-08T10:00:00+0100"

board() { bash "$S/wf-board.sh" --json "$@" 2>"$SB/err"; }
item()  { jq -c --arg id "$1" "[.items[] | select(.id == \$id)][0] | $2" "$SB/m.json"; }
warns() { jq -r --arg k "$1" '[.warnings[] | select(.kind == $k)] | length' "$SB/m.json"; }

echo "═══ wf-board: pure rules (unit) ═══"
OUT="$(python3 -I -B "$REPO/tests/board_rules_test.py" 2>&1)"; RC=$?
eq  "the rules' unit tests pass ($(printf '%s' "$OUT" | grep -o 'Ran [0-9]* tests'))" "0" "$RC"
[ "$RC" -eq 0 ] || printf '%s\n' "$OUT"

# --- the workspace ----------------------------------------------------------
W="$SB/ws"; mkdir -p "$W/.specify/memory" "$W/docs/backlog" "$W/.claude/workflow" "$W/repos"
cd "$W" && g init -q -b main . && cd "$SB" || exit 1
cat > "$W/.specify/memory/registry.md" << 'EOF'
# Registry

| Key | Repo | Path |
|---|---|---|
| `api` | padelvision-api | `repos/api` |
| `ma` | match-analyzer | `repos/ma` |
| `ghost` | gone | `repos/ghost` |

## Contracts

| Contract | Owner | Key |
|---|---|---|
| `upload` | `api` | `fe` |
EOF
echo '{ "backlog": { "lanes": { "product": 30, "research": 50, "odd": "x" } } }' > "$W/.claude/workflow/config.json"
cat > "$W/docs/backlog/workspace.md" << 'EOF'
# Backlog — workspace

## Open

### WS-1 — Ready but waiting

**Status:** ready · **Horizon:** now · **Lane:** product
**Depends on:** API-1

Its note.

### WS-2 — No fields at all

### WS-3 — Ready with no horizon

**Status:** ready

### WS-4 — Odd status

**Status:** maybe · **Horizon:** now

### WS-5 — Waits on nothing known

**Status:** blocked · **Horizon:** next
**Depends on:** NOPE-1, merge of the analyzer's branch

### WS-6 — Consent text

**Status:** to decide · **Horizon:** next · **Needs you:** the consent text · **Repos:** api, ma

### WS-7 — In progress with a table

**Status:** in progress · **Horizon:** now

| X-1 — not a done row | 2026-01-01 | `abc` |
|---|---|---|

### CYC-1 — First of a cycle

**Status:** blocked · **Horizon:** later
**Depends on:** CYC-2

### CYC-2 — Second of a cycle

**Status:** blocked · **Horizon:** later
**Depends on:** CYC-1

### DUP-1 — Here once

**Status:** parked

## Done

| Item | Closed | Commit |
|---|---|---|
| WS-90 — Older | 2026-11-01 | `a1` |
| WS-91 — Newer | 2026-12-01 | `b2` |
EOF
cat > "$W/docs/backlog/api.md" << 'EOF'
# Backlog — api

## Open

### API-1 — Rate limits

**Status:** in progress · **Horizon:** now

### DUP-1 — And here again

**Status:** parked
EOF

printf '## Open\n\n### MA-1 — Kept in the workspace\n\n**Status:** parked\n' > "$W/docs/backlog/ma.md"

# api: a git repo that lists the workspace's api.md with a lane, and its tickets.
A="$W/repos/api"; mkdir -p "$A/.claude/workflow"; cd "$A" || exit 1
g init -q -b main .; echo x > a; g add a; g commit -qm base
echo '{ "workspace": { "path": "../..", "key": "api" },
  "backlog": { "files": [ { "path": "../../docs/backlog/api.md", "lane": "platform" } ] } }' > .claude/workflow/config.json
g checkout -qb feat/API-7; echo y > b; g add b; g commit -qm wip; g checkout -q main
g checkout -qb feat/API-8; echo z > c; g add c; g commit -qm done; g checkout -q main
g merge -q --no-ff -m "merge API-8" feat/API-8
ticket() {  # <id> <json>
  mkdir -p "$A/.claude/workflow/$1"; printf '%s\n' "$2" > "$A/.claude/workflow/$1/state.json"
}
ticket API-7 '{"stage":"implement","branch":"feat/API-7","updated_at":"2026-12-07T09:00:00Z"}'
echo "# Refinement — API-7 — Rate limit headers" > "$A/.claude/workflow/API-7/refinement-summary.md"
ticket API-8 '{"stage":"mr-review","branch":"feat/API-8","updated_at":"2026-12-05T09:00:00Z"}'
ticket API-9 '{"stage":"test","branch":"feat/API-9-deleted","updated_at":"2026-12-04T09:00:00Z"}'
ticket API-10 '{ not json'
ticket API-1 '{"stage":"implement","branch":"feat/API-7"}'
ticket API-11 '{"stage":"retro"}'
cd "$SB" || exit 1

# ma: a checkbox backlog listed by the config, with the file's lane.
M="$W/repos/ma"; mkdir -p "$M/.claude/workflow" "$M/docs"; cd "$M" || exit 1
g init -q -b main .; echo x > a; g add a; g commit -qm base
echo '{ "language": "es", "workspace": { "path": "../..", "key": "ma" },
  "backlog": { "files": [ { "path": "docs/BACKLOG.md", "lane": "research" }, "docs/missing.md" ] } }' \
  > .claude/workflow/config.json
cat > docs/BACKLOG.md << 'EOF'
# Backlog

## Activo

- [~] 🧑 **BALL-12** `gt` Ball ground truth. More text here.
  ⛓ depende de: — · bloquea: BALL-13
- [ ] **BALL-13** `exp` TrackNet v4 against v3b.
  ⛓ depende de: — · bloquea: (blanda) SHOT-21, BALL-16, the paper draft
- [ ] **SHOT-21** Shot split.
  ⛓ depende de: PLAYER-5 ✗ (NO-GO, 2026-07), BALL-13
- [ ] **BALL-16** Higher resolution.
  ⛓ depende de: BALL-13 (blanda)
- [ ] **HW-1** Hardware.
  ⛓ depende de: compra de la cámara
- [ ] **PLAYER-5** Old idea.

```
- [ ] **FAKE-1** not an item
```

## Hecho

- [x] **OLD-1** Done long ago.
- [ ] **OLD-2** Closed, box never ticked.
EOF
mkdir -p .claude/workflow/API-7; echo '{"stage":"retro"}' > .claude/workflow/API-7/state.json
cd "$SB" || exit 1

echo "═══ wf-board: workspace ═══"
board "$W" > "$SB/m.json"; RC=$?
eq  "runs from the workspace root" "0" "$RC"
eq  "repos: the root as workspace, then the registry keys" '["workspace","api","ma"]' "$(jq -c .repos "$SB/m.json")"
eq  "generated-at comes from the run" "2026-12-08T10:00:00+0100" "$(jq -r .generated_at "$SB/m.json")"
eq  "a missing registry repo is a warning" "1" "$(warns repo_missing)"
has "and is said on stderr" "repo_missing.*ghost" "$(cat "$SB/err")"
eq  "a configured backlog file that is missing is a warning" '"repos/ma/docs/missing.md"' \
    "$(jq -c '[.warnings[] | select(.kind == "missing") | .file][0]' "$SB/m.json")"
eq  "language: the repos' majority when there is no global one" "es" "$(jq -r .language "$SB/m.json")"

echo "═══ wf-board: common format ═══"
eq  "fields: column, horizon, lane, source" '["ready","now","product","docs/backlog/workspace.md:5"]' \
    "$(item WS-1 '[.col, .horizon, .lane, .src]')"
eq  "the first paragraph is the note" '"Its note."' "$(item WS-1 .note)"
eq  "ready with an open dependency stays Ready and waits on it" '["ready",["API-1"]]' "$(item WS-1 '[.col, .waits]')"
eq  "no Status → To classify, the missing field named" '["classify",["status","horizon"]]' "$(item WS-2 '[.col, .missing]')"
eq  "open with no Horizon → To classify" '["classify",["horizon"]]' "$(item WS-3 '[.col, .missing]')"
eq  "an unknown Status → To classify" '"classify"' "$(item WS-4 .col)"
eq  "and a warning naming the value" '"maybe"' "$(jq -c '[.warnings[] | select(.kind == "bad_status")][0].value' "$SB/m.json")"
eq  "an unknown dependency → not found, and a warning" '[["NOPE-1"],1]' \
    "$(jq -c "[([.items[] | select(.id == \"WS-5\")][0].not_found), $(warns not_found)]" "$SB/m.json")"
eq  "text that is not an id is an outside wait" '["merge of the analyzer'"'"'s branch"]' "$(item WS-5 .outside)"
eq  "Needs you → needs the user, with its text" '[true,"the consent text"]' "$(item WS-6 '[.needs_user, .needs_text]')"
eq  "Repos lists the repos it touches" '["api","ma"]' "$(item WS-6 .repos)"
eq  "with no Repos, the repo that owns the file" '["api"]' "$(item API-1 .repos)"
eq  "docs/backlog/<key>.md belongs to the repo with that key" '["workspace"]' "$(item WS-1 .repos)"
eq  "even when the key repo does not list it" '["ma"]' "$(item MA-1 .repos)"
eq  "a file a repo lists with a lane, also found by convention, keeps the lane" '"platform"' "$(item API-1 .lane)"
eq  "a table inside an open entry is not read as Done" "null" "$(item X-1 .id)"
eq  "Done rows: newest first" '["WS-91","WS-90"]' \
    "$(jq -c '[.items[] | select(.format == "table") | .id]' "$SB/m.json")"
eq  "a duplicate id → a warning naming both sources" \
    '["docs/backlog/api.md:9","docs/backlog/workspace.md:48"]' \
    "$(jq -c '[.warnings[] | select(.kind == "duplicate")][0].sources | sort' "$SB/m.json")"
eq  "and both copies are tagged" "[true,true]" "$(jq -c '[.items[] | select(.id == "DUP-1") | .dup]' "$SB/m.json")"
eq  "a cycle → both flagged, a warning names it" '[true,true,["CYC-1","CYC-2"]]' \
    "$(jq -c '[(.items[] | select(.id | startswith("CYC")) | .cycle), ([.warnings[] | select(.kind == "cycle")][0].ids)]' "$SB/m.json")"
eq  "and unblocks still terminates" '["CYC-2"]' "$(item CYC-1 .unblocks)"

echo "═══ wf-board: checkbox format ═══"
eq  "[~] → In progress, 🧑 → needs you, kind tag and emoji out of the title" \
    '["doing",true,"Ball ground truth."]' "$(item BALL-12 '[.col, .needs_user, .title]')"
eq  "bloquea adds the reverse edge: waits on what blocks it" '["blocked",["BALL-12"]]' "$(item BALL-13 '[.col, .waits]')"
eq  "a settled dependency (✗) does not block; hard wins over soft" '["blocked",["BALL-13"]]' \
    "$(item SHOT-21 '[.col, .waits]')"
eq  "commas inside parentheses do not split" '["PLAYER-5","BALL-13"]' "$(item SHOT-21 '[.deps[].id]')"
eq  "soft on both sides → Ready" '["ready",[]]' "$(item BALL-16 '[.col, .waits]')"
eq  "non-id text after bloquea is a note" '["the paper draft"]' "$(item BALL-13 .block_notes)"
eq  "an outside wait → Blocked" '"blocked"' "$(item HW-1 .col)"
eq  "nothing to wait on → Ready" '"ready"' "$(item PLAYER-5 .col)"
eq  "lines in fenced code are not items" "null" "$(item FAKE-1 .id)"
eq  "items under the Done section are done, ticked or not" '["done","done"]' "$(jq -c '[.items[] | select(.id == "OLD-1" or .id == "OLD-2") | .col]' "$SB/m.json")"
eq  "the file's default lane applies" '"research"' "$(item BALL-13 .lane)"
eq  "unblocks is transitive and counts only open hard edges" '["BALL-13","SHOT-21"]' "$(item BALL-12 .unblocks)"

echo "═══ wf-board: tickets ═══"
eq  "unmerged branch → In progress card, stage and title" '["doing","implement","Rate limit headers"]' \
    "$(item API-7 '[.col, .ticket.stage, .title]')"
eq  "branch merged into the base → Done" '"done"' "$(item API-8 .col)"
eq  "branch gone → Done" '"done"' "$(item API-9 .col)"
eq  "stage retro → Done" '"done"' "$(item API-11 .col)"
eq  "an invalid state.json → a warning, skipped" '[1,null]' \
    "$(jq -c "[$(warns bad_state), ([.items[] | select(.id == \"API-10\")][0].id)]" "$SB/m.json")"
eq  "one id with tickets in two repos → two cards and a warning" '[2,1]' \
    "$(jq -c '[([.items[] | select(.id == "API-7")] | length), ([.warnings[] | select(.kind == "duplicate" and .id == "API-7")] | length)]' "$SB/m.json")"
eq  "a ticket with an item's id is attached, adds no card" '[1,"implement"]' \
    "$(jq -c '[([.items[] | select(.id == "API-1")] | length), ([.items[] | select(.id == "API-1")][0].ticket.stage)]' "$SB/m.json")"

echo "═══ wf-board: lanes and counts ═══"
eq  "configured lanes in order, then the others" '["product","research","odd","platform"]' "$(jq -c '[.lanes[].key]' "$SB/m.json")"
eq  "shares are integers; a non-number has none" '[30,50,null,null]' "$(jq -c '[.lanes[].share]' "$SB/m.json")"
eq  "a sum other than 100 warns" '80' "$(jq -c '[.warnings[] | select(.kind == "lanes_sum")][0].sum' "$SB/m.json")"
eq  "colour classes go by position" '[0,1,2,3]' "$(jq -c '[.lanes[].cls]' "$SB/m.json")"
eq  "counts add up" "true" "$(jq '.counts.open + .counts.done == (.items | length)' "$SB/m.json")"

echo "═══ wf-board: the same board from anywhere ═══"
board "$M" > "$SB/from-ma.json"
same() { jq -c '[.repos, ([.items[] | [.id, .col]] | sort)]' "$1"; }
eq  "from a registry repo, the same board" "$(same "$SB/m.json")" "$(same "$SB/from-ma.json")"
g -C "$M" worktree add -q -b wt "$SB/far/deeper/ma-wt" HEAD
board "$SB/far/deeper/ma-wt" > "$SB/from-wt.json"
eq  "from a worktree at another depth, the same board" "$(same "$SB/m.json")" "$(same "$SB/from-wt.json")"
mkdir -p "$HOME/.claude/workflow"; echo '{ "language": "en" }' > "$HOME/.claude/workflow/config.json"
eq  "the global language wins" "en" "$(board "$W" | jq -r .language)"
rm -f "$HOME/.claude/workflow/config.json"

echo "═══ wf-board: graph, shared tickets and silent cases ═══"
X="$SB/ws3"; mkdir -p "$X/.specify/memory" "$X/docs/backlog" "$X/.claude/workflow" "$X/specs" "$SB/rel3"
cd "$X" && g init -q -b main . && echo x > a && g add a && g commit -qm base && cd "$SB" || exit 1
printf '| Key | Path\n|---|---\n| api | repos/api\n| nob | repos/nob\n' > "$X/.specify/memory/registry.md"
echo '{ "specs_root": "specs", "backlog": { "lanes": { "Product": 100 } },
  "related_projects": [ { "path": "../rel3" } ] }' > "$X/.claude/workflow/config.json"
cat > "$X/docs/backlog/common.md" << 'EOF'
## Open

### A-1 — Depends on a closed item that named it

**Status:** blocked · **Horizon:** now · **Lane:** Product
**Depends on:** B-1

### C-1 — Soft one way

**Status:** ready · **Horizon:** now
**Depends on:** D-1 (soft)

### D-1 — Soft the other way

**Status:** ready · **Horizon:** now
**Depends on:** C-1 (soft)

## Done

### B-1 — Closed

**Status:** done
**Depends on:** A-1
EOF
cat > "$X/docs/backlog/boxes.md" << 'EOF'
## Open

- [ ] **E-1** Lists with dots inside.
  ⛓ depende de: GT-12 ✓ (DEC-1, a) · (blanda) SHOT-27 ✗ (no) · bloquea: NOPE-9

```
<!-- an unclosed comment inside code
```

- [ ] **F-1** After the fence.
EOF
echo "# Locked" > "$X/docs/backlog/locked.md"; chmod 000 "$X/docs/backlog/locked.md"
XA="$X/repos/api"; mkdir -p "$XA/.claude/workflow"; cd "$XA" || exit 1
g init -q -b main .; echo x > a; g add a; g commit -qm base
echo '{ "workspace": { "path": "../..", "key": "api" }, "specs_root": "../../specs", "base_branch": "main" }' > .claude/workflow/config.json
g branch feat/T-4; g branch feat/T-5
for b in T-2 T-3; do   # unmerged branches of their own: only the tracker can make these Done
  g checkout -qb "feat/$b"; echo "$b" > "$b"; g add "$b"; g commit -qm "$b"; g checkout -q main
done
g checkout -qb feat/T-1; echo y > b; g add b; g commit -qm wip; g checkout -q main
g branch feat/T-7; g branch feat/T-8                # cut at the base, never committed to
g checkout -qb feat/T-6; echo 6 > six; g add six; g commit -qm T-6; g checkout -q main
g merge -q --no-ff -m "merge T-6" feat/T-6          # the base moves on: T-8 is left behind
g checkout -qb feat/T-10; echo t > ten; g add ten; g commit -qm T-10; g checkout -q main
g checkout -q --detach main; g merge -q --no-ff -m "merge T-10 on the host" feat/T-10
g update-ref refs/remotes/origin/main HEAD; g checkout -q main   # the local base is behind origin's
cd "$X" && g checkout -qb feat/T-6 && echo 6 > six && g add six && g commit -qm "T-6 here too" && g checkout -q main
XN="$X/repos/nob"; mkdir -p "$XN/.claude/workflow/U-1"; cd "$XN" || exit 1
g init -q -b main .; echo x > a; g add a; g commit -qm base; g branch feat/U-1
echo '{ "base_branch": "nope" }' > .claude/workflow/config.json
echo '{"stage":"test","branch":"feat/U-1"}' > .claude/workflow/U-1/state.json
cd "$SB" || exit 1
st() { mkdir -p "$X/specs/$1"; printf '%s\n' "$2" > "$X/specs/$1/state.json"; }
st T-1 '{"stage":"implement","branch":"feat/T-1"}'
st T-2 '{"stage":"test","branch":"feat/T-2","tracker":{"merged":"2026-12-01"}}'
st T-3 '{"stage":"mr-review","branch":"feat/T-3","tracker":{"deployed":true}}'
st T-4 '{"stage":"refine","branch":"feat/T-4"}'
st T-5 '{"stage":"implement","branch":"feat/T-5"}'
st T-6 '{"stage":"mr-review","branch":"feat/T-6"}'
st T-7 '{"stage":"quick","branch":"feat/T-7"}'
st T-8 '{"stage":"implement","branch":"feat/T-8"}'
st T-10 '{"stage":"mr-review","branch":"feat/T-10"}'
board "$X" > "$SB/m.json"
eq  "no cycle through a closed item" '[false,false,0]' \
    "$(jq -c "[(.items[] | select(.id == \"A-1\" or .id == \"B-1\") | .cycle), $(warns cycle)]" "$SB/m.json")"
eq  "no cycle over soft edges only" '[false,false]' "$(jq -c '[.items[] | select(.id == "C-1" or .id == "D-1") | .cycle]' "$SB/m.json")"
eq  "· inside the depends list does not end it" '[["GT-12","SHOT-27"],"ready"]' "$(item E-1 '[[.deps[].id], .col]')"
eq  "bloquea naming an unknown id → not found warning" '1' \
    "$(jq -c '[.warnings[] | select(.kind == "not_found" and .id == "E-1" and .dep == "NOPE-9")] | length' "$SB/m.json")"
eq  "an unclosed <!-- inside code hides nothing after the fence" '"ready"' "$(item F-1 .col)"
eq  "a lane in another case is the same lane" '[["product"],[100],"product"]' \
    "$(jq -c "[[.lanes[].key], [.lanes[].share], ([.items[] | select(.id == \"A-1\")][0].lane)]" "$SB/m.json")"
eq  "a registry table without trailing pipes, a nameless related project" '["workspace","api","nob","rel3"]' "$(jq -c .repos "$SB/m.json")"
eq  "shared tickets folder: the branch in a second repo → In progress, owned there" '["doing",["api"]]' \
    "$(item T-1 '[.col, .repos]')"
eq  "tracker.merged → Done" '"done"' "$(item T-2 .col)"
eq  "tracker.deployed → Done" '"done"' "$(item T-3 .col)"
eq  "a planning ticket whose branch is an ancestor of the base stays In progress" '"doing"' "$(item T-4 .col)"
eq  "an implement ticket cut at the base, never committed to, stays In progress" '"doing"' "$(item T-5 .col)"
eq  "merged in one repo, open in another → In progress, owned where it is open" '["doing",["workspace"],0]' \
    "$(jq -c "[([.items[] | select(.id == \"T-6\")][0] | .col, .repos), ([.warnings[] | select(.ticket == \"T-6\")] | length)]" "$SB/m.json")"
eq  "a quick ticket whose branch has no commits yet stays In progress" '"doing"' "$(item T-7 .col)"
eq  "a branch left on the base's line while the base moved on is not merged" '"doing"' "$(item T-8 .col)"
eq  "merged on the host with the local base behind: origin's base decides → Done" '"done"' "$(item T-10 .col)"
eq  "a done item unblocks nothing" '[]' "$(item B-1 .unblocks)"
eq  "git cannot tell (no base) → a warning, the ticket keeps its column" '[1,"doing"]' \
    "$(jq -c "[([.warnings[] | select(.kind == \"git_unknown\" and .ticket == \"U-1\")] | length), ([.items[] | select(.id == \"U-1\")][0].col)]" "$SB/m.json")"
if [ "$(id -u)" -ne 0 ]; then
  eq "an unreadable backlog file → a warning" '1' "$(warns unreadable)"
fi
chmod 644 "$X/docs/backlog/locked.md"

echo "═══ wf-board: a remote not called origin ═══"
RU="$SB/up"; RA="$SB/remote-app"; mkdir -p "$RU"; cd "$RU" || exit 1
g init -q -b main .; echo x > a; g add a; g commit -qm base
for b in R-1 R-2; do g checkout -qb "feat/$b"; echo "$b" > "$b"; g add "$b"; g commit -qm "$b"; g checkout -q main; done
g clone -q -o upstream "$RU" "$RA"
g merge -q --no-ff -m "merge R-2 on the host" feat/R-2
cd "$RA" && g fetch -q upstream           # the local base is behind upstream's
g branch -q --track feat/R-2 upstream/feat/R-2   # local too: only the base can say it is merged
mkdir -p .claude/workflow/R-1 .claude/workflow/R-2 .claude/workflow/R-3
echo '{ "base_branch": "main" }' > .claude/workflow/config.json
for b in R-1 R-2 R-3; do echo "{\"stage\":\"implement\",\"branch\":\"feat/$b\"}" > ".claude/workflow/$b/state.json"; done
cd "$SB" || exit 1
cols() { jq -c '[.items[] | {key: .id, value: .col}] | sort_by(.key) | map(.value)' "$SB/m.json"; }
board "$RA" > "$SB/m.json"
eq  "open only on the remote → In progress; merged there → Done; on no remote → Done" '["doing","done","done"]' "$(cols)"
g -C "$RA" config checkout.defaultRemote nowhere
board "$RA" > "$SB/m.json"
eq  "a checkout.defaultRemote the repo lacks changes nothing" '["doing","done","done"]' "$(cols)"
g -C "$RA" config --unset checkout.defaultRemote
g -C "$RA" remote add origin "$SB/never-fetched"
board "$RA" > "$SB/m.json"
eq  "a branch on the second remote exists, beside an origin never fetched" '["doing","done","done"]' "$(cols)"

doubt() { jq -c '[.warnings[] | select(.kind == "git_unknown") | .ticket]' "$SB/m.json"; }
eq  "and nothing is in doubt" '[]' "$(doubt)"
g -C "$RA" update-ref refs/remotes/origin/main upstream/main   # origin fetched now, without the branches
g -C "$RA" branch -q -D feat/R-2
g -C "$RA" branch -q --unset-upstream main   # else upstream is still the base's own remote
board "$RA" > "$SB/m.json"
eq  "only on another remote: open → In progress, merged into the base → Done" '["doing","done","done"]' "$(cols)"
eq  "and the open one is said to be in doubt" '["R-1"]' "$(doubt)"
echo '{ "base_branch": "upstream/main" }' > "$RA/.claude/workflow/config.json"
g -C "$RA" commit -q --allow-empty -m "local main follows another remote"
board "$RA" > "$SB/m.json"
eq  "a base naming its remote: never the local one" '["doing","done","done"]' "$(cols)"
eq  "and the branches on that remote are not in doubt" '[]' "$(doubt)"
g -C "$RA" merge -q --no-ff -m "merged only here" upstream/feat/R-1
g -C "$RA" remote add ghost "$SB/never-fetched"
echo '{ "base_branch": "ghost/main" }' > "$RA/.claude/workflow/config.json"
board "$RA" > "$SB/m.json"
eq  "a base on a remote never fetched: git cannot tell, not the local base" '["doing",["R-1","R-2"]]' "[$(item R-1 .col),$(doubt)]"

echo "═══ wf-board: a workspace that is not a git repo ═══"
N="$SB/ws4"; mkdir -p "$N/specs/T-9" "$N/.claude/workflow" "$N/repos/api/.claude/workflow"
echo '{ "specs_root": "specs", "related_projects": [ { "name": "api", "path": "repos/api" } ] }' > "$N/.claude/workflow/config.json"
cd "$N/repos/api" || exit 1
g init -q -b main .; echo x > a; g add a; g commit -qm base
echo '{ "specs_root": "../../specs" }' > .claude/workflow/config.json
cd "$SB" || exit 1
echo '{"stage":"mr-review","branch":"feat/T-9-merged-and-deleted"}' > "$N/specs/T-9/state.json"
board "$N" > "$SB/m.json"
eq  "a repo that is not git does not vote: a deleted branch → Done, owned by the repo that said so" \
    '["done",["api"],0]' "$(jq -c "[([.items[] | select(.id == \"T-9\")][0] | .col, .repos), $(warns git_unknown)]" "$SB/m.json")"

echo "═══ wf-board: a standalone repo ═══"
P="$SB/solo"; mkdir -p "$P/.claude/workflow/QUICK-20261208-x"; cd "$P" || exit 1
g init -q -b main .; echo x > a; g add a; g commit -qm base; cd "$SB" || exit 1
printf '# B\n\n### SOLO-1 — Alone\n\n**Status:** ready · **Horizon:** now\n' > "$P/BACKLOG.md"
echo '{"stage":"implement","updated_at":"2026-12-08T08:00:00Z"}' > "$P/.claude/workflow/QUICK-20261208-x/state.json"
echo '{ not json' > "$P/.claude/workflow/config.json"
board "$P" > "$SB/m.json"
eq  "only its own repo" '["solo"]' "$(jq -c .repos "$SB/m.json")"
eq  "a conventional backlog file is read" '"ready"' "$(item SOLO-1 .col)"
eq  "a ticket with no branch → In progress" '["doing","implement"]' "$(item QUICK-20261208-x '[.col, .ticket.stage]')"
eq  "an invalid config.json → a warning, defaults" "1" "$(warns bad_config)"
eq  "no lanes configured → none" "[]" "$(jq -c .lanes "$SB/m.json")"

echo "═══ wf-board: a project config ═══"
PC="$SB/pcfg"; mkdir -p "$PC/.claude/workflow" "$PC/docs"; cd "$PC" || exit 1
g init -q -b main .; echo x > a; g add a; g commit -qm base; cd "$SB" || exit 1
printf '# B\n\n### PC-1 — From the project\n\n**Status:** ready · **Horizon:** now\n' > "$PC/docs/plan.md"
printf '# D\n\n### PC-2 — Repo debt\n\n**Status:** ready · **Horizon:** now\n' > "$PC/docs/debt.md"
echo '{ "backlog": { "files": ["docs/plan.md"], "lanes": { "product": 100 } }, "language": "es" }' > "$PC/.claude/workflow/project.json"
echo '{ "tech_debt_log": "docs/debt.md" }' > "$PC/.claude/workflow/config.json"
board "$PC" > "$SB/m.json"
eq  "the project's backlog files are read" '"ready"' "$(item PC-1 .col)"
eq  "a repo's tech_debt_log is not, once there is a project" 'null' "$(item PC-2 .col)"
eq  "lanes come from project.json" '["product"]' "$(jq -c '[.lanes[].key]' "$SB/m.json")"
eq  "and the language" "es" "$(jq -r .language "$SB/m.json")"
eq  "no warning" "0" "$(jq '.warnings | length' "$SB/m.json")"
echo '{ broken' > "$PC/.claude/workflow/project.json"
board "$PC" > "$SB/m.json"
eq  "a broken project.json → a bad_config warning naming it" "$PC/.claude/workflow/project.json" \
    "$(jq -r '[.warnings[] | select(.kind == "bad_config")][0].file' "$SB/m.json")"
eq  "and the repo's config is read alone" '"ready"' "$(item PC-2 .col)"
rm "$PC/.claude/workflow/project.json" "$PC/.claude/workflow/config.json"
board "$PC" > "$SB/m.json"
eq  "a root with no config at all: no lanes" "[]" "$(jq -c .lanes "$SB/m.json")"

echo "═══ wf-board: done order, titles, language tie, a workspace that does not resolve ═══"
Z="$SB/z"; mkdir -p "$Z/.claude/workflow/Z-5" "$Z/.claude/workflow/Z-6" "$SB/rel5/.claude/workflow"
cd "$Z" || exit 1
g init -q -b main .; echo x > a; g add a; g commit -qm base; g branch feat/Z-5-kept; cd "$SB" || exit 1
echo '{ "language": "es", "workspace": { "path": "../nowhere" }, "tech_debt_log": "docs/tech-debt.md",
  "related_projects": [ { "name": "rel5", "path": "../rel5" } ] }' > "$Z/.claude/workflow/config.json"
echo '{ "language": "pt" }' > "$SB/rel5/.claude/workflow/config.json"
cat > "$Z/BACKLOG.md" << 'EOF'
# Backlog

## Open

### Z-0 — Still open

**Status:** ready · **Horizon:** now

### Z-3 — Escapes </script><b>bold</b> & co

**Status:** parked

## Done

| Item | Closed | Commit |
|---|---|---|
| Z-90 — Older row | 2026-11-01 | `a1` |

### Z-1 — Under Done, no date, its status never updated

**Status:** ready · **Horizon:** now

### Z-2 — Under Done, dated

**Status:** done · **Closed:** 2026-12-02
EOF
echo '{"stage":"implement","branch":"feat/Z-5-kept"}' > "$Z/.claude/workflow/Z-5/state.json"
echo '{"stage":"implement"}' > "$Z/.claude/workflow/Z-6/state.json"
board "$Z" > "$SB/m.json"
eq  "a tech_debt_log never written: no warning, and BACKLOG.md is still read" '[0,"ready"]' \
    "$(jq -c "[$(warns missing), ([.items[] | select(.id == \"Z-0\")][0].col)]" "$SB/m.json")"
eq  "an entry under Done is done whatever its Status says" '"done"' "$(item Z-1 .col)"
eq  "undated done items go after the dated ones" '["Z-2","Z-90","Z-1"]' \
    "$(jq -c '[.items[] | select(.col == "done") | .id]' "$SB/m.json")"
eq  "a ticket with no title note is titled by its branch" '"feat/Z-5-kept"' "$(item Z-5 .title)"
eq  "and with no branch either, by its id" '"Z-6"' "$(item Z-6 .title)"
eq  "repos tied on language → en" "en" "$(jq -r .language "$SB/m.json")"
eq  "a workspace.path that does not resolve → a warning, the repo is the root" '[1,["z","rel5"]]' \
    "$(jq -c "[$(warns workspace_missing), .repos]" "$SB/m.json")"

echo "═══ wf-board: failures ═══"
mkdir -p "$SB/nojq" "$SB/nopy"
ln -s "$(command -v dirname)" "$SB/nojq/dirname"; ln -s "$(command -v dirname)" "$SB/nopy/dirname"
ln -s "$(command -v jq)" "$SB/nopy/jq"
OUT="$(PATH="$SB/nojq" /bin/bash "$S/wf-board.sh" --json "$W" 2>"$SB/err")"
eq  "no jq → exit 1, nothing on stdout" "1|" "$?|$OUT"
has "and says why" "jq is required" "$(cat "$SB/err")"
OUT="$(PATH="$SB/nopy" /bin/bash "$S/wf-board.sh" --json "$W" 2>"$SB/err")"
eq  "no python3 → exit 1, nothing on stdout" "1|" "$?|$OUT"
has "and says why" "python3 is required" "$(cat "$SB/err")"
mkdir -p "$SB/odd/docs"; printf '# Notes\n\n- one thing\n- another\n' > "$SB/odd/docs/backlog.md"
board "$SB/odd" > "$SB/m.json"
eq  "content in no known format → a warning" "1" "$(warns unknown_format)"
mkdir -p "$SB/empty"; cp "$REPO/templates/backlog.md" "$SB/empty/BACKLOG.md"
board "$SB/empty" > "$SB/m.json"
eq  "the empty skeleton is known and holds nothing" '[0,0]' "$(jq -c "[$(warns unknown_format), (.items | length)]" "$SB/m.json")"
mkdir -p "$SB/ws2/.specify/memory" "$SB/ws2/.claude/workflow" "$SB/rel"
printf '| Key | Repo |\n|---|---|\n| `api` | api |\n' > "$SB/ws2/.specify/memory/registry.md"
echo '{ "related_projects": [ { "name": "rel", "path": "../rel" } ] }' > "$SB/ws2/.claude/workflow/config.json"
board "$SB/ws2" > "$SB/m.json"
eq  "a registry with no Path column → a warning, repos from related_projects" '[1,["ws2","rel"]]' \
    "$(jq -c "[$(warns registry_no_path), .repos]" "$SB/m.json")"
bash "$S/wf-board.sh" --json "$SB/nowhere" >/dev/null 2>&1
eq  "a directory that does not exist → exit 2" "2" "$?"

echo "═══ wf-board: the page ═══"
BD="$HOME/.claude/workflow/boards"
data() { python3 -I -B -c 'import re,sys; t=open(sys.argv[1]).read(); print(re.search(r"<script id=\"board-data\" type=\"application/json\">(.*?)</script>", t, re.S).group(1))' "$1"; }
OUT="$(bash "$S/wf-board.sh" --no-open "$Z" 2>/dev/null)"; RC=$?; PG="$(printf '%s\n' "$OUT" | tail -1)"
eq  "writes the page outside every repo; its path is the last line" "0|yes" \
    "$RC|$(printf '%s\n' "$PG" | grep -qE "^$BD/z-[0-9a-f]{8}\.html\$" && [ -f "$PG" ] && echo yes)"
has "and says the counts" "open ·" "$OUT"
eq  "the page holds the same model as --json" "$(board "$Z" | jq -c '[.items[].id]')" "$(data "$PG" | jq -c '[.items[].id]')"
eq  "a title cannot close the data element, and reads back the same" '0|"Escapes </script><b>bold</b> & co"' \
    "$(data "$PG" | grep -c '</\|<b>\|&')|$(data "$PG" | jq '.items[] | select(.id == "Z-3") | .title')"
eq  "exactly one data slot filled, none left" "0" "$(grep -c '__WF_BOARD_DATA__' "$PG")"
printf '#!/bin/sh\necho "$1" > "%s/opened"\n' "$SB" > "$SB/opener"; chmod +x "$SB/opener"
WF_BOARD_OPENER="$SB/opener" bash "$S/wf-board.sh" "$Z" >/dev/null 2>&1
eq  "opens the page it wrote" "$PG" "$(cat "$SB/opened" 2>/dev/null)"
rm -f "$SB/opened"; WF_BOARD_OPENER="$SB/opener" bash "$S/wf-board.sh" --no-open "$Z" >/dev/null 2>&1
eq  "--no-open never calls the opener" "no" "$([ -e "$SB/opened" ] && echo yes || echo no)"
mkdir -p "$SB/elsewhere"; cp -R "$Z" "$SB/elsewhere/z"
P2="$(bash "$S/wf-board.sh" --no-open "$SB/elsewhere/z" 2>/dev/null | tail -1)"
eq  "two projects in folders of the same name get two pages" "yes" \
    "$([ "$P2" != "$PG" ] && [ -f "$P2" ] && [ -f "$PG" ] && echo yes)"
eq  "the page states when it was generated" "true" "$(data "$PG" | jq '.generated_at | length > 0')"
bash "$S/wf-board.sh" --no-open "$Z" >/dev/null 2>&1 & bash "$S/wf-board.sh" --no-open "$Z" >/dev/null 2>&1 & wait
eq  "two runs at once → one complete page, no temporary file left" "true|0" \
    "$(data "$PG" | jq '.items | length > 0')|$(ls "$BD" | grep -vc '\.html$')"
mkdir -p "$SB/blank"
PB="$(bash "$S/wf-board.sh" --no-open "$SB/blank" 2>/dev/null | tail -1)"
eq  "nothing to show → an empty page that names the guide and /wf-init" "0|yes" \
    "$(data "$PB" | jq '.items | length')|$(grep -q 'blankText:.*{g}.*{i}' "$PB" && grep -q 'guides/backlog.md' "$PB" && grep -q '/wf-init' "$PB" && echo yes)"
OUT="$(WF_BOARD_OPENER=false bash "$S/wf-board.sh" "$Z" 2>/dev/null)"; RC=$?
eq  "a browser that does not open → exit 0, the path to open by hand, the path last" \
    "0|Could not open a browser. Open it: file://$PG|$PG" "$RC|$(printf '%s\n' "$OUT" | tail -2 | paste -sd'|' -)"
cp "$PG" "$SB/before.html"
mkdir -p "$SB/noTpl/scripts"; cp "$S"/wf-board.sh "$S"/wf-board.py "$S"/wf_board_*.py "$S"/wf-lib.sh "$SB/noTpl/scripts/"
bash "$SB/noTpl/scripts/wf-board.sh" --no-open "$Z" >/dev/null 2>"$SB/err"
eq  "no template → exit 1, the previous page kept" "1|same" "$?|$(cmp -s "$PG" "$SB/before.html" && echo same)"
has "and says to reinstall" "install.sh" "$(cat "$SB/err")"
mkdir -p "$SB/noTpl/templates"; sed 's/__WF_BOARD_DATA__/__WF_BOARD_DATA____WF_BOARD_DATA__/' "$REPO/templates/wf-board.html" > "$SB/noTpl/templates/wf-board.html"
bash "$SB/noTpl/scripts/wf-board.sh" --no-open "$Z" >/dev/null 2>&1
eq  "a template with two data slots → exit 1, the previous page kept, no temporary file left" "1|same|0" \
    "$?|$(cmp -s "$PG" "$SB/before.html" && echo same)|$(ls "$BD" | grep -vc '\.html$')"
eq  "every text of the page has its Spanish" "" "$(python3 -I -B -c '
import re, sys
t = open(sys.argv[1]).read()
keys = lambda lang: set(re.findall(r"(?:^|[,{]\s*)(\w+):\"", re.search(r"\n%s:\{(.*?)\}(?:,\n|\};)" % lang, t, re.S).group(1), re.M))
en, es = keys("en"), keys("es")
print(" ".join(sorted(en ^ es)))' "$REPO/templates/wf-board.html")"
board "$Z" > "$SB/m.json"; board "$W" > "$SB/m2.json"
eq  "every model field the page reads exists in the model" "" "$(python3 -I -B -c '
import json, re, sys
t, ms = open(sys.argv[1]).read(), [json.load(open(f)) for f in sys.argv[2:]]
m = {k: v for x in ms for k, v in x.items()}
for k in ("items", "lanes", "warnings"):
    m[k] = [y for x in ms for y in x[k]]
script = t[t.index("const D="):]
union = lambda xs: set().union(*[set(x) for x in xs]) if xs else set()
want = {"D": set(re.findall(r"\bD\.(\w+)", script)),
        "x": set(re.findall(r"\bx\.(\w+)", script)) - {"_i"},
        "d": set(re.findall(r"\bd\.(\w+)", script)),
        "l": set(re.findall(r"\bl\.(\w+)", script)) - {"dataset"},
        "w": set(re.findall(r"\bw\.(\w+)", script))}
have = {"D": set(m), "x": union(m["items"]), "d": union([d for x in m["items"] for d in x["deps"]]),
        "l": union(m["lanes"]) | {"key", "share", "cls"}, "w": union(m["warnings"]) | {"kind"}}
have["x"] |= {"ticket"}
print(" ".join(sorted("%s.%s" % (k, f) for k in want for f in want[k] - have[k])))' \
    "$REPO/templates/wf-board.html" "$SB/m.json" "$SB/m2.json")"
eq  "the page knows every column the model can give" "" "$(python3 -I -B -c '
import re, sys
sys.path.insert(0, sys.argv[2]); import wf_board_model as M
cols = re.search(r"const COLS=\[(.*?)\]", open(sys.argv[1]).read()).group(1)
print(" ".join(c for c in M.OPEN_COLS if "\"%s\"" % c not in cols))' "$REPO/templates/wf-board.html" "$S")"
eq  "every warning kind has a text on the page and a row in the guide" "" "$(python3 -I -B -c '
import re, sys
sh, py = open(sys.argv[1]).read(), "".join(open(f).read() for f in sys.argv[2:])
kinds = set(re.findall(r"(?:^|[ )])warn ([a-z_]+)", sh, re.M)) | set(re.findall(r"\"kind\": \"([a-z_]+)\"", py))
kinds |= {k for pair in re.findall(r"kind = \"([a-z_]+)\" if .* else \"([a-z_]+)\"", py) for k in pair}
print("\n".join(sorted(kinds)))' "$S"/wf-board.sh "$S"/wf-board.py "$S"/wf_board_*.py | sort -u | while read -r k; do { grep -q "k_$k:" "$REPO/templates/wf-board.html" && grep -qF "| \`$k\`" "$REPO/guides/backlog.md"; } || printf '%s ' "$k"; done)"
eq  "no __pycache__ written next to the scripts" "" "$(ls -d "$S/__pycache__" 2>/dev/null)"

echo "═══════════════════════════"
echo "  ✅ $PASS   ❌ $FAIL"
cd /; rm -rf "$SB"
[ "$FAIL" -eq 0 ]
