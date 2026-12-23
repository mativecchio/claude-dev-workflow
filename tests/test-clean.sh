#!/bin/bash
#
# Validates wf-clean.sh against throwaway repos, with fake gh and glab and a temporary HOME.
# One repo holds every case, so one listing answers for all of them.
#
# Usage:  ./tests/test-clean.sh   (PYTHON=/usr/bin/python3 to pin the interpreter)

REPO="$(cd "$(dirname "$0")/.." && pwd)"
C="$REPO/scripts/wf-clean.sh"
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

echo "═══ the rules ═══"
if OUT="$(python3 -I -B "$REPO/tests/clean_rules_test.py" 2>&1)"; then ok "clean_rules_test.py ($(printf '%s' "$OUT" | grep -oE 'Ran [0-9]+ tests'))"
else bad "clean_rules_test.py" "all pass" "$OUT"; fi

# The sessions of whoever runs the suite are real processes: ps must not show them.
printf '#!/bin/bash\n/bin/ps "$@" | grep -v -- "--resume"\nexit 0\n' > "$SB/bin/ps"; chmod +x "$SB/bin/ps"

# A gh that answers from prs.json, or fails as told in $SB/gh-fails.
cat > "$SB/bin/gh" << EOF
#!/bin/bash
echo "\$*" >> "$SB/gh-calls"
[ ! -e "$SB/gh-fails" ] || { . "$SB/gh-fails"; }
while [ \$# -gt 0 ]; do case "\$1" in --head) k=headRefName; v="\$2" ;; --base) k=baseRefName; v="\$2" ;; --state) s="\$2" ;; esac; shift; done
jq --arg k "\$k" --arg v "\$v" --arg s "\$s" '[.[] | select(.[\$k] == \$v and (\$s == "all" or .state == "OPEN"))]' "$SB/prs.json"
EOF
chmod +x "$SB/bin/gh"; echo '[]' > "$SB/prs.json"
pr() {  # <number> <state> <head branch> <head sha> <merge sha> [target] [fork]
  jq --argjson n "$1" --arg s "$2" --arg b "$3" --arg h "$4" --arg m "$5" --arg t "${6:-main}" --argjson f "${7:-false}" \
    '. + [{number: $n, state: $s, headRefName: $b, headRefOid: $h, baseRefName: $t, isCrossRepository: $f,
           mergeCommit: (if $m == "" then null else {oid: $m} end)}]' "$SB/prs.json" > "$SB/p" && mv "$SB/p" "$SB/prs.json"
}

# The remote, the clone that plays the host and the teammates, and the repo.
git init -q --bare -b main "$SB/remote/r.git"
git clone -q "$SB/remote/r.git" "$SB/host" 2>/dev/null
R="$SB/w/repo"; W="$SB/w/.worktrees"
( cd "$SB/host" && git checkout -q -b main 2>/dev/null; printf '.env*\nign/\nnode_modules/\n.claude/\n' > .gitignore; echo 1 > base; git add -A; git commit -qm base
  git push -q origin main; git push -q origin main:develop )
git clone -q "$SB/remote/r.git" "$R"; cd "$R" || exit 1
case "$(pwd -P)" in "$SB"/*) ;; *) echo "refusing to run outside $SB"; exit 1 ;; esac
T="$R/.claude/workflow"; mkdir -p "$T"
echo '{"base_branch": "main", "worktree": {"copy": [".env"]}, "ready": {"code_host": "github"}}' > "$T/config.json"
echo "SECRET=main" > .env
state() { mkdir -p "$T/$1"; printf '{"branch": "%s"}' "$2" > "$T/$1/state.json"; }
wt() {  # <ticket> <branch> [commits]: its worktree, its state, and commits of its own
  git worktree add -q -b "$2" "$W/$1/repo" origin/main 2>/dev/null; state "$1" "$2"
  local n; for ((n = 0; n < ${3:-1}; n++)); do (cd "$W/$1/repo" && echo "$1" >> "$1.txt" && git add "$1.txt" && git commit -qm "$1"); done
}
push() { git -C "$W/$1/repo" push -q -u origin HEAD 2>/dev/null; }
sha()  { git rev-parse "$1"; }
merge() {  # <branch> [--squash|--ff-only]: merged on the host
  ( cd "$SB/host" && git fetch -q && git checkout -q main && git merge -q "${2:---no-ff}" -m "merge $1" "origin/$1" >/dev/null 2>&1
    [ "${2:-}" != --squash ] || git commit -qm "squash $1"; git push -q origin main; git rev-parse main )
}

wt MA-1 feat/MA-1; push MA-1; cp .env "$W/MA-1/repo/.env"; mkdir "$W/MA-1/repo/node_modules"; touch "$W/MA-1/repo/node_modules/a"
wt MA-2 feat/MA-2 2; push MA-2
wt MA-3 feat/MA-3; push MA-3; merge feat/MA-3 --ff-only >/dev/null
merge feat/MA-1 >/dev/null; M2="$(merge feat/MA-2 --squash)"; pr 2 MERGED feat/MA-2 "$(sha feat/MA-2)" "$M2"
git fetch -q
# A new branch with the name of an old one, cut where the old one was: before its merge.
git worktree add -q -b feat/MA-5 "$W/MA-5/repo" "$M2^"; state MA-5 feat/MA-5; OLD="$(git commit-tree -p "$(sha feat/MA-5)" -m old "$(sha 'feat/MA-5^{tree}')")"; git update-ref refs/keep/old "$OLD"
pr 5 MERGED feat/MA-5 "$OLD" "$M2"
wt MA-6 feat/MA-6; pr 6 MERGED feat/MA-6 "$OLD" "$M2" main true
wt MA-7 feat/MA-7; push MA-7; merge feat/MA-7 >/dev/null; pr 7 OPEN feat/MA-7 "$(sha feat/MA-7)" "" release/1
wt MA-8 feat/MA-8; push MA-8; pr 8 MERGED feat/MA-8 "$(sha feat/MA-8)" "$(sha feat/MA-8)" feat/parent
wt MA-9 feat/MA-9; push MA-9; merge feat/MA-9 >/dev/null; mkdir "$W/MA-9/repo/ign"; git worktree add -q -b inner "$W/MA-9/repo/ign/inner" origin/main
wt MA-10 feat/MA-10; push MA-10; merge feat/MA-10 >/dev/null; mkdir "$W/MA-10/repo/ign"; git init -q "$W/MA-10/repo/ign/own"
wt MA-12 feat/MA-12; push MA-12; merge feat/MA-12 >/dev/null
( cd "$SB/host" && git fetch -q && git checkout -q feat/MA-12 && git commit -q --allow-empty -m theirs && git push -q origin feat/MA-12 )
wt MA-13 feat/MA-13; push MA-13; merge feat/MA-13 >/dev/null; pr 13 OPEN other "$OLD" "" feat/MA-13
wt MA-14 feat/MA-14; push MA-14; merge feat/MA-14 >/dev/null
( cd "$W/MA-14/repo" && git checkout -q --detach && git commit -q --allow-empty -m loose )
wt MA-15 feat/MA-15; push MA-15; M15="$(merge feat/MA-15 --squash)"; pr 15 MERGED feat/MA-15 "$(sha feat/MA-15)" "$M15"
( cd "$W/MA-15/repo" && git checkout -q --detach ); git branch -qD feat/MA-15; git push -q origin :feat/MA-15
wt MA-16 feat/MA-16; push MA-16; merge feat/MA-16 >/dev/null; echo "SECRET=edited" > "$W/MA-16/repo/.env"
git config status.showUntrackedFiles no
wt MA-18 feat/MA-18; push MA-18; merge feat/MA-18 >/dev/null; touch "$W/MA-18/repo/new"
wt MA-19 feat/MA-19; push MA-19; merge feat/MA-19 >/dev/null; mkdir "$W/MA-19/repo/ign"; ln -s "$W" "$SB/link"
wt MA-20 feat/MA-20 0
git worktree add -q -b develop "$W/MA-21/repo" origin/develop; state MA-21 develop; echo d > "$W/MA-21/repo/d"
( cd "$W/MA-21/repo" && git add d && git commit -qm d && git push -q origin develop ); merge develop >/dev/null
git worktree add -q -b loose-work "$SB/w/elsewhere" origin/main; ( cd "$SB/w/elsewhere" && echo e > e && git add e && git commit -qm e && git push -q origin loose-work ); merge loose-work >/dev/null
wt MA-23 feat/MA-23; push MA-23; merge feat/MA-23 >/dev/null; git worktree remove "$W/MA-23/repo"
git branch -q feat/spec origin/main; state QUICK-20261216-spec feat/spec
wt MA-24 feat/MA-24; push MA-24; merge feat/MA-24 >/dev/null; ( cd "$W/MA-24/repo" && git update-index --assume-unchanged base && echo 2 > base )
wt MA-25 feat/MA-25; push MA-25; merge feat/MA-25 >/dev/null; git worktree lock "$W/MA-25/repo"
wt MA-26 feat/MA-26; push MA-26; merge feat/MA-26 >/dev/null; rm "$W/MA-26/repo/.git"
wt MA-27 feat/MA-27; push MA-27; merge feat/MA-27 >/dev/null; rm -rf "$W/MA-27/repo"
wt MA-28 feat/MA-28; push MA-28; merge feat/MA-28 >/dev/null; touch "$(git -C "$W/MA-28/repo" rev-parse --absolute-git-dir)/MERGE_HEAD"
wt MA-29 feat/MA-29; push MA-29; merge feat/MA-29 >/dev/null; mkdir "$(git -C "$W/MA-29/repo" rev-parse --absolute-git-dir)/sequencer"
wt MA-30 feat/MA-30; push MA-30; merge feat/MA-30 >/dev/null; git branch -qm feat/MA-30 feat/MA-30-new; state MA-30 feat/MA-30-new
( cd "$SB/host" && git fetch -q && git checkout -q feat/MA-30 && git commit -q --allow-empty -m theirs && git push -q origin feat/MA-30 )
wt MA-31 feat/MA-31; push MA-31; merge feat/MA-31 >/dev/null; mkdir "$W/MA-31/repo/node_modules"; git init -q "$W/MA-31/repo/node_modules/dep"
wt MA-32 feat/MA-32; push MA-32; merge feat/MA-32 >/dev/null; echo "SECRET=other" > "$W/MA-32/repo/.env.local"
wt MA-33 feat/MA-33; push MA-33; merge feat/MA-33 >/dev/null
wt MA-34 feat/MA-34; push MA-34; merge feat/MA-34 >/dev/null; mkdir "$W/MA-34/repo/ign"; echo "SECRET=in" > "$W/MA-34/repo/ign/.env"
wt MA-35 feat/MA-35; push MA-35; merge feat/MA-35 >/dev/null
# Cut from another pushed branch, whose PR was merged: git makes it follow that one.
git worktree add -q -b feat/MA-36 "$W/MA-36/repo" origin/feat/MA-2 2>/dev/null; state MA-36 feat/MA-36
wt MA-37 feat/MA-37; push MA-37; merge feat/MA-37 >/dev/null; pr 37 OPEN feat/MA-37 "$OLD" "" main true
jq 'map(if .number == 37 then .headRepositoryOwner = {login: "Remote"} else . end)' "$SB/prs.json" > "$SB/p" && mv "$SB/p" "$SB/prs.json"
wt MA-38 feat/MA-38; git -C "$W/MA-38/repo" push -q -u origin feat/MA-38:me/38 2>/dev/null; merge me/38 >/dev/null; pr 38 OPEN me/38 "$(sha feat/MA-38)" "" release/1
wt MA-39 feat/MA-39; git -C "$W/MA-39/repo" push -q -u origin feat/MA-39:me/39 2>/dev/null; merge me/39 >/dev/null; pr 39 OPEN other2 "$OLD" "" me/39
wt MA-40 feat/MA-40; push MA-40; merge feat/MA-40 >/dev/null; echo "SECRET=rc" > "$W/MA-40/repo/.envrc"
wt MA-41 feat/MA-41; git -C "$W/MA-41/repo" push -q -u origin feat/MA-41:patch-1 2>/dev/null; merge patch-1 >/dev/null; pr 41 OPEN patch-1 "$OLD" "" main true
wt MA-11 feat/MA-11; git merge -q --no-ff -m "not pushed" feat/MA-11

# One open session in a folder inside a worktree, written through a link; one whose pid is another process now.
sleep 300 & LIVE=$!
BORN="$(TZ=UTC LC_ALL=C ps -o lstart= -p "$LIVE")"
printf '{"pid": %s, "sessionId": "s1", "name": "OPEN-1", "procStart": "%s", "cwd": "%s"}' "$LIVE" "$BORN" "$SB/link/MA-19/repo/ign" > "$HOME/.claude/sessions/$LIVE.json"
printf '{"pid": %s, "sessionId": "s2", "procStart": "Mon Jan  5 10:00:00 2026", "cwd": "%s"}' "$LIVE" "$W/MA-1/repo" > "$HOME/.claude/sessions/1.json"
# One launched in another folder, and tied to MA-33 by the session guard.
printf '{"pid": %s, "sessionId": "s3", "name": "AWAY", "procStart": "%s", "cwd": "%s"}' "$LIVE" "$BORN" "$SB" > "$HOME/.claude/sessions/3.json"
mkdir -p "$HOME/.claude/workflow/session-tickets"; echo '{"ticket": "MA-33", "also": ["MA-35"]}' > "$HOME/.claude/workflow/session-tickets/s3.json"
closed() {  # <id> <title> <launch folder>
  local d; d="$HOME/.claude/projects/$(printf '%s' "$3" | sed 's/[^A-Za-z0-9]/-/g')"; mkdir -p "$d"
  printf '{"cwd": "%s", "entrypoint": "cli"}\n{"customTitle": "%s"}\n' "$3" "$2" > "$d/$1.jsonl"
}
closed c1 CLOSED-1 "$W/MA-1/repo"; closed c2 CLOSED-SUB "$W/MA-1/repo/node_modules"; closed c3 NOT-HERE "$W/MA-1/repo-other"

[ -z "${TIMING:-}" ] || echo "setup: ${SECONDS}s"
echo "═══ the list ═══"
git fetch -q origin main; refs() { git for-each-ref | grep -v refs/remotes/origin/main; git worktree list; }; BEFORE="$(refs)"
# Independent listings, two at a time: the JSON, and the text without a host.
bash "$C" --json > "$SB/json" 2> "$SB/err" & J=$!
mkdir "$SB/bin2"; printf '#!/bin/bash\necho "gh auth login" >&2; exit 4\n' > "$SB/bin2/gh"; chmod +x "$SB/bin2/gh"
PATH="$SB/bin2:$PATH" bash "$C" > "$SB/nologin" 2>&1; wait "$J"
eq "nothing on stderr" "" "$(cat "$SB/err")"
row() { jq -r --arg i "$1" '.rows[] | select(.id == $i) | .class + " " + ([.reasons[][0]] | join(","))' "$SB/json"; }
is()  { eq "$1" "$3" "$(row "$2")"; }
is "merged with a merge commit; an equal .env and node_modules do not matter" MA-1/repo "safe merged"
is "squashed: only its PR knows"                       MA-2/repo  "safe merged"
is "fast-forwarded"                                    MA-3/repo  "safe merged"
is "a reused name is not the old PR"                   MA-5/repo  "doubtful later-commits"
is "nor a fork's branch of the same name"              MA-6/repo  "doubtful not-merged"
is "an open PR to another target wins over a merge"    MA-7/repo  "doubtful pr-open"
is "a PR merged into a parent did not reach the base"  MA-8/repo  "doubtful pr-elsewhere"
is "a worktree that holds another one"                 MA-9/repo  "in-use worktree-inside"
is "a repository in an ignored folder"                 MA-10/repo "doubtful nested"
is "merged only in the local base"                     MA-11/repo "doubtful local-only"
is "commits on the remote that are not here"           MA-12/repo "doubtful remote-extra"
is "an open PR into the branch"                        MA-13/repo "doubtful targeted"
is "detached with a commit on no branch"               MA-14/repo "in-use orphans"
is "detached, its branch squashed and deleted"         MA-15/repo "safe merged"
is "a .env that was edited there"                      MA-16/repo "doubtful at-risk"
is "an untracked file, with showUntrackedFiles=no"     MA-18/repo "in-use changes"
is "an open session in a folder inside, through a link" MA-19/repo "in-use session"
is "not started"                                       MA-20/repo "doubtful not-started"
is "develop merged into main, with no deploy config"   MA-21/repo "doubtful long-lived"
is "a branch that is no ticket's"                      "$SB/w/elsewhere" "doubtful no-ticket"
is "a merged ticket branch with no worktree"           branch:feat/MA-23 "safe merged"
is "a live branch with no commits is not listed"       branch:feat/spec ""
is "changes git was told to ignore"                    MA-24/repo "doubtful hidden"
is "locked"                                            MA-25/repo "in-use locked"
is "its .git is gone and its folder is not"            MA-26/repo "in-use broken"
is "its folder is gone"                                MA-27/repo "safe merged"
is "a merge halfway"                                   MA-28/repo "in-use midway"
is "several cherry-picks halfway"                      MA-29/repo "in-use midway"
is "renamed here: its remote name still counts"        MA-30/repo "doubtful remote-extra"
is "a repository in node_modules is a dependency"      MA-31/repo "safe merged"
is "a .env nobody configured to copy"                  MA-32/repo "doubtful at-risk"
is "an open session tied to the ticket, elsewhere"     MA-33/repo "in-use session"
is "a .env inside an ignored folder"                   MA-34/repo "doubtful at-risk"
is "a session allowed to work on the ticket"           MA-35/repo "in-use session"
is "cut from another branch: its PR is not this one's" MA-36/repo "doubtful not-merged"
is "an open PR from the user's own fork"               MA-37/repo "doubtful pr-open"
is "pushed under another name, with its PR open"       MA-38/repo "doubtful pr-open"
is "or with an open PR into it"                        MA-39/repo "doubtful targeted"
is "an .envrc is a .env too"                           MA-40/repo "doubtful at-risk"
is "but not a stranger's PR from a branch called the same" MA-41/repo "safe merged"
eq "the main checkout is not a row" "0" "$(jq --arg r "$R" '[.rows[] | select(.path == $r)] | length' "$SB/json")"
eq "closed sessions started there, or in a folder inside" "CLOSED-1 CLOSED-SUB" "$(jq -r '.rows[] | select(.id == "MA-1/repo") | .closed_sessions | join(" ")' "$SB/json")"
hasnt "the content of a .env is never printed" "SECRET" "$(cat "$SB/json" "$SB/nologin")"
eq "and nothing was changed" "$BEFORE" "$(refs)"

[ -z "${TIMING:-}" ] || echo "lists: ${SECONDS}s"
echo "═══ without the host ═══"
has "it says how to log in" "gh is not logged in: run \`gh auth login\`" "$(cat "$SB/nologin")"
has "what git confirms is still merged" "feat/MA-1: merged" "$(cat "$SB/nologin")"
has "a squash is left to look at" "feat/MA-2: not merged" "$(cat "$SB/nologin")"

echo "═══ one ticket, other answers ═══"
one() { bash "$C" --json "$1" | jq -r '[.rows[] | .id + " " + .class] | join(",")'; }
eq "one ticket, whatever the case" "MA-1/repo safe" "$(one ma-1)"
eq "from inside a worktree, that one is in use" "MA-1/repo in-use" "$(cd "$W/MA-1/repo" && one MA-1)"
has "a folder that is gone is said" "feat/MA-27, its folder is gone: merged" "$(bash "$C" MA-27)"
has "nothing to show" "No worktrees to clean." "$(bash "$C" MA-999)"
echo 'echo "{\"error\": \"x\"}"; exit 0' > "$SB/gh-fails"; : > "$SB/gh-calls"
OUT="$(bash "$C" MA-1)"; has "an answer in another shape falls back to git" "decided from git only" "$OUT"
eq "and is asked once" "1" "$(wc -l < "$SB/gh-calls" | tr -d ' ')"; rm "$SB/gh-fails"
mv "$SB/remote" "$SB/away"; OUT="$(bash "$C" MA-1)"; mv "$SB/away" "$SB/remote"
has "a remote that does not answer is said" "the base may be stale" "$OUT"
has "and the row is not given as clean" "origin did not answer: it may have" "$OUT"
printf '#!/bin/bash\ncase "$*" in *ls-remote*|*fetch*) sleep 60 ;; esac\nexec %s "$@"\n' "$(command -v git)" > "$SB/bin/git"; chmod +x "$SB/bin/git"
: > "$SB/gh-calls"; T0=$SECONDS; OUT="$(bash "$C" MA-1)"; T1=$((SECONDS - T0)); rm "$SB/bin/git"; hash -r
eq "a server that hangs is waited for once" "yes" "$([ "$T1" -lt 20 ] && echo yes || echo "$T1 s")"
eq "and its host is not asked either" "0 1" "$(wc -l < "$SB/gh-calls" | tr -d ' ') $(printf '%s' "$OUT" | grep -c 'decided from git only')"
printf '#!/bin/bash\ncase "$*" in *branch.feat/MA-1.merge*) sleep 30 ;; esac\nexec %s "$@"\n' "$(command -v git)" > "$SB/bin/git"; chmod +x "$SB/bin/git"
OUT="$(bash "$C" --json MA-1 | jq -r '.rows[].class')"; rm "$SB/bin/git"; hash -r
eq "a git call that hangs leaves that row to look at" "doubtful" "$OUT"
echo broken > "$HOME/.claude/sessions/$LIVE.json"
has "a session file that cannot be read leaves every row in use" "MA-1/repo in-use" "$(one MA-1)"
mv "$HOME/.claude/sessions" "$SB/s"; has "so does having none" "MA-1/repo in-use" "$(one MA-1)"; mv "$SB/s" "$HOME/.claude/sessions"
eq "outside a repo" "2" "$(cd "$SB" && bash "$C" >/dev/null 2>&1; echo $?)"
eq "a wrong option is a usage error" "2" "$(bash "$C" --nope >/dev/null 2>&1; echo $?)"
eq "a command that hangs is stopped, children included" "stopped" "$(python3 -I -B -c '
import sys, time; sys.path.insert(0, sys.argv[1]); import wf_clean_git as g
t = time.time()
try: g.run(["bash", "-c", "sleep 20 & sleep 20"], timeout=1)
except g.Failed: print("stopped" if time.time() - t < 5 else "late")' "$REPO/scripts")"
eq "the CLI comes from the host, not from the owner" "gh gh glab glab  gh" "$(python3 -I -B -c '
import sys; sys.path.insert(0, sys.argv[1]); from wf_clean_host import tool_for as t
print(t("https://github.com/o/r.git"), t("git@github-work:o/r"), t("git@gitlab.x.com:github/r.git"), t("https://u:p@gitlab.com/o/r"), t("/srv/github/r"), t("x", "github"))' "$REPO/scripts")"
printf '#!/bin/bash\n[ "$*" != "config get api_host --host git.own.com" ] || echo git.own.com\n' > "$SB/bin/glab"; chmod +x "$SB/bin/glab"
eq "a GitLab with another name, when glab knows it" "glab  " "$(python3 -I -B -c '
import sys; sys.path.insert(0, sys.argv[1]); from wf_clean_host import tool_for as t
print(t("https://me@git.own.com/o/r"), t("https://git.other.com/o/r"), t("/srv/r"))' "$REPO/scripts")"
eq "glab in the same shape; an open one from a fork may be the user's" "3 merged h main m False|4 open h x  False" "$(python3 -I -B -c '
import sys; sys.path.insert(0, sys.argv[1]); import wf_clean_host as h
print("|".join("%s %s %s %s %s %s" % (p["number"], p["state"], p["head"], p["target"], p["merge"], p["fork"]) for p in h._shaped("glab", [
  {"iid": 3, "state": "merged", "sha": "h", "target_branch": "main", "merge_commit_sha": "m", "source_project_id": 1, "target_project_id": 1},
  {"iid": 4, "state": "opened", "sha": "h", "target_branch": "x", "merge_commit_sha": None, "source_project_id": 2, "target_project_id": 1}])))' "$REPO/scripts")"
eq "no __pycache__ written next to the scripts" "" "$(find "$REPO/scripts" -name __pycache__ -newer "$SB/prs.json")"

echo "═══════════════════════════"
echo "  ✅ $PASS   ❌ $FAIL"
[ "$FAIL" -eq 0 ]
