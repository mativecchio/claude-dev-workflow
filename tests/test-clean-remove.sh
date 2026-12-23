#!/bin/bash
#
# Validates what wf-clean.sh changes: remove, keep-file and hint. Throwaway repos only, each
# deletion with the target moved between the table and the yes, and each step cut halfway.
#
# Usage:  ./tests/test-clean-remove.sh   (PYTHON=/usr/bin/python3 to pin the interpreter)

REPO="$(cd "$(dirname "$0")/.." && pwd)"
C="$REPO/scripts/wf-clean.sh"
# Two halves that share nothing, each in its own sandbox, at the same time.
if [ -z "${1:-}" ]; then
  O="$(mktemp -d)"; bash "$0" 1 > "$O/1" 2>&1 & bash "$0" 2 > "$O/2" 2>&1; wait
  grep -hvE "^═+$|^  ✅ [0-9]+   ❌" "$O/1" "$O/2"
  P="$(cat "$O"/* | grep -c '^  ✅ [^0-9]')"; F="$(cat "$O"/* | grep -c '^  ❌ ')"
  [ "$(grep -hcE '^  ✅ [0-9]+   ❌' "$O/1" "$O/2" | tr -d '\n')" = 11 ] || { echo "  ❌ a half did not end"; F=$((F+1)); }
  rm -rf "$O"; echo "═══════════════════════════"; echo "  ✅ $P   ❌ $F"; [ "$F" -eq 0 ]; exit
fi
SB="$(mktemp -d)"; SB="$(cd "$SB" && pwd -P)"; cd "$SB" || exit 1
PASS=0; FAIL=0; LIVE=""
trap '[ -z "$LIVE" ] || { kill "$LIVE"; wait "$LIVE"; } 2>/dev/null; cd /; rm -rf "$SB"' EXIT
ok()    { echo "  ✅ $1"; PASS=$((PASS+1)); }
bad()   { echo "  ❌ $1 — got: '$3', expected: '$2'"; FAIL=$((FAIL+1)); }
eq()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
has()   { if printf '%s' "$3" | grep -qF -- "$2"; then ok "$1"; else bad "$1" "contains $2" "$3"; fi; }
hasnt() { if printf '%s' "$3" | grep -qF -- "$2"; then bad "$1" "without $2" "$3"; else ok "$1"; fi; }

mkdir -p "$SB/bin"
if [ -n "${PYTHON:-}" ]; then ln -s "$PYTHON" "$SB/bin/python3"; fi
export PATH="$SB/bin:$PATH" HOME="$SB/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset WF_TICKET GIT_DIR GIT_WORK_TREE
mkdir -p "$HOME/.claude/sessions" "$HOME/.claude/projects"

# The sessions of whoever runs the suite are real processes: ps must not show them.
printf '#!/bin/bash\n/bin/ps "$@" | grep -v -- "--resume"\nexit 0\n' > "$SB/bin/ps"; chmod +x "$SB/bin/ps"

# A gh with no PRs, or with one open into the branch named in $SB/into; without a login when $SB/nologin is there.
cat > "$SB/bin/gh" << EOF
#!/bin/bash
[ ! -e "$SB/nologin" ] || { echo "gh auth login" >&2; exit 4; }
case "\$*" in *"--base \$(cat "$SB/into" 2>/dev/null) "*)
  echo '[{"number": 9, "state": "OPEN", "headRefOid": "x", "baseRefName": "b", "headRefName": "o"}]' ;; *) echo '[]' ;; esac
EOF
chmod +x "$SB/bin/gh"

git init -q --bare -b main "$SB/remote/r.git"
git clone -q "$SB/remote/r.git" "$SB/host" 2>/dev/null
R="$SB/w/repo"; W="$SB/w/.worktrees"
( cd "$SB/host" && git checkout -q -b main 2>/dev/null; printf '.env*\nign/\nnode_modules/\n.claude/\nout\n' > .gitignore; echo 1 > base; echo 2 > base2; git add -A; git commit -qm base; git push -q origin main )
git clone -q "$SB/remote/r.git" "$R"; cd "$R" || exit 1
case "$(pwd -P)" in "$SB"/*) ;; *) echo "refusing to run outside $SB"; exit 1 ;; esac
T="$R/.claude/workflow"; mkdir -p "$T"
echo '{"base_branch": "main", "worktree": {"copy": [".env"]}, "ready": {"code_host": "github"}}' > "$T/config.json"
echo "SECRET=main" > .env
new() {  # <n> [not-merged]: worktree, state, one commit, pushed, merged on the host
  git worktree add -q -b "feat/MA-$1" "$W/MA-$1/repo" origin/main 2>/dev/null; mkdir -p "$T/MA-$1"; printf '{"branch": "feat/MA-%s"}' "$1" > "$T/MA-$1/state.json"
  (cd "$W/MA-$1/repo" && echo "$1" > "f$1" && git add . && git commit -qm "$1" && git push -q -u origin HEAD 2>/dev/null)
  [ -n "${2:-}" ] || (cd "$SB/host" && git fetch -q && git merge -q --no-ff -m m "origin/feat/MA-$1" && git push -q origin main)
}
git config status.showUntrackedFiles no
if [ "$1" = 1 ]; then for n in 1 2 3 4 5 6 7 8 9 10; do new $n; done; mkdir -p "$W/MA-1/other"
else
for n in 12 13 14 15 16 17 18 21 22; do new $n; done; new 11 no; new 19 no
echo "SECRET=edited" > "$W/MA-12/repo/.env"; mkdir "$W/MA-12/repo/ign"; echo "SECRET=new" > "$W/MA-12/repo/ign/.env.local"; ln -s /nowhere "$W/MA-12/repo/.env.link"
echo "SECRET=gone" > "$W/MA-13/repo/.env"; mkdir "$W/MA-13/repo/ign"; git init -q "$W/MA-13/repo/ign/own"
fi
bash "$C" --json > "$SB/table" 2>"$SB/err"; eq "nothing on stderr" "" "$(cat "$SB/err")"
at()  { jq -r --arg i "$1" '.rows[] | select(.id == $i) | .id + "@" + .token' "${2:-$SB/table}"; }
now() { bash "$C" --json "MA-$1" > "$SB/now"; at "${2:-MA-$1/repo}" "$SB/now"; }
rm_() { OUT="$(bash "$C" remove "$@" 2>&1)"; RC=$?; }
left() {  # what is left of a ticket: w(orktree) l(ocal) r(emote)
  printf '%s%s%s' "$([ -e "$W/MA-$1/repo" ] && echo w)" "$(git show-ref -q --verify "refs/heads/feat/MA-$1" && echo l)" "$(git ls-remote --exit-code --heads origin "refs/heads/feat/MA-$1" >/dev/null && echo r)"; }

half() { A="$(git -C "$W/MA-$1/repo" rev-parse --absolute-git-dir)"; git -C "$W/MA-$1/repo" rev-parse HEAD > "$A/wf-clean"; rm "$W/MA-$1/repo/base"; }
real="$(command -v git)"
after() { rm "$SB/bin/git"; hash -r; }

if [ "$1" = 1 ]; then
echo "═══ the approved rows ═══"
rm_ "$(at MA-1/repo)" "$(at MA-2/repo)"
eq "two rows in one yes" "0||" "$RC|$(left 1)|$(left 2)"
has "it says what went" "MA-2/repo: removed the worktree, origin/feat/MA-2, feat/MA-2" "$OUT"
eq "the ticket's folder goes, unless something else is in it" "other" "$(ls "$W/MA-1")$(ls "$W/MA-2" 2>/dev/null)"
eq "no config nor remote copy of the branch is left" "" "$(git config --get-regexp '^branch\.feat/MA-2\.'; git for-each-ref refs/remotes/origin/feat/MA-2)"
rm_ "$(at MA-1/repo)"; eq "again: already gone" "0|MA-1/repo: already gone" "$RC|$OUT"

echo "═══ it changed after the table ═══"
echo x > "$W/MA-3/repo/untracked"
( cd "$W/MA-4/repo" && git commit -q --allow-empty -m later )
( cd "$SB/host" && git fetch -q && git checkout -q feat/MA-5 && git commit -q --allow-empty -m theirs && git push -q origin feat/MA-5; git checkout -q main )
sleep 300 & LIVE=$!
printf '{"pid": %s, "sessionId": "s1", "name": "OPEN", "procStart": "%s", "cwd": "%s"}' "$LIVE" "$(TZ=UTC LC_ALL=C ps -o lstart= -p "$LIVE")" "$W/MA-6/repo" > "$HOME/.claude/sessions/$LIVE.json"
rm_ "$(at MA-3/repo)" "$(at MA-4/repo)" "$(at MA-5/repo)" "$(at MA-6/repo)"
eq "none of the four is touched" "1|wlr|wlr|wlr|wlr" "$RC|$(left 3)|$(left 4)|$(left 5)|$(left 6)"
has "a new file" "MA-3/repo: skipped, in use: 1 uncommitted" "$OUT"
has "a new commit" "MA-4/repo: skipped, it changed since the table" "$OUT"
has "a push by someone else" "MA-5/repo: skipped, it changed since the table" "$OUT"
has "a session opened there" "MA-6/repo: skipped, in use: open session: OPEN" "$OUT"
rm "$HOME/.claude/sessions/$LIVE.json"
eq "a merged branch with their commits: its worktree goes, the remote branch stays" "r" "$(rm_ --doubtful "$(now 5)"; left 5)"

echo "═══ at the last moment, past the check ═══"
# A git that changes something right before the real one runs.
before() {  # <pattern> <command>
  printf '#!/bin/bash\ncase "$*" in *"%s"*) [ -e "%s" ] || { touch "%s"; PATH="${PATH#*:}"; %s; } ;; esac\nexec %s "$@"\n' "$1" "$SB/once" "$SB/once" "$2" "$real" > "$SB/bin/git"; chmod +x "$SB/bin/git"; rm -f "$SB/once"; hash -r; }
before "worktree remove" "echo x > '$W/MA-7/repo/late'"; rm_ "$(at MA-7/repo)"; after
eq "an untracked file: git refuses, even with showUntrackedFiles=no" "1|wlr" "$RC|$(left 7)"
eq "and no mark is left" "" "$(git config --get branch.feat/MA-7.wf-clean; cat "$(git -C "$W/MA-7/repo" rev-parse --absolute-git-dir)/wf-clean" 2>/dev/null)"
before "push --force-with-lease" "(cd '$SB/host' && git checkout -q feat/MA-8 && git commit -q --allow-empty -m late && git push -q origin feat/MA-8; git checkout -q main)"; rm_ "$(at MA-8/repo)"; after
eq "a push: the remote branch stays" "1|r" "$RC|$(left 8)"; has "and it is said" "someone pushed to it, kept" "$OUT"
before "push --force-with-lease" "git -C '$SB/host' push -q origin :feat/MA-9"; rm_ "$(at MA-9/repo)"; after
eq "deleted by someone else: it counts as done" "0|" "$RC|$(left 9)"
before "update-ref -d refs/heads" "git update-ref refs/heads/feat/MA-10 origin/main"; rm_ "$(at MA-10/repo)"; after
eq "a commit on the branch: it stays" "1|l" "$RC|$(left 10)"

echo "═══ again, over what was left ═══"
# The session that did the ticket, back in the main checkout; and another one, tied to it too.
mkdir -p "$HOME/.claude/workflow/session-tickets"; echo '{"ticket": "MA-6"}' > "$HOME/.claude/workflow/session-tickets/s1.json"
printf '{"pid": %s, "sessionId": "s1", "name": "ME", "procStart": "%s", "cwd": "%s"}' "$LIVE" "$(TZ=UTC LC_ALL=C ps -o lstart= -p "$LIVE")" "$R" > "$HOME/.claude/sessions/$LIVE.json"
rm_ "$(now 6)"; eq "another session tied to the ticket holds it" "1|wlr" "$RC|$(left 6)"
export CLAUDE_CODE_SESSION_ID=s1; rm_ "$(now 6)"; eq "the one that asks, after leaving it, does not" "0|" "$RC|$(left 6)"
unset CLAUDE_CODE_SESSION_ID; rm "$HOME/.claude/sessions/$LIVE.json"
new 23; git worktree remove "$W/MA-23/repo"; T23="$(now 23 branch:feat/MA-23)"; git update-ref refs/heads/feat/MA-23 "$(git commit-tree -p feat/MA-23 -m more 'feat/MA-23^{tree}')"
rm_ "$T23"; eq "a branch row that got a commit is not said to be gone" "1|lr" "$RC|$(left 23)"; has "but changed" "it changed since the table" "$OUT"
new 24; mkdir -p "$SB/o/.worktrees/MA-24"; git worktree add -q --detach "$SB/o/.worktrees/MA-24/repo" origin/main; bash "$C" --json MA-24 > "$SB/now"
rm_ $(jq -r '.rows[] | .id + "@" + .token' "$SB/now"); eq "two with the same short id, in one yes" "0 |" "$RC $(ls -d "$SB/o/.worktrees/MA-24" 2>/dev/null)|$(left 24)"
new 25; mkdir -p "$W/MA-25/repo/ign/hard"; touch "$W/MA-25/repo/ign/hard/f"; T25="$(now 25)"; chmod 500 "$W/MA-25/repo/ign/hard"
rm_ "$T25"; chmod 700 "$W/MA-25/repo/ign/hard"; eq "a file that cannot be deleted" "1|wlr" "$RC|$(left 25)"; has "leaves a folder to delete by hand" "delete the folder $W/MA-25/repo by hand" "$OUT"
new 26; printf '#!/bin/bash\ncase "$*" in *branch.feat/MA-26.merge*) sleep 30 ;; esac\nexec %s "$@"\n' "$real" > "$SB/bin/git"; chmod +x "$SB/bin/git"; hash -r
rm_ --doubtful --delete-branch "$(now 26)"; after; eq "one that could not be read in full is not removed" "1|wlr" "$RC|$(left 26)"; has "and it says why" "could not be read in full" "$OUT"
half 3; rm_ "$(now 3)"; eq "an untracked file is not ours" "1|wlr" "$RC|$(left 3)"
rm "$W/MA-3/repo/untracked"; T3="$(now 3)"; bash "$C" remove "$T3" > "$SB/a" 2>&1 & P=$!; bash "$C" remove "$T3" > "$SB/b" 2>&1; wait "$P"
rm_ "$(at MA-3/repo)"; eq "two at once: nothing is left" "" "$(left 3)"
printf '#!/bin/bash\nexit 1\n' > .git/hooks/pre-push; chmod +x .git/hooks/pre-push; rm -f "$W/MA-7/repo/late"
rm_ "$(now 7)"; eq "a pre-push hook that says no is obeyed" "1|r" "$RC|$(left 7)"; rm .git/hooks/pre-push

fi; if [ "$1" = 2 ]; then
echo "═══ the doubtful ones ═══"
rm_ "$(at MA-11/repo)"; eq "not with the safe ones" "1|wlr" "$RC|$(left 11)"
rm_ --doubtful "$(at MA-11/repo)"; eq "its branch stays" "0|lr" "$RC|$(left 11)"
has "and its commit is said" "kept feat/MA-11 at $(git rev-parse --short=12 feat/MA-11), origin/feat/MA-11" "$OUT"
eq "how much deleting the branch would lose" "[1,0]" "$(jq -c '.rows[] | select(.id == "MA-19/repo") | .lost' "$SB/table")"
rm_ --doubtful --delete-branch "$(at MA-19/repo)"; eq "unless that is asked too" "0|" "$RC|$(left 19)"
rm_ --doubtful --discard .env "$(at MA-13/repo)"; eq "every file and repository has to be given up" "1|wlr" "$RC|$(left 13)"; has "naming what is missing" "nobody gave up ign/own" "$OUT"
rm_ --doubtful --discard .env --discard ign/own "$(at MA-13/repo)"; eq "and then it goes, with its merged branch" "0|" "$RC|$(left 13)"
git branch -q develop origin/main; git worktree add -q "$W/MA-20/repo" develop; mkdir -p "$T/MA-20"; echo '{"branch": "develop"}' > "$T/MA-20/state.json"
rm_ --doubtful --delete-branch "$(now 20)"; eq "a long-lived branch is never deleted" "1|w" "$RC|$(left 20)"; has "whatever is asked" "never deleted" "$OUT"
rm_ --doubtful "$(now 20)"; eq "its worktree can go" "0 develop" "$RC $(git branch --format='%(refname:short)' --list develop)"
echo feat/MA-21 > "$SB/into"; rm_ --doubtful "$(now 21)"; eq "a branch some PR goes into stays on the remote" "0|r" "$RC|$(left 21)"; rm "$SB/into"
touch "$SB/nologin"; rm_ "$(now 22)"; eq "and one nobody could ask about" "1|r" "$RC|$(left 22)"; has "with the command to delete it" "to delete it: git push --force-with-lease=refs/heads/feat/MA-22:" "$OUT"; rm "$SB/nologin"

echo "═══ files to keep ═══"
keep() { OUT="$(bash "$C" keep-file "$@" 2>&1)"; RC=$?; }
keep MA-12/repo .env; eq "another version in the main checkout is not replaced" "3 SECRET=main" "$RC $(cat .env)"
eq "no temporary folder is left" "" "$(find . -maxdepth 1 -name '.env.wf-clean-*')"
keep --replace MA-12/repo .env; eq "only when asked" "0 SECRET=edited" "$RC $(cat .env)"
B="$(find .git/wf-clean/backups -name .env)"; eq "and the old one is saved, for the user alone" "SECRET=main drwx------" "$(cat "$B") $(ls -ld "$(dirname "$B")" | cut -c1-10)"
keep MA-12/repo ign/.env.local; eq "a file missing there, with its folder" "0 SECRET=new" "$RC $(cat ign/.env.local)"
ln -s "$R/.env" "$W/MA-15/repo/.env"; ln -s base "$W/MA-15/repo/.env.rel"
eq "a link to the main checkout's own file is nothing to lose" '[".env.rel"]' "$(bash "$C" --json MA-15 | jq -c '.rows[0].give_up')"
keep MA-15/repo .env.rel; eq "a link that only works there is not copied" "1 " "$RC $(ls .env.rel 2>/dev/null)"; rm "$W/MA-15/repo/.env" "$W/MA-15/repo/.env.rel"
mkdir -p "$SB/vault" "$W/MA-15/repo/ign"; echo SECRET=v > "$SB/vault/app.env"; ln -s "$SB/vault" "$W/MA-15/repo/ign/conf"; ln -s "$W/MA-15/repo/ign/conf/app.env" "$W/MA-15/repo/.env.via"
keep MA-15/repo .env.via; eq "nor one that passes through it" "1 " "$RC $(ls .env.via 2>/dev/null)"
echo SECRET=only > "$W/MA-15/repo/ign/only"; ln -s ign/only "$W/MA-15/repo/.env.x"; ln -s "$W/MA-15/repo/ign/only" .env.x
eq "a link whose file is only in the worktree is something to lose" "true" "$(bash "$C" --json MA-15 | jq '.rows[0].give_up | index(".env.x") != null')"; rm -rf .env.x "$W/MA-15/repo/.env.x" "$W/MA-15/repo/.env.via" "$W/MA-15/repo/ign"
cp "$T/config.json" "$SB/cfg"; jq '.worktree.copy = [".env", "../shared/.env", "", "/", "'"$R"'/base2"]' "$SB/cfg" > "$T/config.json"
eq "a worktree.copy path outside the repo holds nothing back" "safe" "$(bash "$C" --json MA-15 | jq -r '.rows[0].class')"
ln -s "$SB/w" "$SB/alias"; mkdir "$W/MA-15/repo/ign"; echo edited > "$W/MA-15/repo/ign/conf"; jq '.worktree.copy = ["'"$SB"'/alias/repo/ign/conf"]' "$SB/cfg" > "$T/config.json"
eq "one written through a link to the repo does" '["ign/conf"]' "$(bash "$C" --json MA-15 | jq -c '.rows[0].give_up')"; rm -r "$W/MA-15/repo/ign"; cp "$SB/cfg" "$T/config.json"
keep MA-12/repo .env.link; eq "a link is copied as a link" "/nowhere" "$(readlink .env.link)"
has "nothing at risk any more" "MA-12/repo@" "$(now 12)"; eq "so it is a safe row" "safe" "$(jq -r '.rows[].class' "$SB/now")"
for f in ../../../x base /etc/hosts .env; do keep MA-12/repo "$f"; [ "$RC" = 1 ] || bad "keep-file refuses $f" 1 "$RC $OUT"; done; ok "paths that are not at risk are refused"
mkdir "$W/MA-14/repo/ign" "$SB/outside"; echo SECRET=o > "$W/MA-14/repo/ign/.env"; mv ign ign2; ln -s "$SB/outside" ign
keep MA-14/repo ign/.env; eq "nor through a folder that leads outside" "1 " "$RC $(ls "$SB/outside")"; rm ign; mv ign2 ign; rm "$W/MA-14/repo/ign/.env"
echo SECRET=late > "$W/MA-14/repo/.env"; chmod 500 .git/wf-clean/backups; keep --replace MA-14/repo .env; chmod 700 .git/wf-clean/backups
eq "without a backup nothing is replaced" "1 SECRET=edited" "$RC $(cat .env)"; rm "$W/MA-14/repo/.env"

echo "═══ cut halfway, and run again ═══"
cut() { WF_CLEAN_STOP_AFTER="$2" bash "$C" remove "$(at "MA-$1/repo")" >/dev/null 2>&1; }
cut 14 mark; eq "before anything" "wlr" "$(left 14)"; rm_ "$(now 14)"; eq "it ends" "0|" "$RC|$(left 14)"
cut 15 worktree; eq "after the worktree" "lr" "$(left 15)"
rm_ "$(at MA-15/repo)"; has "the old row says where to look" "look again at branch:feat/MA-15" "$OUT"
rm_ "$(now 15 branch:feat/MA-15)"; eq "the branch is a row of its own, and ends" "0|" "$RC|$(left 15)"
cut 16 remote; eq "after the remote branch" "l" "$(left 16)"; rm_ "$(now 16 branch:feat/MA-16)"; eq "it ends too" "0|" "$RC|$(left 16)"
half 17; rm_ "$(now 17)"; eq "inside git's own removal" "0|" "$RC|$(left 17)"
half 18; rm "$W/MA-18/repo/.git"; echo mine > "$W/MA-18/repo/base2"; now 18 >/dev/null
eq "a file written over it since, with its .git gone: in use" "in-use changes" "$(jq -r '.rows[] | .class + " " + .reasons[0][0]' "$SB/now")"
echo 2 > "$W/MA-18/repo/base2"; rm_ "$(now 18)"; eq "without that, it ends" "0|" "$RC|$(left 18)"

echo "═══ the line in /wf ═══"
git clone -q "$SB/remote/r.git" "$SB/fresh"; eq "no worktrees: silent" "0 " "$(cd "$SB/fresh" && OUT="$(bash "$C" hint 2>&1)"; echo "$? $OUT")"
count() { bash "$C" hint | grep -oE '[0-9]+'; }
N="$(count)"; new 31 no; new 30; git fetch -q; eq "a merged one more counts, one that is not does not" "$((N + 1))" "$(count)"
eq "outside a repo: silent" "0 " "$(cd "$SB" && OUT="$(bash "$C" hint 2>&1)"; echo "$? $OUT")"
printf '#!/bin/bash\nsleep 20\n' > "$SB/bin/git"; chmod +x "$SB/bin/git"; hash -r; T0=$SECONDS; OUT="$(bash "$C" hint 2>&1)"; after
eq "a git that hangs: silent, and soon" "yes " "$([ $((SECONDS - T0)) -lt 8 ] && echo yes) $OUT"

echo "═══ usage ═══"
for a in "remove x" "remove" "remove --doubtful a@1 b@2" "remove --discard f a@1" "keep-file x"; do
  bash "$C" $a >/dev/null 2>&1; [ $? = 2 ] || bad "usage: $a" 2 other; done; ok "wrong arguments exit 2"
hasnt "no content of a .env in any output" "SECRET" "$(cat "$SB/table" "$SB/now")$OUT"
fi

echo "═══════════════════════════"
echo "  ✅ $PASS   ❌ $FAIL"
[ "$FAIL" -eq 0 ]
