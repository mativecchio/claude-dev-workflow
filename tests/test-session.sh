#!/bin/bash
#
# Validates wf-session.sh and hooks/wf-session-guard.sh against temporary
# repositories and a temporary WF_HOME. It touches no real project or session.
#
# Usage:  ./tests/test-session.sh

REPO="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO/scripts/wf-session.sh"
H="$REPO/hooks/wf-session-guard.sh"
SB="$(mktemp -d)"; SB="$(cd "$SB" && pwd -P)"
export WF_HOME="$SB/wfhome" HOME="$SB/home"
mkdir -p "$WF_HOME" "$HOME"
unset CLAUDE_CODE_SESSION_ID WF_SESSION_ID WF_TICKET_PATTERN WF_SESSION_GUARD
PASS=0; FAIL=0
ok()  { echo "  ✅ $1"; PASS=$((PASS+1)); }
bad() { echo "  ❌ $1 — got: '$3', expected: '$2'"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
has() { if printf '%s' "$3" | grep -q -- "$2"; then ok "$1"; else bad "$1" "contains $2" "$3"; fi; }
hasnt() { if printf '%s' "$3" | grep -q -- "$2"; then bad "$1" "no $2" "$3"; else ok "$1"; fi; }

# A main clone and worktrees laid out as ~/x/.worktrees/<ticket>/<repo>.
git init -q -b develop "$SB/app"
git -C "$SB/app" -c user.email=t@t.t -c user.name=t commit -q --allow-empty -m base
git -C "$SB/app" worktree add -q -b ma-12-ma-15-cart "$SB/.worktrees/ma-12/app"
git -C "$SB/app" worktree add -q -b fix/ma-30-typo "$SB/.worktrees/plain"
git -C "$SB/app" worktree add -q -b ma-40-x "$SB/.worktrees/MA-40/app"
mkdir -p "$SB/.worktrees/ma-12/app/src/utf-8"

echo "═══ ticket ═══"
eq "from the worktree's folder, upper case" "MA-12" "$(bash "$S" ticket "$SB/.worktrees/ma-12/app")"
eq "parent, not the subtask in the branch"  "MA-12" "$(bash "$S" ticket "$SB/.worktrees/ma-12/app/src")"
eq "folders inside the repo are not read"   "MA-12" "$(bash "$S" ticket "$SB/.worktrees/ma-12/app/src/utf-8")"
eq "a file that does not exist yet"         "MA-12" "$(bash "$S" ticket "$SB/.worktrees/ma-12/app/src/new/file.ts")"
eq "from the branch when the path has none" "MA-30" "$(bash "$S" ticket "$SB/.worktrees/plain")"
eq "main clone on its default branch: none" ""      "$(bash "$S" ticket "$SB/app")"
eq "outside git: none"                      ""      "$(bash "$S" ticket "$SB")"
echo '{"ticket_pattern":"ZZ-[0-9]+"}' > "$WF_HOME/config.json"
eq "the global ticket_pattern applies"      ""      "$(bash "$S" ticket "$SB/.worktrees/ma-12/app")"
mkdir -p "$SB/app/.claude/workflow"; echo '{"ticket_pattern":"MA-[0-9]+"}' > "$SB/app/.claude/workflow/config.json"
eq "the project's pattern wins"             "MA-12" "$(bash "$S" ticket "$SB/.worktrees/ma-12/app")"
# The same key in project.json, and a branch copy that a ticket chose: the
# status line reads the main checkout's, as wf-lib.sh resolves the ticket.
mv "$SB/app/.claude/workflow/config.json" "$SB/app/.claude/workflow/config.json.off"
echo '{"ticket_pattern":"MA-[0-9]+"}' > "$SB/app/.claude/workflow/project.json"
eq "a ticket_pattern only in project.json applies" "MA-12" "$(bash "$S" ticket "$SB/.worktrees/ma-12/app")"
mkdir -p "$SB/.worktrees/ma-12/app/.claude/workflow" "$SB/app/.claude/workflow/MA-12"
echo '{"ticket_pattern":"ZZ-[0-9]+"}' > "$SB/.worktrees/ma-12/app/.claude/workflow/project.json"
echo '{"project_config":"branch"}' > "$SB/app/.claude/workflow/MA-12/state.json"
eq "a branch copy the ticket chose does not change it" "MA-12" "$(bash "$S" ticket "$SB/.worktrees/ma-12/app")"
rm -rf "$SB/.worktrees/ma-12/app/.claude" "$SB/app/.claude/workflow/MA-12" "$SB/app/.claude/workflow/project.json"
mv "$SB/app/.claude/workflow/config.json.off" "$SB/app/.claude/workflow/config.json"
rm -f "$WF_HOME/config.json"
# A repo of a workspace on a feature branch: the slice ticket.
git init -q -b develop "$SB/fe"
git -C "$SB/fe" -c user.email=t@t.t -c user.name=t commit -q --allow-empty -m base
git -C "$SB/fe" checkout -q -b 001-upload
eq "a feature branch outside a workspace: none" "" "$(bash "$S" ticket "$SB/fe")"
mkdir -p "$SB/fe/.claude/workflow"; echo '{"workspace":{"path":"..","key":"fe"}}' > "$SB/fe/.claude/workflow/config.json"
eq "in a workspace, the slice ticket"        "001-FE" "$(bash "$S" ticket "$SB/fe")"
git -C "$SB/fe" checkout -q -b 002-fix-oauth2-10
eq "the slice before a key in the branch name" "002-FE" "$(bash "$S" ticket "$SB/fe")"
git -C "$SB/fe" checkout -q 001-upload
# A key inside a longer word is no key: a UUID folder above the checkout.
git -C "$SB/app" worktree add -q -b 001-upload "$SB/622bb075-54e9-4947/app"
eq "no key from inside a UUID folder name"   ""      "$(bash "$S" ticket "$SB/622bb075-54e9-4947/app")"
git -C "$SB/app" worktree add -q -b 003-x "$SB/tmp-501/scratch/smoke"
eq "no key from a folder two levels above"   ""      "$(bash "$S" ticket "$SB/tmp-501/scratch/smoke")"
# A worktree reads the config committed to its own branch.
git -C "$SB/fe" worktree add -q -b 002-live "$SB/fe-wt" develop
eq "a worktree without its own config uses the main one" "002-FE" "$(bash "$S" ticket "$SB/fe-wt")"
mkdir -p "$SB/fe-wt/.claude/workflow"; echo '{"workspace":{"path":"..","key":"web"}}' > "$SB/fe-wt/.claude/workflow/config.json"
eq "a worktree with its own config uses it"  "002-WEB" "$(bash "$S" ticket "$SB/fe-wt")"
# QUICK tickets: the whole key, and a keyless branch through the state that records it.
git -C "$SB/app" worktree add -q -b fix/copy-fix "$SB/.worktrees/QUICK-20261207-copy-fix/app"
git -C "$SB/app" worktree add -q -b fix/other "$SB/.worktrees/quick-20261207-low-case/app"
eq "a QUICK folder gives the whole key"      "QUICK-20261207-COPY-FIX" "$(bash "$S" ticket "$SB/.worktrees/QUICK-20261207-copy-fix/app")"
eq "a lower-case QUICK folder too"           "QUICK-20261207-LOW-CASE" "$(bash "$S" ticket "$SB/.worktrees/quick-20261207-low-case/app")"
git -C "$SB/app" checkout -q -b feat/add-login
eq "a keyless branch no ticket records: none" "" "$(bash "$S" ticket "$SB/app")"
mkdir -p "$SB/app/.claude/workflow/QUICK-20261208-add-login" "$SB/app/.claude/workflow/MA-99"
echo 'broken{' > "$SB/app/.claude/workflow/MA-99/state.json"
echo '{"branch":"feat/add-login"}' > "$SB/app/.claude/workflow/QUICK-20261208-add-login/state.json"
eq "a keyless branch: the ticket whose state records it" "QUICK-20261208-ADD-LOGIN" "$(bash "$S" ticket "$SB/app")"
git -C "$SB/app" checkout -q -b QUICK-20261208-add-login-the-form
echo '{"branch":"QUICK-20261208-add-login-the-form"}' > "$SB/app/.claude/workflow/QUICK-20261208-add-login/state.json"
eq "a QUICK branch named <ticket>-<slug>: the ticket that records it" "QUICK-20261208-ADD-LOGIN" "$(bash "$S" ticket "$SB/app")"
git -C "$SB/app" checkout -q develop
rm -rf "$SB/app/.claude/workflow/QUICK-20261208-add-login" "$SB/app/.claude/workflow/MA-99"

echo "═══ bind / allow ═══"
export CLAUDE_CODE_SESSION_ID=s1
has "whoami before binding" "ticket: none" "$(bash "$S" whoami)"
bash "$S" bind ma-12 >/dev/null
eq "bind upper-cases" "MA-12" "$(jq -r .ticket "$WF_HOME/session-tickets/s1.json")"
bash "$S" allow ma-30 >/dev/null; bash "$S" allow MA-30 >/dev/null
eq "allow adds once" '["MA-30"]' "$(jq -c .also "$WF_HOME/session-tickets/s1.json")"
unset CLAUDE_CODE_SESSION_ID

echo "═══ waits ═══"
cd "$SB/.worktrees/ma-12/app" || exit 1
OUT="$(bash "$S" wait ma-40 "the endpoint merged" --session MA-12)"
has "wait queues for the checkout's ticket" "#1 queued: MA-12 waits on MA-40" "$OUT"
eq  "a ticket cannot wait on itself" "1" "$(bash "$S" wait MA-12 x >/dev/null 2>&1; echo $?)"
has "waiting lists it" "MA-12 waits on MA-40: the endpoint merged" "$(bash "$S" waiting MA-40)"
eq  "nothing waits on MA-12" "" "$(bash "$S" waiting MA-12)"
OUT="$(bash "$S" done 1 "merged in !7")"
has "done says whom to tell" 'SendMessage to "MA-12"' "$OUT"
eq  "done closes it" "" "$(bash "$S" waits)"
eq  "the note is kept" "merged in !7" "$(jq -r '.[0].note' "$WF_HOME/waits.json")"
cd "$SB" || exit 1

echo "═══ statusline ═══"
sl() { printf '{"session_id":"%s","workspace":{"current_dir":"%s"}%s}' "$1" "$2" "${3:-}" | bash "$S" statusline; }
has   "shows the ticket"            "MA-12"      "$(sl nobody "$SB/.worktrees/ma-12/app")"
has   "shows the repo and branch"   "app"        "$(sl nobody "$SB/.worktrees/ma-12/app")"
has   "no ticket in the main clone" "no ticket"  "$(sl nobody "$SB/app")"
has   "warns in another ticket's checkout" "this checkout is MA-40" "$(sl s1 "$SB/.worktrees/MA-40/app")"
has   "suggests the name"           "/rename MA-12" "$(sl s1 "$SB/.worktrees/ma-12/app" ',"session_name":"specs-04"')"
hasnt "quiet when named right"      "/rename"    "$(sl s1 "$SB/.worktrees/ma-12/app" ',"session_name":"ma-12"')"
CLAUDE_CODE_SESSION_ID=s9 bash "$S" wait MA-12 "a fix" --for MA-40 >/dev/null
has   "says who waits on this"      "MA-40 waits on this" "$(sl s1 "$SB/.worktrees/ma-12/app")"
has   "says what this waits on"     "waits on MA-12" "$(sl x "$SB/.worktrees/MA-40/app")"
echo 'cat >/dev/null; echo from-the-ide' > "$WF_HOME/statusline-chain"
has   "a previous status line still runs" "from-the-ide" "$(sl nobody "$SB/app")"
echo 'sleep 10; echo late' > "$WF_HOME/statusline-chain"
T0=$(date +%s); OUT="$(sl nobody "$SB/app")"; T1=$(date +%s)
hasnt "a hung previous status line is cut" "late" "$OUT"
eq    "within its 3 seconds" "1" "$([ $((T1 - T0)) -lt 6 ] && echo 1 || echo "$((T1 - T0))s")"
rm -f "$WF_HOME/statusline-chain"
eq    "same colour every time"      "$(sl nobody "$SB/.worktrees/ma-12/app")" "$(sl nobody "$SB/.worktrees/ma-12/app")"

echo "═══ feature ═══"
mkdir -p "$SB/app/.claude/workflow/MA-12" "$SB/app/.claude/workflow/MA-40" "$SB/app/.claude/workflow/QUICK-20261208-copy-fix"
echo '{"stage":"implement","branch":"ma-12-ma-15-cart"}' > "$SB/app/.claude/workflow/MA-12/state.json"
echo '{"stage":"quick"}' > "$SB/app/.claude/workflow/QUICK-20261208-copy-fix/state.json"
hasnt "no feature, nothing extra"      "‹"           "$(sl nobody "$SB/.worktrees/ma-12/app")"
eq    "feature shows none"             "MA-12: no feature" "$(cd "$SB/.worktrees/ma-12/app" && bash "$S" feature)"
eq    "feature sets it"                "MA-12 ‹ 001-match-setup" "$(cd "$SB/.worktrees/ma-12/app" && bash "$S" feature 001-match-setup)"
eq    "stored in the ticket's state"   "001-match-setup" "$(jq -r .feature.key "$SB/app/.claude/workflow/MA-12/state.json")"
eq    "the rest of the state is kept"  "implement"   "$(jq -r .stage "$SB/app/.claude/workflow/MA-12/state.json")"
has   "the status line shows it"       "‹ 001-match-setup" "$(sl nobody "$SB/.worktrees/ma-12/app")"
eq    "with a name, by --ticket"       "MA-40 ‹ BC-1100 Checkout redesign" "$(cd "$SB/app" && bash "$S" feature --ticket MA-40 BC-1100 "Checkout redesign")"
eq    "a lower-case ticket finds its folder" "MA-40 ‹ BC-1100 Checkout redesign" "$(cd "$SB/app" && bash "$S" feature --ticket ma-40)"
L="$(cd "$SB/app" && bash "$S" tickets)"
has   "tickets lists every ticket"     "QUICK-20261208-copy-fix" "$L"
has   "tickets shows stage and branch" "implement" "$L"
L="$(cd "$SB/app" && bash "$S" tickets --feature 001)"
has   "--feature by prefix"            "MA-12" "$L"
hasnt "--feature leaves others out"    "MA-40" "$L"
eq    "--feature none: short tasks"    "QUICK-20261208-copy-fix" "$(cd "$SB/app" && bash "$S" tickets --feature none | awk '{print $1}')"
eq    "--clear removes it"             "MA-12: no feature" "$(cd "$SB/.worktrees/ma-12/app" && bash "$S" feature --clear)"
eq    "no ticket folder: says so"      "1" "$(cd "$SB/app" && bash "$S" feature --ticket MA-99 X >/dev/null 2>&1; echo $?)"
# A workspace slice: its spec folder is the feature, with nothing stored.
mkdir -p "$SB/specs/001-upload-photos"
has   "a slice shows its spec"         "‹ 001-upload-photos" "$(sl nobody "$SB/fe")"
mkdir -p "$SB/specs/001-other"
hasnt "two specs with one number: none" "‹" "$(sl nobody "$SB/fe")"
rm -rf "$SB/specs/001-other"

echo "═══ guard ═══"
hook() { bash "$H"; }
edit() { printf '{"session_id":"%s","hook_event_name":"PreToolUse","cwd":"%s","tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$1" "$2" "$3" | hook; }
bashc() { jq -cn --arg s "$1" --arg c "$2" --arg cmd "$3" '{session_id:$s,hook_event_name:"PreToolUse",cwd:$c,tool_name:"Bash",tool_input:{command:$cmd}}' | hook; }

eq  "edit outside any ticket: silent, unbound" "" "$(edit g1 "$SB/app" "$SB/app/a.txt")"
[ -f "$WF_HOME/session-tickets/g1.json" ] && bad "no binding outside a ticket" "no file" "file" || ok "no binding outside a ticket"
eq  "first change binds silently" "" "$(edit g1 "$SB/app" "$SB/.worktrees/ma-12/app/a.ts")"
eq  "bound to the file's ticket" "MA-12" "$(jq -r .ticket "$WF_HOME/session-tickets/g1.json")"
eq  "same ticket: silent" "" "$(edit g1 "$SB/app" "$SB/.worktrees/ma-12/app/b.ts")"
OUT="$(edit g1 "$SB/app" "$SB/.worktrees/MA-40/app/c.ts")"
eq  "another ticket: asks" "ask" "$(printf '%s' "$OUT" | jq -r .hookSpecificOutput.permissionDecision)"
has "and says how to hand it over" "wf-session.sh wait MA-40" "$OUT"
has "the crossing is recorded" "session_cross" "$(cat "$WF_HOME/events.jsonl")"
eq  "reading another ticket in Bash: silent" "" "$(bashc g1 "$SB/app" "cd $SB/.worktrees/MA-40/app && git log -1 2>/dev/null")"
has "git commit after cd into it: asks" "ask" "$(bashc g1 "$SB/app" "cd $SB/.worktrees/MA-40/app && git commit -m x")"
has "git -C into it: asks"   "ask" "$(bashc g1 "$SB/app" "git -C $SB/.worktrees/MA-40/app push")"
has "sed -i run there: asks" "ask" "$(bashc g1 "$SB/.worktrees/MA-40/app" "sed -i s/a/b/ f")"
eq  "a write in its own checkout: silent" "" "$(bashc g1 "$SB/.worktrees/ma-12/app" "git commit -m x")"
WF_SESSION_ID=g1 bash "$S" allow MA-40 >/dev/null
eq  "allowed after the user agreed: silent" "" "$(edit g1 "$SB/app" "$SB/.worktrees/MA-40/app/c.ts")"
eq  "observe only records" "" "$(WF_SESSION_GUARD=observe edit g1 "$SB/app" "$SB/.worktrees/plain/d.ts")"
eq  "off does nothing" "" "$(WF_SESSION_GUARD=off edit g1 "$SB/app" "$SB/.worktrees/plain/d.ts")"
eq  "no session id: silent" "" "$(printf '{"tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$SB/.worktrees/plain/d.ts" | hook)"
eq  "garbage input: silent, exit 0" "0" "$(printf 'nope' | hook >/dev/null 2>&1; echo $?)"
# A redirect counts by the file it writes, not by where the command runs.
W40="$SB/.worktrees/MA-40/app"
binds() {  # binds <cwd> <command> → the ticket a new session is tied to
  rm -f "$WF_HOME/session-tickets/r1.json"; bashc r1 "$1" "$2" >/dev/null
  jq -r '.ticket // "none"' "$WF_HOME/session-tickets/r1.json" 2>/dev/null || echo none
}
eq  "a read saved outside any checkout ties nothing" "none" "$(binds "$SB" "cd $W40 && git log -1 > $SB/log.txt")"
eq  "nor appended, with stderr or quoted"       "none" "$(binds "$W40" "ls >> '$SB/a b.txt' 2>&1; ls &> \"$SB/c.txt\"; ls 2>/dev/null")"
eq  "nor after a cd out of it"                  "none" "$(binds "$W40" "cd $SB && ls > log.txt")"
eq  "a > inside quotes is no redirect"          "none" "$(binds "$W40" "jq '.[] | select(.n > 3)' d.json; echo \"a > b\"")"
eq  "nor one in a heredoc or a comment"         "none" "$(binds "$W40" "$(printf 'python3 - <<-"EOF" # a > b\nif a > b: pass\n\tEOF\nls')")"
eq  "a path in a variable is not judged"        "none" "$(binds "$W40" 'ls > "$OUT/log.txt"; cd "$D" && ls > log.txt')"
eq  "a file in the checkout does tie"           "MA-40" "$(binds "$SB" "ls > $W40/log.txt")"
eq  "also a relative one"                       "MA-40" "$(binds "$W40" "ls>log.txt")"
eq  "also after a cd"                           "MA-40" "$(binds "$SB" "cd '$W40' && ls 2>> src/log.txt")"
eq  "also after a heredoc"                      "MA-40" "$(binds "$SB" "$(printf 'cat <<EOF > /dev/null\nit'"'"'s\nEOF\nls >| %s/log.txt' "$W40")")"
eq  "a change saved outside still ties"         "MA-40" "$(binds "$SB" "cd $W40 && git commit -m x > $SB/log.txt")"
WF_SESSION_ID=r7 bash "$S" bind MA-40 >/dev/null
has "a redirect into another ticket's checkout asks" "ask" "$(bashc r7 "$SB" "ls > $SB/.worktrees/ma-12/app/log.txt")"
eq  "listing stashes or tags ties nothing"      "none"  "$(binds "$W40" "git stash list; git stash show -p | head; git tag -l 'v*'; git tag|tail; (git tag)")"
eq  "nor with git -C"                           "none"  "$(binds "$SB" "git -C $W40 stash list && git -C $W40 tag")"
eq  "a stash does tie, also after a list"       "MA-40" "$(binds "$W40" "git stash list; git stash push -m x")"
eq  "a bare stash and a pop too"                "MA-40 MA-40" "$(binds "$W40" "git stash") $(binds "$W40" "git stash pop")"
eq  "also before a list, and next to a ; or )"  "MA-40 MA-40 MA-40" "$(binds "$W40" "git stash; git stash list") $(binds "$W40" "git pull&&git tag") $(binds "$W40" "(git push); git tag -l")"
eq  "and so does a new tag"                     "MA-40" "$(binds "$W40" "git tag v1")"
eq  "also when xargs names it"                  "MA-40" "$(binds "$W40" "echo v1 | xargs git tag")"
eq  "but not a list that xargs reads"           "none"  "$(binds "$W40" "git tag | xargs -n1 echo; git tag; ls | xargs wc -l")"
eq  "a list next to a redirect or a quote"      "none"  "$(binds "$W40" "git stash list>/dev/null; bash -c \"git stash list\"; x=\`git stash list\`; git tag >/dev/null")"
eq  "or with its option joined"                 "none"  "$(binds "$W40" "git tag -l'v*'; git tag -ln; git tag --list='v*'")"
eq  "a search for git writes is a read"         "none"  "$(binds "$W40" "grep -rnE 'git push|git pull' .")"
# What the shell runs in another folder, or inside quotes, is read as it runs it.
eq  "a cd in a subshell ends with it"           "none"  "$(binds "$SB" "(cd $W40 && git log -1) > log.txt")"
eq  "and does not hide the write after it"      "MA-40" "$(binds "$W40" "(cd $SB && ls) > src.txt")"
eq  "popd undoes pushd"                         "none"  "$(binds "$SB" "pushd $W40; popd; ls > log.txt")"
eq  "a write inside a quoted substitution"      "MA-40" "$(binds "$SB" "x=\"\$(ls \"a\" > $W40/f)\"")"
eq  "or inside backticks"                       "MA-40" "$(binds "$SB" "x=\"\`ls > $W40/f\`\"")"
eq  "text after a quoted substitution is text"  "none"  "$(binds "$W40" "echo \"\$(ls \"a\") > b\"")"
eq  "a commit message in a heredoc is text"     "none"  "$(binds "$W40" "$(printf 'echo "$(cat <<'"'EOF'"'\nit'"'"'s a > b\nEOF\n)"')")"
eq  "a write in bash -c"                        "MA-40" "$(binds "$W40" "bash -c \"ls > f\"")"
eq  "but not a > in another program's -c"       "none"  "$(binds "$W40" "python3 -c 'print(1 > 2)'")"
eq  "a shift in arithmetic is no heredoc"       "MA-40" "$(binds "$SB" "$(printf 'echo $((1<<(2+1)))\nls > %s/f' "$W40")")"
eq  "nor its comparison a redirect"             "none"  "$(binds "$W40" "(( a > b )) && echo \$((3 > 2))")"
eq  "the sixth file counts as the first"        "MA-40" "$(binds "$W40" "for i in 1; do ls > $SB/1/a; ls > $SB/2/a; ls > $SB/3/a; ls > $SB/4/a; ls > $SB/5/a; done; ls > f")"
# Only what this shell runs is read, and only as a command.
eq  "an eval of another program is no shell"    "none"  "$(binds "$W40" "yq eval '.[] | select(.n > 3)' f.yaml")"
eq  "nor is a shell in a container"             "none"  "$(binds "$W40" "docker compose exec app sh -c \"ls > f\"; ssh h bash -c 'ls > f'")"
eq  "bash -c after an assignment or a then"     "MA-40" "$(binds "$W40" "if true; then A=1 /bin/bash -lc 'ls > f'; fi")"
eq  "a case pattern does not end a subshell"    "none"  "$(binds "$W40" "(cd $SB; case \$x in a) ls > f ;; (b|c) ls > g ;; esac; ls > h)")"
eq  "nor a quoted substitution"                 "MA-40" "$(binds "$SB" "y=\"\$(case \$x in a) ls > $W40/f ;; esac)\"")"
eq  "and the subshell ends after esac"          "MA-40" "$(binds "$W40" "(cd $SB; case \$x in a) ls ;; esac); ls > f")"
eq  "a ) in an expansion does not end it"       "none"  "$(binds "$W40" "(cd $SB; echo \${x%)*}; ls > f)")"
eq  "subshells side by side are no arithmetic"  "MA-40" "$(binds "$SB" "((ls > $W40/f) && (ls))")"
eq  "arithmetic with groups is"                 "none"  "$(binds "$W40" "echo \$(((1+2) > (3)))")"
eq  "popd in a subshell leaves the outer stack" "none"  "$(binds "$SB" "pushd $W40; (popd; ls); popd; ls > log.txt")"
eq  "the word popd is no popd"                  "MA-40" "$(binds "$SB" "pushd $W40 && grep -rn popd src > hits.txt")"
eq  "an escaped > in bash -c is no redirect"    "none"  "$(binds "$W40" "bash -c \"expr 3 \\> 2\"")"
eq  "an escaped quote there opens none"         "MA-40" "$(binds "$W40" "bash -c \"echo it\\'s > f\"")"
eq  "a bash -c behind a local wrapper is read"  "MA-40" "$(binds "$W40" "timeout 60 bash -c 'ls > f'")"
eq  "also from find"                            "MA-40" "$(binds "$W40" "find . -exec sh -c 'ls > f' \\;")"
eq  "and this shell's own eval"                 "MA-40" "$(binds "$SB" "eval \"cd $W40 && ls > f\"")"
eq  "a quoted } does not end an expansion"      "MA-40" "$(binds "$W40" "echo \"\${j%\"}\"}\"; ls > f")"
eq  "nor one in single quotes"                  "MA-40" "$(binds "$W40" "echo \${x%%'}'*}; ls > f")"
eq  "an apostrophe in a quoted one is text"     "MA-40" "$(binds "$W40" "echo \"\${x:-it's}\"; ls > f")"
eq  "a > in an expansion is text"               "none"  "$(binds "$W40" "echo \${x#*> } \"\${x:-a > b}\"")"
eq  "a substitution in an expansion is read"    "MA-40" "$(binds "$SB" "echo \"\${O:-\$(ls > $W40/f)}\"")"
eq  "a cd behind builtin or command moves"      "none"  "$(binds "$W40" "builtin cd / && command cd $SB && ls > f")"
eq  "a cd in an eval outlives it"               "none"  "$(binds "$W40" "eval 'cd $SB'; ls > f")"
eq  "but not one in bash -c"                    "MA-40" "$(binds "$W40" "bash -c 'cd $SB'; ls > f")"
eq  "a block's redirect opens where it began"   "MA-40" "$(binds "$W40" "{ cd $SB; ls; } > f")"
eq  "and so does a loop's"                      "none"  "$(binds "$SB" "for i in 1; do cd $W40; ls; done > f")"
eq  "a bash -c fed by a heredoc is read"        "MA-40" "$(binds "$W40" "$(printf "cat <<EOF | bash -c 'cat > f'\na > b\nEOF")")"
eq  "and the heredoc's body is still text"      "none"  "$(binds "$W40" "$(printf "cat <<EOF | bash -c 'cat'\na > b\nEOF")")"
eq  "a launcher it does not know is not read"   "none"  "$(binds "$W40" "sail exec app bash -c 'ls > f'; sudo docker exec a sh -c 'ls > f'; echo sh -c 'a > b'")"
eq  "nor a wrapper that changes folder"         "none"  "$(binds "$W40" "env -C / sh -c 'ls > f'")"
eq  "an eval's redirect opens before its cd"    "MA-40" "$(binds "$W40" "eval 'cd $SB; ls' > f")"
eq  "a quoted pattern keeps its quotes"         "MA-40" "$(binds "$W40" "echo \"\${x%%'\"'*}\"; ls > f")"
eq  "an apostrophe in a nested default is text" "MA-40" "$(binds "$W40" "echo \"\${a:-\${b:-it's}}\"; ls > f")"
eq  "\${done} closes no block"                  "MA-40" "$(binds "$SB" "{ cd $W40; for i in 1; do echo \${done}; done > f; }")"
eq  "nor does a pattern"                        "MA-40" "$(binds "$SB" "{ cd $W40; case x in a) ls ;; done) ls ;; esac > f; }")"
# A default branch is no ticket's, whatever an old state recorded.
OLD="$SB/app/.claude/workflow/MA-90"; mkdir -p "$OLD"; echo '{"branch":"develop"}' > "$OLD/state.json"
eq  "a clone on develop is not an old ticket's" "" "$(bash "$S" ticket "$SB/app")"
eq  "and a change there ties nothing"           "none" "$(binds "$SB/app" "git pull")"
git -C "$SB/app" checkout -q -b trunk; echo '{"branch":"trunk"}' > "$OLD/state.json"
eq  "any other branch is its ticket's"          "MA-90" "$(bash "$S" ticket "$SB/app")"
cp "$SB/app/.claude/workflow/config.json" "$SB/config.keep"
jq '.base_branch = "trunk"' "$SB/config.keep" > "$SB/app/.claude/workflow/config.json"
eq  "but not the configured base"               "" "$(bash "$S" ticket "$SB/app")"
git -C "$SB/app" remote add up "$SB/none"; jq '.base_branch = "up/trunk"' "$SB/config.keep" > "$SB/app/.claude/workflow/config.json"
eq  "nor when it names its remote"              "" "$(bash "$S" ticket "$SB/app")"
jq '.base_branch = "release/trunk"' "$SB/config.keep" > "$SB/app/.claude/workflow/config.json"
eq  "a base that only ends the same is another branch" "MA-90" "$(bash "$S" ticket "$SB/app")"
mv "$SB/config.keep" "$SB/app/.claude/workflow/config.json"; git -C "$SB/app" remote remove up
git -C "$SB/app" checkout -q develop; git -C "$SB/app" branch -q -D trunk; rm -r "$OLD"

# The guard reads ticket_pattern from both config levels, as the status line does.
echo '{"ticket_pattern":"ZZ-[0-9]+"}' > "$WF_HOME/config.json"
mv "$SB/app/.claude/workflow/config.json" "$SB/app/.claude/workflow/config.json.off"
echo '{"ticket_pattern":"MA-[0-9]+"}' > "$SB/app/.claude/workflow/project.json"
git -C "$SB/app" worktree add -q -b ma-77-y "$SB/.worktrees/ma-77/app"   # no ticket records it
edit g5 "$SB/app" "$SB/.worktrees/ma-77/app/z.ts" >/dev/null
eq  "the guard binds with a ticket_pattern only in project.json" "MA-77" "$(jq -r .ticket "$WF_HOME/session-tickets/g5.json" 2>/dev/null)"
git -C "$SB/app" worktree remove --force "$SB/.worktrees/ma-77/app"
rm -f "$WF_HOME/config.json" "$SB/app/.claude/workflow/project.json"
mv "$SB/app/.claude/workflow/config.json.off" "$SB/app/.claude/workflow/config.json"

# A session that moved to its ticket's worktree with /cd and was tied with bind.
Q="$SB/.worktrees/QUICK-20261207-copy-fix/app"
WF_SESSION_ID=m1 bash "$S" bind QUICK-20261207-copy-fix >/dev/null
eq  "moved and tied: an edit in its worktree is silent" "" "$(edit m1 "$Q" "$Q/a.ts")"
eq  "moved and tied: and a commit" "" "$(bashc m1 "$Q" "git commit -m x")"
has "moved and tied: another ticket's checkout still asks" "ask" "$(edit m1 "$Q" "$SB/.worktrees/MA-40/app/a.ts")"
# The main checkout is on MA-12's branch; every ticket's folder is in it.
git -C "$SB/app" checkout -q -b MA-12-main
TR="$SB/app/.claude/workflow"; mkdir -p "$TR/MA-50"
WF_SESSION_ID=m2 bash "$S" bind MA-50 >/dev/null
eq  "a ticket's folder: writing in it is silent" "" "$(edit m2 "$SB/app" "$TR/MA-50/plan.md")"
eq  "also from a worktree"                      "" "$(edit m2 "$Q" "$TR/MA-50/plan.md")"
eq  "also when the folder does not exist yet"   "" "$(edit m2 "$Q" "$TR/MA-51/notes/plan.md")"
edit m3 "$Q" "$TR/MA-50/plan.md" >/dev/null
eq  "and does not tie an untied session"        "none" "$(jq -r '.ticket // "none"' "$WF_HOME/session-tickets/m3.json" 2>/dev/null || echo none)"
has "a file shared by the tickets still asks"   "ask" "$(edit m2 "$Q" "$TR/project.json")"
has "code in the main checkout still asks"      "ask" "$(edit m2 "$Q" "$SB/app/a.ts")"
has "so does a path that leaves the folder"     "ask" "$(edit m2 "$Q" "$TR/MA-50/../../../a.ts")"
has "or leaves one that does not exist"         "ask" "$(edit m2 "$Q" "$TR/MA-52/../../../a.ts")"
ln -s "$SB/app" "$TR/MA-50/out"
has "or through a link"                         "ask" "$(edit m2 "$Q" "$TR/MA-50/out/a.ts")"
ln -s "$SB/app/a.ts" "$TR/MA-50/link.ts"
has "or is itself a link"                       "ask" "$(edit m2 "$Q" "$TR/MA-50/link.ts")"
has "a double slash is not a folder"            "ask" "$(edit m2 "$Q" "$TR//project.json")"
eq  "nor does it hide the ticket's"             "" "$(edit m2 "$Q" "$TR//MA-50//plan.md")"
cp "$TR/config.json" "$SB/config.keep"; jq '.specs_root = "missing"' "$SB/config.keep" > "$TR/config.json"
has "with no tickets folder to be found it is judged by its checkout" "ask" "$(edit m2 "$SB/app" "$TR/MA-50/plan.md")"
# specs_root may be the top of a repo, where most folders are no ticket's.
jq '.specs_root = "."' "$SB/config.keep" > "$TR/config.json"; mkdir -p "$SB/app/notes" "$SB/app/docs"; echo '{}' > "$SB/app/notes/state.json"
has "a folder beside the tickets' is not a ticket's" "ask" "$(edit m2 "$Q" "$SB/app/docs/x.md")"
has "nor one that only mentions a ticket"       "ask" "$(edit m2 "$Q" "$SB/app/MA-50-draft/x.md")"
eq  "one named after a ticket is, before it exists" "" "$(edit m2 "$Q" "$SB/app/ma-51/plan.md")"
eq  "and so is a QUICK one"                     "" "$(edit m2 "$Q" "$SB/app/QUICK-20261207-other/plan.md")"
has "a number is not enough for a slice's"      "ask" "$(edit m2 "$Q" "$SB/app/002-fe/plan.md")"
jq '.specs_root = "." | .workspace.key = "fe"' "$SB/config.keep" > "$TR/config.json"
eq  "a slice's is, before its state.json"   "" "$(edit m2 "$SB/app" "$SB/app/002-fe/plan.md")"
eq  "and any with a state.json"                 "" "$(edit m2 "$Q" "$SB/app/notes/plan.md")"
rm -r "$SB/app/notes" "$SB/app/docs"; mv "$SB/config.keep" "$TR/config.json"
eq  "a redirect into a ticket's folder is silent too" "" "$(mkdir -p "$TR/MA-50"; bashc m2 "$Q" "ls > $TR/MA-50/log.txt")"
ln -s "$SB/app/a.ts" "$TR/MA-50/l.ts"
has "nor a link there after another file"       "ask" "$(bashc m2 "$Q" "ls > $TR/MA-50/log.txt; ls > $TR/MA-50/l.ts")"
rm "$TR/MA-50/l.ts"
has "but not one beside it"                     "ask" "$(bashc m2 "$Q" "ls > $TR/MA-50/log.txt; ls > $TR/log.txt")"
bashc m4 "$SB/app" "git checkout --no-track -b MA-60-y develop" >/dev/null
eq  "a new branch created there ties to that branch's ticket" "MA-12" "$(jq -r .ticket "$WF_HOME/session-tickets/m4.json")"
WF_SESSION_ID=m4 bash "$S" bind QUICK-20261207-copy-fix >/dev/null
eq  "and bind replaces it" "" "$(edit m4 "$Q" "$Q/a.ts")"
# The next ticket in a free checkout: the switch leaves the old ticket's branch.
WF_SESSION_ID=m5 bash "$S" bind MA-12 >/dev/null
eq  "switching before bind is silent"           "" "$(bashc m5 "$SB/app" "git checkout --no-track -b MA-60-y develop")"
WF_SESSION_ID=m5 bash "$S" bind MA-60 >/dev/null
has "binding first would ask about the switch"  "ask" "$(bashc m5 "$SB/app" "git checkout --no-track -b MA-60-y develop")"
git -C "$SB/app" checkout -q develop; rm -rf "$TR/MA-50"

echo "═══ session title ═══"
prompt() { printf '{"session_id":"%s","hook_event_name":"UserPromptSubmit","cwd":"%s","prompt":"hi"}' "$1" "$SB" | hook; }
eq  "names the session after its ticket" "MA-12" "$(prompt g1 | jq -r .hookSpecificOutput.sessionTitle)"
eq  "only once" "" "$(prompt g1)"
eq  "an unbound session is left alone" "" "$(prompt nobody)"
titled() {  # titled <session> <transcript> → the title the hook sets, if any
  printf '{"session_id":"%s","hook_event_name":"UserPromptSubmit","cwd":"%s","prompt":"hi","transcript_path":"%s"}' "$1" "$SB" "$2" |
    hook | jq -r '.hookSpecificOutput.sessionTitle // empty'
}
WF_SESSION_ID=g4 bash "$S" bind MA-12 >/dev/null
printf '{"type":"user","message":{"content":"say \\"type\\":\\"custom-title\\""}}\n' > "$SB/t-none.jsonl"
eq  "a transcript without a title: named"  "MA-12" "$(titled g4 "$SB/t-none.jsonl")"
WF_SESSION_ID=g5 bash "$S" bind MA-12 >/dev/null
printf '{"type":"custom-title","customTitle":"Tests","sessionId":"g5"}\n' > "$SB/t-user.jsonl"
eq  "a name given with /rename is kept"    "" "$(titled g5 "$SB/t-user.jsonl")"
WF_SESSION_ID=g6 bash "$S" bind MA-12 >/dev/null
printf '{"type":"custom-title","customTitle":"MA-12","sessionId":"g6"}\n' > "$SB/t-own.jsonl"
titled g6 "$SB/t-none.jsonl" >/dev/null
WF_SESSION_ID=g6 bash "$S" bind MA-40 >/dev/null 2>&1
eq  "its own earlier name is replaced"     "MA-40" "$(titled g6 "$SB/t-own.jsonl")"
# After /clear the new session's transcript starts with the previous one's title.
titled_in() {  # titled_in <session> <cwd> <transcript>
  printf '{"session_id":"%s","hook_event_name":"UserPromptSubmit","cwd":"%s","prompt":"hi","transcript_path":"%s"}' "$1" "$2" "$3" |
    hook | jq -r '.hookSpecificOutput.sessionTitle // empty'
}
printf 'not json "MA-12"' > "$WF_HOME/session-tickets/0-corrupt.json"
WF_SESSION_ID=c1 bash "$S" bind MA-40 >/dev/null
eq  "bound: a name inherited from another session is replaced" "MA-40" "$(titled c1 "$SB/t-own.jsonl")"
eq  "unbound: named after the checkout's ticket" "MA-40" "$(titled_in c2 "$SB/.worktrees/MA-40/app" "$SB/t-none.jsonl")"
eq  "unbound: only once" "" "$(titled_in c2 "$SB/.worktrees/MA-40/app" "$SB/t-none.jsonl")"
eq  "naming does not bind the session" "null" "$(jq -r .ticket "$WF_HOME/session-tickets/c2.json" 2>/dev/null)"
eq  "unbound: an inherited name is replaced" "MA-40" "$(titled_in c3 "$SB/.worktrees/MA-40/app" "$SB/t-own.jsonl")"
eq  "unbound: a name given with /rename is kept" "" "$(titled_in c4 "$SB/.worktrees/MA-40/app" "$SB/t-user.jsonl")"
# A key the hook has used as a title, typed by the user in this session.
renamed() {  # renamed <name>: what /rename leaves in the transcript
  printf '{"type":"custom-title","customTitle":"%s"}\n' "$1"
  printf '{"type":"system","subtype":"local_command","content":"<command-name>/rename</command-name>\\n <command-message>rename</command-message>\\n <command-args>%s</command-args>"}\n' "$1"
}
{ cat "$SB/t-none.jsonl"; renamed MA-12; } > "$SB/t-typed.jsonl"
eq  "a /rename to another ticket's key is kept" "" "$(titled_in c5 "$SB/.worktrees/MA-40/app" "$SB/t-typed.jsonl")"
{ cat "$SB/t-own.jsonl"; cat "$SB/t-none.jsonl"; cat "$SB/t-own.jsonl"; } > "$SB/t-again.jsonl"
eq  "an inherited name written again later is replaced" "MA-40" "$(titled_in c6 "$SB/.worktrees/MA-40/app" "$SB/t-again.jsonl")"
{ cat "$SB/t-again.jsonl"; printf '{"type":"custom-title","customTitle":"MA-40"}\n'; renamed MA-12; } > "$SB/t-back.jsonl"
WF_SESSION_ID=c6 bash "$S" bind MA-30 >/dev/null
eq  "a /rename back to the inherited name is kept" "" "$(titled c6 "$SB/t-back.jsonl")"
renamed MA-12 > "$SB/t-early.jsonl"
eq  "a /rename before the first prompt is kept" "" "$(titled_in c7 "$SB/.worktrees/MA-40/app" "$SB/t-early.jsonl")"
{ cat "$SB/t-none.jsonl"; cat "$SB/t-own.jsonl"; } > "$SB/t-fork.jsonl"
eq  "a fork does not keep its parent's name" "MA-40" "$(titled_in c8 "$SB/.worktrees/MA-40/app" "$SB/t-fork.jsonl")"
titled_in c9 "$SB/.worktrees/MA-40/app" "$SB/t-own.jsonl" >/dev/null   # emitted, never applied
WF_SESSION_ID=c9 bash "$S" bind MA-30 >/dev/null
eq  "a name that never took effect does not freeze the inherited one" "MA-30" "$(titled c9 "$SB/t-own.jsonl")"
# On the first prompt the transcript may not exist yet; the input has the name.
launched() {  # launched <session> <name> [transcript]
  printf '{"session_id":"%s","hook_event_name":"UserPromptSubmit","cwd":"%s","prompt":"hi","transcript_path":"%s","session_title":"%s"}' \
    "$1" "$SB/.worktrees/MA-40/app" "${3:-$SB/t-missing.jsonl}" "$2" | hook | jq -r '.hookSpecificOutput.sessionTitle // empty'
}
eq  "a name given at launch is kept before the transcript exists" "" "$(launched c10 Tests)"
eq  "and while the transcript has no title" "" "$(launched c12 Tests "$SB/t-none.jsonl")"
eq  "no name and no transcript yet: named" "MA-40" "$(launched c11 "")"
# Reading in another ticket's checkout does not rename; the first change does.
printf '{"type":"custom-title","customTitle":"MA-40"}\n' > "$SB/t-40.jsonl"
eq  "unbound: moving to another checkout keeps the name" "" "$(titled_in c2 "$SB/.worktrees/ma-12/app" "$SB/t-40.jsonl")"
WF_SESSION_ID=c2 bash "$S" bind MA-12 >/dev/null
eq  "the first change names it after the ticket it ties" "MA-12" "$(titled_in c2 "$SB/.worktrees/ma-12/app" "$SB/t-40.jsonl")"
rm -f "$WF_HOME/session-tickets/0-corrupt.json"

git -C "$SB/app" worktree prune 2>/dev/null
rm -rf "$SB"
echo "═══════════════════════════"
echo "  ✅ $PASS   ❌ $FAIL"
[ "$FAIL" -eq 0 ]
