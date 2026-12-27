#!/bin/bash
#
# Validates wf-sessions.sh against invented transcripts in a temporary HOME. It opens no
# window: restore runs with --dry-run, or with a fake osascript that records its arguments.
#
# Usage:  ./tests/test-sessions.sh   (PYTHON=/usr/bin/python3 to pin the interpreter)

REPO="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO/scripts/wf-sessions.sh"
SB="$(mktemp -d)"; SB="$(cd "$SB" && pwd -P)"; cd "$SB" || exit 1
PASS=0; FAIL=0
ok()    { echo "  ✅ $1"; PASS=$((PASS+1)); }
bad()   { echo "  ❌ $1 — got: '$3', expected: '$2'"; FAIL=$((FAIL+1)); }
eq()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
has()   { if printf '%s' "$3" | grep -qF -- "$2"; then ok "$1"; else bad "$1" "contains $2" "$3"; fi; }
hasnt() { if printf '%s' "$3" | grep -qF -- "$2"; then bad "$1" "without $2" "$3"; else ok "$1"; fi; }

if [ -n "${PYTHON:-}" ]; then mkdir -p "$SB/bin"; ln -s "$PYTHON" "$SB/bin/python3"; PATH="$SB/bin:$PATH"; fi
export HOME="$SB/home"; mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions"
export WF_SESSIONS_PAUSE=0 WF_SESSIONS_WAIT=0 WF_SESSIONS_OSASCRIPT="$SB/osascript" WF_SESSIONS_ITERM="$SB/iTerm.app"
# Fake openers record what they open and, as a claude that starts, register it as running (a real
# process named claude). With "$SB/hang" the claude process is there but never registers.
bash -c 'exec -a claude sleep 600' > /dev/null 2>&1 & STARTED=$!
cat > "$SB/start" << EOF
#!/bin/bash
id="\${1##*resume }"; id="\${id%%;*}"
if [ -e "$SB/hang" ]; then bash -c 'exec -a "\$1" cat' _ "claude --resume \$id" <> "$SB/fifo" > /dev/null 2>&1 & echo \$! >> "$SB/hang"; sleep 0.2; exit; fi
printf '{"pid": $STARTED, "sessionId": "%s"}' "\$id" > "$HOME/.claude/sessions/s-\$id.json"
EOF
printf '#!/bin/bash\nshift 2\nprintf "%%s\\n" "$1" >> "%s/opened"\nbash "%s/start" "$1"\n' "$SB" "$SB" > "$SB/osascript"; chmod +x "$SB/osascript"
mkfifo "$SB/fifo"
forget() { rm -f "$HOME"/.claude/sessions/s-*.json; }

NOW="$(date +%s)"
session() {  # <id> <seconds ago> <title> <launch folder> [last cwd] [entrypoint]
  python3 - "$NOW" "$@" << 'PY'
import json, os, re, sys
now, sid, ago, title, launch = sys.argv[1:6]
last = sys.argv[6] if len(sys.argv) > 6 and sys.argv[6] else launch
entry = sys.argv[7] if len(sys.argv) > 7 else "cli"
d = os.path.join(os.environ["HOME"], ".claude/projects", re.sub("[^A-Za-z0-9]", "-", launch))
os.makedirs(d, exist_ok=True)
p = os.path.join(d, sid + ".jsonl")
with open(p, "w") as f:
    for c in (launch, last):
        f.write(json.dumps({"type": "user", "cwd": c, "entrypoint": entry}) + "\n")
    f.write("not json\n[1]\n" + json.dumps({"type": "custom-title", "customTitle": title}) + "\n")
t = int(now) - int(ago)
os.utime(p, (t, t))
PY
}
at() { python3 -c 'import sys,time; print(time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(int(sys.argv[1]))))' "$((NOW - $1))"; }

mkdir -p "$SB/alpha" "$SB/it's \"b\" \$x" "$SB/gamma"
git init -q "$SB/alpha"; touch "$SB/alpha/new"
echo "═══ wf-sessions ═══"
claude_as() { bash -c 'exec -a claude sleep 60' > /dev/null & LIVE=$!; sleep 0.3; }   # a fake running claude
bye()       { kill "$LIVE"; wait "$LIVE" 2>/dev/null; rm -f "$HOME/.claude/sessions/1.json"; }
eq  "no sessions at all" "No sessions found." "$(bash "$S")"

session lone-new   100    LONE-1  "$SB/gamma"
session sdk-1      1000   SDK-1   "$SB/gamma" "" sdk-cli
session sdk-2      1001   SDK-2   "$SB/gamma" "" sdk-cli
session mass-a     3600   BC-1    "$SB/alpha"
session mass-home  3601   BC-2    "$HOME" "$SB/alpha"
session mass-quote 3650   BC-3    "$SB/it's \"b\" \$x"
session mass-gone  3651   BC-4    "$SB/deleted"
session old-1      90000  OLD-1   "$SB/alpha"
session old-2      90001  OLD-2   "$SB/alpha"

L="$(bash "$S")"
eq  "one heading for a project's sessions" "1" "$(printf '%s\n' "$L" | grep -cx alpha)"
eq  "the mass close is marked, a lone close, headless runs and an older one are not" \
    "BC-1 BC-2 BC-3 BC-4 " "$(printf '%s\n' "$L" | grep '^  \*' | awk '{print $4}' | sort | tr '\n' ' ')"
has "a lone close is still listed" "LONE-1" "$L"
hasnt "a headless run is not" "SDK-" "$L"
has "uncommitted changes are counted" "BC-1  (1 uncommitted)" "$L"
eq  "the list of one project" "alpha" "$(bash "$S" list ALPHA | grep -v '^ \|^$\|^\*')"

D="$(bash "$S" restore --dry-run)"; RC=$?
has "launched from its launch folder, not the last cwd" "cd $HOME && { update_terminal_cwd 2>/dev/null; claude --resume mass-home; }" "$D"
has "under the project of its last cwd" "alpha · BC-2" "$D"
has "a missing folder is reported" "BC-4: its launch folder is gone: $SB/deleted" "$D"
eq  "and fails the run" "1" "$RC"
hasnt "a missing folder is not opened" "resume mass-gone" "$D"
eq  "a dry run opens nothing" "" "$(cat "$SB/opened" 2>/dev/null)"
CMD="$(printf '%s\n' "$D" | grep 'resume mass-quote' | sed 's/&&.*/\&\& pwd/')"
eq  "a folder with spaces and quotes survives the shell" "$SB/it's \"b\" \$x" "$(bash -c "$CMD")"

printf '{"pid": %s, "sessionId": "mass-a"}' "$$" > "$HOME/.claude/sessions/1.json"
has "a leftover session file whose process is not claude does not count" "resume mass-a" "$(bash "$S" restore --dry-run)"
claude_as
printf '{"pid": %s, "sessionId": "mass-a"}' "$LIVE" > "$HOME/.claude/sessions/1.json"
hasnt "a running session is never reopened" "resume mass-a" "$(bash "$S" restore --dry-run)"
has "and is listed as open" "BC-1  (open now, 1 uncommitted)" "$(bash "$S")"
printf '{"pid": %s, "sessionId": "mass-a", "procStart": "%s"}' "$LIVE" "$(TZ=UTC LC_ALL=C ps -o lstart= -p "$LIVE")" > "$HOME/.claude/sessions/1.json"
hasnt "nor one whose start time matches" "resume mass-a" "$(bash "$S" restore --dry-run)"
sleep 60 & OTHER=$!
printf '{"pid": %s, "sessionId": "mass-a", "procStart": "%s"}' "$OTHER" "$(TZ=UTC LC_ALL=C ps -o lstart= -p "$OTHER")" > "$HOME/.claude/sessions/1.json"
hasnt "whatever name it runs under" "resume mass-a" "$(bash "$S" restore --dry-run)"
kill "$OTHER"; wait "$OTHER" 2>/dev/null
printf '{"pid": %s, "sessionId": "mass-a", "procStart": "Mon Jan  5 10:00:00 2026"}' "$LIVE" > "$HOME/.claude/sessions/1.json"
has "a leftover file whose pid is another claude now does not count" "resume mass-a" "$(bash "$S" restore --dry-run)"
bye

R="$(bash "$S" restore alpha)"; RC=$?
eq  "restore of one project opens only its sessions" \
    "cd $SB/alpha && { update_terminal_cwd 2>/dev/null; claude --resume mass-a; }
cd $HOME && { update_terminal_cwd 2>/dev/null; claude --resume mass-home; }" "$(cat "$SB/opened")"
eq  "and succeeds" "0" "$RC"
forget
has "it says how to restore the rest" "restore --at \"$(at 3651)..$(at 3600)\"" "$R"
has "an unknown project is said" "Nothing to restore for nope." "$(bash "$S" restore nope)"

# What restoring leaves: the reopened ones have a new mtime, one of the close remains.
rm "$HOME"/.claude/projects/*/mass-gone.jsonl
session mass-a 10 BC-1 "$SB/alpha"; session mass-home 300 BC-2 "$HOME" "$SB/alpha"
D="$(bash "$S" restore --dry-run --at "$(at 3651)..$(at 3600)")"
has   "--at finds the last one left of a close" "resume mass-quote" "$D"
hasnt "and not the ones of an older close" "resume old-" "$D"

# Reopened sessions leave a hole over 60 s in the close; --at still takes what is on both sides.
rm -rf "$HOME/.claude/projects"
session far-1 7200 FAR-1 "$SB/alpha"; session far-2 7250 FAR-2 "$SB/alpha"; session far-3 7300 FAR-3 "$SB/gamma"
AT="$(bash "$S" restore --dry-run alpha | sed -n 's/.*(--at "\(.*\)").*/\1/p')"
eq  "the dry run prints the times of the whole close" "$(at 7300)..$(at 7200)" "$AT"
session far-1 10 FAR-1 "$SB/alpha"; session far-2 200 FAR-2 "$SB/alpha"
has "what is left across a hole is found" "resume far-3" "$(bash "$S" restore --dry-run --at "$AT")"
eq  "a wrong --at is a usage error" "2" "$(bash "$S" restore --dry-run --at yesterday >/dev/null 2>&1; echo $?)"

# Opened by hand while the restore runs: the fake opener registers the second one as running.
forget; rm -rf "$HOME/.claude/projects"; rm "$SB/opened"; claude_as
session dup-1 7200 DUP-1 "$SB/alpha"; session dup-2 7201 DUP-2 "$SB/alpha"
printf 'printf %s > "%s"\n' "'{\"pid\": $LIVE, \"sessionId\": \"dup-2\"}'" "$HOME/.claude/sessions/1.json" >> "$SB/osascript"
R="$(bash "$S" restore)"
has "a session opened during the restore is skipped" "DUP-2: already open" "$R"
eq  "and only the other one was opened" "1" "$(grep -c resume "$SB/opened")"
bye; forget

rm -rf "$HOME/.claude/projects"
session moved 7200 MOVED-1 "$SB/alpha" "$SB/removed-worktree"; session mixed 7201 MIXED-1 "$SB/alpha"
session homed 7202 HOMED-1 "$HOME" "$SB/.worktrees/T-1/alpha/scripts"
session gone-repo 7203 GONE-1 "$SB/omega" "$SB/omega/src"
session claude-wt 7204 CWT-1 "$HOME" "$SB/alpha/.claude/worktrees/T-1"
session subdir 7204 SUB-1 "$HOME" "$SB/alpha/dist"
session launch-wt 7205 LWT-1 "$SB/alpha/.claude/worktrees/T-2" "$SB/temp-gone"
session wandered 7205 WANDER-1 "$SB/gamma" "$SB/removed"
W="$(ls "$HOME"/.claude/projects/*/wandered.jsonl)"
{ echo "{\"cwd\": \"$SB/alpha\"}"; echo "{\"cwd\": \"$SB/removed\"}"; echo '{"entrypoint": "claude-vscode"}'; } >> "$W"
python3 -c 'import os,sys; os.utime(sys.argv[1], (int(sys.argv[2]),)*2)' "$W" $((NOW - 7205))
echo '{"type": "user", "entrypoint": "sdk-cli"}' >> "$(ls "$HOME"/.claude/projects/*/mixed.jsonl)"
python3 -c 'import os,sys; os.utime(sys.argv[1], (int(sys.argv[2]),)*2)' "$(ls "$HOME"/.claude/projects/*/mixed.jsonl)" $((NOW - 7201))
D="$(bash "$S" restore --dry-run alpha)"
has "a session whose last folder is gone stays in its launch project" "alpha · MOVED-1" "$D"
has "one closed with the others after a claude -p is still in the close" "alpha · MIXED-1" "$D"

has "one launched from home keeps the name of its removed worktree's repo" "alpha · HOMED-1" "$D"

has "and so does one under .claude/worktrees" "alpha · CWT-1" "$D"
D="$(bash "$S" restore --dry-run)"
has "a removed repo keeps its name, not its subfolder's" "omega · GONE-1: its launch folder is gone" "$D"
has "a folder only visited does not decide; another interactive client is no headless run" "gamma · WANDER-1" "$D"

has "a deleted subfolder does not hide its repo" "alpha · SUB-1" "$D"
has "nor does a removed launch worktree" "alpha · LWT-1: its launch folder is gone" "$D"

# Two sessions continued with claude -p, later than the close: written together, not closed together.
for i in 1 2; do
  session "p-$i" 600 "HEADLESS-$i" "$SB/alpha"; P="$(ls "$HOME"/.claude/projects/*/"p-$i.jsonl")"
  echo '{"type": "user", "entrypoint": "sdk-cli"}' >> "$P"
  python3 -c 'import os,sys; os.utime(sys.argv[1], (int(sys.argv[2]),)*2)' "$P" $((NOW - 600))
done
D="$(bash "$S" restore --dry-run)"
hasnt "headless runs over interactive sessions are not a mass close" "HEADLESS-" "$D"
has   "and do not hide the real one" "MOVED-1" "$D"
has   "but they are listed" "HEADLESS-1" "$(bash "$S")"
session lone 590 LONE-2 "$SB/alpha"
hasnt "nor are they with one session closed alone" "LONE-2" "$(bash "$S" restore --dry-run)"

# Home as a git repo (dotfiles) is no project for what was deleted under it.
rm -rf "$HOME/.claude/projects"; git init -q "$HOME"; mkdir -p "$HOME/ws/alpha" "$SB/locked"; git init -q "$HOME/ws/alpha"
session dot-1 7200 DOT-1 "$HOME/ws/alpha" "$HOME/ws/tmp"
session lock-1 7201 LOCK-1 "$HOME/ws/alpha" "$SB/locked/x/y"
chmod 000 "$SB/locked"
D="$(bash "$S" restore --dry-run)"
chmod 755 "$SB/locked"
has "with home as a repo, a deleted folder leaves the session in its launch project" "alpha · DOT-1" "$D"
has "a folder that cannot be read does not drop the session" "alpha · LOCK-1" "$D"

# iTerm2: one window per project, one tab per session. The fake opener records "[window asked for]
# session" and returns the window: the one asked for, or a new one when none, or when it is closed.
rm -rf "$HOME/.claude/projects" "$HOME/.git"; mkdir "$SB/iTerm.app"
cat > "$SB/osascript" << EOF
#!/bin/bash
id="\${3##*resume }"; id="\${id%%;*}"
bash "$SB/start" "\$3"
[[ "\$2" == *iterm2* ]] || { echo "terminal \$id" >> "$SB/opened"; exit; }
echo "[\$4] \$id" >> "$SB/opened"
if [ -n "\$4" ] && [ ! -e "$SB/closed-\$4" ]; then echo "\$4"; else echo x >> "$SB/windows"; echo \$(wc -l < "$SB/windows"); fi
EOF
session it-1 7200 IT-1 "$SB/alpha"; session it-2 7201 IT-2 "$SB/gamma"
session it-3 7202 IT-3 "$SB/alpha"; session it-4 7203 IT-4 "$SB/gamma"; session it-5 7204 IT-5 "$SB/alpha"
opened() { forget; rm -f "$SB/opened" "$SB/windows"; bash "$S" restore "$@" > "$SB/out" 2>&1; tr '\n' ' ' < "$SB/opened"; }
eq  "in iTerm2, interleaved sessions go to one window per project" \
    "[] it-1 [1] it-3 [1] it-5 [] it-2 [2] it-4 " "$(opened)"
has "and it says where they open" "in iTerm2" "$(cat "$SB/out")"
touch "$SB/closed-1"
eq  "a window closed meanwhile gives a new one, which the next tab uses" "[] it-1 [1] it-3 [2] it-5 " "$(opened alpha)"
rm "$SB/closed-1"
T="terminal it-1 terminal it-2 terminal it-3 terminal it-4 terminal it-5 "
eq  "--app terminal opens Terminal windows, in the order of the close" "$T" "$(opened --app terminal)"
forget
has "and the dry run says it" "in Terminal" "$(bash "$S" restore --dry-run --app terminal 2>&1)"
rmdir "$SB/iTerm.app"
eq  "without iTerm2, Terminal" "$T" "$(opened)"
has "--app iterm uses iTerm2 wherever it is" "[1] it-3" "$(opened --app iterm)"

# The tab opens but claude does not start: macOS is asking for the folder, for example.
# Its process is looked for in the whole machine: ids of this run only.
forget; rm -rf "$HOME/.claude/projects"; touch "$SB/hang"; rm "$SB/opened"
for i in 1 2 3; do session "hung-$$-$i" $((7200 + i)) "HUNG-$i" "$SB/alpha"; done
mkdir -p "$SB/one"; cp "$REPO"/scripts/* "$SB/one/" 2>/dev/null
printf '#!/bin/bash\necho 2\n' > "$SB/one/wf-resources.sh"
R="$(bash "$SB/one/wf-sessions.sh" restore 2>&1)"; RC=$?
eq  "claude does not start: no batch after the first" "2" "$(wc -l < "$SB/opened" | tr -d ' ')"
has "each one is named" "HUNG-2: opened, but Claude has not started" "$R"
eq  "and the run fails" "1" "$RC"
kill $(cat "$SB/hang"); rm "$SB/hang"
# cat, which needs no argument, on a fifo nobody writes to: the command line is the one given.
hung() { bash -c 'exec -a "$1" cat' _ "$1" <> "$SB/fifo" > /dev/null 2>&1 & HUNG=$!; sleep 0.3; }
unhang() { kill "$HUNG"; wait "$HUNG" 2>/dev/null; rm -f "$HOME/.claude/sessions/$HUNG.json"; }
again() { forget; : > "$SB/opened"; R="$(bash "$SB/one/wf-sessions.sh" restore 2>&1)"; RC=$?; }
hung "claude --resume hung-$$-1"; again
eq  "with one still stuck, running it again opens nothing" "1/" "$RC/$(cat "$SB/opened")"
has "and names it" "HUNG-1: opened, but Claude has not started" "$R"
echo '{"other": "format"}' > "$HOME/.claude/sessions/$HUNG.json"; again
eq  "one with a session file of its own has started, even if unreadable" "0/2" "$RC/$(wc -l < "$SB/opened" | tr -d ' ')"
touch -t 202001010000 "$HOME/.claude/sessions/$HUNG.json"; again
eq  "a file older than the process is another one's, left by a crash" "1/" "$RC/$(cat "$SB/opened")"
unhang; hung "node /x/bin/claude --resume hung-$$-1"; again
has "a claude run by node counts too" "HUNG-1: opened, but" "$R"
unhang; hung "claude --some-flag --resume hung-$$-1"; again
eq  "and one with the flags of an alias" "1/" "$RC/$(cat "$SB/opened")"
for c in "claude --resume other look at claude --resume hung-$$-1" "claude -p --output-format json --resume hung-$$-1"; do
  unhang; hung "$c"; again
  eq "but not: ${c%hung-*}" "0/3" "$RC/$(wc -l < "$SB/opened" | tr -d ' ')"
done
unhang; hung "claude --resume hung-$$-1"
(sleep 1; kill "$HUNG") & WF_SESSIONS_WAIT=4 again; wait "$HUNG" 2>/dev/null
eq  "one stuck before that ends during the wait is opened again" "0/3" "$RC/$(wc -l < "$SB/opened" | tr -d ' ')"
# One that ends at once: its tab opens, no process is left.
sed "s/^printf.*/[[ \$id == hung-$$-1 ]] || &/" "$SB/start" > "$SB/start2"; mv "$SB/start" "$SB/start1"; mv "$SB/start2" "$SB/start"
again; mv "$SB/start1" "$SB/start"
eq  "one that cannot start does not hold the rest" "1/3" "$RC/$(wc -l < "$SB/opened" | tr -d ' ')"
has "and is named" "HUNG-1: opened, but" "$R"; hasnt "alone" "HUNG-2: opened, but" "$R"
mv "$SB/start" "$SB/start1"; sed "s/^printf.*/[[ \$id == *-3 ]] \&\& &/" "$SB/start1" > "$SB/start"; again
eq  "nor do two in a row" "1/3" "$RC/$(wc -l < "$SB/opened" | tr -d ' ')"
# The second is opened elsewhere while the first is, gets stuck, and ends while the third opens.
session "hung-$$-4" 7204 HUNG-4 "$SB/alpha"; printf '#!/bin/bash\necho 1\n' > "$SB/one/wf-resources.sh"
{ cat "$SB/start1"; cat << EOF
case "\$id" in
  *-1) bash -c 'exec -a "claude --resume hung-$$-2" cat' <> "$SB/fifo" > /dev/null 2>&1 & echo \$! > "$SB/other"; sleep 0.3 ;;
  *-3) kill \$(cat "$SB/other") ;;
esac
EOF
} > "$SB/start"; again; mv "$SB/start1" "$SB/start"
has "one found open that ends before the check is still named" "HUNG-2: opened, but" "$R"
eq  "and the rest are opened" "1/3" "$RC/$(wc -l < "$SB/opened" | tr -d ' ')"

echo "═══ on ═══"
# The sessions of whoever runs the suite are real processes: ps must not show them.
mkdir -p "$SB/bin"; printf '#!/bin/bash\n/bin/ps "$@" | grep -v -- "--resume"\nexit 0\n' > "$SB/bin/ps"; chmod +x "$SB/bin/ps"
rm -f "$HOME"/.claude/sessions/*.json; mkdir -p "$HOME/.claude/workflow/session-tickets" "$SB/wt/sub" "$SB/wt-2"
open_as() {  # <id> <name> <folder> [pid]
  printf '{"pid": %s, "sessionId": "%s", "name": "%s", "cwd": "%s"}' "${4:-$STARTED}" "$1" "$2" "$3" > "$HOME/.claude/sessions/s-$1.json"; }
tied() { printf '%s' "$2" > "$HOME/.claude/workflow/session-tickets/$1.json"; }
on() { OUT="$(PATH="$SB/bin:$PATH" WF_SESSION_ID=me bash "$S" on "$@" 2>"$SB/err")"; RC=$?; }
on MA-50 "$SB/wt"; eq "on: nobody" "1/" "$RC/$OUT"
open_as a "Copy fix" "$SB/alpha"; tied a '{"ticket":"MA-50"}'
on MA-50; eq "on: a session tied to the ticket is named" "0/Copy fix" "$RC/$OUT"
on ma-50; eq "on: in any case" "0/Copy fix" "$RC/$OUT"
tied a '{"ticket":"MA-12","also":["MA-50"]}'
on MA-50; eq "on: one only allowed on it is not" "1/" "$RC/$OUT"
open_as b "In it" "$SB/wt/sub"; open_as c "Beside" "$SB/wt-2"
on MA-50 "$SB/wt"; eq "on: one standing in the worktree is, and not in a folder that starts alike" "0/In it" "$RC/$OUT"
printf 'broken{' > "$HOME/.claude/sessions/$STARTED.json"
on MA-50 "$SB/wt"; eq "on: named even with a doubt" "0/In it" "$RC/$OUT"
has "on: and the doubt is said" "cannot read the session file" "$(cat "$SB/err")"
rm "$HOME/.claude/sessions/s-b.json"
on MA-50 "$SB/wt"; eq "on: nobody found, but it cannot tell" "2/" "$RC/$OUT"
rm "$HOME/.claude/sessions/$STARTED.json"; open_as me "Me" "$SB/wt"; tied me '{"ticket":"MA-50"}'
on MA-50 "$SB/wt"; eq "on: the session that asks is left out" "1/" "$RC/$OUT"
sleep 0 & GONE=$!; wait "$GONE"; open_as d "Closed" "$SB/wt" "$GONE"
on MA-50 "$SB/wt"; eq "on: a closed one is left out" "1/" "$RC/$OUT"
# Resumed and not registered yet, as one waiting for macOS to grant access to its folder.
starting() { session "$1" 10 "$1" "$SB/wt"; cp "$SB/bin/ps" "$SB/ps.keep"
  printf 'case "$*" in *command=*) echo "99999 Mon Jan  5 10:00:00 2026 claude --resume %s" ;; esac\n' "$1" > "$SB/ps.add"
  { echo '#!/bin/bash'; cat "$SB/ps.add"; tail -n +2 "$SB/ps.keep"; } > "$SB/bin/ps"; }
rm "$HOME/.claude/sessions/s-me.json"
starting start-1; on MA-50 "$SB/wt"; eq "on: one still starting there is named" "0/start-1" "$RC/$OUT"; cp "$SB/ps.keep" "$SB/bin/ps"
starting me; on MA-50 "$SB/wt"; eq "on: unless it is the one that asks" "1/" "$RC/$OUT"; cp "$SB/ps.keep" "$SB/bin/ps"
on; eq "on: no ticket is a usage error" "2" "$RC"
mv "$HOME/.claude/sessions" "$SB/no-sessions"
on MA-50; eq "on: without the sessions folder it cannot tell" "2/" "$RC/$OUT"
mv "$SB/no-sessions" "$HOME/.claude/sessions"

echo "═══════════════════════════"
echo "  ✅ $PASS   ❌ $FAIL"
kill "$STARTED"; wait "$STARTED" 2>/dev/null; cd /; rm -rf "$SB"
[ "$FAIL" -eq 0 ]
