#!/bin/bash
#
# Validates wf-lib.sh, wf-diff.sh, wf-checks.sh and wf-gate.sh against a
# temporary git repo. It touches no real project.
#
# Usage:  ./tests/test-scripts.sh

REPO="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO/scripts"
SB="$(mktemp -d)"
PASS=0; FAIL=0
ok()   { echo "  ✅ $1"; PASS=$((PASS+1)); }
bad()  { echo "  ❌ $1 — got: '$3', expected: '$2'"; FAIL=$((FAIL+1)); }
eq()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
has()  { if printf '%s' "$3" | grep -q "$2"; then ok "$1"; else bad "$1" "contains $2" "$3"; fi; }

# --- test repo -------------------------------------------------------------
cd "$SB" || exit 1
SB="$(pwd -P)"   # on macOS /var is a symlink to /private/var and git resolves the real one
git init -q -b develop .
git config user.email t@t.t; git config user.name t
mkdir -p .claude/workflow/MA-100 src
echo "base" > src/a.js
git add -A >/dev/null; git commit -qm "base"
git checkout -qb MA-100-feature
echo '{"activeTicket":"MA-100"}' > .claude/workflow/state.json
cat > .claude/workflow/config.json << 'EOF'
{ "base_branch": "develop",
  "checks": { "ok": "true", "fails": "echo 'boom' >&2; exit 1" } }
EOF
echo '{}' > .claude/workflow/MA-100/state.json

echo "═══ wf-lib ═══"
eq "wf_ticket"  "MA-100"  "$(bash "$S/wf-lib.sh" ticket)"
eq "wf_base (from config)" "develop" "$(bash "$S/wf-lib.sh" base)"
eq "wf_dir"     "$SB/.claude/workflow/MA-100" "$(bash "$S/wf-lib.sh" dir)"

# Output language: English unless the project overrides it.
eq "wf_language defaults to en" "en" "$(bash "$S/wf-lib.sh" language)"
jq '.language="es"' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
eq "wf_language honors the config" "es" "$(bash "$S/wf-lib.sh" language)"
has "context exposes lang" "lang=es" "$(bash "$S/wf-lib.sh" context)"
jq 'del(.language)' .claude/workflow/config.json > t && mv t .claude/workflow/config.json

bash "$S/wf-lib.sh" enter-stage analyze >/dev/null
eq "enter_stage writes stage"        "analyze" "$(jq -r .stage .claude/workflow/MA-100/state.json)"
eq "enter_stage appends to completed" "analyze" "$(jq -r '.completed[0]' .claude/workflow/MA-100/state.json)"

bash "$S/wf-lib.sh" enter-stage analyze >/dev/null
eq "completed does not duplicate" "1" "$(jq -r '.completed | length' .claude/workflow/MA-100/state.json)"

# Fields the commands manage must not be lost.
jq '.branch="MA-100-feature" | .notes="something" | .iterations={"analyze":2}' \
   .claude/workflow/MA-100/state.json > t && mv t .claude/workflow/MA-100/state.json
bash "$S/wf-lib.sh" enter-stage review-plan >/dev/null
eq "preserves branch"      "MA-100-feature" "$(jq -r .branch .claude/workflow/MA-100/state.json)"
eq "preserves notes"       "something"      "$(jq -r .notes .claude/workflow/MA-100/state.json)"
eq "preserves iterations"  "2"              "$(jq -r '.iterations.analyze' .claude/workflow/MA-100/state.json)"

OUT="$(bash "$S/wf-lib.sh" enter-stage refinement 2>&1)"; RC=$?
eq "invalid stage fails"            "1" "$RC"
has "invalid stage explains why"    "invalid stage\|valid:" "$OUT"

cp .claude/workflow/MA-100/state.json /tmp/wf-good.json
echo 'broken{' > .claude/workflow/MA-100/state.json
bash "$S/wf-lib.sh" enter-stage test >/dev/null 2>&1
eq "does not overwrite a corrupt state" "broken{" "$(cat .claude/workflow/MA-100/state.json)"
cp /tmp/wf-good.json .claude/workflow/MA-100/state.json

echo "═══ wf-diff ═══"
echo "change" >> src/a.js; echo "new" > src/b.js
git add -A >/dev/null; git commit -qm "feature"
# The base advances AFTER the branch was created: the case that breaks `base..HEAD`.
git checkout -q develop; echo "foreign" > src/third-party.js
git add -A >/dev/null; git commit -qm "someone else's commit"
git checkout -q MA-100-feature

FILES="$(bash "$S/wf-diff.sh" --files)"
has "includes the feature's files"  "src/b.js"       "$FILES"
if printf '%s' "$FILES" | grep -q "third-party"; then
  bad "excludes commits foreign to the branch" "no src/third-party.js" "$FILES"
else ok "excludes commits foreign to the branch"; fi
has "--base reports the range"        "merge_base="  "$(bash "$S/wf-diff.sh" --base)"
has "--log lists the branch's commits" "feature"     "$(bash "$S/wf-diff.sh" --log)"

mkdir -p src/__tests__; echo "test" > src/__tests__/a.test.js
git add -A >/dev/null; git commit -qm "tests"
W="$(bash "$S/wf-diff.sh" --weight)"
has "separates test weight" "weight_tests=1" "$W"
has "production weight kept apart" "weight_prod=" "$W"

Z="$(bash "$S/wf-diff.sh" --size 2>/dev/null)"; ZX=$?
P0="$(printf '%s\n' "$Z" | sed -n 's/^weight_prod=//p')"
F0="$(printf '%s\n' "$Z" | sed -n 's/^files_prod=//p')"
T0="$(printf '%s\n' "$Z" | sed -n 's/^weight_tests=//p')"
has "--size reports production files" "files_prod=" "$Z"
has "--size defaults to 400 lines"   "max_prod_lines=400" "$Z"
eq  "--size under the limit exits 0" "0" "$ZX"

mkdir -p src/locales/es src/fixtures
seq 1 900 > src/locales/es/translation.json; seq 1 900 > src/fixtures/big.js
git add -A >/dev/null; git commit -qm "translations and fixtures"
Z="$(bash "$S/wf-diff.sh" --size 2>/dev/null)"
eq "translations do not count"          "weight_prod=$P0 files_prod=$F0" \
   "$(printf '%s\n' "$Z" | grep -E '^(weight_prod|files_prod)=' | paste -sd' ' -)"
eq "fixtures go with the tests"         "weight_tests=$((T0 + 900))" "$(printf '%s\n' "$Z" | grep '^weight_tests=')"

seq 1 401 > src/big.js; git add -A >/dev/null; git commit -qm "big"
Z="$(bash "$S/wf-diff.sh" --size)"; ZX=$?
has "--size reports over" "over=true" "$Z"
eq  "--size over the limit exits 3" "3" "$ZX"
jq '.mr_size={"max_prod_lines":1000,"max_prod_files":10}' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
bash "$S/wf-diff.sh" --size >/dev/null; eq "the project's mr_size wins" "0" "$?"
jq 'del(.mr_size)' .claude/workflow/config.json > t && mv t .claude/workflow/config.json

# --quick: same weight, the quick-track limit (100 lines / 3 files by default)
Q="$(bash "$S/wf-diff.sh" --quick 2>/dev/null)"; QX=$?
has "--quick defaults to 100 lines" "max_prod_lines=100" "$Q"
has "--quick defaults to 3 files"   "max_prod_files=3"   "$Q"
eq  "--quick over the limit exits 3" "3" "$QX"
jq '.quick={"max_prod_lines":5000,"max_prod_files":50}' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
bash "$S/wf-diff.sh" --quick >/dev/null 2>&1; eq "the project's quick limit wins" "0" "$?"
bash "$S/wf-diff.sh" --size  >/dev/null 2>&1; eq "quick limit does not leak into --size" "3" "$?"
jq 'del(.quick)' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
git rm -q -r src/big.js src/locales src/fixtures >/dev/null; git commit -qm "drop size fixtures"
# the sandbox branch already holds 5 small production files: lift only the
# file limit, so the default 100-line limit is what decides
jq '.quick={"max_prod_files":10}' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
Q="$(bash "$S/wf-diff.sh" --quick 2>/dev/null)"; QX=$?
has "--quick keeps the default line limit" "max_prod_lines=100" "$Q"
eq  "--quick under the limit exits 0" "0" "$QX"
jq 'del(.quick)' .claude/workflow/config.json > t && mv t .claude/workflow/config.json

# The weight is the whole change: untracked files and uncommitted edits count,
# and measuring leaves the user's index alone.
w() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }
echo "ignored.js" >> .gitignore; git add .gitignore; git commit -qm "gitignore"
W0="$(bash "$S/wf-diff.sh" --size 2>/dev/null)"
mkdir -p "src/new dir/__tests__"
seq 1 50 > "src/new dir/untracked.js"; seq 1 7 > "src/new dir/__tests__/u.test.js"
seq 1 30 > ignored.js; seq 1 30 > .claude/scratch.js
IDX="$(git rev-parse --git-path index)"; IDX0="$(shasum < "$IDX")"
W1="$(bash "$S/wf-diff.sh" --size 2>/dev/null)"
eq "untracked production lines weigh" "$(( $(w "$W0" weight_prod) + 50 ))"  "$(w "$W1" weight_prod)"
eq "untracked production files count" "$(( $(w "$W0" files_prod) + 1 ))"    "$(w "$W1" files_prod)"
eq "untracked tests go with the tests" "$(( $(w "$W0" weight_tests) + 7 ))" "$(w "$W1" weight_tests)"
eq "same weight from a subdirectory" "$W1" "$(cd src && bash "$S/wf-diff.sh" --size 2>/dev/null)"
eq "measuring does not change the index" "$IDX0" "$(shasum < "$IDX")"
seq 1 20 >> src/b.js
W2="$(bash "$S/wf-diff.sh" --weight 2>/dev/null)"
eq "uncommitted edits to tracked files weigh" "$(( $(w "$W1" weight_prod) + 20 ))" "$(w "$W2" weight_prod)"
eq "--branch weighs that branch's commits only" "$(w "$W0" weight_prod)" \
   "$(w "$(bash "$S/wf-diff.sh" --weight --branch MA-100-feature 2>/dev/null)" weight_prod)"
eq "--committed leaves the working tree out" "$W0" "$(bash "$S/wf-diff.sh" --size --committed 2>/dev/null)"
eq "--branch is read after another option" "0" \
   "$(w "$(bash "$S/wf-diff.sh" --weight --committed --branch develop 2>/dev/null)" weight_prod)"
# The workflow's own files never weigh, tracked or not, at any depth.
mkdir -p src/.claude; seq 1 30 > src/.claude/x.js; seq 1 30 >> .claude/workflow/MA-100/state.json
eq "the workflow's files do not weigh" "$W2" "$(bash "$S/wf-diff.sh" --weight 2>/dev/null)"
git checkout -q .claude/workflow/MA-100/state.json; rm -rf src/.claude
if [ "$(id -u)" -ne 0 ]; then
  echo x > src/secret.js; chmod 000 src/secret.js
  OUT="$(bash "$S/wf-diff.sh" --weight 2>&1)"
  eq "an unreadable file does not zero the weight" "$(w "$W2" weight_prod)" "$(w "$OUT" weight_prod)"
  has "an unreadable file is named" "src/secret.js" "$OUT"
  rm -f src/secret.js
fi
git checkout -q src/b.js; rm -rf "src/new dir" ignored.js .claude/scratch.js

# Documentation is weighed apart, in the three modes, and no limit counts it.
D0="$(bash "$S/wf-diff.sh" --size 2>/dev/null)"
mkdir -p docs commands tests/fixtures
seq 1 500 > docs/guide.txt; seq 1 40 > commands/wf-test.md; seq 1 6 > tests/fixtures/case.md
for m in --weight --size --quick; do
  D1="$(bash "$S/wf-diff.sh" $m 2>/dev/null)"
  eq "$m counts docs apart" "$(w "$D0" weight_prod) 546" "$(w "$D1" weight_prod) $(w "$D1" weight_docs)"
done
bash "$S/wf-diff.sh" --size >/dev/null 2>&1; eq "docs do not cross the limit" "0" "$?"
eq "docs are not production files" "$(w "$D0" files_prod)" "$(w "$(bash "$S/wf-diff.sh" --size 2>/dev/null)" files_prod)"
jq '.quick={"max_prod_files":10}' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
bash "$S/wf-diff.sh" --quick >/dev/null 2>&1; eq "docs do not leave the quick track" "0" "$?"
jq 'del(.quick)' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
seq 1 6 > docs/guía.md; seq 1 3 > docs/flow.svg; seq 1 30 > docs/app.js
D1="$(bash "$S/wf-diff.sh" --size 2>/dev/null)"
eq "accents and diagrams are still docs" "555" "$(w "$D1" weight_docs)"
eq "code under docs/ is production" "$(( $(w "$D0" weight_prod) + 30 ))" "$(w "$D1" weight_prod)"
rm -f docs/guía.md docs/flow.svg docs/app.js
jq '.weight_docs=["docs/*"]' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
D1="$(bash "$S/wf-diff.sh" --size 2>/dev/null)"
eq "weight_docs replaces the default" "500" "$(w "$D1" weight_docs)"
eq "a product .md named test is production" "$(( $(w "$D0" weight_prod) + 40 ))" "$(w "$D1" weight_prod)"
eq "a product .md counts as a file" "$(( $(w "$D0" files_prod) + 1 ))" "$(w "$D1" files_prod)"
eq "a .md in a fixtures folder is a test" "$(( $(w "$D0" weight_tests) + 6 ))" "$(w "$D1" weight_tests)"
mkdir -p src/__fixtures__ src/testdata; seq 1 5 > src/__fixtures__/c.md; seq 1 3 > src/testdata/d.md
eq "a .md in __fixtures__ or testdata is a test" "$(( $(w "$D1" weight_tests) + 8 ))" \
   "$(w "$(bash "$S/wf-diff.sh" --size 2>/dev/null)" weight_tests)"
rm -rf src/__fixtures__ src/testdata
mkdir -p specs/001-a skills/test-runner skills/load-fixtures; seq 1 4 > specs/001-a/spec.md
seq 1 3 > skills/test-runner/SKILL.md; seq 1 2 > skills/load-fixtures/SKILL.md
eq "a product .md is no test for a word in its folder" "$(( $(w "$D1" weight_prod) + 9 ))" \
   "$(w "$(bash "$S/wf-diff.sh" --size 2>/dev/null)" weight_prod)"
rm -rf specs/001-a skills/test-runner skills/load-fixtures; rmdir specs skills 2>/dev/null
jq '.weight_docs=[]' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
eq "weight_docs [] means nothing is docs" "0" "$(w "$(bash "$S/wf-diff.sh" --size 2>/dev/null)" weight_docs)"
jq 'del(.weight_docs)' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
# A rename is weighed by its new path: only the edited lines, in the new class.
RN="$(mktemp -d)"; ( cd "$RN"; git init -q -b main; git config user.email t@t; git config user.name t
  mkdir commands guides; seq 1 200 > commands/wf-a.md; seq 1 200 > guides/old.md
  git add -A; git commit -qm base; git checkout -qb x
  git mv commands/wf-a.md commands/wf-test.md; git mv guides/old.md guides/new.md
  seq 1 5 >> commands/wf-test.md; seq 1 7 >> guides/new.md; git add -A; git commit -qm rename )
D1="$(cd "$RN" && bash "$S/wf-diff.sh" --weight 2>/dev/null)"
eq "a renamed document is docs" "0 0 12" "$(w "$D1" weight_prod) $(w "$D1" weight_tests) $(w "$D1" weight_docs)"
mkdir -p "$RN/.claude/workflow"; echo '{"weight_docs":["guides/*"]}' > "$RN/.claude/workflow/config.json"
D1="$(cd "$RN" && bash "$S/wf-diff.sh" --weight 2>/dev/null)"
eq "a renamed product .md is production" "5 0 7" "$(w "$D1" weight_prod) $(w "$D1" weight_tests) $(w "$D1" weight_docs)"
rm -rf "$RN"
rm -rf docs/guide.txt commands/wf-test.md tests/fixtures/case.md; rmdir docs commands tests/fixtures tests 2>/dev/null

echo "═══ wf-checks ═══"
J="$(bash "$S/wf-checks.sh" --json)"
eq "detects that checks exist"  "true"  "$(printf '%s' "$J" | jq -r .configured)"
eq "reports the global failure" "false" "$(printf '%s' "$J" | jq -r .passed)"
eq "check that passes"          "true"  "$(printf '%s' "$J" | jq -r '.results[] | select(.name=="ok") | .passed')"
has "captures the failing check's output" "boom" "$(printf '%s' "$J" | jq -r '.results[] | select(.name=="fails") | .output')"
bash "$S/wf-checks.sh" >/dev/null 2>&1
eq "exit 1 if any fails" "1" "$?"

jq 'del(.checks)' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
bash "$S/wf-checks.sh" >/dev/null 2>&1
eq "exit 2 with no checks configured" "2" "$?"

echo "═══ wf-gate ═══"
G="$REPO/hooks/wf-gate.sh"
gate() { echo "{\"tool_name\":\"$1\",\"cwd\":\"$SB\",\"tool_input\":{\"file_path\":\"$2\"}}" | \
         WF_GATE="${3:-observe}" HOME="$SB" bash "$G" >/dev/null 2>&1; echo $?; }

jq '.stage="review-plan" | .approved=false' .claude/workflow/MA-100/state.json > t && mv t .claude/workflow/MA-100/state.json
eq "observe does not block"              "0" "$(gate Edit "$SB/src/a.js" observe)"
eq "enforce blocks in review-plan"       "2" "$(gate Edit "$SB/src/a.js" enforce)"
eq "enforce allows .claude/workflow"     "0" "$(gate Edit "$SB/.claude/workflow/MA-100/plan.md" enforce)"
eq "enforce allows docs/"                "0" "$(gate Edit "$SB/docs/x.md" enforce)"
eq "does not apply to Read"              "0" "$(gate Read "$SB/src/a.js" enforce)"
eq "WF_GATE=off never blocks"            "0" "$(gate Edit "$SB/src/a.js" off)"

jq '.approved=true' .claude/workflow/MA-100/state.json > t && mv t .claude/workflow/MA-100/state.json
eq "approved lets it through"            "0" "$(gate Edit "$SB/src/a.js" enforce)"

jq '.approved=false | .stage="implement"' .claude/workflow/MA-100/state.json > t && mv t .claude/workflow/MA-100/state.json
rm -f .claude/workflow/MA-100/plan.md
eq "implement without a plan: no block"  "0" "$(gate Edit "$SB/src/a.js" enforce)"

printf '# Plan\n\n## Files to modify/create\n| File | Change | Reason |\n|---|---|---|\n| src/a.js | new | x |\n\n## Suggested implementation order\n1. a\n' \
  > .claude/workflow/MA-100/plan.md
eq "implement, files but no Responsibilities: blocks" "2" "$(gate Edit "$SB/src/a.js" enforce)"
eq "implement, no Responsibilities, observe: passes"  "0" "$(gate Edit "$SB/src/a.js" observe)"
eq "implement, no Responsibilities: plan.md editable"  "0" "$(gate Edit "$SB/.claude/workflow/MA-100/plan.md" enforce)"
eq "the would-block event names its reason" "1" \
   "$(grep -c '"event":"gate_would_block".*"reason":"no-responsibilities"' "$SB/.claude/workflow/events.jsonl")"

printf '\n## Responsibilities\nApproach: x\n\n| File | Its one responsibility | New functions / hooks it holds | Why here |\n|---|---|---|---|\n' \
  >> .claude/workflow/MA-100/plan.md
eq "an empty Responsibilities table still blocks" "2" "$(gate Edit "$SB/src/a.js" enforce)"
printf '| src/a.js | storage of the tab state | readA | R3 |\n' >> .claude/workflow/MA-100/plan.md
eq "a filled Responsibilities table lets it through" "0" "$(gate Edit "$SB/src/a.js" enforce)"

printf '# Plan\n\n## Files to modify/create\n| File | Change | Reason |\n|---|---|---|\n' > .claude/workflow/MA-100/plan.md
eq "a plan with no files to place: no block" "0" "$(gate Edit "$SB/src/a.js" enforce)"
rm -f .claude/workflow/MA-100/plan.md

jq '.stage="test"' .claude/workflow/MA-100/state.json > t && mv t .claude/workflow/MA-100/state.json
eq "other stages do not block"           "0" "$(gate Edit "$SB/src/a.js" enforce)"

jq '.stage="review-plan"' .claude/workflow/MA-100/state.json > t && mv t .claude/workflow/MA-100/state.json
echo 'broken{' > .claude/workflow/MA-100/state.json
eq "fail-open with a corrupt state"      "0" "$(gate Edit "$SB/src/a.js" enforce)"

NOWF="$(mktemp -d)"; git -C "$NOWF" init -q .
eq "project without a workflow: stays out" "0" \
   "$(echo "{\"tool_name\":\"Edit\",\"cwd\":\"$NOWF\",\"tool_input\":{\"file_path\":\"$NOWF/x.js\"}}" | \
      WF_GATE=enforce bash "$G" >/dev/null 2>&1; echo $?)"

echo "═══ wf-shape ═══"
H="$REPO/hooks/wf-shape.sh"
shape() { echo "{\"tool_name\":\"${3:-Edit}\",\"cwd\":\"$SB\",\"tool_input\":{\"file_path\":\"$1\"}}" | \
          HOME="$SB" WF_SHAPE="${2:-on}" bash "$H" >/dev/null 2>&1; echo $?; }
lines() { seq 1 "$2" > "$1"; }

lines src/grow.js 10; git add src/grow.js >/dev/null; git commit -qm grow
lines src/grow.js 300
eq "at the limit: silent"                      "0" "$(shape "$SB/src/grow.js")"
lines src/grow.js 301
eq "crossing the limit: speaks"                "2" "$(shape "$SB/src/grow.js")"
eq "the warning is recorded as an event"       "1" "$(grep -c '"event":"shape_warning".*"file":"src/grow.js"' "$SB/.claude/workflow/events.jsonl")"
lines src/grow.js 330
eq "growing a little more: silent"             "0" "$(shape "$SB/src/grow.js")"
lines src/grow.js 351
eq "another step past the warning: speaks"     "2" "$(shape "$SB/src/grow.js")"

lines src/legacy.js 400; git add src/legacy.js >/dev/null; git commit -qm legacy
lines src/legacy.js 420
eq "big at HEAD, small growth: silent"         "0" "$(shape "$SB/src/legacy.js")"
lines src/legacy.js 450
eq "big at HEAD, grows a step: speaks"         "2" "$(shape "$SB/src/legacy.js")"

mkdir -p src/tests; lines src/tests/huge.test.js 900
eq "tests are not production"                  "0" "$(shape "$SB/src/tests/huge.test.js")"
lines src/notes.md 900
eq "non-code files are ignored"                "0" "$(shape "$SB/src/notes.md")"
lines src/new.ts 500
eq "WF_SHAPE=off stays quiet"                  "0" "$(shape "$SB/src/new.ts" off)"
eq "a new file over the limit speaks"          "2" "$(shape "$SB/src/new.ts")"
eq "Read is not its business"                  "0" "$(shape "$SB/src/new.ts" on Read)"

jq '.max_file_lines=1000' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
lines src/configured.ts 600
eq "the project's max_file_lines wins"         "0" "$(shape "$SB/src/configured.ts")"
jq 'del(.max_file_lines)' .claude/workflow/config.json > t && mv t .claude/workflow/config.json

NOWF2="$(mktemp -d)"; git -C "$NOWF2" init -q .; seq 1 900 > "$NOWF2/x.js"
eq "project without a workflow: stays out"     "0" \
   "$(echo "{\"tool_name\":\"Edit\",\"cwd\":\"$NOWF2\",\"tool_input\":{\"file_path\":\"$NOWF2/x.js\"}}" | \
      HOME="$SB" bash "$H" >/dev/null 2>&1; echo $?)"
rm -rf "$NOWF2" src/grow.js src/legacy.js src/tests src/notes.md src/new.ts src/configured.ts
git rm -q --cached src/grow.js src/legacy.js >/dev/null 2>&1; git commit -qm "drop shape fixtures" >/dev/null 2>&1

echo "═══ wf-prod-guard ═══"
P="$REPO/hooks/wf-prod-guard.sh"
PH="$(mktemp -d)"; mkdir -p "$PH/.claude/workflow"
echo '{"prod_hosts":["prod\\.example\\.com"]}' > "$PH/.claude/workflow/config.json"
guard() { out="$(printf '%s' "$1" | HOME="${2:-$PH}" bash "$P" 2>/dev/null)"; [ -z "$out" ] && { echo allow; return; }; printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // "allow"'; }
pjs() { jq -cn --arg c "$1" '{tool_name:"mcp__claude-in-chrome__javascript_tool",tool_input:{tabId:1,text:$c}}'; }
psh() { jq -cn --arg c "$1" --arg d "${2:-/}" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}'; }
eq "fetch DELETE asks"                    "ask"   "$(guard "$(pjs "fetch('/x/36',{method:'DELETE'})")")"
eq "a helper's POST argument asks"        "ask"   "$(guard "$(pjs "await bc('/x','POST',{code:'a'})")")"
eq "lower-case method option asks"        "ask"   "$(guard "$(pjs "fetch(u,{method:'delete'})")")"
eq "XHR open PATCH asks"                  "ask"   "$(guard "$(pjs "x.open('PATCH', u)")")"
eq "a batch step with DELETE asks"        "ask"   "$(guard "$(jq -cn '{tool_name:"mcp__claude-in-chrome__browser_batch",tool_input:{actions:[{text:"fetch(u,{method:\"DELETE\"})"}]}}')")"
eq "a plain GET passes"                   "allow" "$(guard "$(pjs "fetch('/api/carts/1?lang=en')")")"
eq "a helper defaulting to GET passes"    "allow" "$(guard "$(pjs "const bc = async (p, method='GET') => {}")")"
eq "curl DELETE to a configured prod host asks" "ask" "$(guard "$(psh "curl -X DELETE https://prod.example.com/x/36")")"
eq "curl with a body to it asks"          "ask"   "$(guard "$(psh "curl -d '{}' https://prod.example.com/x")")"
eq "curl GET to it passes"                "allow" "$(guard "$(psh "curl -s https://prod.example.com/x")")"
eq "curl DELETE to another host passes"   "allow" "$(guard "$(psh "curl -X DELETE https://staging.example.com/x")")"
EMPTYH="$(mktemp -d)"
eq "no prod_hosts anywhere: curl passes"  "allow" "$(guard "$(psh "curl -X DELETE https://prod.example.com/x")" "$EMPTYH")"
PROJ="$(mktemp -d)"; git -C "$PROJ" init -q .; mkdir -p "$PROJ/.claude/workflow"
echo '{"prod_hosts":["api\\.shop\\.test"]}' > "$PROJ/.claude/workflow/config.json"
eq "the project's prod_hosts count"       "ask"   "$(guard "$(psh "curl -X PUT https://api.shop.test/x" "$PROJ")" "$EMPTYH")"
eq "WF_PROD_HOSTS counts"                 "ask"   "$(WF_PROD_HOSTS='env\.test' guard "$(psh "curl -X DELETE https://env.test/x")" "$EMPTYH")"
eq "curl inside a string is not a call"   "allow" "$(guard "$(psh "echo 'curl -X DELETE https://prod.example.com/x' | bash hook.sh")")"
eq "curl in a JSON fixture is not a call" "allow" "$(guard "$(psh 'printf %s "{\"command\":\"curl -X DELETE https://prod.example.com/x\"}" | jq .')")"
eq "curl after && asks"                   "ask"   "$(guard "$(psh "cd /tmp && curl -X DELETE https://prod.example.com/x")")"
eq "curl inside \$( ) asks"               "ask"   "$(guard "$(psh 'r=$(curl -s -X PUT https://prod.example.com/x)')")"
eq "curl behind an env var asks"          "ask"   "$(guard "$(psh "TOKEN=1 curl -X DELETE https://prod.example.com/x")")"
eq "WF_PROD_GUARD=off stays quiet"        "allow" "$(WF_PROD_GUARD=off guard "$(pjs "fetch(u,{method:'DELETE'})")")"
eq "garbage input fails open"             "0"     "$(echo 'not json' | bash "$P" >/dev/null 2>&1; echo $?)"
# project.json: the union of every copy on disk, with no per-ticket choice.
PJG="$(cd "$(mktemp -d)" && pwd -P)"; git -C "$PJG" init -q -b main .
git -C "$PJG" -c user.email=t@t.t -c user.name=t commit -q --allow-empty -m base
mkdir -p "$PJG/.claude/workflow"; echo '{"prod_hosts":["main\\.shop\\.test"]}' > "$PJG/.claude/workflow/project.json"
git -C "$PJG" worktree add -q -b PG-1-x "$PJG-wt" HEAD; mkdir -p "$PJG-wt/.claude/workflow"
echo '{"prod_hosts":["branch\\.shop\\.test"]}' > "$PJG-wt/.claude/workflow/project.json"
eq "a host in the main checkout's project.json asks there"  "ask"   "$(guard "$(psh "curl -X PUT https://main.shop.test/x" "$PJG")" "$EMPTYH")"
eq "and from a worktree"                                   "ask"   "$(guard "$(psh "curl -X PUT https://main.shop.test/x" "$PJG-wt")" "$EMPTYH")"
eq "a host only in the worktree's copy asks there"         "ask"   "$(guard "$(psh "curl -X PUT https://branch.shop.test/x" "$PJG-wt")" "$EMPTYH")"
eq "but not from the main checkout"                        "allow" "$(guard "$(psh "curl -X PUT https://branch.shop.test/x" "$PJG")" "$EMPTYH")"
echo '{"prod_hosts":["main\\.shop\\.test"]}' > "$PJG/.claude/workflow/config.json"
echo '{ broken' > "$PJG/.claude/workflow/project.json"
eq "a broken project.json leaves config.json's hosts guarded" "ask" "$(guard "$(psh "curl -X PUT https://main.shop.test/x" "$PJG")" "$EMPTYH")"
eq "and the global ones"                                   "ask"   "$(guard "$(psh "curl -X DELETE https://prod.example.com/x" "$PJG")")"
echo '{"prod_hosts":["(bad"]}' > "$PJG/.claude/workflow/project.json"
eq "an invalid host regex does not unguard the others"     "ask"   "$(guard "$(psh "curl -X PUT https://main.shop.test/x" "$PJG")" "$EMPTYH")"
mkdir -p "$PJG/.claude/workflow/PG-1"; echo '{"project_config":"branch"}' > "$PJG/.claude/workflow/PG-1/state.json"
echo '{"ticket_pattern":"MAIN-[0-9]+"}' > "$PJG/.claude/workflow/project.json"
echo '{"ticket_pattern":"BR-[0-9]+"}' > "$PJG-wt/.claude/workflow/project.json"
eq "config-main ignores the ticket's choice of copy" "MAIN-[0-9]+" "$(cd "$PJG-wt" && bash "$S/wf-lib.sh" config-main .ticket_pattern)"
eq "project-files lists both copies" "$PJG/.claude/workflow/project.json
$PJG-wt/.claude/workflow/project.json" "$(cd "$PJG-wt" && bash "$S/wf-lib.sh" project-files)"
git -C "$PJG" worktree remove --force "$PJG-wt"
rm -rf "$PH" "$EMPTYH" "$PROJ" "$PJG"

echo "═══ model selection ═══"
# The gate section deliberately left a corrupt state behind; restore it so
# enter-stage can write (it correctly refuses to touch unparseable JSON).
cp /tmp/wf-good.json .claude/workflow/MA-100/state.json
# The four Agent-spawning stages used to pass no model, so the agent inherited
# the session's — making plan.md a product of an unrelated setting.
eq "analyze defaults to opus"       "opus" "$(bash "$S/wf-lib.sh" model analyze)"
eq "review-plan defaults to opus"   "opus" "$(bash "$S/wf-lib.sh" model review-plan)"
eq "validate defaults to opus"      "opus" "$(bash "$S/wf-lib.sh" model validate)"
eq "mr-review defaults to opus"     "opus" "$(bash "$S/wf-lib.sh" model mr-review)"

# Bounded transformation with a checkable result: sonnet is adequate, and
# delegating also keeps the diff out of the session's context window.
eq "mr-desc defaults to sonnet"     "sonnet" "$(bash "$S/wf-lib.sh" model mr-desc)"
eq "commit defaults to sonnet"      "sonnet" "$(bash "$S/wf-lib.sh" model commit)"
eq "test defaults to sonnet"        "sonnet" "$(bash "$S/wf-lib.sh" model test)"

# Stages that run in the user's session have no model to choose.
bash "$S/wf-lib.sh" model implement >/dev/null 2>&1
eq "main-context stage has no model" "1" "$?"

jq '.models={"validate":"sonnet"}' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
eq "config overrides the default"   "sonnet" "$(bash "$S/wf-lib.sh" model validate)"
eq "unconfigured stage keeps default" "opus" "$(bash "$S/wf-lib.sh" model analyze)"
eq "WF_MODEL overrides everything"  "haiku"  "$(WF_MODEL=haiku bash "$S/wf-lib.sh" model validate)"

# A typo must not silently route a stage somewhere unintended.
jq '.models={"analyze":"gtp-4"}' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
eq "unknown model falls back to opus" "opus" "$(bash "$S/wf-lib.sh" model analyze 2>/dev/null)"
has "unknown model warns"  "unknown model" "$(bash "$S/wf-lib.sh" model analyze 2>&1 >/dev/null)"

jq 'del(.models)' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
# HOME is redirected so the update notice — which reads the real global config —
# can't leak into this assertion. A suite must not depend on the machine it runs on.
bash "$S/wf-lib.sh" enter-stage analyze >/dev/null
has "context exposes the model" "model=opus" "$(HOME="$SB/nohome" bash "$S/wf-lib.sh" context)"

echo "═══ implement advice ═══"
# Conservative by construction: anything missing means "stay on the strong
# model". Advising a downgrade on an unverified plan is the worse failure.
adv() { bash "$S/wf-lib.sh" implement-advice | sed -n '1s/recommended_model=//p'; }
CX=.claude/workflow/MA-100/complexity.json

jq '.approved=true' .claude/workflow/MA-100/state.json > t && mv t .claude/workflow/MA-100/state.json
rm -f "$CX"
eq "no estimate → strong model"        "opus" "$(adv)"

echo '{"points":2,"dimensions":{"sister_feature":{"value":"found"}}}' > "$CX"
eq "simple + sister + approved → sonnet" "sonnet" "$(adv)"

echo '{"points":2,"dimensions":{"sister_feature":{"value":"none"}}}' > "$CX"
eq "no sister feature → strong model"  "opus" "$(adv)"

echo '{"points":8,"dimensions":{"sister_feature":{"value":"found"}}}' > "$CX"
eq "high complexity → strong model"    "opus" "$(adv)"

echo '{"points":2,"dimensions":{"sister_feature":{"value":"found"}}}' > "$CX"
jq '.approved=false' .claude/workflow/MA-100/state.json > t && mv t .claude/workflow/MA-100/state.json
eq "plan not approved → strong model"  "opus" "$(adv)"

echo 'broken{' > "$CX"
jq '.approved=true' .claude/workflow/MA-100/state.json > t && mv t .claude/workflow/MA-100/state.json
eq "corrupt complexity.json → strong model" "opus" "$(adv)"
has "advice explains itself" "reason=" "$(bash "$S/wf-lib.sh" implement-advice)"
rm -f "$CX"

echo "═══ update notice (wf-lib) ═══"
# Lives here rather than in a hook because a SessionStart hook fires but its
# stdout never reaches the terminal — an unseen notice is not a notice.
VH="$(mktemp -d)"; mkdir -p "$VH/.claude/workflow"
FAKE="$(mktemp -d)"
fgit() { git -C "$FAKE" -c user.name=t -c user.email=t@t "$@"; }
# origin/main is a local ref here: the notice only ever reads refs.
fake_main() { fgit add -A; fgit commit -q -m "$1"; fgit update-ref refs/remotes/origin/main HEAD; fgit rev-parse HEAD; }
installed_as() {  # installed_as <version> [commit]
  jq -n --arg p "$FAKE" --arg v "$1" --arg c "${2:-}" \
    '{repo_path:$p, installed_version:$v} + (if $c == "" then {} else {installed_commit:$c} end)' > "$VH/.claude/workflow/config.json"
}
notice() { HOME="$VH" "$S/wf-lib.sh" version-notice 2>&1; }
# A fresh cache, so that no case starts the background fetch. Its old `behind` is ignored.
jq -n --argjson n "$(date +%s)" '{last_fetch:$n, behind:7}' > "$VH/.claude/workflow/.version-check"
git init -q "$FAKE"; mkdir "$FAKE/commands" "$FAKE/docs"
echo "1.9.0" > "$FAKE/VERSION"; echo a > "$FAKE/commands/wf.md"; C1="$(fake_main one)"
echo "1.10.0" > "$FAKE/VERSION"; echo b > "$FAKE/commands/wf.md"; C2="$(fake_main two)"

installed_as 1.9.0 "$C1"; OUT="$(notice)"
has "warns when main has something new" "v1.10.0 available (v1.9.0 installed), 1 new commit(s) in main" "$OUT"
has "names /wf-update"                  "→ /wf-update" "$OUT"

# After /wf-update: main is installed, and the checkout stays where it was.
fgit checkout -q --detach "$C1"
installed_as 1.10.0 "$C2"; eq "no downgrade when the checkout is behind"  "" "$(notice)"
installed_as 1.10.0;       eq "nor without the installed commit"           "" "$(notice)"
installed_as 1.9.0;        has "without the commit, a newer version is told" "v1.10.0 available (v1.9.0 installed)" "$(notice)"
installed_as 1.11.0 "$(printf '%040d' 1)"; eq "an unknown commit falls back to the version" "" "$(notice)"
fgit checkout -q --detach "$C2"

echo x > "$FAKE/docs/backlog.md"; fake_main docs >/dev/null
installed_as 1.10.0 "$C2"; eq "silent when only docs changed" "" "$(notice)"
echo c > "$FAKE/commands/wf.md"; fake_main three >/dev/null
OUT="$(notice)"
has "same version, new commits: told" "claude-workflow: 1 new commit(s) in main" "$OUT"
eq  "silent when disabled"            "" "$(WF_VERSION_CHECK=off notice)"
C3="$(fgit rev-parse HEAD)"; echo d > "$FAKE/commands/wf.md"; fake_main four >/dev/null
echo c > "$FAKE/commands/wf.md"; fake_main revert >/dev/null
installed_as 1.10.0 "$C3"; eq "silent when a change was reverted" "" "$(notice)"

# The daily fetch, in the background, follows main also after it was rewritten.
git init -q --bare "$VH/origin.git"; fgit remote add origin "$VH/origin.git"
NEW="$(fgit commit-tree "$C2^{tree}" -m rewritten)"; fgit push -q origin "$NEW:refs/heads/main"
fgit update-ref refs/remotes/origin/main "$C3"
echo '{"last_fetch":0}' > "$VH/.claude/workflow/.version-check"; notice >/dev/null
for _ in $(seq 50); do grep -q '"last_fetch":0' "$VH/.claude/workflow/.version-check" || break; sleep 0.2; done
eq "the daily fetch follows a rewritten main" "$NEW" "$(fgit rev-parse refs/remotes/origin/main)"
fgit update-ref -d refs/remotes/origin/main
eq  "silent without origin/main"      "" "$(notice)"

# Fail-silent: this runs at the top of every stage command, so a broken global
# config must never produce noise, let alone a non-zero exit.
echo 'not json' > "$VH/.claude/workflow/config.json"
OUT="$(HOME="$VH" "$S/wf-lib.sh" version-notice 2>&1)"; RC=$?
eq "silent on corrupt global config"  "" "$OUT"
eq "exit 0 on corrupt global config"  "0" "$RC"

OUT="$(HOME="$VH/nope" "$S/wf-lib.sh" version-notice 2>&1)"
eq "silent with no global config"     "" "$OUT"

# repo_path pointing somewhere that no longer exists is a real case: the repo
# gets moved or deleted, and every stage command would start erroring.
jq -n '{repo_path:"/nonexistent/repo", installed_version:"0.0.1"}' > "$VH/.claude/workflow/config.json"
OUT="$(HOME="$VH" "$S/wf-lib.sh" version-notice 2>&1)"
eq "silent when repo_path is gone"    "" "$OUT"
rm -rf "$VH" "$FAKE"

# Every way into the pipeline has to surface the notice, or it reaches nobody:
# `/wf` and `/wf-refine` run before a ticket exists and call `version-notice`
# directly, the rest inherit it from `context`. This asserts the wiring in the
# command files, which is the part a refactor silently drops.
for c in wf wf-refine wf-analyze wf-review-plan wf-implement wf-validate wf-test wf-mr-desc wf-mr-review wf-retro; do
  if grep -qE 'wf-lib\.sh (context|version-notice)' "$REPO/commands/$c.md"; then
    ok "/$c surfaces the update notice"
  else
    bad "/$c surfaces the update notice" "a context or version-notice call" "neither"
  fi
done

echo ""
echo "═══ docs line before the MR ═══"
# The rule lives once, in the guide; both closing stages have to point at it.
DOCS_RULE="Before the MR: the docs line"
if grep -qxF "## $DOCS_RULE" "$REPO/guides/documentation.md"; then
  ok "the guide has the docs line rule"
else
  bad "the guide has the docs line rule" "## $DOCS_RULE" "no such section"
fi
for c in wf-test wf-quick; do
  if tr '\n' ' ' < "$REPO/commands/$c.md" | grep -qF "guides/documentation.md\` → *$DOCS_RULE*"; then
    ok "/$c applies the docs line rule"
  else
    bad "/$c applies the docs line rule" "a pointer to *$DOCS_RULE*" "none"
  fi
done

echo ""
echo "═══ continue here or open another session ═══"
# One rule, in the guide. The three commands follow it and repeat none of it.
GUIDE="$REPO/guides/ticket-resolution.md"
EXITS="$(sed -n '/^### Continue here or open another session$/,/^## /p' "$GUIDE")"
has "the guide offers to continue here"        "continue here (recommended)" "$EXITS"
has "and to open another session"              "open another session in" "$EXITS"
has "the session moves with /cd"               '`/cd <path>`' "$EXITS"
has "and is tied to the ticket"                'wf-session.sh bind <ticket>' "$EXITS"
has "the pointer is only for the main checkout" "From a worktree, never" "$(cat "$GUIDE")"
WHERE="$(sed -n "/^### Where a ticket's work goes$/,/^### /p" "$GUIDE" | tr '\n' ' ' | tr -s ' ')"
has "a worktree made for other work is busy"  "This checkout is a worktree.*as .busy. below, whatever .checkout-busy. says" "$WHERE"
has "the session's ticket is defined once"     "at the very start of the command the user typed" "$WHERE"
has "a lost reading is asked for"             "if it was lost (a compaction), ask the user" "$WHERE"
has "working here ties an untied session"     "is none, or this one is only on its .also:. line → .wf-session.sh bind <ticket>." "$WHERE"
has "and asks one tied to another ticket"     "it is another → don't go on yet" "$WHERE"
has "a free checkout asks, switches and then binds" "the answer, the switch, .bind.*ask 2's question, but don't .bind. on the yes" "$WHERE"
has "and it binds when the branch is declined"  "When the user declines the branch and the work stays here all the same (4), run it then" "$WHERE"
has "an allowed ticket is said, not asked"     "say that the session changes from <other> to it before the .bind." "$WHERE"
has "a switch in a free checkout is followed by bind" "Once on the ticket's branch, always run .wf-session.sh bind <ticket>." "$WHERE"
eq  "nowhere else says when to read it"       "1" "$(grep -c 'wf-session.sh whoami' "$GUIDE")"
has "after /clear the command names the ticket" "After a ./clear. it is ./wf <ticket>." "$(sed -n '/^### Continue here/,/^## /p' "$GUIDE" | tr '\n' ' ')"
MOVE="$(printf '%s' "$EXITS" | tr '\n' ' ' | tr -s ' ')"
has "a session on another ticket is not moved" "| another ticket, even a closed one | Don't move. .*open a session in .<path>. .*type ./clear. here" "$MOVE"
has "one on this ticket moves without asking" "| this ticket, or this one on its .also:. line | Continue here, without asking" "$MOVE"
has "going on without /cd is noticed"         "git rev-parse --show-toplevel. is .<path>.. If not, say where the session is and show the line again" "$MOVE"
has "who else has the ticket is checked"      "wf-sessions.sh on <ticket> <path>.*recommend going on there" "$MOVE"
has "EnterWorktree is ruled out"              "Do not use .EnterWorktree. instead" "$MOVE"
has "a pending install does not hold the move" "it does not hold the move, only the tests wait for it" "$WHERE"
has "/wf-implement moves by the same rule"    "Continue here or open another session" "$(cat "$REPO/commands/wf-implement.md")"
for c in wf wf-quick wf-refine; do
  BODY="$(tr '\n' ' ' < "$REPO/commands/$c.md")"
  eq "/$c follows where a ticket's work goes" "yes" \
    "$(printf '%s' "$BODY" | grep -qF "guides/ticket-resolution.md\` → *Where a ticket's work goes*" && echo yes)"
  eq "/$c does not decide the exit itself" "" "$(printf '%s' "$BODY" | grep -o "open a session")"
  # A relative path is the worktree's own .claude once the session has moved.
  eq "/$c writes no ticket file by a relative path" "" "$(grep -nE '`\.claude/workflow/(BC-XXXX|\{ticketId\})' "$REPO/commands/$c.md")"
done
for c in wf wf-quick wf-refine wf-implement; do
  eq "/$c reads the session's ticket before anything else" "1" "$(awk '/^## Step 0/ { on = 1 }
    on && /wf-session.sh whoami/ { print 1; exit } on && /wf-lib.sh|activeTicket/ { print 0; exit }' "$REPO/commands/$c.md")"
done

# /wf-refine's own block, run as it is written: the folder is readable, and a broken state stops it.
BLOCK="$(awk '/^```/ { if (on && /^```$/) { if (b ~ /enter-stage refine/) printf "%s", b; on = 0 } else { on = 1; b = "" } next }
  on { b = b $0 "\n" }' "$REPO/commands/wf-refine.md" | sed "s#~/.claude/scripts#$S#g; s/BC-XXXX/MA-951/g")"
OUT="$(cd "$SB" && bash -c "$BLOCK" 2>/dev/null)"
eq "/wf-refine finds the ticket's folder" "dir=$SB/.claude/workflow/MA-951" "$(printf '%s\n' "$OUT" | grep '^dir=')"
echo 'broken{' > "$SB/.claude/workflow/MA-951/state.json"
eq "/wf-refine stops on a broken state" "1" "$(cd "$SB" && bash -c "$BLOCK" >/dev/null 2>&1; echo $?)"
rm -rf "$SB/.claude/workflow/MA-951"

echo ""
echo "═══ stage vocabulary ═══"
# `commit` carries a model default without being a pipeline stage; validating
# model lookups against WF_STAGES alone used to reject it.
eq "commit resolves a model without being a stage" "sonnet" "$(bash "$S/wf-lib.sh" model commit 2>/dev/null)"
bash "$S/wf-lib.sh" model implement >/dev/null 2>&1
eq "a stage with no agent exits 1, silently" "1" "$?"
eq "a stage with no agent prints nothing" "" "$(bash "$S/wf-lib.sh" model implement 2>/dev/null)"
bash "$S/wf-lib.sh" model testing >/dev/null 2>&1
eq "an unknown stage exits 2" "2" "$?"
has "an unknown stage suggests the closest one" "Did you mean 'test'" "$(bash "$S/wf-lib.sh" model testing 2>&1)"
has "separators are ignored when suggesting" "Did you mean 'mr-review'" "$(bash "$S/wf-lib.sh" enter-stage mrreview 2>&1)"
eq "a name close to nothing gets no suggestion" "" "$(bash "$S/wf-lib.sh" enter-stage zzz 2>&1 | grep -o "Did you mean")"
bash "$S/wf-lib.sh" set-state stage '"testing"' >/dev/null 2>&1
eq "set-state refuses an invalid stage" "1" "$?"
eq "set-state left the state untouched" "analyze" "$(bash "$S/wf-lib.sh" state '.stage')"

echo "═══ related_projects ═══"
mkdir -p "$SB/../sibling" && (cd "$SB/../sibling" && git init -q . && git remote add origin git@x:g/sibling.git)
jq '.related_projects=[{"name":"sibling","path":"../sibling"}]' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
has "a resolvable entry is reported" "related_project=sibling" "$(bash "$S/wf-lib.sh" related-check 2>&1)"
bash "$S/wf-lib.sh" related-check >/dev/null 2>&1
eq "a valid config exits 0" "0" "$?"
jq '.related_projects=["https://example.com/org/repo"]' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
has "a URL entry is rejected, not skipped" "not an object" "$(bash "$S/wf-lib.sh" related-check 2>&1)"
bash "$S/wf-lib.sh" related-check >/dev/null 2>&1
eq "a malformed config exits 1" "1" "$?"
jq '.related_projects=[{"name":"nopath"}]' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
has "an entry with no path is rejected" 'has no' "$(bash "$S/wf-lib.sh" related-check 2>&1)"
jq '.related_projects=[{"name":"sibling","path":"../does-not-exist"}]' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
has "a broken path is reported" "DOES NOT RESOLVE" "$(bash "$S/wf-lib.sh" related-check 2>&1)"
jq '.related_projects=[{"name":"wrongname","path":"../sibling"}]' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
has "a path pointing at another repo is caught" "DIFFERENT repo" "$(bash "$S/wf-lib.sh" related-check 2>&1)"

echo "═══ ticket repo ownership ═══"
jq '.related_projects=[{"name":"sibling","path":"../sibling"}]' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
# The guard compares this checkout's identity against the ticket's `repo`, so it
# is deliberately inert until the repo has an origin to be identified by.
bash "$S/wf-lib.sh" repo-check >/dev/null 2>&1
eq "without an origin the guard stays silent" "0" "$?"
git remote add origin "git@x:g/$(basename "$SB").git"
jq --arg n "$(basename "$SB")" '.related_projects=[{"name":"sibling","path":"../sibling"}]' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
bash "$S/wf-lib.sh" repo-check >/dev/null 2>&1
eq "a ticket with no repo field is fine" "0" "$?"
jq '.repo="sibling"' .claude/workflow/MA-100/state.json > t && mv t .claude/workflow/MA-100/state.json
bash "$S/wf-lib.sh" repo-check >/dev/null 2>&1
eq "a ticket belonging elsewhere is refused" "1" "$?"
has "the refusal names the relocate command" "relocate MA-100" "$(bash "$S/wf-lib.sh" repo-check 2>&1)"
bash "$S/wf-lib.sh" enter-stage implement >/dev/null 2>&1
eq "enter-stage refuses a misfiled ticket" "1" "$?"
eq "the refused stage was not written" "analyze" "$(bash "$S/wf-lib.sh" state '.stage')"
jq '.repo="ghost"' .claude/workflow/MA-100/state.json > t && mv t .claude/workflow/MA-100/state.json
has "a repo absent from config is refused on that ground" "related_project in config.json" "$(bash "$S/wf-lib.sh" repo-check 2>&1)"

echo "═══ relocate ═══"
jq '.repo="sibling"' .claude/workflow/MA-100/state.json > t && mv t .claude/workflow/MA-100/state.json
TMPBEFORE="$(ls /tmp/tmp.* 2>/dev/null | wc -l)"
# Destination state.json is corrupt, so the adopt step must fail.
mkdir -p "$SB/../sibling/.claude/workflow"
printf 'not json{{' > "$SB/../sibling/.claude/workflow/state.json"
OUT="$(bash "$S/wf-lib.sh" relocate 2>&1)"; RC=$?
eq "a half-done relocate exits non-zero" "1" "$RC"
has "it says the move happened" "moved" "$OUT"
has "it names what is left by hand" "by hand" "$OUT"
eq "it does not claim the ticket is ready" "" "$(printf '%s' "$OUT" | grep -o 'from now on')"
eq "the directory did move" "yes" "$([ -d "$SB/../sibling/.claude/workflow/MA-100" ] && echo yes || echo no)"
eq "no temp file was leaked" "$TMPBEFORE" "$(ls /tmp/tmp.* 2>/dev/null | wc -l)"
# Now the happy path. The failed run correctly cleared the pointer here before
# it hit the corrupt destination, so put both the directory and the pointer back.
mv "$SB/../sibling/.claude/workflow/MA-100" .claude/workflow/MA-100
echo '{"activeTicket":"MA-100"}' > .claude/workflow/state.json
echo '{}' > "$SB/../sibling/.claude/workflow/state.json"
OUT="$(bash "$S/wf-lib.sh" relocate 2>&1)"; RC=$?
eq "a clean relocate exits 0" "0" "$RC"
has "it says where to work from now on" "from now on" "$OUT"
eq "the destination adopted the ticket" "MA-100" "$(jq -r .activeTicket "$SB/../sibling/.claude/workflow/state.json")"
eq "the origin dropped its pointer" "" "$(jq -r '.activeTicket // empty' .claude/workflow/state.json)"
rm -rf "$SB/../sibling"

echo "═══ wf-clip ═══"
cat > clip.md << 'EOF'
## Ticket title

### Section
Two lines with `a <b>`, **bold**, *italic*, snake_case and
a [link](https://x.y/?a=1&b=2), plus https://x.y/z.

- [ ] open task
- [x] done task
- parent
  - child
    continued

1. first

```json
{ "k": 1 }
```

| A | B |
|---|---|
| `c` | d |
EOF
HTML="$(bash "$S/wf-clip.sh" --html clip.md 2>/dev/null)"
has "headings become h tags"         "<h2>Ticket title</h2>" "$HTML"
has "lines join into one paragraph"  "snake_case and a <a" "$HTML"
has "code spans are escaped"         "<code>a &lt;b&gt;</code>" "$HTML"
has "bold and italic"                "<strong>bold</strong>, <em>italic</em>" "$HTML"
has "links keep their query string"  'href="https://x.y/?a=1&amp;b=2">link</a>' "$HTML"
has "bare URLs are linked"           '<a href="https://x.y/z">https://x.y/z</a>.' "$HTML"
has "task boxes"                     "☐ open task" "$HTML"
has "checked task boxes"             "☑ done task" "$HTML"
has "nested list with continuation"  "child continued" "$HTML"
has "ordered list"                   "<ol><li>" "$HTML"
has "fenced code block"              '<pre><code>{ "k": 1 }</code></pre>' "$HTML"
has "table header"                   "<th>A</th><th>B</th>" "$HTML"
has "table cell keeps inline code"   "<td><code>c</code></td>" "$HTML"
eq  "lists are balanced" "$(printf '%s' "$HTML" | grep -o '<ul>' | wc -l)" "$(printf '%s' "$HTML" | grep -o '</ul>' | wc -l)"
TITLE="$(bash "$S/wf-clip.sh" --html --drop-title clip.md 2>&1 >/dev/null)"
HTML="$(bash "$S/wf-clip.sh" --html --drop-title clip.md 2>/dev/null)"
has "--drop-title reports the title" "Ticket title" "$TITLE"
eq  "--drop-title leaves it out"     "" "$(printf '%s' "$HTML" | grep -o '<h2>')"
eq  "stdin works" "<p>hi</p>" "$(printf 'hi\n' | bash "$S/wf-clip.sh" --html - | sed 's/<meta charset="utf-8">//')"
bash "$S/wf-clip.sh" --html missing.md >/dev/null 2>&1
eq  "a missing file exits 1" "1" "$?"
OUT="$(env -u WAYLAND_DISPLAY -u DISPLAY PATH=/usr/bin:/bin bash "$S/wf-clip.sh" clip.md 2>&1)"; RC=$?
if command -v pbcopy >/dev/null 2>&1; then
  ok "no clipboard check skipped (pbcopy present)"
else
  eq  "no clipboard tool exits 1" "1" "$RC"
  has "it suggests --html" "\-\-html" "$OUT"
fi
rm -f clip.md

echo "═══ wf-daily ═══"
export WF_DAILY_DIR="$SB/daily" WF_DAILY_SESSIONS="$SB/daily-sessions"
mkdir -p "$WF_DAILY_SESSIONS/p"
eq  "since with no work found is the last weekday" "2026-10-23" "$(WF_DAILY_TODAY=2026-10-26 bash "$S/wf-daily.sh" since)"
eq  "since on a Wednesday is Tuesday"  "2026-10-27" "$(WF_DAILY_TODAY=2026-10-28 bash "$S/wf-daily.sh" since)"
eq  "since takes a date"               "2026-10-23" "$(bash "$S/wf-daily.sh" since 2026-10-25)"
# The window starts on the last day with work: a typed message in an interactive
# session counts; a headless run, a tool result or a meta message does not.
T="$WF_DAILY_SESSIONS/p/s.jsonl"
cat > "$T" <<'JSONL'
{"type":"user","entrypoint":"cli","timestamp":"2026-12-23T10:00:00.000Z","message":{"role":"user","content":"BC-1: go on"}}
{"type":"user","entrypoint":"sdk-cli","timestamp":"2026-12-24T08:05:00.000Z","message":{"role":"user","content":"/wf-daily"}}
{"type":"user","entrypoint":"cli","timestamp":"2026-12-25T10:00:00.000Z","message":{"role":"user","content":[{"type":"tool_result","content":"x"}]}}
{"type":"user","entrypoint":"cli","isMeta":true,"timestamp":"2026-12-25T10:01:00.000Z","message":{"role":"user","content":"caveat"}}
{"type":"assistant","entrypoint":"cli","timestamp":"2026-12-25T10:02:00.000Z","message":{"role":"assistant","content":"hi"}}
JSONL
touch -d 2026-12-28 "$T" 2>/dev/null || touch -t 202612280000 "$T"
eq  "since skips holidays and headless runs" "2026-12-23" "$(WF_DAILY_TODAY=2026-12-28 bash "$S/wf-daily.sh" since)"
WF_DAILY_TODAY=2026-12-24 bash "$S/wf-daily.sh" note plan "BC-1: next" >/dev/null
eq  "a note makes a day worked"        "2026-12-24" "$(WF_DAILY_TODAY=2026-12-28 bash "$S/wf-daily.sh" since)"
WF_DAILY_TODAY=2026-12-28 bash "$S/wf-daily.sh" active 2026-12-23; eq "active on a day with work" "0" "$?"
WF_DAILY_TODAY=2026-12-28 bash "$S/wf-daily.sh" active 2026-12-25; eq "not active on a day without" "1" "$?"
eq  "work older than the lookback falls back to the weekday" "2026-12-25" \
    "$(WF_DAILY_LOOKBACK=3 WF_DAILY_TODAY=2026-12-28 bash "$S/wf-daily.sh" since)"
rm -f "$T" "$WF_DAILY_DIR/2026-12-24.md"
WF_DAILY_TODAY=2026-10-27 bash "$S/wf-daily.sh" note done "MA-100: spec merged" >/dev/null
WF_DAILY_TODAY=2026-10-28 bash "$S/wf-daily.sh" note blocker "MA-101: waiting on design" >/dev/null
has "a note carries its kind and the repo" "\[done\] MA-100: spec merged (" "$(cat "$WF_DAILY_DIR/2026-10-27.md")"
OUT="$(WF_DAILY_TODAY=2026-10-28 bash "$S/wf-daily.sh" notes)"
has "notes include the last working day" "MA-100" "$OUT"
has "notes include today"                "MA-101" "$OUT"
WF_DAILY_TODAY=2026-10-28 bash "$S/wf-daily.sh" note maybe "x" >/dev/null 2>&1
eq  "an unknown kind exits 2" "2" "$?"
WF_DAILY_TODAY=2026-10-28 bash "$S/wf-daily.sh" note decision "MA-101: cache in memory over Redis, needs the team" >/dev/null
has "a decision is a kind" "\[decision\] MA-101: cache in memory" "$(cat "$WF_DAILY_DIR/2026-10-28.md")"
echo gif > "$SB/flow.gif"
OUT="$(WF_DAILY_TODAY=2026-10-28 bash "$S/wf-daily.sh" show "$SB/flow.gif" "MA-101: the new checkout step")"
eq  "show copies the capture to media/" "gif" "$(cat "$OUT" 2>/dev/null)"
has "show leaves a note pointing to it" "\[show\] MA-101: the new checkout step -> media/2026-10-28-" "$(cat "$WF_DAILY_DIR/2026-10-28.md")"
WF_DAILY_TODAY=2026-10-28 bash "$S/wf-daily.sh" show "$SB/missing.gif" "x" >/dev/null 2>&1
eq  "show without a file exits 2" "2" "$?"
WF_DAILY_TODAY=2026-10-28 bash "$S/wf-daily.sh" note show "x" >/dev/null 2>&1
eq  "show is not a plain note kind" "2" "$?"
echo old > "$SB/flow-old.png"
OUT="$(WF_DAILY_TODAY=2026-10-28 bash "$S/wf-daily.sh" show --before "$SB/flow-old.png" "$SB/flow.gif" "MA-102: the migrated search")"
eq  "show --before copies both captures" "gif old" "$(cat $OUT 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
has "show --before names the old screen in the note" "\[show\] MA-102: the migrated search -> media/2026-10-28-[0-9]*-flow.gif | before media/2026-10-28-[0-9]*-before-flow-old.png" "$(cat "$WF_DAILY_DIR/2026-10-28.md")"
WF_DAILY_TODAY=2026-10-28 bash "$S/wf-daily.sh" show --before "$SB/missing.png" "$SB/flow.gif" "x" >/dev/null 2>&1
eq  "show --before without its file exits 2" "2" "$?"
unset WF_DAILY_DIR

echo "═══ wf-daily-hook ═══"
export WF_DAILY_DIR="$SB/daily-hook" WF_DAILY_BIN="$S/wf-daily.sh" WF_DAILY_SYNC=1
H="$REPO/hooks/wf-daily-hook.sh"
mkdir -p "$SB/bin" "$WF_DAILY_DIR"
cat > "$SB/bin/claude" << 'STUB'
#!/bin/bash
echo call >> "$WF_DAILY_DIR/calls"
printf 'done\tMA-100: MR opened\nnoise line\n'
STUB
chmod +x "$SB/bin/claude"
T="$SB/transcript.jsonl"
{ echo '{"type":"user","message":{"content":"open the MR"}}'
  echo '{"type":"assistant","message":{"content":[{"type":"text","text":"MR opened"}]}}'
  echo '{"type":"user","message":{"content":"thanks"}}'; } > "$T"
IN="{\"session_id\":\"s1\",\"transcript_path\":\"$T\",\"cwd\":\"$SB\"}"
calls() { wc -l < "$WF_DAILY_DIR/calls" | tr -d ' '; }
echo "$IN" | PATH="$SB/bin:$PATH" bash "$H" session-end
has "the model's milestone becomes a note" "\[done\] MA-100: MR opened" "$(cat "$WF_DAILY_DIR"/2*.md 2>/dev/null)"
eq  "lines that are not notes are dropped" "1" "$(grep -c '^- ' "$WF_DAILY_DIR"/2*.md)"
echo "$IN" | PATH="$SB/bin:$PATH" bash "$H" session-end
eq  "nothing new in the transcript, no call" "1" "$(calls)"
echo '{"type":"user","message":{"content":"more"}}' >> "$T"
echo "$IN" | PATH="$SB/bin:$PATH" bash "$H" stop
eq  "stop waits for the interval" "1" "$(calls)"
echo "$IN" | WF_DAILY_HOOK=1 PATH="$SB/bin:$PATH" bash "$H" session-end
eq  "the hook's own model call feeds nothing back" "1" "$(calls)"
unset WF_DAILY_DIR WF_DAILY_BIN WF_DAILY_SYNC

echo "═══ wf-voice ═══"
V="$S/wf-voice.sh"
export WF_VOICE_HOME="$SB/voice" WF_VOICE_CONF="$SB/voice.json"
has "defaults to the agreed voice" "voice=es_AR-daniela-high" "$(bash "$V" config)"
has "listens for Cristina by default" "wake=cristina|crisinta|cristi" "$(bash "$V" config)"
echo '{"voice":"es_ES-davefx-medium","length_scale":0.9,"wake":"hey"}' > "$WF_VOICE_CONF"
has "the config picks the voice" "voice=es_ES-davefx-medium" "$(bash "$V" config)"
has "the config picks the speed" "length_scale=0.9" "$(bash "$V" config)"
has "the config picks the wake word" "wake=hey" "$(bash "$V" config)"
has "an empty install says what setup brings" "MISSING piper" "$(bash "$V" check)"
bash "$V" check >/dev/null; eq "check fails while something is missing" "1" "$?"
has "say without text says how" "Usage: wf-voice.sh say" "$(bash "$V" say 2>&1)"
bash "$V" nonsense >/dev/null; eq "an unknown subcommand fails" "1" "$?"
unset WF_VOICE_HOME WF_VOICE_CONF

echo "═══ ticket resolution ═══"
# A fresh repo per section: the earlier sections leave state behind.
# The repo sits in a folder the test owns: worktree-new and the specs_root case write next to it.
TRP="$(mktemp -d)"; mkdir "$TRP/repo"; cd "$TRP/repo" || exit 1; TR="$(pwd -P)"
git init -q -b develop .; git config user.email t@t.t; git config user.name t
mkdir -p .claude/workflow src; echo x > src/a.js
echo '{ "base_branch": "develop" }' > .claude/workflow/config.json
printf '.claude/\n' > .gitignore
git add -A >/dev/null; git commit -qm base
echo '{"activeTicket":"MA-800"}' > .claude/workflow/state.json

git checkout -qb fix/MA-801
eq  "the branch key wins over the pointer" "MA-801" "$(bash "$S/wf-lib.sh" ticket)"
eq  "and says where it came from" "branch" "$(bash "$S/wf-lib.sh" ticket-source)"

git checkout -qb release/1.3.1
eq  "a branch without a key falls back to the pointer" "MA-800" "$(bash "$S/wf-lib.sh" ticket)"
eq  "flagged as the pointer" "pointer" "$(bash "$S/wf-lib.sh" ticket-source)"
has "context warns when the ticket is only the pointer" "comes from the activeTicket pointer" "$(bash "$S/wf-lib.sh" context 2>&1)"

# set-state through the pointer: never into a ticket whose work is elsewhere.
MA8=.claude/workflow/MA-800/state.json
bash "$S/wf-lib.sh" set-state notes '"n"'
eq  "set-state writes through the pointer when the ticket records no branch" "n" "$(jq -r .notes $MA8)"
bash "$S/wf-lib.sh" set-state branch '"release/1.3.1"' >/dev/null 2>&1
eq  "but never records a branch through it" "1 null" "$? $(jq -r .branch $MA8)"
echo '{"branch":"feat/other-session"}' > $MA8
OUT="$(bash "$S/wf-lib.sh" set-state branch '"release/1.3.1"' 2>&1)"; RC=$?
eq  "set-state refuses a pointer ticket that records another branch" "1 feat/other-session" "$RC $(jq -r .branch $MA8)"
has "and shows how to name the ticket" "WF_TICKET=<ticket> wf-lib.sh set-state branch '\"release/1.3.1\"'" "$OUT"
git checkout -q --detach
bash "$S/wf-lib.sh" set-state notes '"d"' >/dev/null 2>&1
eq  "and on a detached HEAD" "1 null" "$? $(jq -r .notes $MA8)"
git checkout -q release/1.3.1
WF_TICKET=MA-800 bash "$S/wf-lib.sh" set-state notes '"named"'
eq  "naming the ticket writes" "named" "$(jq -r .notes $MA8)"
mkdir -p .claude/workflow/MA-801; echo '{"branch":"feat/elsewhere"}' > .claude/workflow/MA-801/state.json
git checkout -q fix/MA-801; bash "$S/wf-lib.sh" set-state notes '"key"'
eq  "a branch that names its ticket writes, whatever it records" "key" "$(jq -r .notes .claude/workflow/MA-801/state.json)"
git checkout -q release/1.3.1; rm -r .claude/workflow/MA-801

# The worktree's folder confirms the pointer or stops the write.
git worktree add -q -b fix/filed "$TRP/.worktrees/ma-800/repo"
(cd "$TRP/.worktrees/ma-800/repo" && bash "$S/wf-lib.sh" set-state notes '"own"')
eq  "a worktree filed under the pointer's ticket writes, with another branch recorded" "own" "$(jq -r .notes $MA8)"
git worktree remove --force "$TRP/.worktrees/ma-800/repo"
echo '{}' > $MA8; git worktree add -q "$TRP/.worktrees/MA-77/repo" fix/filed
OUT="$(cd "$TRP/.worktrees/MA-77/repo" && bash "$S/wf-lib.sh" set-state notes '"x"' 2>&1)"
eq  "one filed under another ticket writes nothing" "1 {}" "$? $(cat $MA8)"
has "and says why" "filed under MA-77" "$OUT"
git worktree remove --force "$TRP/.worktrees/MA-77/repo"; git branch -qD fix/filed; rm -r "$TRP/.worktrees" .claude/workflow/MA-800
eq  "no command or guide records a branch or an approval without naming the ticket" "" \
    "$(grep -rnE 'wf-lib\.sh set-state (branch|approved)' "$REPO/commands" "$REPO/guides" | grep -v 'WF_TICKET=')"

mkdir -p .claude/workflow/QUICK-20261123-copy
echo '{"branch":"release/1.3.1"}' > .claude/workflow/QUICK-20261123-copy/state.json
eq  "a ticket that records the branch wins" "QUICK-20261123-copy" "$(bash "$S/wf-lib.sh" ticket)"
eq  "flagged as state" "state" "$(bash "$S/wf-lib.sh" ticket-source)"
eq  "WF_TICKET wins over everything" "MA-5" "$(WF_TICKET=MA-5 bash "$S/wf-lib.sh" ticket)"
has "context <ticket> names it explicitly" "ticket_source=arg" "$(bash "$S/wf-lib.sh" context MA-5 2>/dev/null)"
has "context exposes the worktree" "worktree=$TR" "$(bash "$S/wf-lib.sh" context MA-5 2>/dev/null)"

rm .claude/workflow/state.json
git checkout -q develop
OUT="$(bash "$S/wf-lib.sh" context 2>&1)"; RC=$?
eq  "no branch key, no record, no pointer: context fails" "1" "$RC"
has "and asks for the ticket" "Ask the user which ticket" "$OUT"

# Worktrees share the main checkout's workflow.
git branch -q MA-803-tag-guard develop
git worktree add -q "$TR-wt" MA-803-tag-guard
mkdir -p .claude/workflow/MA-803
echo '{"branch":"MA-803-tag-guard","stage":"quick"}' > .claude/workflow/MA-803/state.json
eq  "a worktree resolves its own ticket" "MA-803" "$(cd "$TR-wt" && bash "$S/wf-lib.sh" ticket)"
eq  "and the main checkout's ticket dir" "$TR/.claude/workflow/MA-803" "$(cd "$TR-wt" && bash "$S/wf-lib.sh" dir)"
eq  "the ticket finds its worktree" "$TR-wt" "$(bash "$S/wf-lib.sh" worktree MA-803)"
bash "$S/wf-lib.sh" worktree MA-999 >/dev/null 2>&1; eq "an unknown ticket has no worktree" "1" "$?"
git checkout -qb MA-803-other
has "context warns when the ticket lives on another branch" "Its worktree is $TR-wt" "$(bash "$S/wf-lib.sh" context MA-803 2>&1)"
git checkout -q develop

# ── worktree-new and its helpers ──
L="$S/wf-lib.sh"
WTS="$(dirname "$TR")/.worktrees"; RN="$(basename "$TR")"
lib() { bash -c 'source "$1"; shift; "$@"' _ "$L" "$@"; }
cfg() { jq "$1" .claude/workflow/config.json > t && mv t .claude/workflow/config.json; }
cp .claude/workflow/config.json cfg.bak

# Keys: normalised, and refused before anything is written.
OUT="$(bash "$L" worktree-new ma-820 MA-820-x 2>/dev/null)"
eq  "a lower-case key is upper-cased" "$WTS/MA-820/$RN" "$OUT"
eq  "and its state is filed under the upper-case key" "MA-820-x" "$(jq -r .branch .claude/workflow/MA-820/state.json 2>/dev/null)"
for k in ../MA-1 MA-1/x .hidden "MA 1" foo QUICK-20261207; do
  bash "$L" worktree-new "$k" some-branch >/dev/null 2>&1; eq "key '$k' is refused" "1" "$?"
done
eq  "a refused key leaves no ticket dir" "none" "$(ls -a .claude/workflow | grep -xE 'foo|MA 1|\.hidden|QUICK-20261207' || echo none)"
eq  "a QUICK key keeps a lower-case slug" "QUICK-20261207-some-fix" "$(lib _wf_key_normalise quick-20261207-Some-Fix '[A-Z][A-Z0-9]+-[0-9]+' '')"
eq  "a slice key takes the config's case" "001-fe" "$(lib _wf_key_normalise 001-FE '[A-Z][A-Z0-9]+-[0-9]+' fe)"
eq  "a lower-case ticket_pattern keeps the key as typed" "abc-12" "$(lib _wf_key_normalise abc-12 '[a-z]+-[0-9]+' '')"

# Branch names: one rule, two configurable patterns, no collisions.
bn() { bash "$L" branch-name "$@" 2>/dev/null; }
eq  "branch-name: ticket and five words" "MA-830-fix-the-cart-total-rounding" "$(bn MA-830 "Fix the cart total rounding bug now")"
eq  "branch-name: a QUICK ticket gets type/slug" "fix/copy-fix" "$(bn QUICK-20261207-x "Copy fix" fix)"
eq  "branch-name: Spanish is transliterated" "feat/correccion-del-bano" "$(bn QUICK-20261207-x "Corrección del baño")"
cfg '.tracker.kind="none"'
eq  "branch-name: no tracker means type/slug" "feat/add-x" "$(bn MA-831 "Add x")"
cfg 'del(.tracker) | .branch_pattern="feature/{ticket}/{slug}"'
eq  "branch_pattern shapes keyed tickets" "feature/MA-832/add-x" "$(bn MA-832 "Add x")"
cfg '.branch_pattern_no_key="{type}-{slug}"'
eq  "branch_pattern_no_key shapes the rest" "feat-add-x" "$(bn QUICK-20261207-x "Add x")"
cfg '.branch_pattern="a..{slug}"'
bn MA-833 "Add x" >/dev/null; eq "a pattern giving an invalid name is refused" "1" "$?"
cfg 'del(.branch_pattern) | del(.branch_pattern_no_key)'
mkdir -p .claude/workflow/MA-899; echo '{"branch":"MA-834-add-x"}' > .claude/workflow/MA-899/state.json
has "a name another ticket records is refused" "MA-899" "$(bash "$L" branch-name MA-834 "Add x" 2>&1)"
mv .claude/workflow/MA-899 .claude/workflow/MA-834
eq  "the ticket's own recorded name is fine" "MA-834-add-x" "$(bn MA-834 "Add x")"
mkdir -p .claude/workflow/ma-836; echo '{"branch":"MA-836-add-x"}' > .claude/workflow/ma-836/state.json
eq  "its own name, with the folder in lower case" "MA-836-add-x" "$(bn MA-836 "Add x")"
rm -rf .claude/workflow/ma-836
eq  "branch-name: an emoji does not cut the name" "MA-837-fix-crash-on-login" "$(bn MA-837 "Fix 🐛 crash on login")"
eq  "branch-name: CJK does not cut the name" "MA-837-cafe-sushi-bar" "$(bn MA-837 "café 日本 sushi bar")"
git branch -q fix/taken develop
has "a branch that exists in git with no ticket is refused" "already exists in git" "$(bash "$L" branch-name QUICK-20261207-y "Taken" fix 2>&1)"
bn MA-835 '!!!' >/dev/null; eq "a description with no words is refused" "1" "$?"
bn MA-835 "Add x" 'Fix!' >/dev/null; eq "a bad type is refused" "1" "$?"

# Remotes (named upstream, not origin) and the base start point.
git init -q --bare "$TRP/up.git"; git remote add upstream "$TRP/up.git"; git push -q upstream develop 2>/dev/null
git clone -q "$TRP/up.git" "$TRP/other" 2>/dev/null
O() { git -C "$TRP/other" "$@"; }
O config user.email t@t.t; O config user.name t
eq  "the only remote is used when there is no origin" "upstream" "$(lib _wf_remote)"
git config branch.fix/taken.remote .
eq  "a local upstream is not a remote" "upstream" "$(lib _wf_remote fix/taken)"
O checkout -q -b MA-860-pushed; echo p > "$TRP/other/p.txt"; O add p.txt; O commit -qm pushed; O push -q origin MA-860-pushed 2>/dev/null
OUT="$(bash "$L" worktree-new MA-860 MA-860-pushed 2>/dev/null)"
eq  "a branch pushed after the last fetch is checked out with its commits" "$(O rev-parse HEAD)" "$(git -C "$OUT" rev-parse HEAD 2>/dev/null)"
eq  "tracking the remote it came from" "upstream" "$(git -C "$OUT" config branch.MA-860-pushed.remote)"
git remote set-url upstream "$TRP/nowhere.git"
ERR="$(bash "$L" worktree-new MA-861 MA-861-x 2>&1 >/dev/null)"
has "an unreachable remote warns and carries on" "may be stale" "$ERR"
eq  "from the local base" "$(git rev-parse develop)" "$(git -C "$WTS/MA-861/$RN" rev-parse HEAD 2>/dev/null)"
git remote set-url upstream "$TRP/up.git"
ERR="$(bash "$L" worktree-new MA-862 MA-862-x 2>&1 >/dev/null)"
eq  "a branch absent on the remote raises no warning" "" "$(printf '%s' "$ERR" | grep -i stale)"
O checkout -q develop; echo r5 > "$TRP/other/r5.txt"; O add r5.txt; O commit -qm r5; O push -q origin develop 2>/dev/null
bash "$L" worktree-new MA-863 MA-863-x >/dev/null 2>&1
eq  "a local base behind the remote: the new branch starts from the remote" "$(O rev-parse HEAD)" "$(git -C "$WTS/MA-863/$RN" rev-parse HEAD 2>/dev/null)"
git merge -q --ff-only upstream/develop; echo r6 > r6.txt; git add r6.txt; git commit -qm local-only
bash "$L" worktree-new MA-864 MA-864-x >/dev/null 2>&1
eq  "a local base with unpushed commits is the start" "$(git rev-parse develop)" "$(git -C "$WTS/MA-864/$RN" rev-parse HEAD 2>/dev/null)"
echo r7 > "$TRP/other/r7.txt"; O add r7.txt; O commit -qm r7; O push -q origin develop 2>/dev/null
ERR="$(bash "$L" worktree-new MA-865 MA-865-x 2>&1 >/dev/null)"
eq  "a diverged base starts from local" "$(git rev-parse develop)" "$(git -C "$WTS/MA-865/$RN" rev-parse HEAD 2>/dev/null)"
has "and says they diverged" "diverged" "$ERR"
git clone -q --single-branch -b develop "$TRP/up.git" "$TRP/sb" 2>/dev/null
O checkout -q -b MA-866-sb; O commit -q --allow-empty -m sb; O push -q origin MA-866-sb 2>/dev/null
OUT="$(cd "$TRP/sb" && bash "$L" worktree-new MA-866 MA-866-sb 2>/dev/null)"
eq  "a single-branch clone finds another remote branch" "$(O rev-parse HEAD)" "$(git -C "$OUT" rev-parse HEAD 2>/dev/null)"
git -C "$TRP/sb" worktree remove -f "$OUT" 2>/dev/null
RB="$TRP/r1"; git init -q -b other "$RB"; git -C "$RB" commit -q --allow-empty -m x
git -C "$TRP/other" push -q origin develop:master 2>/dev/null
git -C "$RB" remote add upstream "$TRP/up.git"; git -C "$RB" fetch -q upstream master:refs/remotes/upstream/master 2>/dev/null
eq  "base finds a branch on a remote that is not origin" "master" "$(cd "$RB" && bash "$L" base)"
O checkout -q -b MA-867-pushed; O push -q origin MA-867-pushed 2>/dev/null; git fetch -q upstream
has "a branch that exists only on the remote is refused as a name" "already exists in git" "$(bash "$L" branch-name MA-867 "Pushed" 2>&1)"

# Lookup: by folder first, never a missing one, detached included.
git worktree add -q -b unrelated "$WTS/ma-840/$RN" develop
git worktree add -q -b fix/MA-840-x "$TRP/wt840" develop
eq  "the folder .worktrees/<ticket>/ wins, whatever the case" "$WTS/ma-840/$RN" "$(bash "$L" worktree MA-840)"
git worktree add -q -b MA-841-y "$WTS/MA-841/$RN" develop; rm -rf "$WTS/MA-841/$RN"
bash "$L" worktree MA-841 >/dev/null 2>&1; eq "a worktree whose folder is gone is not returned" "1" "$?"
git worktree add -q --detach "$WTS/MA-842/$RN" develop
eq  "a detached worktree is found by its folder" "$WTS/MA-842/$RN" "$(bash "$L" worktree MA-842)"

# Setup, called directly: copies, install, lock, marker.
echo "SECRET=1" > .env
mkdir -p conf && echo tracked > conf/a.txt && git add conf/a.txt && git commit -qm conf
echo key > conf/secret.json; echo dirty > conf/a.txt
cfg '.worktree={"copy":[".env","conf","missing.txt"],"install":"echo noise; echo \"w=$WF_MAX_WORKERS\" > installed.txt"}'
setup() { lib wf_worktree_setup "$@"; }
marker() { cat "$(git -C "$1" rev-parse --absolute-git-dir)/wf-setup" 2>/dev/null; }
SW="$TRP/s1"; git worktree add -q -b s1 "$SW" develop
ERR="$(setup MA-870 "$SW" 0 2>&1 >/dev/null)"; RC=$?
eq  "setup without --install is not ready" "3" "$RC"
eq  "a tracked file keeps its committed content" "tracked" "$(cat "$SW/conf/a.txt")"
eq  "an untracked file under a listed dir is copied" "key" "$(cat "$SW/conf/secret.json" 2>/dev/null)"
eq  "a listed untracked file is copied" "SECRET=1" "$(cat "$SW/.env" 2>/dev/null)"
eq  "a listed path missing in main is skipped silently" "" "$(printf '%s' "$ERR" | grep missing.txt)"
has "and the install command is printed" "worktree-new MA-870 --install" "$ERR"
eq  "nothing installed" "no" "$([ -e "$SW/installed.txt" ] && echo yes || echo no)"
eq  "the marker says pending" "pending" "$(marker "$SW")"
OUT="$(setup MA-870 "$SW" 1 2>/dev/null)"; RC=$?
eq  "setup with --install is ready" "0" "$RC"
eq  "the install's output stays off stdout" "" "$OUT"
has "installed with the worker budget" "^w=[0-9]" "$(cat "$SW/installed.txt" 2>/dev/null)"
eq  "the marker says ready" "ready" "$(marker "$SW")"
rm -f "$SW/installed.txt"; echo EDITED > "$SW/.env"
setup MA-870 "$SW" 1 >/dev/null 2>&1
eq  "a ready worktree is not installed again" "no" "$([ -e "$SW/installed.txt" ] && echo yes || echo no)"
eq  "a file already in the worktree is never overwritten" "EDITED" "$(cat "$SW/.env")"
rm -f "$SW/conf/secret.json"; chmod 555 "$SW/conf"
ERR="$(setup MA-870 "$SW" 0 2>&1)"; RC=$?
chmod 755 "$SW/conf"
eq  "a failed copy is not ready" "3" "$RC"
has "and names the file" "could not copy conf/secret.json" "$ERR"
setup MA-870 "$SW" 0 >/dev/null 2>&1; RC=$?
eq  "a rerun completes the copy without reinstalling" "0/key" "$RC/$(cat "$SW/conf/secret.json" 2>/dev/null)"
cfg '.worktree.install="exit 7"'
SW2="$TRP/s2"; git worktree add -q -b s2 "$SW2" develop
ERR="$(setup MA-871 "$SW2" 1 2>&1)"; RC=$?
eq  "a failing install is not ready" "3/pending" "$RC/$(marker "$SW2")"
has "and says so" "install failed" "$ERR"
cfg '.worktree.install="echo \"w=$WF_MAX_WORKERS\" > installed.txt"'
SW3="$TRP/s3"; git worktree add -q -b s3 "$SW3" develop
LK="$(git -C "$SW3" rev-parse --absolute-git-dir)/wf-install.lock"
sleep 30 & SP=$!; ln -s "$SP 0" "$LK"
ERR="$(setup MA-872 "$SW3" 1 2>&1)"; RC=$?
eq  "an install running elsewhere is not started again" "3/no" "$RC/$([ -e "$SW3/installed.txt" ] && echo yes || echo no)"
has "and is reported as running" "install running (pid $SP)" "$ERR"
has "the worktree command reports it too" "install running" "$(cd "$SW3" && WF_TICKET= bash -c 'source "$1"; _wf_setup_notice MA-872 "$2"' _ "$L" "$SW3" 2>&1)"
kill "$SP" 2>/dev/null; wait "$SP" 2>/dev/null
setup MA-872 "$SW3" 1 >/dev/null 2>&1; RC=$?
eq  "a lock left by a dead process is taken over" "0/yes/no" "$RC/$([ -e "$SW3/installed.txt" ] && echo yes || echo no)/$([ -L "$LK" ] && echo yes || echo no)"
rm -f "$SW3/installed.txt"; echo pending > "$(git -C "$SW3" rev-parse --absolute-git-dir)/wf-setup"; mkdir -p "$LK"
setup MA-872 "$SW3" 1 >/dev/null 2>&1; RC=$?
eq  "a directory lock of the earlier format is treated as stale" "0/yes" "$RC/$([ -e "$SW3/installed.txt" ] && echo yes || echo no)"
rm -f "$SW3/installed.txt"; echo pending > "$(git -C "$SW3" rev-parse --absolute-git-dir)/wf-setup"
DP=99999999   # above any pid_max: never a live process
ln -s "$DP 0" "$LK"; mkdir "$LK.cleanup"
ERR="$(setup MA-872 "$SW3" 1 2>&1)"; RC=$?
eq  "a stale lock another process is clearing: no install" "3/no/yes" "$RC/$([ -e "$SW3/installed.txt" ] && echo yes || echo no)/$([ -L "$LK" ] && echo yes || echo no)"
has "and it says to run it again" "being cleared" "$ERR"
has "and names the guard to remove if it stays" "remove $LK.cleanup" "$ERR"
hasnt=$(printf '%s' "$ERR" | grep -c "install pending" || true)
eq  "and gives no second, conflicting instruction" "0" "$hasnt"
touch -t 202001010000 "$LK.cleanup"
setup MA-872 "$SW3" 1 >/dev/null 2>&1; RC=$?
eq  "an old cleanup guard does not expire on its own" "3/no/yes" "$RC/$([ -e "$SW3/installed.txt" ] && echo yes || echo no)/$([ -d "$LK.cleanup" ] && echo yes || echo no)"
rmdir "$LK.cleanup"
setup MA-872 "$SW3" 1 >/dev/null 2>&1; RC=$?
eq  "once the user removes the guard, the stale lock is taken over" "0/yes/no" "$RC/$([ -e "$SW3/installed.txt" ] && echo yes || echo no)/$([ -d "$LK.cleanup" ] && echo yes || echo no)"
ln -s "$DP 0" "$LK"   # stale: the take goes through the cleanup guard
has "taking the lock leaves the caller's own traps alone" "echo mine" "$(cd "$SW3" && bash -c 'source "$1"; trap "echo mine" INT; _wf_install_take "$2" >/dev/null 2>&1; trap -p INT' _ "$L" "$SW3")"
rm -f "$LK"
echo pending > "$(git -C "$SW3" rev-parse --absolute-git-dir)/wf-setup"
ERR="$(cd "$SW3" && bash -c 'source "$1"; _wf_install_take() { return 130; }; wf_worktree_setup MA-872 "$2" 1' _ "$L" "$SW3" 2>&1)"; RC=$?
eq  "an interrupt while taking the lock stops the setup" "130/0" "$RC/$(printf '%s' "$ERR" | grep -c "cannot create" || true)"
rm -f "$(git -C "$SW3" rev-parse --absolute-git-dir)/wf-setup"
(cd "$SW3" && bash -c 'source "$1"; _wf_install_take() { return 130; }; wf_worktree_setup MA-872 "$2" 1' _ "$L" "$SW3" >/dev/null 2>&1)
eq  "an interrupted first setup still leaves the worktree pending" "pending" "$(marker "$SW3")"
echo garbage > "$(git -C "$SW3" rev-parse --absolute-git-dir)/wf-setup"; rm -f "$SW3/installed.txt"
setup MA-872 "$SW3" 0 >/dev/null 2>&1; RC=$?
eq  "a marker with unknown content is not ready" "3/pending" "$RC/$(marker "$SW3")"
G3="$(git -C "$SW3" rev-parse --absolute-git-dir)"; chmod 555 "$G3"
ERR="$(setup MA-872 "$SW3" 1 2>&1)"; RC=$?
chmod 755 "$G3"
eq  "an install lock that cannot be created: no install, not ready" "3/no" "$RC/$([ -e "$SW3/installed.txt" ] && echo yes || echo no)"
has "and it says so" "cannot create the install lock" "$ERR"
cfg 'del(.worktree.install)'
SW4="$TRP/s4"; git worktree add -q -b s4 "$SW4" develop
G4="$(git -C "$SW4" rev-parse --absolute-git-dir)"; chmod 555 "$G4"
ERR="$(setup MA-873 "$SW4" 0 2>&1)"; RC=$?
chmod 755 "$G4"
eq  "a marker that cannot be written is not ready" "3" "$RC"
has "and says where" "cannot write the setup marker" "$ERR"
mkdir -p data/sub && git -C data/sub init -q && echo t > target.txt && ln -s target.txt link.lnk
cfg '.worktree.copy=["data","link.lnk"]'
ERR="$(setup MA-873 "$SW4" 0 2>&1)"; RC=$?
eq  "a nested repository is skipped, not a failure" "0" "$RC"
has "with a warning" "nested repository" "$ERR"
eq  "a symlink is copied as a link" "target.txt" "$(readlink "$SW4/link.lnk")"
cfg '.worktree.copy=["../outside"]'
ERR="$(setup MA-873 "$SW4" 0 2>&1)"; RC=$?
eq  "a copy entry outside the repo is not ready" "3" "$RC"
has "and is named" "not a path in the repo" "$ERR"
eq  "a failed copy with no install configured is 'installed', not 'pending'" "installed" "$(marker "$SW4")"
has "and the worktree command says setup incomplete, not install pending" "setup incomplete" "$(bash -c 'source "$1"; _wf_setup_notice MA-873 "$2"' _ "$L" "$SW4" 2>&1)"
rm -rf data target.txt link.lnk
mkdir -p "$TRP/lonely"; cp "$L" "$TRP/lonely/"
cfg '.worktree={"install":"echo \"w=$WF_MAX_WORKERS\" > installed.txt"}'
SW5="$TRP/s5"; git worktree add -q -b s5 "$SW5" develop
ERR="$(HOME="$TRP/nohome" WF_SCRIPTS_DIR= bash -c 'source "$1"; wf_worktree_setup MA-874 "$2" 1' _ "$TRP/lonely/wf-lib.sh" "$SW5" 2>&1)"
eq  "without the resource script the install gets 1 worker" "w=1" "$(cat "$SW5/installed.txt" 2>/dev/null)"
has "and says so" "resource budget not found" "$ERR"
if command -v zsh >/dev/null 2>&1; then
  eq "the resource script is found when sourced from zsh" "$HOME/.claude/scripts/wf-resources.sh" \
     "$(HOME="$HOME" zsh -c "source '$L' 2>/dev/null; _wf_resources_bin" 2>/dev/null)"
fi

# What wf-clean asks for.
eq  "base-refs: the local base and the remote's" "refs/heads/develop refs/remotes/upstream/develop" "$(bash "$L" base-refs | tr '\n' ' ' | sed 's/ $//')"
eq  "remote-of a branch" "upstream" "$(bash "$L" remote-of anything)"
bash "$L" install-running "$SW" >/dev/null 2>&1; eq "no install running" "1" "$?"
ln -s "$$ 1" "$(git -C "$SW" rev-parse --absolute-git-dir)/wf-install.lock"
eq  "an install running, by its pid" "$$" "$(bash "$L" install-running "$SW")"
rm "$(git -C "$SW" rev-parse --absolute-git-dir)/wf-install.lock"

# worktree-new: find or create, then setup on every path.
cfg '.worktree={"copy":[".env","conf"],"install":"echo noise; echo \"w=$WF_MAX_WORKERS\" > installed.txt"}'
rm -f .env; echo "SECRET=1" > .env
WT="$WTS/MA-810/$RN"
OUT="$(bash "$L" worktree-new MA-810 MA-810-cart 2>/dev/null)"; RC=$?
eq  "worktree-new creates it, install pending" "3" "$RC"
eq  "and prints only the path" "$WT" "$OUT"
eq  "on the new branch" "MA-810-cart" "$(git -C "$WT" branch --show-current)"
eq  "records the branch in the ticket's state" "MA-810-cart" "$(jq -r .branch .claude/workflow/MA-810/state.json 2>/dev/null)"
eq  "copies the listed files" "SECRET=1" "$(cat "$WT/.env" 2>/dev/null)"
has "the worktree command says the install is pending" "install pending" "$(bash "$L" worktree MA-810 2>&1 >/dev/null)"
OUT="$(bash "$L" worktree-new MA-810 --install 2>/dev/null)"; RC=$?
eq  "--install completes it" "0/$WT" "$RC/$OUT"
has "with the worker budget" "^w=[0-9]" "$(cat "$WT/installed.txt" 2>/dev/null)"
rm -f "$WT/.env"
OUT="$(bash "$L" worktree-new MA-810 2>/dev/null)"; RC=$?
eq  "a rerun returns the same worktree, ready" "0/$WT" "$RC/$OUT"
eq  "having copied what was missing" "SECRET=1" "$(cat "$WT/.env" 2>/dev/null)"
eq  "and no second worktree" "1" "$(git worktree list | grep -c "/MA-810/")"
bash "$L" worktree-new MA-810 MA-810-other >/dev/null 2>&1; eq "a branch other than the worktree's is refused" "1" "$?"
git worktree add -q -b feature/x "$WTS/MA-813/$RN" develop
OUT="$(bash "$L" worktree-new MA-813 2>/dev/null)"
eq  "an interrupted run's worktree is found by its folder" "$WTS/MA-813/$RN" "$OUT"
eq  "set up" "SECRET=1" "$(cat "$WTS/MA-813/$RN/.env" 2>/dev/null)"
eq  "and its branch recorded" "feature/x" "$(jq -r .branch .claude/workflow/MA-813/state.json 2>/dev/null)"
echo '{"branch":"other"}' > .claude/workflow/MA-813/state.json
ERR="$(bash "$L" worktree-new MA-813 2>&1 >/dev/null)"
has "a worktree on another branch than the recorded one warns" "the state is kept" "$ERR"
eq  "and keeps the state" "other" "$(jq -r .branch .claude/workflow/MA-813/state.json)"
OUT="$(bash "$L" worktree-new MA-842 2>/dev/null)"
eq  "worktree-new on a detached worktree returns it" "$WTS/MA-842/$RN" "$OUT"
eq  "without recording a branch" "" "$(jq -r '.branch // empty' .claude/workflow/MA-842/state.json 2>/dev/null)"
ERR="$(bash "$L" worktree-new MA-814 2>&1)"; RC=$?
eq  "no branch given or recorded is refused" "1" "$RC"
has "with a branch-name example" "branch-name MA-814" "$ERR"
git worktree add -q -b loose-b "$TRP/wtl" develop
ERR="$(bash "$L" worktree-new MA-815 loose-b 2>&1)"; RC=$?
eq  "a branch checked out elsewhere is refused" "1/no" "$RC/$([ -e "$WTS/MA-815" ] && echo yes || echo no)"
has "naming where" "$TRP/wtl" "$ERR"
mkdir -p "$WTS/MA-812/$RN"; echo mine > "$WTS/MA-812/$RN/keep.txt"
bash "$L" worktree-new MA-812 MA-812-x >/dev/null 2>&1; RC=$?
eq  "an occupied target is refused, untouched" "1/mine" "$RC/$(cat "$WTS/MA-812/$RN/keep.txt")"
WT2="$(bash "$L" worktree-new MA-811 MA-811-x 2>/dev/null)"; rm -rf "$WT2"
eq  "a worktree deleted by hand is created again" "$WT2" "$(bash "$L" worktree-new MA-811 2>/dev/null)"
eq  "and exists" "yes" "$([ -d "$WT2" ] && echo yes || echo no)"
has "a branch another ticket records is refused" "MA-803's branch" "$(bash "$L" worktree-new MA-816 MA-803-tag-guard 2>&1)"
O checkout -q develop; O push -q origin develop:main-only 2>/dev/null
cfg '.base_branch="main-only"'
bash "$L" worktree-new MA-817 MA-817-x >/dev/null 2>&1
eq  "a base found only on the remote is the start" "$(O rev-parse develop)" "$(git -C "$WTS/MA-817/$RN" rev-parse HEAD 2>/dev/null)"
cfg '.base_branch="nowhere"'
bash "$L" worktree-new MA-818 MA-818-x >/dev/null 2>&1; RC=$?
eq  "a base found nowhere is refused, never main's HEAD" "1/no" "$RC/$([ -e "$WTS/MA-818" ] && echo yes || echo no)"
cfg '.base_branch="develop"'
mkdir -p "$TR-wt/.claude/workflow"; echo '{"base_branch":"develop","worktree":{"copy":["other.txt"]}}' > "$TR-wt/.claude/workflow/config.json"
OUT="$(cd "$TR-wt" && bash "$L" worktree-new MA-819 MA-819-x 2>/dev/null)"
eq  "run from another ticket's worktree, main's config is used" "SECRET=1" "$(cat "$OUT/.env" 2>/dev/null)"
eq  "and main's state" "MA-819-x" "$(jq -r .branch .claude/workflow/MA-819/state.json 2>/dev/null)"
rm -rf "$TR-wt/.claude"
git branch -q MA-821 develop
bash "$L" worktree-new MA-822 MA-821/x >/dev/null 2>&1; RC=$?
eq  "a failed git worktree add leaves nothing" "1/no" "$RC/$([ -e "$WTS/MA-822" ] && echo yes || echo no)"
git checkout -q -b fix/MA-823-x
bash "$L" worktree-new MA-823 other-b >/dev/null 2>&1; eq "a branch argument is checked before the main-checkout shortcut" "1" "$?"
eq  "the main checkout on the ticket's branch is returned as is" "$TR" "$(bash "$L" worktree-new MA-823 2>/dev/null)"
git checkout -q develop
for a in "MA-824 a b" "--help" "MA-824 --no-install" "MA-824 @{-1}" 'MA-824 a"b'; do
  # shellcheck disable=SC2086
  bash "$L" worktree-new $a >/dev/null 2>&1; eq "worktree-new $a is refused" "1" "$?"
done
mkdir -p .claude/workflow/MA-825; echo 'broken{' > .claude/workflow/MA-825/state.json
ERR="$(bash "$L" worktree-new MA-825 MA-825-x 2>&1 >/dev/null)"
has "a state that cannot be written is reported, the worktree kept" "could not record the branch" "$ERR"
eq  "the worktree exists" "yes" "$([ -d "$WTS/MA-825/$RN" ] && echo yes || echo no)"
chmod 555 "$WTS"
ERR="$(bash "$L" worktree-new MA-826 MA-826-x 2>&1)"; RC=$?
chmod 755 "$WTS"
eq  "a .worktrees folder that cannot be written is refused" "1" "$RC"
has "saying so" "cannot create" "$ERR"

# Clean up everything this block made.
git worktree list --porcelain | awk '/^worktree /{print substr($0,10)}' | while read -r w; do
  case "$w" in "$TR"|"$TR-wt") ;; *) git worktree remove -f "$w" 2>/dev/null ;; esac
done
git worktree prune; git remote remove upstream
rm -rf "$WTS" "$TRP/up.git" "$TRP/other" "$TRP/sb" "$TRP/r1" "$TRP/wt840" "$TRP/wtl" "$TRP"/s[1-5] "$TRP/lonely"
rm -rf .claude/workflow/MA-8[0-9][0-9] .claude/workflow/QUICK-* .env conf/secret.json r6.txt
mkdir -p .claude/workflow/MA-803; echo '{"branch":"MA-803-tag-guard","stage":"quick"}' > .claude/workflow/MA-803/state.json
mv cfg.bak .claude/workflow/config.json

# specs_root moves the ticket dirs, keyed by ticket.
jq '.specs_root="../specs"' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
eq  "specs_root relative to the main checkout" "$TR/../specs" "$(bash "$S/wf-lib.sh" tickets-root)"
mkdir -p "$TR/../specs/MA-803"; echo '{"branch":"MA-803-tag-guard"}' > "$TR/../specs/MA-803/state.json"
eq  "the worktree's ticket dir follows specs_root" "$TR/../specs/MA-803" "$(cd "$TR-wt" && bash "$S/wf-lib.sh" dir)"
jq 'del(.specs_root)' .claude/workflow/config.json > t && mv t .claude/workflow/config.json

echo "═══ scope check ═══"
cat > .claude/workflow/MA-803/quick.md << 'EOF2'
# MA-803

## Files
| File | Change |
|---|---|
| `fastlane/Fastfile` | calls |
| `fastlane/guard/` | new dir |

## Tests
EOF2
cd "$TR-wt" || exit 1
bash "$S/wf-lib.sh" scope-check fastlane/Fastfile >/dev/null; eq "a listed file is in scope" "0" "$?"
bash "$S/wf-lib.sh" scope-check "$TR-wt/fastlane/guard/check.rb" >/dev/null; eq "a file under a listed dir is in scope" "0" "$?"
eq  "an unlisted file is reported" "src/App.tsx" "$(bash "$S/wf-lib.sh" scope-check src/App.tsx)"
bash "$S/wf-lib.sh" scope-check src/__tests__/a.test.ts CLAUDE.md >/dev/null; eq "tests and docs are never out of scope" "0" "$?"

G="$REPO/hooks/wf-gate.sh"
gate_in() { jq -cn --arg f "$1" --arg c "$2" '{tool_name:"Edit", cwd:$c, tool_input:{file_path:$f}}'; }
OUT="$(gate_in "$TR-wt/src/App.tsx" "$TR" | HOME="$TR/home" bash "$G")"
has "the hook asks before an edit outside the spec" '"permissionDecision":"ask"' "$OUT"
has "naming the ticket of the file's worktree, not the session's" "MA-803" "$OUT"
OUT="$(gate_in "$TR-wt/fastlane/Fastfile" "$TR" | HOME="$TR/home" bash "$G")"
eq  "an edit inside the spec passes silently" "" "$OUT"
OUT="$(gate_in "$TR-wt/src/App.tsx" "$TR" | WF_SCOPE=observe HOME="$TR/home" bash "$G")"
eq  "observe records without asking" "" "$OUT"
has "and the event is recorded" "scope_outside" "$(cat "$TR/home/.claude/workflow/events.jsonl")"
OUT="$(gate_in "$TR/src/a.js" "$TR" | HOME="$TR/home" bash "$G")"
eq  "a checkout with no ticket is left alone" "" "$OUT"
cd /; git -C "$TR" worktree remove --force "$TR-wt" 2>/dev/null; rm -rf "$TRP"

echo "═══ checkout-busy ═══"
CB="$(mktemp -d)"; cd "$CB" || exit 1
git init -q -b develop .; git config user.email t@t.t; git config user.name t
echo x > a; git add a; git commit -qm base
# .claude/ is left untracked on purpose: checkout-busy must ignore it by itself.
mkdir -p .claude/workflow; echo '{ "base_branch": "develop" }' > .claude/workflow/config.json
busy() { local o; o="$(bash "$S/wf-lib.sh" checkout-busy "$@" 2>/dev/null)"; printf '%s rc=%s' "$o" "$?"; }
eq  "on base, clean (and .claude/ untracked): free" "free rc=1" "$(busy MA-851)"
git checkout -qb MA-850-x; mkdir -p .claude/workflow/MA-850; echo '{"branch":"MA-850-x"}' > .claude/workflow/MA-850/state.json
echo y >> a
eq  "another ticket's uncommitted changes: busy" "busy MA-850 uncommitted changes rc=0" "$(busy MA-851)"
git commit -qam work
eq  "another ticket's commits ahead of base: busy" "busy MA-850 1 commits ahead of develop rc=0" "$(busy MA-851)"
eq  "the ticket's own checkout is free for it" "free rc=1" "$(busy ma-850)"
git checkout -q develop; git checkout -qb experiment; echo z >> a
eq  "a branch of no ticket with changes: busy none" "busy none uncommitted changes rc=0" "$(busy MA-851)"
git commit -qam exp
eq  "a branch of no ticket with commits: busy none" "busy none 1 commits ahead of develop rc=0" "$(busy MA-851)"
git checkout -q develop; echo w >> a
eq  "on base with changes: busy (switching carries them)" "busy none uncommitted changes rc=0" "$(busy MA-851)"
git checkout -q -- a; echo n > new.txt
eq  "on base with a new untracked file: busy" "busy none uncommitted changes rc=0" "$(busy MA-851)"
rm new.txt; git checkout -q --detach develop
eq  "detached at base, clean: free" "free rc=1" "$(busy MA-851)"
git checkout -q MA-850-x; jq '.base_branch="nope"' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
eq  "base not found: only changes decide" "free rc=1" "$(busy MA-851)"
has "and it says so" "base nope not found" "$(bash "$S/wf-lib.sh" checkout-busy MA-851 2>&1)"
cd /; bash "$S/wf-lib.sh" checkout-busy MA-851 >/dev/null 2>&1; eq "outside a repo it cannot tell" "2" "$?"
rm -rf "$CB"

echo "═══ base on any remote ═══"
# The only remote is `upstream`, and the local base is one commit behind it.
AR="$(mktemp -d)"; git init -q --bare "$AR/up.git"; git init -q -b main "$AR/r"; cd "$AR/r" || exit 1
git config user.email t@t.t; git config user.name t; git remote add upstream "$AR/up.git"
mkdir -p .claude/workflow; echo '{ "base_branch": "main" }' > .claude/workflow/config.json
echo .claude > .gitignore; git add .gitignore; git commit -qm base; git push -q upstream main
git checkout -qb other; echo o > other.txt; git add other.txt; git commit -qm "MA-871 other"; git push -q upstream other:main
git fetch -q upstream; git checkout -q --no-track -b MA-870-x upstream/main; git branch -qD other
eq  "a clean branch from a newer remote base: free" "free rc=1" "$(busy MA-872)"
echo m > mine.txt; git add mine.txt; git commit -qm "MA-870 mine"
eq  "only its own commits count as ahead" "busy MA-870 1 commits ahead of main rc=0" "$(busy MA-872)"
eq  "wf-diff leaves out what came from the remote base" "mine.txt" "$(bash "$S/wf-diff.sh" --files 2>/dev/null)"
has "wf-diff names the remote it used" "base_ref=upstream/main" "$(bash "$S/wf-diff.sh" --base 2>/dev/null)"
eq  "commits leaves out the remote base's" "" "$(bash "$S/wf-lib.sh" commits MA-871)"
git update-ref -d refs/remotes/upstream/main
has "--fetch refreshes that remote" "base_ref=upstream/main" "$(bash "$S/wf-diff.sh" --base --fetch 2>/dev/null)"
git branch -qD main
eq  "no local base: wf-diff uses the remote's" "mine.txt" "$(bash "$S/wf-diff.sh" --files 2>/dev/null)"
has "no local base: commits still lists" "MA-870 mine" "$(bash "$S/wf-lib.sh" commits MA-870 2>/dev/null)"
git branch -q main upstream/main; git checkout -q main; echo l > local.txt; git add local.txt; git commit -qm unpushed
git checkout -qb MA-873-y
eq  "unpushed commits of the local base are not the branch's" "free rc=1" "$(busy MA-872)"
git checkout -q MA-870-x; git branch -qf main main~2; git config checkout.defaultRemote nowhere
has "a configured remote this repo lacks: wf-diff uses the one that has the base" "base_ref=upstream/main" "$(bash "$S/wf-diff.sh" --base 2>/dev/null)"
eq  "and so does checkout-busy" "busy MA-870 1 commits ahead of main rc=0" "$(busy MA-872)"
git remote add fork "$AR/none.git"; git config checkout.defaultRemote fork
has "a remote that lacks the base: the same" "base_ref=upstream/main" "$(bash "$S/wf-diff.sh" --base 2>/dev/null)"
echo '{ "base_branch": "upstream/main" }' > .claude/workflow/config.json
has "base_branch as a remote ref: commits lists" "MA-870 mine" "$(bash "$S/wf-lib.sh" commits MA-870 2>/dev/null)"
echo '{ "base_branch": "main" }' > .claude/workflow/config.json; git config --unset checkout.defaultRemote; git remote remove fork
eq  "a new branch starts from the remote base when the local one is behind" "upstream/main" "$(bash "$S/wf-lib.sh" base-start 2>/dev/null)"
git checkout -q main; git merge -q --ff-only upstream/main; git commit -q --allow-empty -m unpushed2
eq  "and from the local one when it has unpushed commits" "main" "$(bash "$S/wf-lib.sh" base-start 2>/dev/null)"
git checkout -q MA-870-x
git checkout -q main; echo '{ "base_branch": "upstream/main" }' > .claude/workflow/config.json
eq  "base prints base_branch as configured, usable as a ref" "upstream/main" "$(bash "$S/wf-lib.sh" base)"
eq  "its local base with unpushed commits is free" "free rc=1" "$(busy MA-872)"
git reset -q --hard main~1
eq  "and a new branch starts from that remote's base" "upstream/main" "$(git branch -qf old main~1; git checkout -q old; git branch -qf main main~1; bash "$S/wf-lib.sh" base-start 2>/dev/null)"
# origin holds an older copy; the remote the config prefers was never fetched.
git init -q --bare "$AR/fork.git"; git remote add origin "$AR/fork.git"; git push -q origin main; git fetch -q origin
git checkout -q MA-870-x; git config checkout.defaultRemote upstream; echo '{ "base_branch": "main" }' > .claude/workflow/config.json
git update-ref -d refs/remotes/upstream/main
eq  "base-start asks the preferred remote before using another's copy" "upstream/main" "$(bash "$S/wf-lib.sh" base-start 2>/dev/null)"
git update-ref -d refs/remotes/upstream/main
has "and so does wf-diff --fetch" "base_ref=upstream/main" "$(bash "$S/wf-diff.sh" --base --fetch 2>/dev/null)"
echo '{ "base_branch": "origin/main" }' > .claude/workflow/config.json
eq  "a remote named in base_branch wins over the default one" "origin/main" "$(bash "$S/wf-lib.sh" base-start 2>/dev/null)"
has "in wf-diff too" "base_ref=origin/main" "$(bash "$S/wf-diff.sh" --base 2>/dev/null)"
# The local main has commits its own remote lacks, but the config names upstream.
git checkout -q main; git commit -q --allow-empty -m fork-only; git checkout -q MA-870-x
echo '{ "base_branch": "upstream/main" }' > .claude/workflow/config.json
eq  "a named remote's base never gives way to the local one" "upstream/main" "$(bash "$S/wf-lib.sh" base-start 2>/dev/null)"
# The preferred remote does not answer: another copy is used, and it is said.
echo '{ "base_branch": "main" }' > .claude/workflow/config.json
git update-ref -d refs/remotes/upstream/main; git remote set-url upstream "$AR/nowhere.git"
has "an unreachable preferred remote is said by base-start" "using origin/main instead of upstream" "$(bash "$S/wf-lib.sh" base-start 2>&1 >/dev/null)"
has "and by wf-diff --fetch" "using origin/main instead of upstream" "$(bash "$S/wf-diff.sh" --base --fetch 2>&1 >/dev/null)"
git remote set-url upstream "$AR/up.git"; git fetch -q upstream
git tag v1 upstream/main; echo '{ "base_branch": "v1" }' > .claude/workflow/config.json
has "base_branch as a tag: commits lists" "MA-870 mine" "$(bash "$S/wf-lib.sh" commits MA-870 2>/dev/null)"
eq  "and base-start starts from it" "v1" "$(bash "$S/wf-lib.sh" base-start 2>/dev/null)"
cd /; rm -rf "$AR"

echo "═══ tracker status ═══"
TK="$(mktemp -d)"; cd "$TK" || exit 1
git init -q -b develop .; git config user.email t@t.t; git config user.name t
mkdir -p .claude/workflow; echo x > a; git add a; git commit -qm base
echo '{ "base_branch": "develop", "tracker": { "transitions": { "start": "In Progress" } } }' > .claude/workflow/config.json
git checkout -qb MA-900-thing
OUT="$(bash "$S/wf-lib.sh" enter-stage implement 2>&1 >/dev/null)"
has "entering implement asks to move the ticket" 'Move MA-900 to "In Progress"' "$OUT"
eq  "the stage name alone stays on stdout" "implement" "$(bash "$S/wf-lib.sh" enter-stage implement 2>/dev/null)"
has "an unconfigured event says how to name it" '"tracker": {"transitions": {"review"' "$(bash "$S/wf-lib.sh" tracker-notice review)"
bash "$S/wf-lib.sh" tracker-done start
eq  "tracker-done records the status" "In Progress" "$(jq -r .tracker_status .claude/workflow/MA-900/state.json)"
eq  "a recorded event stops asking" "" "$(bash "$S/wf-lib.sh" enter-stage implement 2>&1 >/dev/null)"
bash "$S/wf-lib.sh" tracker-notice nonsense >/dev/null 2>&1; eq "an unknown event fails" "1" "$?"
eq  "a QUICK ticket has no tracker" "" "$(WF_TICKET=QUICK-20261123-x bash "$S/wf-lib.sh" tracker-notice start)"
jq '.tracker.kind="none"' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
eq  "tracker.kind none silences it" "" "$(bash "$S/wf-lib.sh" tracker-notice review)"
cd /; rm -rf "$TK"

echo "═══ workspace slices ═══"
WS="$(mktemp -d)"; cd "$WS" || exit 1; WS="$(pwd -P)"
git init -q -b main .; git config user.email t@t.t; git config user.name t
mkdir -p .specify/memory specs/001-upload repos
printf '| Key | Repo |\n|---|---|\n| `api` | api |\n| `fe` | fe |\n' > .specify/memory/registry.md
echo "# Spec: upload" > specs/001-upload/spec.md
cat > specs/001-upload/plan.md << 'EOF2'
# Implementation Plan: upload

## Slices

### Slice 1 — `api` padelvision-api · wf ticket `001-api`

- **Goal**: endpoint
- **Depends on**: none

### Slice 2 — `fe` padelvision-fe · wf ticket `001-fe`

- **Goal**: screen
- **Depends on**: Slice 1 merged

## End-to-end verification

1. upload

## Delivery tracking

| Slice | Repo | Branch | MR | State |
|---|---|---|---|---|
| 1 | api | `001-upload` | | in progress |
| 2 | fe | `001-upload` | | not started |
EOF2
cat > specs/001-upload/tasks.md << 'EOF2'
# Tasks

## Slice 1 — `api` padelvision-api · branch `001-upload` · wf ticket `001-api`

- [ ] T001 api: route

## Slice 2 — `fe` padelvision-fe · branch `001-upload` · wf ticket `001-fe`

- [ ] T010 fe: screen

## End-to-end
EOF2
printf 'repos/\n' > .gitignore
git add -A >/dev/null; git commit -qm "registry"
# The fe repo, inside the workspace as repos/fe.
FE="$WS/repos/fe"; mkdir -p "$FE"; cd "$FE" || exit 1
git init -q -b develop .; git config user.email t@t.t; git config user.name t
mkdir -p .claude/workflow; echo x > a; git add a; git commit -qm base
echo '{ "base_branch": "develop", "tracker": { "transitions": { "start": "In Progress" } } }' > .claude/workflow/config.json
git checkout -qb 001-upload

bash "$S/wf-lib.sh" ticket >/dev/null 2>&1; eq "without a workspace, 001-upload names no ticket" "1" "$?"
jq '.workspace={"path":"../..","key":"fe"}' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
eq  "in a workspace the feature branch names the slice ticket" "001-fe" "$(bash "$S/wf-lib.sh" ticket)"
eq  "flagged as slice" "slice" "$(bash "$S/wf-lib.sh" ticket-source)"
eq  "workspace resolves relative to the main checkout" "$WS" "$(bash "$S/wf-lib.sh" workspace)"
eq  "workspace-check passes" "workspace=$WS key=fe" "$(bash "$S/wf-lib.sh" workspace-check 2>&1)"
eq  "spec-dir finds the feature by number" "$WS/specs/001-upload" "$(bash "$S/wf-lib.sh" spec-dir)"
eq  "branch-name gives a slice its feature's branch" "001-upload" "$(bash "$S/wf-lib.sh" branch-name 001-FE "anything" 2>/dev/null)"
OUT="$(bash "$S/wf-lib.sh" slice)"
has "slice gives the plan's slice of this repo" "Goal\*\*: screen" "$OUT"
has "and its tasks" "T010 fe: screen" "$OUT"
if printf '%s' "$OUT" | grep -qE "T001|Goal\*\*: endpoint|End-to-end"; then bad "and nothing of the other slices" "no api slice" "$OUT"; else ok "and nothing of the other slices"; fi
eq  "slice-deps lists the unmerged dependency" "slice 1 (in progress)" "$(bash "$S/wf-lib.sh" slice-deps)"
has "entering implement warns about it" "depends on slices the plan does not record as merged" "$(bash "$S/wf-lib.sh" enter-stage implement 2>&1 >/dev/null)"
OUT="$(bash "$S/wf-lib.sh" tracker-notice review)"
has "a slice records its MR in the plan" "slice 2.*Delivery tracking" "$OUT"
if printf '%s' "$OUT" | grep -q "tracker now"; then bad "and never asks for a tracker move" "no tracker" "$OUT"; else ok "and never asks for a tracker move"; fi
eq  "deployed has no delivery step" "" "$(bash "$S/wf-lib.sh" tracker-notice deployed)"
bash "$S/wf-lib.sh" tracker-done review
eq  "a recorded delivery step stops asking" "" "$(bash "$S/wf-lib.sh" tracker-notice review)"
OUT="$(bash "$S/wf-lib.sh" context 2>&1)"
has "context names the slice" "slice=2" "$OUT"
has "and its spec dir" "spec_dir=$WS/specs/001-upload" "$OUT"
if printf '%s' "$OUT" | grep -q "not on main"; then bad "a merged spec raises no warning" "no warning" "$OUT"; else ok "a merged spec raises no warning"; fi
sed -i.bak 's/| in progress |/| merged |/' "$WS/specs/001-upload/plan.md"
eq  "a merged dependency is no longer listed" "" "$(bash "$S/wf-lib.sh" slice-deps)"
mkdir -p "$WS/specs/002-live"; printf '### Slice 1 — `fe` · wf ticket `002-fe`\n- **Depends on**: none\n' > "$WS/specs/002-live/plan.md"
has "an unmerged spec is flagged" "not on main of the workspace" "$(bash "$S/wf-lib.sh" context 002-fe 2>&1)"
# A worktree elsewhere on disk: config of its own branch, related paths from the main checkout.
mkdir -p "$WS/repos/api"; git -C "$WS/repos/api" init -q -b develop; git -C "$WS/repos/api" remote add origin git@x:o/api.git
jq '.related_projects=[{"name":"api","path":"../api"}]' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
git add .claude/workflow/config.json && git commit -qm "config committed"
git worktree add -q -b 004-far "$WS/../far-wt-$$" HEAD
eq  "a worktree reads the config committed to its branch" "004-fe" "$(cd "$WS/../far-wt-$$" && bash "$S/wf-lib.sh" ticket)"
jq '.workspace.key="api"' "$WS/../far-wt-$$/.claude/workflow/config.json" > t && mv t "$WS/../far-wt-$$/.claude/workflow/config.json"
eq  "its own config wins over the main checkout's" "004-api" "$(cd "$WS/../far-wt-$$" && bash "$S/wf-lib.sh" ticket)"
OUT="$(cd "$WS/../far-wt-$$" && bash "$S/wf-lib.sh" related-check 2>&1)"
eq  "related paths resolve from the main checkout" "related_project=api:../api" "$OUT"
git worktree remove --force "$WS/../far-wt-$$"
bash "$S/wf-lib.sh" spec-dir 003-fe >/dev/null 2>&1; eq "a feature not specified yet has no spec dir" "1" "$?"
eq  "a ticket of another repo is not this repo's slice" "" "$(bash "$S/wf-lib.sh" spec-dir 001-api 2>/dev/null)"
jq '.workspace.key="web"' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
has "a key the registry does not know is refused" "not in .*registry.md" "$(bash "$S/wf-lib.sh" workspace-check 2>&1)"
jq '.workspace.path="../nowhere"' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
has "a workspace path that does not resolve is refused" "DOES NOT RESOLVE" "$(bash "$S/wf-lib.sh" workspace-check 2>&1)"
cd /; rm -rf "$WS"

echo "═══ path resolution and backlog files ═══"
RW="$(mktemp -d)"; cd "$RW" || exit 1; RW="$(pwd -P)"
mkdir -p ws/.specify/memory ws/docs/backlog ws/repos/api ws/repos/ma
cat > ws/.specify/memory/registry.md << 'EOF2'
# Registry

| Key | Repo | Path | Stack |
|---|---|---|---|
| `api` | padelvision-api | `repos/api` | Node |
| `ma` | match-analyzer | `repos/ma` | Python |

## Contracts

| Contract | Owner | Key |
|---|---|---|
| `upload` | `api` | `fe` |
EOF2
echo "# Backlog" > ws/docs/backlog/api.md
A="$RW/ws/repos/api"; cd "$A" || exit 1
git init -q -b main .; git config user.email t@t.t; git config user.name t
mkdir -p .claude/workflow docs/backlog
echo x > a; git add a; git commit -qm base
echo '{ "workspace": { "path": "../..", "key": "api" }, "tech_debt_log": "../../docs/backlog/api.md" }' > .claude/workflow/config.json
eq  "resolve-path: absolute stays as written" "/abs/x" "$(bash "$S/wf-lib.sh" resolve-path /abs/x)"
eq  "resolve-path: ~/ is under HOME" "$HOME/notes.md" "$(bash "$S/wf-lib.sh" resolve-path '~/notes.md')"
eq  "resolve-path: relative is under the main checkout" "$A/docs/x.md" "$(bash "$S/wf-lib.sh" resolve-path docs/x.md)"
eq  "tech_debt_log is read as a backlog file" "$A/../../docs/backlog/api.md	tech_debt_log	" "$(bash "$S/wf-lib.sh" backlog-files)"
git worktree add -q -b wt "$RW/deep/er/wt" HEAD
eq  "from a worktree at another depth, backlog files resolve from the main checkout" \
    "$A/../../docs/backlog/api.md	tech_debt_log	" "$(cd "$RW/deep/er/wt" && bash "$S/wf-lib.sh" backlog-files)"
eq  "and so does the workspace" "$RW/ws" "$(cd "$RW/deep/er/wt" && bash "$S/wf-lib.sh" workspace)"
jq '.backlog.files=["../../docs/backlog/api.md", {"path":"docs/b.md","lane":"research"}]' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
OUT="$(bash "$S/wf-lib.sh" backlog-files)"
eq  "a file listed twice is printed once" "2" "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')"
has "backlog.files keeps the file's lane" "docs/b.md	config	research" "$OUT"
jq 'del(.backlog, .tech_debt_log)' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
echo "# B" > docs/backlog/x.md; echo "# R" > docs/backlog/README.md; echo "# B" > BACKLOG.md
OUT="$(bash "$S/wf-lib.sh" backlog-files)"
eq  "with neither key, the conventional files that exist (README.md skipped)" \
    "$A/docs/backlog/x.md	convention	
$A/BACKLOG.md	convention	" "$OUT"
jq '.tech_debt_log="docs/never-written.md"' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
eq  "a tech_debt_log never written is not listed, and the conventions are still read" "$OUT" \
    "$(bash "$S/wf-lib.sh" backlog-files)"
jq '.tech_debt_log="../../docs/backlog/api.md"' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
eq  "an existing tech_debt_log is read beside the conventions" \
    "$(printf '%s\ttech_debt_log\t\n%s' "$A/../../docs/backlog/api.md" "$OUT")" "$(bash "$S/wf-lib.sh" backlog-files)"
jq 'del(.tech_debt_log) | .backlog.files="docs/backlog/x.md"' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
eq  "backlog.files as one path: that file, no conventions" "$A/docs/backlog/x.md	config	" \
    "$(bash "$S/wf-lib.sh" backlog-files)"
jq 'del(.backlog)' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
jq ".workspace.path=\"$RW/ws\"" .claude/workflow/config.json > t && mv t .claude/workflow/config.json
eq  "workspace: an absolute path" "$RW/ws" "$(bash "$S/wf-lib.sh" workspace)"
jq '.workspace.path="~/ws"' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
eq  "workspace: a ~/ path" "$RW/ws" "$(HOME="$RW" bash "$S/wf-lib.sh" workspace)"
jq '.workspace.path="../nowhere"' .claude/workflow/config.json > t && mv t .claude/workflow/config.json
OUT="$(bash "$S/wf-lib.sh" workspace)"; RC=$?
eq  "workspace: a missing path exits 2" "2" "$RC"
eq  "and prints the path it tried" "$A/../nowhere" "$OUT"
eq  "registry-repos reads only the table with Key and Path" \
    "api	$RW/ws/repos/api
ma	$RW/ws/repos/ma" "$(bash "$S/wf-lib.sh" registry-repos "$RW/ws")"
printf '| Key | Path\n|---|---\n| api | repos/api\n' > "$RW/ws/.specify/memory/registry.md"
eq  "registry-repos: a table without trailing pipes" "api	$RW/ws/repos/api" "$(bash "$S/wf-lib.sh" registry-repos "$RW/ws")"
printf '| Key | Repo |\n|---|---|\n| `api` | api |\n' > "$RW/ws/.specify/memory/registry.md"
OUT="$(bash "$S/wf-lib.sh" registry-repos "$RW/ws" 2>&1)"; RC=$?
eq  "a registry with no Path column exits 3" "3" "$RC"
has "and says why" "no Path column" "$OUT"
git worktree remove --force "$RW/deep/er/wt"
cd /; rm -rf "$RW"

echo "═══ project config ═══"
PJ="$(mktemp -d)"; cd "$PJ" || exit 1; PJ="$(pwd -P)"
L="$S/wf-lib.sh"
mkrepo() {  # <dir>: a repo with one commit, on main
  mkdir -p "$1/.claude/workflow" && git -C "$1" init -q -b main && git -C "$1" config user.email t@t.t &&
    git -C "$1" config user.name t && echo x > "$1/a" && git -C "$1" add a && git -C "$1" commit -qm base
}
setcfg() { printf '%s\n' "$2" > "$1/.claude/workflow/config.json"; }
setprj() { printf '%s\n' "$2" > "$1/.claude/workflow/project.json"; }

# A single-repo project: the project root is the repo's main checkout.
R="$PJ/single"; mkrepo "$R"; cd "$R" || exit 1
setcfg "$R" '{"base_branch":"main"}'
eq  "no project.json: the repo's config is read" "main" "$(bash "$L" config .base_branch)"
OUT="$(bash "$L" project-check 2>&1)"; RC=$?
has "no project.json: one line naming the guide" "no project.json at $R/.claude/workflow/: .*guides/documentation.md" "$OUT"
has "and project_status=none" "project_status=none" "$OUT"
eq  "and exit 0" "0" "$RC"
mkdir -p .claude/workflow/PC-1; echo '{}' > .claude/workflow/PC-1/state.json
eq  "context gives the notice once" "1" "$(bash "$L" context PC-1 2>&1 | grep -c 'no project.json at')"
mkdir -p docs; echo "# D" > docs/debt.md; echo "# B" > docs/b.md
setcfg "$R" '{"base_branch":"main","tech_debt_log":"docs/debt.md","backlog":{"files":["docs/b.md"]}}'
eq  "no project: the repo's backlog keys still count" "$R/docs/b.md	config	
$R/docs/debt.md	tech_debt_log	" "$(bash "$L" backlog-files)"
eq  "and config reads tech_debt_log" "docs/debt.md" "$(bash "$L" config .tech_debt_log)"
rm -rf docs

setcfg "$R" '{"base_branch":"main","tracker":{"transitions":{"start":"Z"}}}'
setprj "$R" '{"tracker":{"kind":"jira","transitions":{"start":"A","review":"B"}},"language":"es"}'
eq  "merge: the repo overrides a leaf" "Z" "$(bash "$L" config .tracker.transitions.start)"
eq  "merge: the project's sibling leaf stays" "B" "$(bash "$L" config .tracker.transitions.review)"
eq  "merge: and so does the rest of the object" "jira" "$(bash "$L" config .tracker.kind)"
eq  "merge: a key only the project sets" "es" "$(bash "$L" language)"
has "project_status=ok" "project_status=ok" "$(bash "$L" project-check 2>/dev/null)"
setcfg "$R" '{"base_branch":"main","language":null}'
eq  "a repo null unsets a project key" "en" "$(bash "$L" language)"
setcfg "$R" '{"base_branch":"main","checks":{"b":"true","a":"true"}}'
rm .claude/workflow/project.json
eq  "a caller's filter keeps its precedence (repo only)" "a
b" "$(bash "$L" config '.checks // {} | keys[]')"
setprj "$R" '{"checks":{"c":"true"}}'
eq  "and merged" "a
b
c" "$(bash "$L" config '.checks // {} | keys[]')"
setprj "$R" '{"language":"es"}'
setcfg "$R" '{"base_branch":"main"}'

# A worktree at another depth reads the main checkout's copy; one that differs
# is told, and the ticket can choose it.
git worktree add -q -b PC-7-wt "$PJ/deep/er/wt" HEAD; WT="$PJ/deep/er/wt"
eq  "a worktree reads the main checkout's project.json" "es" "$(cd "$WT" && bash "$L" language)"
mkdir -p "$WT/.claude/workflow"; setprj "$WT" '{"language":"fr"}'
eq  "a worktree copy that differs: the main checkout's is still read" "es" "$(cd "$WT" && bash "$L" language)"
OUT="$(cd "$WT" && bash "$L" context 2>&1)"
has "context says it differs and which one PC-7 uses" "differs from the main checkout's ($R/.claude/workflow/project.json); PC-7 uses the latter" "$OUT"
has "and gives the command to choose" "wf-lib.sh set-state project_config" "$OUT"
has "status differs" "project_status=differs" "$OUT"
(cd "$WT" && bash "$L" set-state project_config '"branch"')
eq  "chosen: the worktree copy is read" "fr" "$(cd "$WT" && bash "$L" language)"
OUT="$(cd "$WT" && bash "$L" context 2>&1)"
has "and context says so" "PC-7 uses this checkout's project.json" "$OUT"
has "status other" "project_status=other" "$OUT"
eq  "another ticket in the same repo still reads main's" "es" "$(cd "$WT" && WF_TICKET=PC-8 bash "$L" language)"
setprj "$WT" '{"language":'
OUT="$(cd "$WT" && bash "$L" project-check 2>&1)"; RC=$?
eq  "a chosen copy that is broken: exit 1" "1" "$RC"
has "named, with the reason" "project.json at $WT/.claude/workflow/project.json cannot be read: " "$OUT"
eq  "and the repo is read alone" "en" "$(cd "$WT" && bash "$L" language)"
git worktree add -q -b nothing "$PJ/wt2" HEAD; mkdir -p "$PJ/wt2/.claude/workflow"; setprj "$PJ/wt2" '{"language":"fr"}'
OUT="$(cd "$PJ/wt2" && bash "$L" project-check 2>&1)"
has "no ticket: the default is used" "differs from the main checkout's .*; the default is used" "$OUT"
if printf '%s' "$OUT" | grep -q set-state; then bad "and no set-state command is offered" "none" "$OUT"; else ok "and no set-state command is offered"; fi
rm .claude/workflow/project.json
eq  "main has none, the worktree has one: the repo alone" "en" "$(cd "$PJ/wt2" && bash "$L" language)"
has "and it is told" "differs from the main checkout's, which has none" "$(cd "$PJ/wt2" && bash "$L" project-check 2>&1)"

# The main checkout on a feature branch: the base's committed copy by default.
R2="$PJ/offbase"; mkrepo "$R2"; cd "$R2" || exit 1
setprj "$R2" '{"language":"es"}'; git add .claude/workflow/project.json; git commit -qm project
git checkout -qb PC-9-x; setprj "$R2" '{"language":"de"}'
eq  "main checkout off base: the base's committed copy is read" "es" "$(bash "$L" language)"
has "and the difference is told" "differs from main's committed copy (main:.claude/workflow/project.json); PC-9 uses the latter" \
    "$(bash "$L" project-check 2>&1)"
GW="$PJ/gitwrap"; mkdir -p "$GW"
printf '#!/bin/bash\ncase "$*" in *":.claude/workflow/project.json"*) echo x >> "%s/count" ;; esac\nexec "%s" "$@"\n' \
  "$PJ" "$(command -v git)" > "$GW/git"; chmod +x "$GW/git"
: > "$PJ/count"; PATH="$GW:$PATH" bash "$L" context >/dev/null 2>&1
eq  "context locates the project once" "1" "$(wc -l < "$PJ/count" | tr -d ' ')"
bash "$L" set-state project_config '"branch"'
eq  "chosen: the working file" "de" "$(bash "$L" language)"
R3="$PJ/nobase"; mkrepo "$R3"; cd "$R3" || exit 1
git checkout -qb PC-11-x; setprj "$R3" '{"language":"de"}'
eq  "off base, and the base has none: the repo alone until chosen" "en" "$(bash "$L" language)"
has "and it is told" "differs from main's committed copy, which has none" "$(bash "$L" project-check 2>&1)"
setcfg "$R3" '{"base_branch":"nope"}'
eq  "a base that does not exist: this checkout's is read" "de" "$(bash "$L" language)"
has "with a line saying why" "cannot compare project.json with nope: no such ref" "$(bash "$L" project-check 2>&1)"

# Only project.json; then an invalid repo config beside it.
R6="$PJ/onlyproject"; mkrepo "$R6"; cd "$R6" || exit 1
setprj "$R6" '{"base_branch":"main","language":"es","checks":{"ok":"true"}}'
eq  "only project.json: config" "es" "$(bash "$L" config .language)"
eq  "only project.json: base" "main" "$(bash "$L" base)"
eq  "only project.json: wf-checks runs its checks" "true" "$(bash "$S/wf-checks.sh" --json | jq -r .passed)"
setcfg "$R6" '{bad'
eq  "an invalid repo config.json empties every key, even with a valid project" "" "$(bash "$L" config .language)"

# A workspace that is not git and not Spec Kit.
W="$PJ/ws"; mkdir -p "$W/docs/backlog" "$W/.claude/workflow"
echo "# WS" > "$W/docs/backlog.md"; echo "# D" > "$W/docs/debt.md"
WR="$W/repos/api"; mkrepo "$WR"; cd "$WR" || exit 1
mkdir -p docs; echo "# mine" > docs/mine.md; echo "# x" > docs/x.md
setcfg "$WR" '{"workspace":{"path":"../.."},"tech_debt_log":"docs/mine.md","backlog":{"files":["docs/x.md"]}}'
setprj "$W" '{"tech_debt_log":"docs/debt.md","backlog":{"files":["docs/backlog.md"]}}'
eq  "the project root is the workspace" "$W" "$(bash "$L" project-root)"
eq  "backlog keys: the project's, resolved from the project root" "$W/docs/backlog.md	config	
$W/docs/debt.md	tech_debt_log	" "$(bash "$L" backlog-files)"
has "a repo that sets them is warned" "tech_debt_log, backlog.files in $WR/.claude/workflow/config.json are ignored: $W/.claude/workflow/project.json owns the backlog" \
    "$(bash "$L" project-check 2>&1)"
setprj "$W" '{}'
rm "$W/docs/backlog.md"; echo "# WS" > "$W/docs/backlog/ws.md"
eq  "ignored even when the project has none; conventions under the project root" "$W/docs/backlog/ws.md	convention	" \
    "$(bash "$L" backlog-files)"
has "and still warned" "are ignored" "$(bash "$L" project-check 2>&1)"
setcfg "$WR" '{"workspace":{"path":"../.."},"backlog":"x","language":"pt"}'
eq  "a string backlog in the repo does not break the read" "pt" "$(bash "$L" language)"
setprj "$W" '{"backlog":{"files":["docs/backlog/ws.md"]}}'
eq  "nor replaces the project's backlog" "$W/docs/backlog/ws.md	config	" "$(bash "$L" backlog-files)"
setprj "$W" '{"backlog":"docs/backlog/ws.md"}'
eq  "a string backlog in the project: ignored, conventions still read" "$W/docs/backlog/ws.md	convention	" "$(bash "$L" backlog-files)"
has "and warned" '"backlog" in .*project.json is not an object' "$(bash "$L" project-check 2>&1)"
setprj "$W" '{}'
OUT="$(bash "$L" project-check 2>&1)"; RC=$?
eq  "nor project-check" "0" "$RC"
eq  "a workspace with no Spec Kit and no key is a project root" "workspace=$W (project only: no Spec Kit, no slices)" \
    "$(bash "$L" workspace-check 2>&1)"
setcfg "$WR" '{"workspace":{"path":"../..","key":"api"},"language":"pt"}'
has "with a key it still needs Spec Kit" "names slices, but $W has neither specs/ nor .specify/" "$(bash "$L" workspace-check 2>&1)"
setcfg "$WR" '{"workspace":{"path":"../.."}}'
setprj "$W" '{"workspace":{"path":"/elsewhere","key":"zz"},"language":"it"}'
eq  "workspace in project.json is not read" "" "$(bash "$L" config .workspace.key)"
eq  "the rest of it is" "it" "$(bash "$L" language)"
has "and it is warned" '"workspace" in .*project.json is ignored' "$(bash "$L" project-check 2>&1)"
setcfg "$WR" '{"workspace":{"path":"../.."},"language":"pt"}'
printf '{"language": ' > "$W/.claude/workflow/project.json"
OUT="$(bash "$L" project-check 2>&1)"; RC=$?
eq  "broken project.json: exit 1" "1" "$RC"
has "named, with the reason" "project.json at $W/.claude/workflow/project.json cannot be read: " "$OUT"
has "status broken" "project_status=broken" "$OUT"
has "project= names the broken file" "project=$W/.claude/workflow/project.json" "$OUT"
eq  "and the repo's config is read alone" "pt" "$(bash "$L" language)"
echo '[1]' > "$W/.claude/workflow/project.json"
has "a JSON array is not an object" "cannot be read: not a JSON object" "$(bash "$L" project-check 2>&1)"
setcfg "$WR" '{"workspace":{"path":"../nowhere"},"language":"pt"}'
OUT="$(bash "$L" project-check 2>&1)"; RC=$?
has "workspace.path that does not resolve: loud" "project.json cannot be located: workspace.path does not resolve ($WR/../nowhere)" "$OUT"
eq  "exit 1" "1" "$RC"
eq  "and the repo is read alone" "pt" "$(bash "$L" language)"

# A workspace that is a sub-folder of another repo, also through its worktree.
E="$PJ/enclosing"; mkrepo "$E"; mkdir -p "$E/clients/p"; echo x > "$E/clients/p/k"
git -C "$E" add -A; git -C "$E" commit -qm p; git -C "$E" worktree add -q -b other "$PJ/enc-wt" HEAD
SR="$PJ/subrepo"; mkrepo "$SR"; cd "$SR" || exit 1
setcfg "$SR" "{\"workspace\":{\"path\":\"$E/clients/p\"}}"
eq  "a workspace that is a sub-folder of a repo stays that sub-folder" "$E/clients/p" "$(bash "$L" project-root)"
setcfg "$SR" "{\"workspace\":{\"path\":\"$PJ/enc-wt/clients/p\"}}"
eq  "through a worktree of that repo: its main checkout's sub-folder" "$E/clients/p" "$(bash "$L" project-root)"

# The rule that picks the copy, without storage: every case.
OUT="$(bash -c '. "$1"; while read -r d o c e1 e2; do [ "$c" = - ] && c=""
  got="$(_wf_project_pick "$d" "$o" "$c")"; [ "$got" = "$e1 $e2" ] || echo "$d $o ${c:--}: $got, expected $e1 $e2"
  done' _ "$L" << 'EOF2'
none none main none -
none none branch none -
none none - none -
none same main none -
none same branch none -
none same - none -
none ok main none differs
none ok branch other chosen
none ok - none differs
none bad main none differs
none bad branch broken-other chosen
none bad - none differs
ok none main default -
ok none branch default -
ok none - default -
ok same main default -
ok same branch default -
ok same - default -
ok ok main default differs
ok ok branch other chosen
ok ok - default differs
ok bad main default differs
ok bad branch broken-other chosen
ok bad - default differs
bad none main broken-default -
bad none branch broken-default -
bad none - broken-default -
bad same main broken-default -
bad same branch broken-default -
bad same - broken-default -
bad ok main broken-default differs
bad ok branch other chosen
bad ok - broken-default differs
bad bad main broken-default differs
bad bad branch broken-other chosen
bad bad - broken-default differs
EOF2
)"
eq  "_wf_project_pick: all 36 cases" "" "$OUT"
cd /; rm -rf "$PJ"

echo "═══════════════════════════"
echo "  ✅ $PASS   ❌ $FAIL"
cd /; rm -rf "$SB" "$NOWF" /tmp/wf-good.json
[ "$FAIL" -eq 0 ]
