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
export WF_SESSIONS_PAUSE=0 WF_SESSIONS_OSASCRIPT="$SB/osascript"
printf '#!/bin/bash\nshift 2\nprintf "%%s\\n" "$1" >> "%s/opened"\n' "$SB" > "$SB/osascript"; chmod +x "$SB/osascript"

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
bash -c 'exec -a claude sleep 60' & LIVE=$!
sleep 0.3
printf '{"pid": %s, "sessionId": "mass-a"}' "$LIVE" > "$HOME/.claude/sessions/1.json"
hasnt "a running session is never reopened" "resume mass-a" "$(bash "$S" restore --dry-run)"
has "and is listed as open" "BC-1  (open now, 1 uncommitted)" "$(bash "$S")"
kill "$LIVE"; wait "$LIVE" 2>/dev/null; rm "$HOME/.claude/sessions/1.json"

R="$(bash "$S" restore alpha)"; RC=$?
eq  "restore of one project opens only its sessions" \
    "cd $SB/alpha && { update_terminal_cwd 2>/dev/null; claude --resume mass-a; }
cd $HOME && { update_terminal_cwd 2>/dev/null; claude --resume mass-home; }" "$(cat "$SB/opened")"
eq  "and succeeds" "0" "$RC"
has "it says how to restore the rest" "restore --at \"$(at 3600)\"" "$R"
has "an unknown project is said" "Nothing to restore for nope." "$(bash "$S" restore nope)"

# What restoring leaves: the reopened ones have a new mtime, one of the close remains.
rm "$HOME"/.claude/projects/*/mass-gone.jsonl
session mass-a 10 BC-1 "$SB/alpha"; session mass-home 300 BC-2 "$HOME" "$SB/alpha"
D="$(bash "$S" restore --dry-run --at "$(at 3600)")"
has   "--at finds the last one left of a close" "resume mass-quote" "$D"
hasnt "and not the ones of an older close" "resume old-" "$D"

echo "═══════════════════════════"
echo "  ✅ $PASS   ❌ $FAIL"
cd /; rm -rf "$SB"
[ "$FAIL" -eq 0 ]
