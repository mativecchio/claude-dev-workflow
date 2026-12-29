#!/bin/bash
#
# Validates the merge check: its rules (scripts/wf-merge-rules.sh) by table,
# then hooks/wf-merge-check.sh end to end against temporary git repositories
# with stub gh and glab. It touches no real project and no real PR.
#
# Usage:  ./tests/test-merge.sh [section]...
#
# The sections share nothing and run WF_MAX_WORKERS at a time (2 by default).

REPO="$(cd "$(dirname "$0")/.." && pwd)"
RULES="$REPO/scripts/wf-merge-rules.sh"
unset WF_TICKET WF_TICKET_PATTERN WF_MERGE_CHECK WF_MERGE_CHECK_TIMEOUT
PASS=0; FAIL=0
ok()  { echo "  ✅ $1"; PASS=$((PASS+1)); }
bad() { echo "  ❌ $1 — got: '$3', expected: '$2'"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
has() { if printf '%s' "$3" | grep -qF -- "$2"; then ok "$1"; else bad "$1" "contains $2" "$3"; fi; }

# Each table row: the input, a tab, the expected output with | for tabs and ; for newlines.
table() {
  local fn="$1" in want got
  while IFS=$'\t' read -r in want; do
    [ -n "$in" ] || continue
    in="$(printf '%b' "$in")"
    # wm_gaps reads its input on stdin; the others take it as their argument.
    if [ "$fn" = wm_gaps ]; then got="$(printf '%s\n' "$in" | bash -c '. "$1"; "$2"' _ "$RULES" "$fn" | tr '\t\n' '|;')"
    else got="$(bash -c '. "$1"; "$2" "$3"' _ "$RULES" "$fn" "$in" </dev/null | tr '\t\n' '|;')"; fi
    eq "$fn $(printf '%q' "$in")" "$want" "$got"
  done
}

t_calls() {
echo "═══ which commands merge ═══"
table wm_merge_calls <<'ROWS'
gh pr merge 12	gh||12|;
gh pr merge	gh|||;
gh pr merge --squash --delete-branch	gh|||;
gh pr merge feat/MA-1-x	gh||feat/MA-1-x|;
gh pr merge https://github.com/o/r/pull/7	gh||https://github.com/o/r/pull/7|;
gh pr merge -R o/r 12	gh||12|o/r;
gh pr merge 12 --repo=o/r	gh||12|o/r;
gh pr merge -Ro/r 12	gh||12|o/r;
gh pr merge -b "body; with gh pr merge 9" -t subj 12	gh||12|;
gh pr merge --auto 12	gh||12|;
/opt/homebrew/bin/gh pr merge 3	gh||3|;
glab mr merge 3 -R g/p	glab||3|g/p;
glab mr merge -m "msg" --squash	glab|||;
cd "/a b" && gh pr merge --squash	gh|/a b||;
cd /x; cd sub && gh pr merge 4	gh|/x/sub|4|;
cd ~/w && gh pr merge 4	gh|~/w|4|;
FOO=1 gh pr merge 1	gh||1|;
x; gh pr merge 1	gh||1|;
true && gh pr merge 1 || echo no	gh||1|;
(gh pr merge 1)	gh||1|;
gh pr merge 1 && gh pr merge 2	gh||1|;gh||2|;
gh pr merge 2>/dev/null	gh|||;
gh pr merge 5 2>&1 | tail	gh||5|;
cat <<EOF\ngh pr merge 1\nEOF\ngh pr merge 2	gh||2|;
cat <<-'X'\n\tgh pr merge 1\n\tX\necho done
x="$(gh pr merge 1)"; echo "$x"	gh||1|;
echo "$(gh pr merge 12)"	gh||12|;
echo `gh pr merge --squash`	gh|||;
x=$(cd /a && gh pr merge 3 | tail -1)	gh|?|3|;
gh pr merge "$(echo 12)"	gh||$(…)|;
echo "a (b) $(echo ")") c"; gh pr merge 9	gh||9|;
cat <<EOF\n$(gh pr merge 10)\nEOF	gh||10|;
echo $((1 << 2))\ngh pr merge 4	gh||4|;
GH_REPO=o/other gh pr merge 12	gh||12|o/other;
export GH_REPO=o/x; gh pr merge 5	gh||5|o/x;
sudo -u me gh pr merge 6	gh||6|;
timeout 60 gh pr merge 7	gh||7|;
nice -n 5 gh pr merge 8	gh||8|;
x=$((cd /a && gh pr merge 3) | tail -1)	gh|?|3|;
echo $(( (1+2) * 3 ))\ngh pr merge 11	gh||11|;
cat <<EOF > f\na \"b\nEOF\ngh pr merge 2	gh||2|;
cat <<EOF\nuse `x\nEOF\ngh pr merge 2	gh||2|;
cat <<EOF\n$(gh pr merge 10) and `gh pr merge 12`\nEOF	gh||10|;gh||12|;
sudo -n gh pr merge 6	gh||6|;
export GH_REPO=o/x FOO=1; gh pr merge 5	gh||5|o/x;
gh 'pr' merge 5	gh||5|;
cat <<EOF\n\$(gh pr merge 10)\nEOF
cat <<EOF\n$((cd /a && gh pr merge 3) | tail -1)\nEOF	gh|?|3|;
sudo --user me gh pr merge 6	gh||6|;
sudo -iu me gh pr merge 6	gh||6|;
sudo -uroot gh pr merge 6	gh||6|;
timeout --signal KILL 60 gh pr merge 7	gh||7|;
nice --adjustment 5 gh pr merge 8	gh||8|;
env -i gh pr merge 1	gh||1|;
env -u FOO X=1 gh pr merge 1	gh||1|;
command -p gh pr merge 1	gh||1|;
exec -a x gh pr merge 1	gh||1|;
time -p gh pr merge 1	gh||1|;
export GH_REPO=o/x; export GH_REPO=; gh pr merge 5	gh||5|;
gh pr 'mer'ge 5	gh||5|;
cat <<EOF\n$((1+2)) fine\nEOF
cat <<EOF\n$(( $(gh pr merge 4) + 1 ))\nEOF	gh||4|;
echo $(( $(gh pr merge 4) + 1 ))	gh||4|;
echo $(( `gh pr merge 5` + 1 ))	gh||5|;
cd /a && env -C /b gh pr merge	gh|/b||;
cd /a && env -C sub gh pr merge	gh|/a/sub||;
env --chdir=/c gh pr merge 1	gh|/c|1|;
sudo -D /d gh pr merge 1	gh|/d|1|;
sudo --chroot /x gh pr merge 1	gh||1|;
sudo --auth-type x gh pr merge 1	gh||1|;
env - gh pr merge 1	gh||1|;
cd /a && echo $(( $(gh pr merge 4) )) && cd sub	gh|?|4|;
echo $(( $(gh pr merge 4) )); cd /b	gh|?|4|;
echo $(( $(gh pr merge 4) )); export GH_REPO=o/x	gh||4|?;
env -C /b -C sub gh pr merge 1	gh|?|1|;
cd /a; x=$(cd /b); gh pr merge 1	gh|?|1|;
x=$(GH_REPO=o/y; gh pr merge 1); gh pr merge 2	gh||1|?;gh||2|?;
x=$(export GH_REPO=o/y; gh pr merge 1)	gh||1|?;
export GH_REPO=o/z; x=$(gh pr merge 1)	gh||1|?;
(cd /b); gh pr merge 1	gh|?|1|;
(cd /b && gh pr merge 2)	gh|?|2|;
cd /b | gh pr merge 1	gh|?|1|;
pushd /b; popd; gh pr merge 1	gh|?|1|;
cd /a && gh pr merge 2 | tail -1	gh|?|2|;
cd /a; (cd b; (cd c; gh pr merge 3))	gh|?|3|;
(cd /b; x=$(gh pr merge 1))	gh|?|1|;
cd "$(git rev-parse --show-toplevel | head -1)" && gh pr merge 1	gh|?|1|;
(cd /b | gh pr merge 1)	gh|?|1|;
x |& cd /b; gh pr merge 1	gh|?|1|;
{ cd /b; } | gh pr merge 1	gh|?|1|;
(case $x in a) cd /b;; esac); gh pr merge 1	gh|?|1|;
if [ -d /b ]; then cd /b; fi; gh pr merge 1	gh|?|1|;
x=$(date); cd /a && gh pr merge 1	gh|?|1|;
out=$(gh pr merge 12 --squash); echo "$out"	gh||12|;
cd /a && gh pr merge 3 --squash	gh|/a|3|;
cd /other & gh pr merge 1	gh|?|1|;
export GH_REPO=o/x & gh pr merge 1	gh||1|?;
cd /a && gh pr merge 1 &>/dev/null	gh|/a|1|;
cd /a && gh pr merge 1 2>&1	gh|/a|1|;
cd /x \&& gh pr merge 1	gh|?|1|;
cd /x\|& gh pr merge 1	gh|?|1|;
cd /x \\\\&& gh pr merge 1	gh|/x|1|;
caffeinate -i gh pr merge 12 --squash	gh|?|12|?;
doas /usr/bin/gh pr merge 3	gh|?|3|?;
stdbuf -oL glab mr merge 4	glab|?|4|;
echo gh pr merge 1 | bash	gh|?|1|?;
echo '$(gh pr merge 1)'
cat <<'EOF'\n$(gh pr merge 1)\nEOF
cat <<EOF\ngh pr merge 1\nEOF
git commit -m "x\ngh pr merge 1"
echo 'a\ngh pr merge 2'
gh pr view 12
gh pr merge --help
gh pr merge -h
gh pr merge --disable-auto 12
gh pr list
git merge main
echo "gh pr merge 1"
echo 'a; gh pr merge 1'
# gh pr merge 1
echo gh pr merge 1
printf '%s\\n' gh pr merge 3
nice -n 5 caffeinate gh pr merge 2	gh|?|2|?;
ROWS
}

t_kind() {
echo "═══ what the target names ═══"
table wm_target_kind <<'ROWS'
12	number;
https://github.com/o/r/pull/7	url|o/r;
https://github.com/o/r/pull/7/files	url|o/r;
https://gitlab.com/g/sub/p/-/merge_requests/3	url|g/sub/p;
https://example.com/somewhere	unknown;
feat/MA-1-x	branch;
$PR	unknown;
--x	unknown;
a..b	unknown;
ROWS
eq "wm_target_kind '' (no target)" "current" "$(bash -c '. "$1"; wm_target_kind ""' _ "$RULES")"
}

t_gaps() {
echo "═══ what the record lacks ═══"
table wm_gaps <<'ROWS'
cycle=none\nunreviewed=3	no review is recorded for this branch;
cycle=open\nrounds=0\nunreviewed=0\nimportant=0	its review cycle is still open (0 rounds recorded);
cycle=open\nrounds=1\nunreviewed=2\nimportant=0	its review cycle is still open (1 round recorded);2 commits are not reviewed;
cycle=open\nrounds=2\nunreviewed=1\nimportant=3	its review cycle is still open (2 rounds recorded);1 commit is not reviewed;3 important findings are still open;
cycle=closed\nunreviewed=4\nafter_close=0\nimportant=0\nleft=minor: x
cycle=closed\nunreviewed=4\nafter_close=1\nimportant=0	1 commit was made after the cycle closed and not reviewed;
cycle=closed\nafter_close=0\nimportant=1\nleft=important: a.sh:3 races\nleft=minor: b	the cycle closed leaving 1 important finding: a.sh:3 races;
cycle=closed\nafter_close=2\nimportant=2\nleft=important: a\nleft=important: b	2 commits were made after the cycle closed and not reviewed;the cycle closed leaving 2 important findings: a; b;
ROWS
OUT="$(printf 'one\ntwo\n' | bash -c '. "$1"; wm_reason "PR 12 (branch feat/x)"' _ "$RULES")"
has "the reason names the PR" "before merging PR 12 (branch feat/x)" "$OUT"
has "and lists each gap" $'- one\n- two' "$OUT"
}

# ── the hook, end to end ─────────────────────────────────────────────────────
HOOK="$REPO/hooks/wf-merge-check.sh"
RV="$REPO/scripts/wf-review.sh"
rv()  { bash "$RV" "$@" 2>/dev/null; }
get() { printf '%s\n' "$2" | sed -n "s/^$1=//p"; }
sha() { git rev-parse "${1:-HEAD}"; }
commit() { git add -A . && git commit -qm "$1"; }
edit()   { echo "$2" >> "$1"; commit "${3:-$2}"; }
EV() { cat "$HOME/.claude/workflow/events.jsonl" 2>/dev/null; }
events() { EV | jq -r "select(.event == \"$1\") | ${2:-.event}" 2>/dev/null; }

# The hook's answer to a Bash call: hk <event> <command> [permission_mode] [tool_use_id]
hk() {
  jq -cn --arg e "$1" --arg c "$2" --arg cwd "$PWD" --arg pm "${3:-default}" --arg id "${4:-tu-1}" \
    '{hook_event_name:$e, tool_name:"Bash", tool_input:{command:$c}, cwd:$cwd,
      session_id:"s-1", tool_use_id:$id, permission_mode:$pm}' | bash "$HOOK"
}
dec() { printf '%s' "$1" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null; }
why() { printf '%s' "$1" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null; }

# A repo on ticket MA-1's branch with one commit of its own, and stub gh/glab
# that answer from GH_STUB (ok|auth|slow|empty|notfound) and log their arguments.
new_repo() {
  D="$SB/$1"; git init -q -b main "$D"; cd "$D" || exit 1
  git config user.email t@t.t; git config user.name t
  git remote add origin "git@github.com:o/$1.git"
  echo '.claude/' > .gitignore; seq 1 40 > a.txt; commit base
  git checkout -q -b feat/MA-1-x
  mkdir -p .claude/workflow; echo '{"base_branch":"main"}' > .claude/workflow/config.json
  edit a.txt feature
  mkdir -p "$SB/bin"
  for t in gh glab; do
    cat > "$SB/bin/$t" <<'STUB'
#!/bin/bash
echo "$*" >> "$STUB_LOG"
case "${GH_STUB:-ok}" in
  ok)       if [ "$(basename "$0")" = gh ]; then printf '{"headRefName":"%s","headRefOid":"%s"}\n' "$GH_BRANCH" "$GH_SHA"
            else printf '{"source_branch":"%s","sha":"%s"}\n' "$GH_BRANCH" "$GH_SHA"; fi ;;
  auth)     echo "To get started with GitHub CLI, please run:  gh auth login" >&2; exit 4 ;;
  slow)     sleep 6 ;;
  empty)    echo '{}' ;;
  notfound) echo "GraphQL: Could not resolve to a PullRequest with the number of 99." >&2; exit 1 ;;
esac
STUB
    chmod +x "$SB/bin/$t"
  done
  export PATH="$SB/bin:$PATH" STUB_LOG="$SB/stub.log" GH_STUB=ok GH_BRANCH=feat/MA-1-x GH_SHA="$(sha)"
}

t_hook() {
echo "═══ the hook: when it asks ═══"
new_repo h
eq "a command with no merge passes" "" "$(hk PreToolUse 'git status')"
eq "gh pr view passes" "" "$(hk PreToolUse 'gh pr view 12')"
eq "a merge split by a line continuation still asks" "ask" "$(dec "$(hk PreToolUse $'gh pr \\\nmerge --squash')")"
eq "and one with a quoted subcommand" "ask" "$(dec "$(hk PreToolUse "gh 'pr' merge")")"
eq "and one with the word merge split by quotes" "ask" "$(dec "$(hk PreToolUse "gh pr 'mer'ge")")"
eq "or pr split by a backslash" "ask" "$(dec "$(hk PreToolUse 'gh p\r merge')")"
OUT="$(hk PreToolUse 'gh pr merge --squash')"
eq "no review recorded: asks" "ask" "$(dec "$OUT")"
has "and says so" "no review is recorded for this branch" "$(why "$OUT")"
has "naming the PR and its branch" "the PR of the current branch (branch feat/MA-1-x)" "$(why "$OUT")"
eq "a merge_ask is recorded" "ask" "$(events merge_ask .data.decision | tail -n 1)"
eq "with the ticket of the branch" "MA-1" "$(events merge_ask .ticket | tail -n 1)"
rv start code-review --important "a.txt:1 wrong" >/dev/null
OUT="$(hk PreToolUse 'gh pr merge')"
has "an open cycle asks" "its review cycle is still open" "$(why "$OUT")"
has "with its open important finding" "1 important finding is still open" "$(why "$OUT")"
edit a.txt fix
OUT="$(hk PreToolUse 'gh pr merge')"
has "a commit not reviewed asks" "1 commit is not reviewed" "$(why "$OUT")"
rv round "$(sha)" >/dev/null; rv close done >/dev/null
n="$(events merge_ask | wc -l)"
eq "a cleanly closed cycle passes" "" "$(hk PreToolUse 'gh pr merge')"
eq "and records no ask" "$n" "$(events merge_ask | wc -l)"
edit a.txt late
OUT="$(hk PreToolUse 'gh pr merge')"
has "a commit after the close asks" "1 commit was made after the cycle closed" "$(why "$OUT")"
rv start user >/dev/null; rv round "$(sha)" >/dev/null
rv close scope --left "important: b.sh:2 left for later" >/dev/null
OUT="$(hk PreToolUse 'gh pr merge')"
has "a close leaving an important finding asks" "the cycle closed leaving 1 important finding: b.sh:2 left for later" "$(why "$OUT")"
OUT="$(hk PreToolUse 'cd /tmp && echo "gh pr merge"')"
eq "a merge in a quoted string passes" "" "$OUT"
OUT="$(cd / && hk PreToolUse "cd $D && gh pr merge")"
eq "a merge after cd into the checkout asks" "ask" "$(dec "$OUT")"
eq "gh pr merge --auto asks too" "ask" "$(dec "$(hk PreToolUse 'gh pr merge --auto --squash')")"
OUT="$(hk PreToolUse 'gh pr merge 1 && gh pr merge 2')"
eq "two merges, one answer" "1" "$(printf '%s\n' "$OUT" | grep -c hookSpecificOutput)"

echo "═══ the hook: modes ═══"
n="$(EV | wc -l)"
eq "off: nothing" "" "$(WF_MERGE_CHECK=off hk PreToolUse 'gh pr merge')"
eq "off: no event" "$n" "$(EV | wc -l)"
eq "observe: no answer" "" "$(WF_MERGE_CHECK=observe hk PreToolUse 'gh pr merge' default tu-obs)"
eq "observe: the ask is recorded as observe" "observe" "$(events merge_ask .data.decision | tail -n 1)"
hk PostToolUse 'gh pr merge' default tu-obs >/dev/null
eq "observe: PostToolUse records no acceptance" "" "$(events merge_accepted)"
hk PreToolUse 'gh pr merge' default tu-dlg >/dev/null
eq "the hook exits 0 when it asks" "0" "$?"
hk PostToolUse 'gh pr merge' default tu-dlg
eq "PostToolUse after an ask records merge_accepted how=dialog" "dialog" "$(events merge_accepted .data.how)"
eq "for that call" "tu-dlg" "$(events merge_accepted .data.tool_use_id)"
hk PostToolUse 'gh pr merge' default tu-none
eq "a call it never asked about is not accepted" "1" "$(events merge_accepted | wc -l | tr -d ' ')"
eq "bypassPermissions still asks (the dialog appears there)" "ask" "$(dec "$(hk PreToolUse 'gh pr merge' bypassPermissions)")"

echo "═══ the hook: dontAsk, and the yes given in the chat ═══"
export GH_SHA="$(sha)"   # the PR's head is the branch's tip
OUT="$(hk PreToolUse 'gh pr merge 7' dontAsk tu-da)"
eq "dontAsk denies" "deny" "$(dec "$OUT")"
has "with what is missing" "the cycle closed leaving 1 important finding" "$(why "$OUT")"
has "and the command to record the user's yes" "wf-review.sh accept-merge --branch feat/MA-1-x --commit $(sha) --state " "$(why "$OUT")"
eq "the event says deny" "deny" "$(events merge_ask .data.decision | tail -n 1)"
eq "and the permission mode" "dontAsk" "$(events merge_ask .data.permission_mode | tail -n 1)"
ACC="$(why "$OUT" | grep -o 'wf-review.sh accept-merge.*' | sed "s#^#bash $RV #; s#bash $RV wf-review.sh #bash $RV #")"
eval "$ACC" >/dev/null 2>&1
OUT="$(hk PreToolUse 'gh pr merge 7' dontAsk tu-da2)"
eq "after the yes is recorded the merge passes" "" "$OUT"
eq "recording merge_accepted how=chat" "chat" "$(events merge_accepted .data.how | tail -n 1)"
eq "a yes recorded in the chat does not skip the dialog where there is one" "ask" "$(dec "$(hk PreToolUse 'gh pr merge 7')")"
edit a.txt after-yes; export GH_SHA="$(sha)"
eq "a new commit asks again" "deny" "$(dec "$(hk PreToolUse 'gh pr merge 7' dontAsk)")"
}

t_pr() {
echo "═══ the hook: which PR ═══"
new_repo p
git checkout -q main
OUT="$(hk PreToolUse 'gh pr merge 12')"
has "a PR number reads its head branch's record, not the checkout's" "PR 12 (branch feat/MA-1-x)" "$(why "$OUT")"
has "and asks for it" "no review is recorded for this branch" "$(why "$OUT")"
has "gh was asked about that PR" "pr view 12 --json headRefName,headRefOid" "$(cat "$STUB_LOG")"
git checkout -q feat/MA-1-x; rv start code-review >/dev/null; rv round "$(sha)" >/dev/null; rv close done >/dev/null
git checkout -q main
eq "a reviewed PR, merged from main, passes" "" "$(hk PreToolUse 'gh pr merge 12')"
eq "by branch name too" "" "$(hk PreToolUse 'gh pr merge feat/MA-1-x')"
eq "by URL too" "" "$(hk PreToolUse 'gh pr merge https://github.com/o/p/pull/12')"
eq "-R of this repo passes" "" "$(hk PreToolUse 'gh pr merge -R o/p 12')"
has "-R reaches gh" "-R o/p" "$(tail -n 1 "$STUB_LOG")"
has "-R of another repo asks" "it is a PR of o/other, whose review record is not in this checkout" "$(why "$(hk PreToolUse 'gh pr merge -R o/other 12')")"
has "a URL of another repo asks" "of o/other" "$(why "$(hk PreToolUse 'gh pr merge https://github.com/o/other/pull/3')")"
eq "glab: a reviewed MR passes" "" "$(hk PreToolUse 'glab mr merge 3')"
has "glab was asked as glab" "mr view 3 -F json" "$(tail -n 1 "$STUB_LOG")"
has "the current branch with nothing checked out asks" "no branch is checked out" "$(why "$(git checkout -q --detach && hk PreToolUse 'gh pr merge')")"
git checkout -q main
git branch -q chore/no-key main
has "a branch that names no ticket asks" "branch chore/no-key names no ticket" "$(why "$(GH_BRANCH=chore/no-key GH_SHA="$(sha main)" hk PreToolUse 'gh pr merge 5')")"
git branch -q "x';true;'" main
OUT="$(why "$(GH_BRANCH="x';true;'" GH_SHA="$(sha main)" hk PreToolUse 'gh pr merge 6')")"
has "it points to the guide that says how to record the branch" "guides/ticket-resolution.md" "$OUT"
eq "and prints no command holding the branch's name" "0" "$(printf '%s' "$OUT" | grep -c 'set-state')"
OUT="$(GH_BRANCH=chore/no-key GH_SHA="$(sha main)" hk PreToolUse 'glab mr merge 5')"
eq "glab: an MR missing something asks" "ask" "$(dec "$OUT")"
has "naming it as an MR" "before merging MR 5" "$(why "$OUT")"
OUT="$(hk PreToolUse 'gh pr merge feat/MA-1-x && gh pr merge chore/no-key')"
has "two merges, one missing something: it is named" "chore/no-key names no ticket" "$(why "$OUT")"
case "$(why "$OUT")" in *"feat/MA-1-x"*) bad "and the reviewed one is not" "no feat/MA-1-x" "$(why "$OUT")" ;; *) ok "and the reviewed one is not" ;; esac
has "a head not in this clone asks" "its head 1234567 is not in this clone" "$(why "$(GH_SHA=1234567890abcdef1234567890abcdef12345678 hk PreToolUse 'gh pr merge 5')")"
has "a branch not in this clone asks" "it cannot be told what was reviewed" "$(why "$(hk PreToolUse 'gh pr merge feat/MA-9-gone')")"
has "a merge whose directory cannot be told asks" "it is not known in which directory it runs" "$(why "$(hk PreToolUse 'env -C /x -C y gh pr merge 3')")"
has "and says how to have it checked" "Run the merge as a command of its own (cd <checkout> && gh pr merge <number>, or with -R)" "$(why "$(hk PreToolUse 'env -C /x -C y gh pr merge 3')")"
has "and one whose repository cannot be told" "it is not known which repository it merges in" "$(why "$(hk PreToolUse 'echo $(( $(gh pr merge 4) )); export GH_REPO=o/x')")"
has "a target that is no PR asks" "is not a PR number, URL or branch" "$(why "$(hk PreToolUse 'gh pr merge $PR')")"

echo "═══ the hook: when gh fails ═══"
has "gh not authenticated asks" "gh is not authenticated" "$(why "$(GH_STUB=auth hk PreToolUse 'gh pr merge 12')")"
has "glab not authenticated asks" "glab is not authenticated" "$(why "$(GH_STUB=auth hk PreToolUse 'glab mr merge 3')")"
OUT="$(GH_STUB=auth hk PreToolUse 'gh pr merge 12' dontAsk)"
eq "dontAsk with a PR it cannot resolve denies" "deny" "$(dec "$OUT")"
has "saying a yes cannot be recorded" "a yes cannot be recorded: the user merges it themselves" "$(why "$OUT")"
case "$(why "$OUT")" in *accept-merge*) bad "and offering no accept-merge" "no accept-merge" "$(why "$OUT")" ;; *) ok "and offering no accept-merge" ;; esac
has "a PR gh cannot find asks" "Could not resolve to a PullRequest" "$(why "$(GH_STUB=notfound hk PreToolUse 'gh pr merge 99')")"
has "an empty answer asks" "gh gave no head branch" "$(why "$(GH_STUB=empty hk PreToolUse 'gh pr merge 12')")"
s=$SECONDS; OUT="$(GH_STUB=slow WF_MERGE_CHECK_TIMEOUT=1 hk PreToolUse 'gh pr merge 12')"
has "gh not answering asks" "gh did not answer in 1 s" "$(why "$OUT")"
[ $((SECONDS - s)) -lt 5 ] && ok "without waiting for it" || bad "without waiting for it" "< 5 s" "$((SECONDS - s)) s"
# A PATH with every tool but gh and glab.
mkdir -p "$SB/nogh"
IFS=: read -ra dirs <<< "$PATH"
for d in "${dirs[@]}"; do
  [ "$d" = "$SB/bin" ] && continue
  for f in "$d"/*; do
    b="${f##*/}"; case "$b" in gh|glab) continue ;; esac
    [ -x "$f" ] && [ ! -e "$SB/nogh/$b" ] && ln -s "$f" "$SB/nogh/$b" 2>/dev/null
  done
done
has "gh not installed asks" "gh is not installed" "$(why "$(PATH="$SB/nogh" hk PreToolUse 'gh pr merge 12')")"
}

t_failopen() {
echo "═══ the hook: fail-open ═══"
new_repo f
rv start code-review >/dev/null
mkdir -p "$SB/nojq"; for t in cat grep bash; do ln -s "$(command -v $t)" "$SB/nojq/$t"; done
OUT="$(jq -cn --arg c 'gh pr merge' --arg cwd "$PWD" '{hook_event_name:"PreToolUse", tool_name:"Bash", tool_input:{command:$c}, cwd:$cwd}' > "$SB/in.json"
       PATH="$SB/nojq" bash "$HOOK" < "$SB/in.json")"
eq "without jq it passes, silent" "" "$OUT"
REC="$D/.claude/workflow/MA-1/reviews.jsonl"
chmod 000 "$REC"
OUT="$(hk PreToolUse 'gh pr merge')"
eq "an unreadable record passes" "" "$OUT"
has "and records merge_check_skipped with its cause" "wf-review.sh status exited" "$(events merge_check_skipped .data.cause)"
eq "with the ticket and the call" "MA-1 gh tu-1" "$(events merge_check_skipped '"\(.ticket) \(.data.tool) \(.data.tool_use_id)"' | tail -n 1)"
chmod 644 "$REC"
mkdir -p "$HOME/.claude/workflow"; chmod 500 "$HOME/.claude/workflow"
OUT="$(hk PreToolUse 'gh pr merge')"
eq "an unwritable events.jsonl still asks" "ask" "$(dec "$OUT")"
chmod 000 "$REC"
OUT="$(hk PreToolUse 'gh pr merge'; echo "rc=$?")"
eq "an unreadable record and an unwritable events.jsonl: it passes, silent" "rc=0" "$OUT"
chmod 644 "$REC"
chmod 700 "$HOME/.claude/workflow"
# A copy of the installed layout whose wf-review.sh misbehaves.
mkdir -p "$SB/inst"; cp -R "$REPO/hooks" "$REPO/scripts" "$SB/inst/"
printf '#!/bin/bash\ncase "$STUB_REVIEW" in slow) sleep 6 ;; other) echo "branch=feat/MA-7-other" ;; *) echo "branch=$3"; echo "something=else" ;; esac\n' > "$SB/inst/scripts/wf-review.sh"
SHOOK="$SB/inst/hooks/wf-merge-check.sh"
hs() { jq -cn --arg c "$1" --arg cwd "$PWD" '{hook_event_name:"PreToolUse", tool_name:"Bash", tool_input:{command:$c}, cwd:$cwd, tool_use_id:"tu-s", permission_mode:"default"}' | bash "$SHOOK"; }
eq "an unexpected status output passes" "" "$(STUB_REVIEW=garbage hs 'gh pr merge')"
eq "recording why" "unexpected status output" "$(events merge_check_skipped .data.cause | tail -n 1)"
has "a record of another branch (an older wf-review.sh) asks" "wf-review.sh may be older than this hook" "$(why "$(STUB_REVIEW=other hs 'gh pr merge')")"
eq "a status that does not answer passes" "" "$(STUB_REVIEW=slow WF_MERGE_CHECK_STATUS_TIMEOUT=1 hs 'gh pr merge')"
eq "recording why" "wf-review.sh status did not answer in 1 s" "$(events merge_check_skipped .data.cause | tail -n 1)"
mv "$SB/inst/scripts/wf-merge-rules.sh" "$SB/inst/rules.bak"
eq "without its rules it passes" "" "$(hs 'gh pr merge')"
eq "recording why" "wf-merge-rules.sh or wf-session.sh is missing" "$(events merge_check_skipped .data.cause | tail -n 1)"
mv "$SB/inst/rules.bak" "$SB/inst/scripts/wf-merge-rules.sh"
n="$(EV | wc -l)"
eq "a command that only mentions merge, in this worktree's path, passes" "" "$(hk PreToolUse "git log --grep=merge -- $D")"
eq "without an event" "$n" "$(EV | wc -l)"
OUT="$(hk PreToolUse 'gh pr merge' default x; echo "rc=$?")"
has "always exit 0" "rc=0" "$OUT"
printf '#!/bin/bash\n. "%s/scripts/wf-merge-rules.sh"\nwm_merge_calls() { printf "gh\\t\\t1\\t\\n"; return 1; }\n' "$REPO" > "$SB/inst/scripts/wf-merge-rules.sh.part"
cp "$SB/inst/scripts/wf-merge-rules.sh" "$SB/inst/rules.full"; mv "$SB/inst/scripts/wf-merge-rules.sh.part" "$SB/inst/scripts/wf-merge-rules.sh"
has "a command read in part still asks about the merges found" "it is not known what the rest of the command does" "$(why "$(hs 'gh pr merge 1')")"
mv "$SB/inst/rules.full" "$SB/inst/scripts/wf-merge-rules.sh"
( . "$REPO/scripts/wf-merge-rules.sh"; wm__words() { return 1; }; wm_merge_calls 'gh pr merge 1' >/dev/null ); r=$?
[ "$r" -ne 0 ] && ok "a parser failure is not taken for no merge" || bad "a parser failure is not taken for no merge" "non-zero" "$r"
eq "another tool passes" "" "$(printf '{"hook_event_name":"PreToolUse","tool_name":"Edit","tool_input":{"command":"gh pr merge"}}' | bash "$HOOK")"
}

SECTIONS="calls kind gaps hook pr failopen"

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
  sh -c '"$1" "$2" --one "$3" > "$4/$3" 2>&1' _ "$BASH" "$REPO/tests/test-merge.sh" {} "$LOGS"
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
