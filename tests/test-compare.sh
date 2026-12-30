#!/bin/bash
#
# Validates wf-compare.sh, the record of comparing a ticket's spec with its
# branch: its rules on their own, then against temporary git repositories. It
# touches no real project.
#
# Usage:  ./tests/test-compare.sh [section]...
#
# The sections share nothing and run WF_MAX_WORKERS at a time (2 by default).

REPO="$(cd "$(dirname "$0")/.." && pwd)"
C="$REPO/scripts/wf-compare.sh"
unset WF_TICKET WF_TICKET_PATTERN
PASS=0; FAIL=0
ok()  { echo "  ✅ $1"; PASS=$((PASS+1)); }
bad() { echo "  ❌ $1 — got: '$3', expected: '$2'"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
has() { if printf '%s' "$3" | grep -qF -- "$2"; then ok "$1"; else bad "$1" "contains $2" "$3"; fi; }
cp_() { bash "$C" "$@" 2>/dev/null; }
get() { printf '%s\n' "$2" | sed -n "s/^$1=//p"; }
st()  { get "$1" "$(cp_ status)"; }                          # one value of status
sha() { git rev-parse "${1:-HEAD}"; }
commit() { git add -A . && git commit -qm "$1"; }
edit()   { mkdir -p "$(dirname "$1")"; echo "$2" >> "$1"; commit "${3:-$2}"; }   # <file> <line> [message]

# A repo on ticket MA-1's branch with one commit of code and a quick.md.
new_repo() {
  D="$SB/$1"; git init -q -b main "$D"; cd "$D" || exit 1
  git config user.email t@t.t; git config user.name t
  echo '.claude/' > .gitignore; seq 1 60 > a.txt; echo base > other.txt; echo base > README.md; commit base
  git checkout -q -b feat/MA-1-x
  T="$D/.claude/workflow/MA-1"; mkdir -p "$T"; echo '# q' > "$T/quick.md"
  echo '{"base_branch":"main"}' > .claude/workflow/config.json
  edit a.txt feature
}

t_rules() {
echo "═══ rules ═══"
OUT="$(bash -c '. "$1"
  while read -r c f q k; do [ "$(sp_kind "$c" "$f" "$q")" = "$k" ] || echo "$c $f $q: $(sp_kind "$c" "$f" "$q"), not $k"; done' _ "$C" <<'ROWS'
0 0 0 docs
0 1 1 docs
1 1 0 full
1 1 1 full
1 0 1 quick
1 0 0 none
ROWS
)"
eq "sp_kind: every row" "" "$OUT"
eq "sp_state: never, same, other" "missing current expired " "$(bash -c '. "$1"; for a in "" x y; do sp_state "$a" x; done | tr "\n" " "' _ "$C")"
fold() { bash -c '. "$1"; sp_fold r b' _ "$C" | jq -r '"\(.at.commit // "-") \([.diffs[] | "\(.name)=\(.decision)/\(.named)"] | join(", "))"'; }
cmp() { printf '{"kind":"compare","repo":"%s","branch":"%s","commit":"%s","code":"x","diffs":[%s]}\n' "${3:-r}" "${4:-b}" "$1" "$2"; }
dcd() { printf '{"kind":"decide","repo":"r","branch":"b","type":"%s","summary":"%s","decision":"%s"}\n' "$1" "$2" "$3"; }
M='{"type":"missing","summary":"One"}'
eq "no line: never compared" "- " "$(fold < /dev/null)"
eq "another repo and another branch are ignored" "- " "$({ cmp c1 "$M" other; cmp c1 "$M" r other; } | fold)"
eq "broken and wrong-shaped lines are skipped" "c2 missing: One=/true" "$({ echo '{bad'; echo '[1]'; echo '{"kind":"compare","repo":"r","branch":"b","commit":7}'; cmp c2 "$M,3,{\"type\":\"missing\"}"; } | fold)"
eq "a comparison that does not name an open difference keeps it" "c2 missing: One=/false" "$({ cmp c1 "$M"; cmp c2 ''; } | fold)"
eq "a rewritten one is never open" "c1 " "$(cmp c1 '{"type":"rewritten","summary":"x"}' | fold)"
eq "a decision matches in any case" "c1 missing: One=accepted/true" "$({ cmp c1 "$M"; dcd missing ONE accepted; } | fold)"
eq "but not in another type" "c1 missing: One=/true" "$({ cmp c1 "$M"; dcd added One accepted; } | fold)"
for d in accepted backlog; do eq "$d holds when named again" "c2 missing: One=$d/true" "$({ cmp c1 "$M"; dcd missing One $d; cmp c2 "$M"; } | fold)"; done
eq "decided twice: the last one counts" "c1 missing: One=backlog/true" "$({ cmp c1 "$M"; dcd missing One accepted; dcd missing One backlog; } | fold)"
for d in "done" withdrawn; do eq "$d is open again when named again" "c2 missing: One=/true" "$({ cmp c1 "$M"; dcd missing One "$d"; cmp c2 "$M"; } | fold)"; done
}

t_kinds() {
echo "═══ what there is to compare with ═══"
new_repo kinds
eq "a quick.md" "quick" "$(st spec)"
eq "never compared" "missing" "$(st spec_state)"
touch "$T/plan.md"; eq "an escalated ticket keeps its quick.md: full" "full" "$(st spec)"
rm "$T/quick.md"; eq "a plan" "full" "$(st spec)"
mv "$T/plan.md" "$T/refinement-summary.md"; eq "a refinement" "full" "$(st spec)"
git checkout -q -b feat/MA-2-y main; edit b.txt y
eq "another ticket's branch checked out: its own" "none" "$(st spec)"
eq "--branch reads that branch's ticket" "full" "$(get spec "$(cp_ status --branch feat/MA-1-x)")"
mkdir -p .claude/workflow/MA-2; echo '{"notes":"done"}' > .claude/workflow/MA-2/state.json
eq "only notes: no spec" "none" "$(st spec)"
eq "with no state to tell" "" "$(st spec_state)"
git worktree add -q "$SB/wt" feat/MA-1-x; cd "$SB/wt" || return
eq "from a worktree, the main checkout's ticket folder" "full" "$(st spec)"
cd "$D" || return
git checkout -q -b feat/MA-3-z main; mkdir -p .claude/workflow/MA-3; touch .claude/workflow/MA-3/plan.md
edit docs/a/b.md text; edit README.md text
eq "only documentation, with a plan: docs" "docs" "$(st spec)"
cp_ record HEAD; eq "and nothing to record: 3" "3" "$?"
echo '{"base_branch":"main","weight_docs":["docs/*"]}' > .claude/workflow/config.json
eq "weight_docs says what is documentation" "full" "$(st spec)"
echo '{"base_branch":"main","weight_docs":[]}' > .claude/workflow/config.json
git reset -q --hard HEAD~1; eq "[]: nothing is" "full" "$(st spec)"
echo '{"base_branch":"main"}' > .claude/workflow/config.json
git config diff.relative true; mkdir -p sub "$SB/wt/sub"; edit README.md text
eq "from a subfolder, with diff.relative set: the whole branch" "full" "$(cd "$SB/wt/sub" && st spec)"
eq "and only documentation is still that" "docs" "$(cd sub && st spec)"
git config --unset diff.relative
# The folder of the tickets is not code; the config next to it is.
git checkout -q -b feat/MA-3-w main; git add -f .claude/workflow/MA-3/plan.md; commit "ticket folder"
eq "only a ticket's folder, tracked: docs" "docs" "$(st spec)"
echo '{"checks":{"test":"true"}}' > .claude/workflow/project.json; git add -f .claude/workflow/project.json; commit "config"
eq "the project's config is not documentation" "full" "$(st spec)"
WS="$SB/ws"; mkdir -p "$WS/specs/004-up/" "$WS/.claude/workflow"; git init -q "$WS"
echo '{"registry":"projects.json"}' > "$WS/.claude/workflow/config.json"
echo '{"projects":[]}' > "$WS/projects.json"
echo "{\"base_branch\":\"main\",\"workspace\":{\"path\":\"$WS\",\"key\":\"fe\"}}" > .claude/workflow/config.json
git checkout -q -b 004-up main; edit c.txt slice
eq "a workspace slice, with its spec in the workspace: full" "full" "$(st spec)"
}

t_base() {
echo "═══ which base the branch is measured against ═══"
new_repo base; B="$(sha main)"
state() { local o; o="$(cp_ status)"; echo "$(get spec "$o") $(get spec_state "$o") $(get spec_commits "$o")"; }
# The local base takes the branch, to try it, while the remote's does not have it yet.
git remote add origin "$SB/nowhere.git"; git update-ref refs/remotes/origin/main "$B"
try() { git checkout -q main; git merge -q --no-edit feat/MA-1-x; git checkout -q feat/MA-1-x; }
try; eq "merged into the local base and never compared: it says so" "quick missing " "$(state)"
edit README.md later; eq "also with a documentation commit after it" "quick missing " "$(state)"
cp_ record HEAD >/dev/null; try; eq "compared: it holds" "quick current " "$(state)"
edit a.txt more; try; eq "and new code expires it, merged there or not" "quick expired 1" "$(state)"
cp_ record HEAD >/dev/null; git update-ref refs/remotes/origin/main "$(sha HEAD~1)"
eq "the base took the first part of the branch: the commit compared still holds" "quick current " "$(state)"
git update-ref -d refs/remotes/origin/main; git checkout -q -b fix/MA-1-other
eq "no copy of the remote's base, and the local one has it all: not documentation" "quick missing " "$(state)"
cp_ record HEAD >/dev/null; edit a.txt again; git checkout -q main; git merge -q --no-edit fix/MA-1-other; git checkout -q fix/MA-1-other
eq "compared there, code it takes later is not taken as compared" "quick expired 0" "$(state)"
# Another remote took the branch, to try it: the PR does not go there.
git update-ref refs/remotes/origin/main "$B"; git remote add upstream "$SB/nowhere2.git"
git update-ref refs/remotes/upstream/main "$(sha)"; edit README.md text
eq "another remote's base has the branch: origin's counts" "quick expired 1" "$(state)"
# A fork: origin's base is far behind, and the config names the one that counts.
echo '{"base_branch":"upstream/main"}' > .claude/workflow/config.json
git checkout -q main; edit new.txt theirs; git update-ref refs/remotes/upstream/main "$(sha)"
git checkout -q -b docs/MA-1-text; edit README.md text; eq "a fork: only the ticket's own commits say what it is" "docs  " "$(state)"
git checkout -q -b fix/MA-1-fork "$B"; edit b.txt mine; cp_ record HEAD >/dev/null; git merge -q --no-edit main
eq "and merging the updated base expires nothing" "quick current " "$(state)"
}

t_validity() {
echo "═══ until when it holds ═══"
new_repo valid; A="$(sha)"
cp_ record HEAD >/dev/null
eq "recorded: current" "current" "$(st spec_state)"
echo more >> "$T/quick.md"; eq "the spec edited: current" "current" "$(st spec_state)"
edit README.md text; eq "a documentation commit: current" "current" "$(st spec_state)"
git checkout -q main; seq 1 9 > new.txt; commit base2; git checkout -q feat/MA-1-x
git merge -q --no-edit main; eq "the base merged in: current" "current" "$(st spec_state)"
git reset -q --hard HEAD~1; git rebase -q main; eq "a rebase: current" "current" "$(st spec_state)"
edit test/a.test.js t; OUT="$(cp_ status)"
eq "a commit of tests: expired" "expired" "$(get spec_state "$OUT")"
edit a.txt two; edit README.md again
OUT="$(cp_ status)"
eq "after a rebase, only commits with code or tests count" "2" "$(get spec_commits "$OUT")"
eq "and the compared state is found" "$(sha HEAD~4)" "$(get spec_from "$OUT")"
cp_ record HEAD >/dev/null; B="$(sha)"; edit a.txt three
git checkout -q main; edit new.txt base3; git checkout -q feat/MA-1-x; git merge -q --no-edit main
OUT="$(cp_ status)"
eq "commits a merge brings from the base do not count" "1" "$(get spec_commits "$OUT")"
eq "the point is the commit compared" "$B" "$(get spec_from "$OUT")"
git revert --no-edit HEAD~1 >/dev/null; eq "a commit and its revert: current" "current" "$(st spec_state)"
cp_ record HEAD >/dev/null
sed -i.bak 's/^60$/sixty/' a.txt; rm a.txt.bak; git stash -q
git checkout -q main; sed -i.bak 's/^58$/fifty-eight/' a.txt; rm a.txt.bak; commit near; git checkout -q feat/MA-1-x; git stash drop -q
git merge -q --no-edit main
OUT="$(cp_ status)"
eq "the base changed next to our lines: expired" "expired" "$(get spec_state "$OUT")"
eq "with no commit of ours after it" "0" "$(get spec_commits "$OUT")"
cp_ record HEAD >/dev/null; P="$(sha HEAD~1)"; echo z >> a.txt; git commit -qa --amend -m amended
OUT="$(cp_ status)"
eq "an amend: the compared state is not in the history" "expired  " "$(get spec_state "$OUT") $(get spec_from "$OUT") $(get spec_commits "$OUT")"
cp_ record HEAD >/dev/null
eq "a head behind the commit compared: no number either" "expired  " "$(OUT="$(cp_ status --branch feat/MA-1-x --commit "$P")"; echo "$(get spec_state "$OUT") $(get spec_from "$OUT") $(get spec_commits "$OUT")")"
edit a.txt x; cp_ record HEAD~1 >/dev/null
eq "a commit made while comparing is not taken as compared" "expired 1" "$(st spec_state) $(st spec_commits)"
# A side branch whose commits undo each other leaves no trace in the simplified history.
undone() {  # <side branch>
  git checkout -q -b "$1"; edit other.txt "$1"; git revert --no-edit HEAD >/dev/null
  git checkout -q feat/MA-1-x; edit a.txt "$1"; git merge -q --no-edit --no-ff "$1"
}
cp_ record HEAD >/dev/null; edit a.txt one; undone side1
eq "commits undone inside a merged side branch count" "4" "$(st spec_commits)"
edit a.txt zero; cp_ record HEAD >/dev/null; R="$(sha)"; git commit -q --amend -m rewritten; edit a.txt one; undone side2
eq "also after a rewrite" "4" "$(st spec_commits)"
eq "with the compared state found" "$(git rev-parse HEAD^1~2)" "$(st spec_from)"
[ "$(st spec_from)" != "$R" ] && ok "under its new commit" || bad "under its new commit" "not $R" "$R"
}

t_scan() {
echo "═══ how far back the compared state is looked for ═══"
new_repo scan; cp_ record HEAD >/dev/null; git commit -q --amend -m rewritten; R="$(sha)"
for i in $(seq 19); do echo "$i" >> a.txt; git commit -qam "$i"; done
OUT="$(cp_ status)"
eq "19 commits after it in a rewritten branch: found" "19 $R" "$(get spec_commits "$OUT") $(get spec_from "$OUT")"
edit a.txt 20; OUT="$(cp_ status)"
eq "20: not looked for, and it asks with no number" "expired  " "$(get spec_state "$OUT") $(get spec_commits "$OUT") $(get spec_from "$OUT")"
}

t_record() {
echo "═══ record and decide ═══"
new_repo rec; L="$T/spec-checks.jsonl"
cp_ record HEAD --missing "option x" --added "a flag" --rewritten "symlink" >/dev/null
OUT="$(cp_ status)"
eq "the open ones, without the rewritten" $'missing: option x\nadded: a flag' "$(get spec_open "$OUT")"
eq "the rewritten one is in the record" "rewritten" "$(jq -r '.diffs[2].type' "$L")"
cp_ decide "missing: option x" "done" "did it"; eq "completed with no new comparison: refused" "3" "$?"
eq "and it stays open" "2" "$(get spec_open "$(cp_ status)" | wc -l | tr -d ' ')"
edit a.txt "option x"; cp_ decide "missing: option x" "done" "did it"; eq "committed but not compared: refused" "3" "$?"
cp_ record HEAD --added "a flag" >/dev/null
cp_ decide "missing: option x" "done" "did it" >/dev/null; eq "compared without it: decided" "added: a flag" "$(st spec_open)"
cp_ decide "added: a flag" accepted "  "; eq "a reason is required" "1" "$?"
cp_ decide "added: a flag" maybe x; eq "a decision is one of four" "1" "$?"
has "an unknown one lists the open ones" "added: a flag" "$(bash "$C" decide "missing: other" accepted y 2>&1 >/dev/null)"
cp_ decide "ADDED:  a  FLAG" accepted "the user wants it" >/dev/null; eq "named in other case and spaces" "" "$(st spec_open)"
ODD=$'it\'s "x"; a: b \\ $(id) %s\nspec_state=current\ncycle=closed'
cp_ record HEAD --missing "$ODD" >/dev/null; OUT="$(cp_ status)"
eq "a newline forges no line" "1 0" "$(grep -c '^spec_open=' <<< "$OUT") $(grep -c '^cycle=' <<< "$OUT")"
cp_ decide "$(get spec_open "$OUT")" withdrawn "not a difference" >/dev/null; eq "named as printed, it is decided" "" "$(st spec_open)"
LONG="$(printf 'x%.0s' $(seq 1 400))"
cp_ record HEAD --missing "$LONG" >/dev/null; eq "a long summary is cut" "309" "$(st spec_open | tr -d '\n' | wc -c | tr -d ' ')"
cp_ decide "missing: $LONG" backlog "WF-60" >/dev/null; eq "and still decided by its whole text" "" "$(st spec_open)"
jq -cn --arg s $'a\ncycle=closed' '{kind:"compare",repo:"rec",branch:"feat/MA-1-x",commit:"c",code:"x",diffs:[{type:"missing",summary:$s}]}' >> "$L"
eq "nor does a line written by hand" "0" "$(cp_ status | grep -c '^cycle=')"
eq "a dirty tree is said" "1" "$(echo d >> other.txt; bash "$C" record HEAD 2>&1 >/dev/null | grep -c uncommitted)"
git checkout -q other.txt; echo d >> README.md
eq "but not for documentation" "0" "$(bash "$C" record HEAD 2>&1 >/dev/null | grep -c uncommitted)"
git checkout -q README.md

echo "═══ a decision can be corrected ═══"
git checkout -q -b fix/MA-1-again; a="missing: a"
cp_ record HEAD --missing a --missing b >/dev/null; cp_ decide "$a" accepted "meant for b" >/dev/null
cp_ decide "$a" backlog "WF-61"; eq "decided again" "0 backlog" "$? $(tail -n 1 "$L" | jq -r .decision)"
cp_ decide "$a" "done" "it is there"; eq "but not completed while the comparison names it" "3" "$?"
has "the error names the decided ones too" "missing: a (backlog)" "$(bash "$C" decide "missing: other" accepted y 2>&1 >/dev/null)"
cp_ decide "$a" withdrawn "the wrong line" >/dev/null; cp_ record HEAD --missing a >/dev/null
eq "withdrawn and named again: open" $'missing: a\nmissing: b' "$(st spec_open)"
}

t_failures() {
echo "═══ failures ═══"
new_repo fail; L="$T/spec-checks.jsonl"
cp_ record; eq "record needs a commit" "1" "$?"
cp_ record HEAD --missing " "; eq "and a summary" "1" "$?"
cp_ record HEAD --other x; eq "an unknown option is refused" "1" "$?"
git checkout -q -b side main; edit s.txt s; S="$(sha)"; git checkout -q feat/MA-1-x
cp_ record "$S"; eq "a commit outside HEAD's history is refused" "1" "$?"
git checkout -q main; WF_TICKET=MA-1 cp_ record HEAD; eq "the base branch is refused" "4" "$?"
git checkout -q -b chore/none; echo '{"activeTicket":"MA-1"}' > .claude/workflow/state.json
edit n.txt n; cp_ record HEAD; eq "a ticket guessed from the pointer is refused" "4" "$?"
git checkout -q --detach feat/MA-1-x; WF_TICKET=MA-1 cp_ record HEAD; eq "a detached HEAD is refused" "4" "$?"
git checkout -q feat/MA-1-x; mv "$T/quick.md" "$T/q"; cp_ record HEAD; eq "nothing to compare with" "3" "$?"; mv "$T/q" "$T/quick.md"
[ -e "$L" ] && bad "a refusal records nothing" "no file" "$(cat "$L")" || ok "a refusal records nothing"
chmod a-w "$T"; cp_ record HEAD; eq "an unwritable folder: 1" "1" "$?"; chmod u+w "$T"
cp_ record HEAD >/dev/null; chmod a-r "$L"
cp_ status; eq "an unreadable record: 1" "1" "$?"
cp_ decide "missing: x" accepted y; eq "nor can it be decided on" "1" "$?"
chmod u+r "$L"; cp_ record HEAD --missing x >/dev/null; chmod a-w "$L"
cp_ decide "missing: x" accepted y; eq "a decision that cannot be written: 1" "1" "$?"
eq "and the difference stays open" "missing: x" "$(st spec_open)"; chmod u+w "$L"
edit a.txt later; mkdir -p "$SB/bin"
for d in --name-only --no-ext-diff; do   # what the branch changes, and the id of its content
  printf '#!/bin/bash\ncase " $* " in *" diff %s "*) exit 128 ;; esac\nexec "%s" "$@"\n' "$d" "$(command -v git)" > "$SB/bin/git"; chmod +x "$SB/bin/git"
  OUT="$(PATH="$SB/bin:$PATH" cp_ status)"; eq "git diff $d failing is an error, never documentation nor a state" "1 " "$? $OUT"
  PATH="$SB/bin:$PATH" cp_ record HEAD; eq "and nothing is recorded with it" "1 2" "$? $(grep -c compare "$L")"
done
echo '{broken' > "$L"; eq "only broken lines: never compared" "missing" "$(st spec_state)"
cp_ nothing; eq "an unknown subcommand" "1" "$?"
}

SECTIONS="validity record failures kinds base scan rules"

# One section, in a directory of its own.
if [ "${1:-}" = "--one" ]; then
  SB="$(mktemp -d)"; SB="$(cd "$SB" && pwd -P)"
  export HOME="$SB/home"; mkdir -p "$HOME"
  "t_$2"
  cd /; chmod -R u+rw "$SB"; rm -rf "$SB"
  echo "@ $PASS $FAIL"
  exit 0
fi

[ $# -gt 0 ] && SECTIONS="$*"
LOGS="$(mktemp -d)"
# shellcheck disable=SC2086
printf '%s\n' $SECTIONS | xargs -P "${WF_MAX_WORKERS:-2}" -I{} \
  sh -c '"$1" "$2" --one "$3" > "$4/$3" 2>&1' _ "$BASH" "$REPO/tests/test-compare.sh" {} "$LOGS"
for s in $SECTIONS; do
  grep -v '^@ ' "$LOGS/$s"
  # A section that died reports no totals: that is a failure, not a silence.
  if n="$(grep '^@ ' "$LOGS/$s")"; then
    read -r _ p f <<< "$n"; PASS=$((PASS + p)); FAIL=$((FAIL + f))
  else bad "section $s finished" "totals" "none"; fi
done
rm -rf "$LOGS"
echo "═══════════════════════════"
echo "  ✅ $PASS   ❌ $FAIL"
[ "$FAIL" -eq 0 ]
