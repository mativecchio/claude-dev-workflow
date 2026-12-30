#!/bin/bash
#
# Validates wf-review.sh: its rules on their own, then the whole cycle against
# temporary git repositories. It touches no real project.
#
# Usage:  ./tests/test-review.sh [section]...
#
# The sections share nothing and run WF_MAX_WORKERS at a time (2 by default).

REPO="$(cd "$(dirname "$0")/.." && pwd)"
R="$REPO/scripts/wf-review.sh"
unset WF_TICKET WF_TICKET_PATTERN
PASS=0; FAIL=0
ok()  { echo "  ✅ $1"; PASS=$((PASS+1)); }
bad() { echo "  ❌ $1 — got: '$3', expected: '$2'"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
has() { if printf '%s' "$3" | grep -qF -- "$2"; then ok "$1"; else bad "$1" "contains $2" "$3"; fi; }
rv()  { bash "$R" "$@" 2>/dev/null; }
get() { printf '%s\n' "$2" | sed -n "s/^$1=//p"; }
state() { get state "$(rv next)"; }
rounds() { get rounds "$(rv status)"; }
sha() { git rev-parse "${1:-HEAD}"; }
commit() { git add -A . && git commit -qm "$1"; }          # everything changed so far
edit()   { echo "$2" >> "$1"; commit "${3:-$2}"; }          # <file> <line> [message]
round()  { rv round "$(get to "$(rv next)")" "$@" >/dev/null; }
WR_EMPTY=4b825dc642cb6eb9a060e54bf8d69288fbee4904

# A repo on ticket MA-1's branch with one commit of its own.
new_repo() {
  D="$SB/$1"; git init -q -b main "$D"; cd "$D" || exit 1
  git config user.email t@t.t; git config user.name t
  echo '.claude/' > .gitignore; seq 1 40 > a.txt; echo base > other.txt; commit base
  git checkout -q -b feat/MA-1-x
  mkdir -p .claude/workflow; echo '{"base_branch":"main"}' > .claude/workflow/config.json
  edit a.txt feature
}

t_rules() {
echo "═══ rules ═══"
OUT="$(bash -c '. "$1"
  while read -r r i m n p s; do
    [ "$(wr_decide "$r" "$i" "$m" "$n" "$p")" = "${s/_/ }" ] || echo "$r $i $m $n $p: $(wr_decide "$r" "$i" "$m" "$n" "$p"), not $s"
  done' _ "$R" <<'ROWS'
0 0 0 0 0 fix_findings
0 2 0 0 0 fix_findings
0 0 0 1 0 review_unreviewed
1 0 0 0 0 end_empty
1 0 2 0 0 fix_findings
1 1 0 0 0 fix_findings
1 0 0 1 0 review_unreviewed
1 1 0 1 0 review_unreviewed
2 0 0 0 0 end_clean
2 0 3 1 0 end_clean
2 1 0 0 0 fix_findings
2 1 0 1 0 review_unreviewed
3 0 0 1 0 end_clean
3 1 0 0 0 fix_findings
3 1 0 1 0 review_unreviewed
4 1 0 0 0 stop_round-limit
4 1 0 1 0 stop_round-limit
4 0 1 0 0 end_clean
5 1 0 1 0 stop_round-limit
0 0 0 1 1 stop_same-race
2 0 0 0 1 stop_same-race
4 1 0 0 1 stop_same-race
ROWS
)"
eq "wr_decide: every row" "" "$OUT"
}

t_cycle() {
echo "═══ the cycle ═══"
new_repo cycle
OUT="$(rv next)"; RC=$?
eq "no record: none" "none" "$(get state "$OUT")"
eq "no record: exit 0" "0" "$RC"
eq "reading creates no ticket folder" "no" "$([ -d .claude/workflow/MA-1 ] && echo yes || echo no)"
rv round HEAD >/dev/null; eq "round with no cycle: exit 3" "3" "$?"
rv close done >/dev/null;  eq "close with no cycle: exit 3" "3" "$?"
rv start nonsense >/dev/null; eq "an unknown source: exit 1" "1" "$?"
C0="$(sha)"
OUT="$(rv start validate --important "a.txt:41 off by one" --minor "a.txt:1 naming")"
eq "straight after start: fix, not end" "fix" "$(get state "$OUT")"
has "a cut session sees what to fix" "finding=important: a.txt:41 off by one" "$(rv next)"
eq "a start commit is not shown as reviewed" "" "$(get reviewed "$(rv status)")"
edit a.txt fix1; C1="$(sha)"
OUT="$(rv next)"
eq "a fix committed: review"    "review"     "$(get state "$OUT")"
eq "only the increment"         "$C0..$C1"   "$(get range "$OUT")"
edit a.txt mine; C2="$(sha)"     # the user commits while the review of C1 runs
OUT="$(rv round "$C1" --important "a.txt:42 wrong")"
eq "a commit made during the review goes to the next range" "$C1..$C2" "$(get range "$OUT")"
round --minor "b.txt:2 wording"; eq "two rounds, clean: end" "end" "$(state)"
OUT="$(rv next)"
has "the end lists every minor finding of the cycle" "minor=a.txt:1 naming" "$OUT"
has "the last round's too" "minor=b.txt:2 wording" "$OUT"
edit a.txt trivial
eq "a trivial fix after the last round adds none" "end" "$(state)"
OUT="$(rv close done --left "minor: a.txt:1 naming")"
eq "and is counted as unreviewed" "1" "$(get unreviewed "$OUT")"
has "what is left is on record" "left=minor: a.txt:1 naming" "$OUT"
eq "closed" "closed" "$(state)"
rv start user >/dev/null; edit a.txt again
eq "a commit made between two cycles is in the next range" "$C2..$(sha)" "$(get range "$(rv next)")"
eq "a new cycle counts from zero" "0" "$(rounds)"

}

t_ends() {
echo "═══ how it ends ═══"
new_repo limits
rv start code-review >/dev/null
for i in 1 2 3 4; do edit a.txt "fix$i"; [ "$(state)" = review ] || bad "round $i starts" review "$(state)"; round --important "still wrong"; done
eq "four rounds, still important: stop" "stop round-limit" "$(get state "$(rv next)") $(get reason "$(rv next)")"
has "and shows what is left" "finding=important: still wrong" "$(rv next)"
rv close round-limit >/dev/null
OUT="$(rv status)"
eq "a close with no --left keeps the open important finding" "1" "$(get important "$OUT")"
has "and lists it as left" "left=important: still wrong" "$OUT"
rv start user --important "a.txt:2 Race on write" >/dev/null; edit a.txt f5; round --important "a.txt:2 race  on write"
rv close round-limit --left "important: a.txt:2 race on write" >/dev/null
eq "named again in --left, in other case and spacing, it counts once" "1" "$(get important "$(rv status)")"
rv start code-review --important "a.txt:9 not a bug after all" >/dev/null
rv close done >/dev/null
eq "close done keeps an important finding it does not name" "1" "$(get important "$(rv status)")"
rv start code-review --important "a.txt:9 not a bug after all" >/dev/null
rv close done --left "minor: a.txt:9 not a bug after all (not a bug: the value is checked above)" >/dev/null
eq "and drops one it names as minor, with the reason" "0" "$(get important "$(rv status)")"
rv start code-review --important "a.txt:9 off by one" >/dev/null
rv close done --left "minor: a.txt:9 off by one in the other loop too" >/dev/null
eq "a --left that only starts with its summary does not name it" "1" "$(get important "$(rv status)")"
eq "no range to review at a stop" "" "$(get range "$(rv next)")"

new_repo clean
rv start code-review --important "a real bug" >/dev/null
rv round "$(sha)" >/dev/null
eq "a round on the start commit is not a round" "fix 0" "$(state) $(rounds)"
has "and keeps its findings" "finding=important: a real bug" "$(rv next)"
eq "no range to review while fixing" "" "$(get to "$(rv next)")"
edit a.txt fix; round
eq "a first round with nothing to fix ends it" "end" "$(state)"
new_repo minors
rv start code-review >/dev/null; edit a.txt fix; round --minor "naming"
eq "minor findings of round 1: fix"            "fix"    "$(state)"
edit a.txt naming; eq "then reviewed"          "review" "$(state)"
rv close done >/dev/null; eq "declining everything has an exit" "closed" "$(state)"
rv start user >/dev/null; edit a.txt x; round --inline
eq "an inline round is told apart" "1" "$(get inline "$(rv status)")"
}

t_nothing_new() {
echo "═══ nothing new to review ═══"
new_repo loops
rv start code-review --important x >/dev/null; edit a.txt fix; round --important y
git checkout -q main; edit other.txt "from main"; git checkout -q -
git merge -q --no-edit main
eq "a clean merge of the base is not a review" "fix" "$(state)"
git commit -q --allow-empty -m empty
eq "nor an empty commit" "fix" "$(state)"
edit a.txt oops; git revert --no-edit HEAD >/dev/null
eq "nor a fix and its revert" "fix" "$(state)"
rv round "$(sha)" >/dev/null; eq "reviewing it again adds no round" "1" "$(rounds)"
new_repo back
rv start code-review >/dev/null; edit a.txt one; round --important a
edit a.txt two; round --important b
git revert --no-edit HEAD >/dev/null
eq "back to an older reviewed state: reviewed" "review" "$(state)"
round --important c; eq "and counted" "3" "$(rounds)"
}

t_second_start() {
echo "═══ a second start ═══"
new_repo second
rv start validate --important a >/dev/null; edit a.txt fix1; round --important b; edit a.txt fix2
OUT="$(rv start mr-review --important c --race "Install lock")"
eq "hides no unreviewed commit" "review" "$(get state "$OUT")"
eq "keeps the rounds"           "1"      "$(get rounds "$OUT")"
eq "adds its races"             "install lock" "$(get known_races "$OUT")"
eq "the same start twice is not a repeated race" "review" "$(get state "$(rv start mr-review --race "Install lock")")"
new_repo names
OUT="$(rv start code-review --race "lock" --race " LOCK " --race "$(printf 'the\nqueue')")"
eq "one race named twice in a line is not repeated" "fix" "$(get state "$OUT")"
eq "a newline in a name keeps next readable" "lock, the queue" "$(get known_races "$OUT")"
new_repo names2
rv start code-review >/dev/null; edit a.txt fix
eq "nor in a round" "fix" "$(get state "$(rv round "$(sha)" --important y --race lock --race Lock)")"
}

t_same_race() {
echo "═══ the same race ═══"
new_repo race
rv start code-review --race "Install lock" >/dev/null; edit a.txt fix
T="$(sha)"
OUT="$(rv round "$T" --important "lock again" --race " install LOCK ")"
eq "a second fix of a race: stop" "stop same-race" "$(get state "$OUT") $(get reason "$OUT")"
rv start validate --minor z >/dev/null; eq "a later start does not cancel it" "stop" "$(state)"
rv close same-race >/dev/null
eq "a redesign under a new name goes on" "fix" "$(get state "$(rv start user)")"
rv close done >/dev/null; edit a.txt more
eq "remembered across cycles" "stop" "$(get state "$(rv start validate --race "install lock")")"
new_repo race2
rv start code-review >/dev/null; edit a.txt fix; T="$(sha)"
rv round "$T" --important l --race lock >/dev/null; rv round "$T" --important l --race lock >/dev/null
eq "a duplicate round is not a repeated race" "fix 1" "$(state) $(rounds)"
}

t_rewritten() {
echo "═══ rewritten history ═══"
new_repo rebase
rv start code-review >/dev/null; edit a.txt fix; round --important x; OLD="$(sha)"
git checkout -q main; edit other.txt "from main"; git checkout -q -
git rebase -q main >/dev/null 2>&1
eq "a rebase: found by content" "equivalent" "$(get basis "$(rv next)")"
eq "and not reviewed again"     "fix"        "$(state)"
eq "the hash did change"        "no"         "$([ "$OLD" = "$(sha)" ] && echo yes || echo no)"
edit a.txt fix2; REB="$(sha HEAD~1)"
eq "a new fix: only it is reviewed" "$REB..$(sha)" "$(get range "$(rv next)")"
git commit -q --amend -m "other words"
eq "an amended message is still one commit" "1" "$(get commits "$(rv next)")"
new_repo squash
rv start code-review >/dev/null; edit a.txt fix; round --important x
git reset -q --soft main; git commit -qm squashed
eq "a squash: found by content" "equivalent" "$(get basis "$(rv next)")"
new_repo reorder
rv start code-review >/dev/null; edit a.txt fix; round --important x
B="$(sha)"; git reset -q --hard HEAD~1; echo new > new.txt; commit unreviewed; git cherry-pick "$B" >/dev/null
eq "an unreviewed commit under the reviewed one: whole branch" "branch $(git merge-base main HEAD)" \
  "$(get basis "$(rv next)") $(get from "$(rv next)")"
eq "and it is reviewed" "review" "$(state)"
eq "and status shows nothing as reviewed" "" "$(get reviewed "$(rv status)")"
new_repo binary
printf 'a\0b' > b.bin; commit bin
rv start code-review >/dev/null; edit a.txt fix; round --important x
printf 'a\0c' > b.bin; git add -A; git commit -q --amend --no-edit
eq "a changed binary is not taken as reviewed" "branch" "$(get basis "$(rv next)")"
new_repo space
rv start code-review >/dev/null; edit a.txt fix; round --important x
sed 's/^fix$/  fix/' a.txt > t && cat t > a.txt && rm t; commit indent
eq "a whitespace-only change is reviewed" "review" "$(state)"
}

t_place() {
echo "═══ where it runs, and the record ═══"
new_repo place
rv start code-review >/dev/null; J="$PWD/.claude/workflow/MA-1/reviews.jsonl"
echo 'not json' >> "$J"; echo '5' >> "$J"; edit a.txt fix
eq "a broken line is skipped" "review" "$(state)"
T="$(sha)"; rv round "$T" >/dev/null & rv round "$T" >/dev/null & wait
eq "two sessions, one commit: one round" "1" "$(rounds)"
eq "and both lines landed whole" "3" "$(jq -cR 'fromjson? | objects' "$J" | wc -l | tr -d ' ')"
rv round deadbeef >/dev/null; eq "a commit that does not exist: exit 1" "1" "$?"
printf '%s\n' '{"kind":"round","repo":"place","branch":"feat/MA-1-x","commit":null,"content":"x"}' \
  '{"kind":"round","repo":"place","branch":"feat/MA-1-x","commit":"abc","content":"x","findings":"oops"}' >> "$J"
eq "a line of the wrong shape is no round" "1" "$(rounds)"
rv start user --important >/dev/null;         eq "an option with no value: exit 1" "1" "$?"
rv close done --left "severe: x" >/dev/null;  eq "a --left of another severity: exit 1" "1" "$?"
chmod 444 "$J"; edit a.txt ro
rv round "$(sha)" >/dev/null;                 eq "a record that cannot be written: exit 1" "1" "$?"
eq "and nothing counts as recorded" "1" "$(rounds)"
chmod 644 "$J"
if ! PATH=/usr/bin:/bin command -v jq >/dev/null 2>&1; then
  PATH=/usr/bin:/bin bash "$R" next >/dev/null 2>&1; eq "no jq: exit 1, never 'reviewed'" "1" "$?"
fi
git checkout -q -b fix/MA-1-other
eq "another branch of the ticket has its own cycle" "none" "$(state)"
git checkout -q main
WF_TICKET=MA-1 rv start user >/dev/null; eq "refused on the base branch: exit 4" "4" "$?"
git checkout -q --detach
WF_TICKET=MA-1 rv start user >/dev/null; eq "refused on a detached HEAD: exit 4" "4" "$?"
git checkout -q -b feat/no-key; echo '{"activeTicket":"MA-1"}' > .claude/workflow/state.json
rv start user >/dev/null; eq "refused for a guessed ticket: exit 4" "4" "$?"
WF_TICKET=MA-1 rv start user >/dev/null; edit a.txt nokey
eq "a start does not record the branch in the ticket's state" "" "$(jq -r '.branch // empty' .claude/workflow/MA-1/state.json)"
rv round "$(sha)" >/dev/null; eq "so its rounds need WF_TICKET: exit 4" "4" "$?"
rv close done >/dev/null;     eq "and its close: exit 4" "4" "$?"
eq "with WF_TICKET the cycle is found" "review" "$(get state "$(WF_TICKET=MA-1 rv next)")"
rm .claude/workflow/state.json; rv status >/dev/null; eq "no ticket: exit 2" "2" "$?"
git worktree add -q -b feat/MA-2-y "$SB/wt" main; cd "$SB/wt" || exit 1
edit a.txt wt; rv start user >/dev/null
eq "from a worktree, the main checkout holds the record" "yes" "$([ -s "$SB/place/.claude/workflow/MA-2/reviews.jsonl" ] && echo yes || echo no)"
if [ "$(id -u)" -ne 0 ]; then
  chmod 000 "$SB/place/.claude/workflow/MA-2/reviews.jsonl"
  rv next >/dev/null; eq "an unreadable record is an error, never 'reviewed'" "1" "$?"
fi
cd "$SB" || exit 1; rv next >/dev/null; eq "outside git: exit 2" "2" "$?"
}

t_failures() {
echo "═══ when git or the base fails ═══"
new_repo oldgit
mkdir -p "$SB/shim"
printf '#!/bin/sh\nfor a; do [ "$a" = --no-relative ] && { echo "unknown option" >&2; exit 129; }; done\nexec %s "$@"\n' \
  "$(command -v git)" > "$SB/shim/git"; chmod +x "$SB/shim/git"
# The whole cycle with that git: every line of the record is written with it.
OLDPATH="$PATH"; PATH="$SB/shim:$PATH"
rv start code-review --important x >/dev/null; edit a.txt fix; rv round "$(sha)" --important y >/dev/null
edit a.txt unreviewed
git checkout -q main; edit other.txt "from main"; git checkout -q -; git merge -q --no-edit main
eq "a git whose diff fails never makes a commit look reviewed" "review" "$(state)"
PATH="$OLDPATH"
new_repo nobase
echo '{"base_branch":"nope"}' > .claude/workflow/config.json
rv start code-review --important x >/dev/null; edit a.txt fix; round --important y
git commit -q --amend -m rewritten
OUT="$(rv next)"
eq "no base and a rewritten commit: the whole history, root included" "branch $WR_EMPTY" "$(get basis "$OUT") $(get from "$OUT")"
eq "counted from the root" "$(git rev-list --count HEAD)" "$(get commits "$OUT")"
new_repo tworepos
echo '{"base_branch":"main","specs_root":"'"$SB/specs"'"}' > .claude/workflow/config.json
rv start code-review >/dev/null; edit a.txt fix
ONE="$PWD"; new_repo tworepos2
echo '{"base_branch":"main","specs_root":"'"$SB/specs"'"}' > .claude/workflow/config.json
eq "another repo of the same ticket has its own cycle" "none" "$(state)"
cd "$ONE" || exit 1; eq "while the first keeps its own" "review" "$(state)"
}

t_branch() {
echo "═══ status of another branch ═══"
new_repo branch
rv start code-review --important "a.txt:1 x" >/dev/null; edit a.txt fix; round
HERE="$(rv status)"
git checkout -q main
THERE="$(rv status --branch feat/MA-1-x)"
eq "status --branch from another checkout reads the same record" "$HERE" "$THERE"
eq "it names the branch it read" "feat/MA-1-x" "$(get branch "$THERE")"
eq "and its tip" "$(sha feat/MA-1-x)" "$(get tip "$THERE")"
OLD="$(sha feat/MA-1-x~1)"
eq "--commit reads the record up to that commit" "$OLD" "$(get tip "$(rv status --branch feat/MA-1-x --commit "$OLD")")"
rv status --branch feat/MA-9-none; eq "a branch not in this clone exits 5" "5" "$?"
rv status --branch feat/MA-1-x --commit 0123456789abcdef0123456789abcdef01234567; eq "a commit not in this clone exits 5" "5" "$?"
git branch -q chore/nothing main
rv status --branch chore/nothing; eq "a branch that names no ticket exits 2" "2" "$?"
rv status --commit HEAD; eq "--commit without --branch is refused" "1" "$?"
rv status --branch 'bad..name'; eq "a bad branch name is refused" "1" "$?"
git remote add origin "$SB/nowhere.git"; git update-ref refs/remotes/origin/feat/MA-2-y "$(sha feat/MA-1-x)"
eq "a branch only on the remote is read from its tracking ref" "feat/MA-2-y" "$(get branch "$(rv status --branch feat/MA-2-y)")"
eq "and its ticket comes from that branch" "none" "$(get cycle "$(rv status --branch feat/MA-2-y)")"
git checkout -q feat/MA-1-x
eq "after_close is 0 on an open cycle" "0" "$(get after_close "$(rv status)")"
rv close done >/dev/null
eq "nothing after a close: after_close=0" "0" "$(get after_close "$(rv status)")"
ID1="$(get state_id "$(rv status)")"
edit a.txt later
OUT="$(rv status)"
eq "a commit after the close is counted in after_close" "1" "$(get after_close "$OUT")"
[ "$(get state_id "$OUT")" != "$ID1" ] && ok "and changes state_id" || bad "and changes state_id" "a new id" "$ID1"
echo text >> README.md; commit "only documentation"
eq "a documentation commit after the close does not count" "1" "$(get after_close "$(rv status)")"
echo text >> README.md; edit a.txt "both"
eq "one with code and documentation does" "2" "$(get after_close "$(rv status)")"
mkdir -p .claude/workflow/MA-1; echo n > .claude/workflow/MA-1/notes.txt; git add -f .claude/workflow/MA-1/notes.txt; commit "ticket folder"
eq "nor does one of a ticket's folder" "2" "$(get after_close "$(rv status)")"
echo '{"checks":{"test":"true"}}' > .claude/workflow/project.json; git add -f .claude/workflow/project.json; commit config
eq "the project's config does" "3" "$(get after_close "$(rv status)")"
git checkout -q -b side; edit other.txt s; git revert --no-edit HEAD >/dev/null
git checkout -q feat/MA-1-x; git merge -q --no-edit --no-ff side
eq "and so do commits undone inside a merged side branch" "5" "$(get after_close "$(rv status)")"
mkdir -p "$SB/bin"; printf '#!/bin/bash\ncase "$*" in "rev-list --count --full-history "*) exit 128 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$SB/bin/git"; chmod +x "$SB/bin/git"
eq "when git cannot tell which touch code, all of them count" "8" "$(get after_close "$(PATH="$SB/bin:$PATH" rv status)")"
git rm -rq --cached .claude; commit "untrack"
rv start user >/dev/null
eq "a cycle started again has no after_close" "0" "$(get after_close "$(rv status)")"
git checkout -q -b chore/no-key-cycle main; edit a.txt nk
WF_TICKET=MA-1 rv start user >/dev/null; git checkout -q main
rv status --branch chore/no-key-cycle >/dev/null; eq "a branch with no key that its ticket does not record names no ticket: exit 2" "2" "$?"
WF_TICKET=MA-1 bash "$REPO/scripts/wf-lib.sh" set-state branch '"chore/no-key-cycle"' >/dev/null
eq "once recorded with set-state branch, it is found" "open" "$(get cycle "$(rv status --branch chore/no-key-cycle)")"
git checkout -q chore/no-key-cycle; git commit -q --amend -m rebased; git checkout -q main
eq "a rewritten branch keeps its ticket" "open" "$(get cycle "$(rv status --branch chore/no-key-cycle)")"
}

t_accept() {
echo "═══ accept-merge ═══"
new_repo accept
rv start code-review >/dev/null
git checkout -q main
OUT="$(rv status --branch feat/MA-1-x)"; ID="$(get state_id "$OUT")"
eq "accept-merge records the yes for that state" "accepted=$ID" "$(rv accept-merge --branch feat/MA-1-x --state "$ID" --pr 12)"
eq "status lists it" "$ID" "$(get accepted "$(rv status --branch feat/MA-1-x)")"
eq "the accepted line does not change the state" "$ID" "$(get state_id "$(rv status --branch feat/MA-1-x)")"
[ -s "$D/.claude/workflow/MA-1/reviews.jsonl" ] && ok "written to the branch's ticket, from a checkout with none" || bad "written to the branch's ticket" "MA-1/reviews.jsonl" "missing"
rv accept-merge --branch feat/MA-1-x --state 123; eq "a stale state is refused with 6" "6" "$?"
rv accept-merge --state "$ID"; eq "accept-merge needs --branch" "1" "$?"
rv accept-merge --branch feat/MA-1-x; eq "and --state" "1" "$?"
git checkout -q feat/MA-1-x; edit a.txt more
OUT="$(rv status)"
[ "$(get state_id "$OUT")" != "$ID" ] && ok "a new commit leaves the yes behind" || bad "a new commit leaves the yes behind" "another id" "$ID"
}

t_spec() {
echo "═══ the comparison with the spec, in status ═══"
new_repo spec
CM="$REPO/scripts/wf-compare.sh"; T="$D/.claude/workflow/MA-1"; mkdir -p "$T"
cm() { bash "$CM" "$@" >/dev/null 2>&1; }
id() { get state_id "$(rv status)"; }
rv start code-review >/dev/null
eq "no spec" "none" "$(get spec "$(rv status)")"
touch "$T/plan.md"; I0="$(id)"
eq "a spec never compared" "full missing" "$(OUT="$(rv status)"; echo "$(get spec "$OUT") $(get spec_state "$OUT")")"
cm record HEAD; I1="$(id)"
cm record HEAD --missing "option x"; I2="$(id)"
rv accept-merge --branch feat/MA-1-x --state "$I1"; eq "a yes from before a new difference is refused" "6" "$?"
eq "a yes for this state is taken" "accepted=$I2" "$(rv accept-merge --branch feat/MA-1-x --state "$I2")"
cm decide "missing: option x" accepted "agreed"; I3="$(id)"
edit a.txt later; I4="$(id)"
eq "a comparison, a difference and an expiry change state_id" "4" "$(printf '%s\n' "$I0" "$I1" "$I2" "$I4" | sort -u | wc -l | tr -d ' ')"
eq "decided is compared with nothing open" "$I1" "$I3"
git checkout -q -b fix/MA-1-second main; edit b.txt second
OUT="$(rv status)"
eq "the ticket's other branch has its own cycle and comparison" "none missing" "$(get cycle "$OUT") $(get spec_state "$OUT")"
git checkout -q feat/MA-1-x
chmod a-r "$T/spec-checks.jsonl"; OUT="$(rv status)"; RC=$?
eq "an unreadable comparison: error, alone, and status goes on" "0 error  open" "$RC $(get spec "$OUT") $(get spec_state "$OUT") $(get cycle "$OUT")"
chmod u+r "$T/spec-checks.jsonl"
cp -R "$REPO/scripts" "$SB/old"; rm "$SB/old/wf-compare.sh"
OUT="$(bash "$SB/old/wf-review.sh" status 2>/dev/null)"
eq "so does a missing wf-compare.sh" "error open" "$(get spec "$OUT") $(get cycle "$OUT")"
}

SECTIONS="rules cycle ends nothing_new second_start same_race rewritten failures place branch accept spec"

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
  sh -c '"$1" "$2" --one "$3" > "$4/$3" 2>&1' _ "$BASH" "$REPO/tests/test-review.sh" {} "$LOGS"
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
