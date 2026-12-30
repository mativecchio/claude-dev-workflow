#!/bin/bash
#
# wf-session-guard — keeps a session on its own ticket (scripts/wf-session.sh).
#
#   PreToolUse (Edit, Write, MultiEdit, NotebookEdit, Bash)
#     The first change made in a ticket's checkout ties the session to that
#     ticket. A later change in another ticket's checkout asks the user first:
#     the session that owns that ticket should make it, or be asked to through
#     a queued wait. Edits are judged by the file's checkout; Bash by the
#     directory it runs in and the `cd <dir>` / `git -C <dir>` it names, and a
#     redirect only by the file it writes. Reading
#     another ticket's files is never stopped, and an edit inside a ticket's
#     folder (the main checkout's .claude/workflow/<ticket>/) neither ties nor
#     asks: every ticket's notes live there, whatever branch that checkout is on.
#
#   UserPromptSubmit
#     Names the session after its ticket, as /rename would, so other sessions
#     can address it with SendMessage and the user sees the ticket in the session
#     list. A session not tied to a ticket yet is named once, after its checkout's:
#     going to read in another checkout does not rename it, or two sessions would
#     answer to one name. A name the user gave is kept: the last title in
#     the transcript is replaced only when this hook gave it, to this session or
#     to the one it was inherited from (/clear, a fork), and no /rename here
#     typed it.
#
# It asks, it never blocks. Fail-open: any error exits 0 with no output.
# WF_SESSION_GUARD=ask (default) | observe (only records session_cross) | off

MODE="${WF_SESSION_GUARD:-ask}"
[ "$MODE" = "off" ] && exit 0
command -v jq >/dev/null 2>&1 || exit 0
INPUT="$(cat)"; [ -n "$INPUT" ] || exit 0

LIB="$(dirname "$0")/../scripts/wf-session.sh"
[ -f "$LIB" ] || exit 0
WS_LIB="$(cd "$(dirname "$0")/../scripts" 2>/dev/null && pwd)/wf-lib.sh"   # read by ws_pattern
# Load the functions only: wf-session.sh's main part runs on its first argument.
# shellcheck source=../scripts/wf-session.sh
eval "$(sed -n '/^# ── main/q;p' "$LIB")" 2>/dev/null || exit 0

jget() { printf '%s' "$INPUT" | jq -r "$1 // empty" 2>/dev/null; }

SID="$(jget '.session_id')"; [ -n "$SID" ] || exit 0
EVENT="$(jget '.hook_event_name')"
CWD="$(jget '.cwd')"; [ -n "$CWD" ] || CWD="$PWD"

# Whether this hook gave a title to some session. One jq per record, so a
# corrupt one cannot hide the others.
hook_title() {  # hook_title <title>
  local f
  while IFS= read -r f; do
    [ "$(jq -r '.titled // empty' "$f" 2>/dev/null)" = "$1" ] && return 0
  done < <(grep -lF -- "\"$1\"" "$SESS_DIR"/*.json 2>/dev/null)
  return 1
}

# Whether the user typed a title with /rename: the transcript keeps the command
# with its argument. Only a string content counts, not a tool result quoting one.
typed_title() {  # typed_title <title> <transcript>
  grep -F '<command-name>/rename<' "$2" 2>/dev/null |
    jq -r --arg a "<command-args>$1</command-args>" '(.content? // .message.content?) |
      select(type == "string" and startswith("<command-name>/rename<") and contains($a)) | "yes"' 2>/dev/null |
    grep -q yes
}

if [ "$EVENT" = "UserPromptSubmit" ]; then
  F="$(ws_session_file "$SID")"
  TITLED="$(jq -r '.titled // empty' "$F" 2>/dev/null)"
  if ! T="$(ws_bound "$SID" 2>/dev/null)"; then
    [ -z "$TITLED" ] || exit 0
    T="$(ws_ticket_of "$CWD" 2>/dev/null)" || exit 0
  fi
  [ "$TITLED" = "$T" ] && exit 0
  TP="$(jget '.transcript_path')"
  LAST=""
  if [ -n "$TP" ] && [ -f "$TP" ]; then
    LAST="$(grep -F '"type":"custom-title"' "$TP" 2>/dev/null |
      jq -r 'select(.type == "custom-title") | .customTitle // empty' 2>/dev/null | tail -n 1)"
  fi
  # On the first prompt the transcript may not exist yet: a name given at launch
  # (claude -n) is only in the input. Titles Claude generates are not there.
  [ -n "$LAST" ] || LAST="$(jget '.session_title')"
  if [ -n "$LAST" ] && [ "$LAST" != "$TITLED" ]; then
    hook_title "$LAST" && ! typed_title "$LAST" "$TP" || exit 0
  fi
  ws_write_session "$SID" --arg t "$T" '.titled = $t' || exit 0
  jq -cn --arg t "$T" '{hookSpecificOutput:{hookEventName:"UserPromptSubmit", sessionTitle:$t}}'
  exit 0
fi

# Whether a file is inside some ticket's folder. The files directly under the
# tickets root (project.json, the improvement log) are shared, not a ticket's, and
# so is any other folder there: specs_root may be the top of a repo. A ticket's
# folder has its state.json, or is named after a ticket when it is just created.
in_ticket_folder() {  # in_ticket_folder <absolute path>
  local root dir rest name
  [ -L "$1" ] && return 1   # it writes wherever the link points
  root="$(ws_tickets_root "$CWD")" && root="$(cd "$root" 2>/dev/null && pwd -P)" || return 1
  dir="$(ws_existing_dir "$1")"
  rest="${1#"$dir"}"   # what does not exist yet: links and .. cannot be resolved there
  case "$rest/" in */../*) return 1 ;; esac
  dir="$(cd "$dir" 2>/dev/null && pwd -P)" || return 1
  name="$(printf '%s' "$dir$rest" | tr -s /)"
  case "$name" in "$root"/*/*) name="${name#"$root"/}"; name="${name%%/*}" ;; *) return 1 ;; esac
  [ -f "$root/$name/state.json" ] && return 0
  [ "$(ws_quick_key "$name" || ws_slice_of "$CWD" "$name" || ws_key "$name" "$(ws_pattern "$CWD")")" = "$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')" ]
}

# The files a command's redirects write, one per line. Quoted text,
# comments, arithmetic and heredoc bodies are skipped: a > there writes nothing.
# What runs inside $( ), backticks or `bash -c` is read. A relative path starts at
# the last cd; one that needs a variable or a substitution is left out.
redirect_files() {  # redirect_files <command> <cwd>
  printf '%s\n' "$1" | WS_CWD="$2" LC_ALL=C awk '
    function path(p) {
      if (var || p == "-") return ""
      if (p ~ /^\//) return p
      if (p ~ /^~\//) return ENVIRON["HOME"] substr(p, 2)
      return dir == "" ? "" : dir "/" p
    }
    function found(p) { if (p != "" && !seen[p]++) print p }
    # cmd is the command so far: cd, popd and eval count only where one starts, and
    # `bash -c` alone or behind a wrapper known to run it here, in this folder.
    function word_end(  script, stays, now) {
      if (!has) return
      if (heredoc) { ends[++n] = w; tabs[n] = (heredoc == 2) }
      else if (redir) {   # the redirect of a whole { }, loop, if or case opens where it began
        now = dir
        if (cmd ~ /^(}|fi|done|esac) /) dir = began[blocks + 1]
        if (cmd ~ /^eval /) dir = evaled
        found(path(w)); dir = now
      }
      else {
        if (cmd == "" && w ~ /^({|if|for|while|until|case|select)$/ && !pattern) began[++blocks] = dir
        else if (cmd == "" && w ~ /^(}|fi|done|esac)$/ && blocks && (!pattern || w == "esac")) blocks--
        if (cmd == "" && w == "eval") evaled = dir
        if (cmd == "pushd ") back = dir "\n" back
        if (cmd == "cd " || cmd == "pushd ") dir = path(w)
        else if (cmd == "" && w == "popd" && back != "") { dir = substr(back, 1, index(back, "\n") - 1); back = substr(back, length(dir) + 2) }
        else if (cmd == "eval " || (cmd ~ /^(([^ ]*\/)?(timeout|env|nice|sudo|xargs|find|nohup|exec|stdbuf|caffeinate) (.* )?)?([^ ]*\/)?(ba|da|z)?sh -[a-z]*c $/ && cmd !~ /[ \/](docker|podman|kubectl|ssh|-C|--chdir[^ ]*) /)) { script = w; stays = (cmd == "eval ") }
        if (w == "in" && cmd ~ /^case /) pattern = 1
        else if (w == "esac") pattern = 0
        if (cmd != "" || w !~ /^([{!]|then|do|else|elif|if|while|until|time|builtin|command|[A-Za-z_][A-Za-z0-9_]*=.*)$/) cmd = substr(cmd w " ", 1, 200)
      }
      w = ""; has = var = redir = heredoc = 0
      if (script != "") run(script, stays)
    }
    # Reads a script given as an argument; a cd in an eval outlives it.
    function run(script, stays,  line, lines, l, d, b, top, n0, done0) {
      open("run"); top = depth
      n0 = n; done0 = done; done = n   # a heredoc still to come is not the script
      lines = split(script, line, "\n")
      for (l = 1; l <= lines; l++) scan(line[l])
      d = dir; b = back
      while (depth >= top) shut()
      n = n0; done = done0
      if (stays) { dir = d; back = b }
    }
    # A subshell or a substitution: what is around it goes on when it closes.
    function open(k) {
      kind[++depth] = k; o_dir[depth] = dir; o_w[depth] = w; o_has[depth] = has; o_var[depth] = var
      o_redir[depth] = redir; o_cmd[depth] = cmd; o_q[depth] = q; o_back[depth] = back; o_pattern[depth] = pattern
      w = cmd = q = ""; has = var = redir = pattern = 0
    }
    function shut() {
      if (kind[depth] != "}" || !depth) word_end()
      cmd = ""; redir = 0
      if (pattern) { pattern = 0; return }   # case x in a)
      if (!depth) return
      dir = o_dir[depth]; w = o_w[depth]; has = o_has[depth]; var = o_var[depth]
      redir = o_redir[depth]; cmd = o_cmd[depth]; back = o_back[depth]; pattern = o_pattern[depth]; q = o_q[depth--]
    }
    # The position where (( ... )) ends; 0 when it does not end on its line.
    function arithmetic(t, i,  level, c) {
      for (; i <= length(t); i++) {
        c = substr(t, i, 1)
        if (c == "(") level++
        else if (c == ")" && --level == 1) return substr(t, i + 1, 1) == ")" ? i + 1 : 0
      }
      return 0
    }
    function scan(t,  len, i, c, d, e, rest) {
      if (n > done) {   # inside a heredoc
        if (tabs[done + 1]) sub(/^\t+/, "", t)
        if (t == ends[done + 1]) done++
        return
      }
      len = length(t)
      for (i = 1; i <= len; i++) {
        c = substr(t, i, 1); d = substr(t, i + 1, 1)
        if (q == "\047") { if (c == q) q = ""; else w = w c }
        else if (c == "\\") { if (i < len) { w = w (q != "" && d !~ /[$`"\\]/ ? c : "") d; has = 1 }; i++ }
        else if (c == "`") { if (depth && kind[depth] == c) shut(); else { has = var = 1; open(c) } }
        else if (c == "$") {
          has = var = 1; w = w c
          if (d == "(") {
            if (substr(t, i + 2, 1) == "(" && (e = arithmetic(t, i + 1))) i = e
            else { i++; open(")") }
          }
          else if (d == "{") {   # in quotes, a \047 is text in a default and a quote in a pattern
            e = (q != "" || (depth && kind[depth] == "}" && text[depth])) && substr(t, i + 2) ~ /^[A-Za-z0-9_@*#?!]+(\[[^]]*\])?:?[-=+?]/
            i++; open("}"); text[depth] = e
          }
        }
        else if (c == "\"") { q = (q == c ? "" : c); has = 1 }
        else if (q != "") w = w c
        else if (depth && kind[depth] == "}" && (c != "\047" || text[depth])) { if (c == "}") shut(); else { w = w c; has = 1 } }
        else if (c == "\047") { q = c; has = 1 }
        else if (c == "#" && !has) break
        else if (c == " " || c == "\t") word_end()
        else if (c == "(") {
          word_end(); redir = 0
          if (pattern) continue
          cmd = ""
          if (d == "(" && (e = arithmetic(t, i))) i = e
          else open(")")
        }
        else if (c == ")") shut()
        else if (c ~ /[;&|]/) { word_end(); cmd = ""; redir = 0; if (c d == ";;") { pattern = 1; i++ } }
        else if (c == "<") {
          word_end()
          if (substr(t, i, 3) == "<<<") i += 2
          else if (d == "<") { i++; heredoc = 1; if (substr(t, i + 1, 1) == "-") { heredoc = 2; i++ } }
        }
        else if (c == ">") {
          if (w ~ /^[0-9]+$/) { w = ""; has = 0 } else word_end()
          rest = substr(t, i + 1)
          if (rest ~ /^&[0-9-]/) i += 2                    # 2>&1
          else { redir = 1; if (rest ~ /^[>|&]/) i++ }     # >> >| >&file
        }
        else { w = w c; has = 1 }
      }
      if (q != "") w = w "\n"
      else if (substr(t, len) != "\\") { word_end(); cmd = "" }
    }
    BEGIN { dir = ENVIRON["WS_CWD"] }
    { scan($0) }' 2>/dev/null
}

TOOL="$(jget '.tool_name')"
TARGETS=()
case "$TOOL" in
  Edit|Write|MultiEdit|NotebookEdit)
    f="$(jget '.tool_input.file_path // .tool_input.notebook_path')"
    [ -n "$f" ] || exit 0
    case "$f" in /*) ;; *) f="$CWD/$f" ;; esac
    in_ticket_folder "$f" && exit 0
    TARGETS+=("$f") ;;
  Bash)
    cmd="$(jget '.tool_input.command')"
    # Only a command that changes something counts: git writes, in-place edits,
    # file moves. `cd other && git log` is reading, and reading another ticket's
    # checkout is fine, also when a redirect saves it elsewhere (below). The
    # forms of stash and tag that only list are taken out first. A bare `git
    # tag` is one, unless xargs or the like gives it names: that is a write.
    scan="$(printf '%s' "$cmd" | sed -E \
      -e 's/(git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?)[[:space:]]+(stash[[:space:]]+(list|show)([^[:alnum:]_-]|$)|tag[[:space:]]+(-l|--list))/\1 log\5/g' \
      -e 's/((xargs|parallel|-exec)[^;&|]*git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+)tag([[:space:]]|$)/\1commit\4/g' \
      -e 's/(git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?)[[:space:]]+tag[[:space:]]*([;&|)<>]|$)/\1 log\3/g')"
    if printf '%s' "$scan" | grep -qE \
      'git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+(commit|push|add|rm|mv|checkout|switch|reset|rebase|merge|cherry-pick|revert|restore|stash|pull|tag|am|apply)([[:space:];&)]|$)|sed[[:space:]][^;&|]*-i|(^|[;&|([:space:]])(rm|mv|cp|tee|touch|mkdir|ln|truncate|patch)[[:space:]]|slice\.sh'
    then
      TARGETS+=("$CWD")
      # Directories the command moves into or points git at.
      while IFS= read -r d; do
        [ -n "$d" ] || continue
        d="${d%\"}"; d="${d#\"}"; d="${d%\'}"; d="${d#\'}"
        case "$d" in "~"/*) d="$HOME/${d#"~/"}" ;; /*) ;; *) continue ;; esac
        TARGETS+=("$d")
      done < <(printf '%s' "$cmd" | grep -oE '(^|[;&|( ])(cd|pushd)[[:space:]]+[^;&| ]+|git[[:space:]]+-C[[:space:]]+[^;&| ]+' \
               | sed -E 's/^[;&|( ]?(cd|pushd)[[:space:]]+//; s/^git[[:space:]]+-C[[:space:]]+//' | head -5)
    fi
    case "$cmd" in *">"*)
      tops=$'\n'
      while IFS= read -r f; do
        top="$(git -C "$(ws_existing_dir "$f")" rev-parse --show-toplevel 2>/dev/null)" || continue
        in_ticket_folder "$f" && continue
        case "$tops" in *$'\n'"$top"$'\n'*) continue ;; esac   # one file per checkout is enough
        tops+="$top"$'\n'; TARGETS+=("$f")
      done < <(redirect_files "$cmd" "$CWD") ;;
    esac ;;
  *) exit 0 ;;
esac

BOUND="$(ws_bound "$SID" 2>/dev/null)" || BOUND=""

for target in "${TARGETS[@]}"; do
  T="$(ws_ticket_of "$target" 2>/dev/null)" || continue
  if [ -z "$BOUND" ]; then
    # The bash cwd at session start is often a main clone on its default
    # branch, which names no ticket; the first checkout that does names it.
    ws_bind "$SID" "$T" "first-change" >/dev/null 2>&1
    BOUND="$T"; continue
  fi
  ws_allowed "$SID" "$T" && continue

  mkdir -p "$WF_HOME" 2>/dev/null
  { jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg ticket "$BOUND" --arg other "$T" \
    --arg tool "$TOOL" --arg target "$target" --arg mode "$MODE" \
    '{ts:$ts, project:null, ticket:$ticket, subtask:null, stage:null, source:"hook",
      event:"session_cross", data:{other:$other, tool:$tool, target:$target, mode:$mode}}' >> "$WF_HOME/events.jsonl"; } 2>/dev/null
  [ "$MODE" = "ask" ] || exit 0

  why="This session works on $BOUND, and $target belongs to $T. The session of $T should make this change: queue it with \`wf-session.sh wait $T \"<what $BOUND needs>\"\` and tell that session (SendMessage to \"$T\"). If the user wants this session to do it anyway, they say yes here; for more than one change, run \`wf-session.sh allow $T\` after they agree."
  jq -cn --arg r "$why" '{hookSpecificOutput:{hookEventName:"PreToolUse", permissionDecision:"ask", permissionDecisionReason:$r}}'
  exit 0
done
exit 0
