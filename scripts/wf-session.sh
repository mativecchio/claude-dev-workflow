#!/bin/bash
#
# wf-session — one Claude Code session per ticket.
#
# With several tickets open at once, each in its own terminal and worktree,
# two things went wrong: the user lost track of which terminal was which ticket,
# and a session drifted into another ticket's worktree and changed it, so the
# spec of that ticket went stale behind the back of the session that owned it.
#
# The rule this script supports: a session works on one ticket. What it needs
# from another ticket is queued here and waited for, and the session that owns
# that ticket tells the waiting one when it is done (SendMessage between local
# sessions). The pieces:
#
#   statusline           the ticket of the session's checkout, in a colour of
#                        its own, for statusLine in settings.json
#   ticket [dir]         the ticket a checkout belongs to: from the worktree's
#                        path first (~/x/.worktrees/MA-12/app), then the branch
#   bind <ticket>        tie this session to a ticket (the guard hook also does
#                        it on the session's first change in a ticket checkout)
#   allow <ticket>       after the user agreed, let this session also change
#                        another ticket's checkout without asking again
#   whoami               the session's ticket and the tickets it may also touch
#   wait <on> <need> [--session <name>] [--for <ticket>]
#                        queue a dependency: this ticket waits on <on>
#   waiting [ticket]     open waits on a ticket (default: this session's)
#   waits                every open wait
#   done <id> [note]     close a wait; prints whom to tell
#   feature [--ticket T] [<key> [name] | --clear]
#                        the feature (spec or epic) this checkout's ticket
#                        belongs to: show, set or clear it
#   tickets [--feature <key>|none]
#                        this project's tickets with stage, branch and feature
#
# The session id comes from CLAUDE_CODE_SESSION_ID, which Claude Code exports to
# the commands it runs; the hook gets it in its input. State lives in
# ~/.claude/workflow/session-tickets/ and ~/.claude/workflow/waits.json, outside every
# project, since one ticket spans several repositories.
#
# The ticket pattern is the project's `ticket_pattern`, else the one in
# ~/.claude/workflow/config.json, else a generic KEY-123; matched case
# insensitively (branches are often lower case) and printed in upper case.
#
# PRINCIPLE: degrade, don't break. Without jq or git it prints nothing.

WF_HOME="${WF_HOME:-$HOME/.claude/workflow}"
SESS_DIR="$WF_HOME/session-tickets"   # sessions/ belongs to wf-telemetry.sh
WAITS="$WF_HOME/waits.json"

have_jq() { command -v jq >/dev/null 2>&1; }
# The guard loads these functions with eval, where BASH_SOURCE names the hook:
# it sets WS_LIB first. Installed, both scripts live in ~/.claude/scripts.
WS_LIB="${WS_LIB:-$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/wf-lib.sh}"
[ -f "$WS_LIB" ] || WS_LIB="$HOME/.claude/scripts/wf-lib.sh"

# The project config of a checkout: its own when committed (it differs per
# branch), else the main checkout's — the same rule as wf-lib.sh wf_config_file.
ws_config_file() {
  local dir="${1:-$PWD}" top common main
  top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || return 1
  [ -f "$top/.claude/workflow/config.json" ] && { printf '%s' "$top/.claude/workflow/config.json"; return 0; }
  common="$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
  case "$common" in */.git) main="${common%/.git}" ;; *) return 1 ;; esac
  [ -f "$main/.claude/workflow/config.json" ] && printf '%s' "$main/.claude/workflow/config.json"
}

ws_pattern() {
  local dir="${1:-$PWD}" p="" cfg
  if [ -n "${WF_TICKET_PATTERN:-}" ]; then printf '%s' "$WF_TICKET_PATTERN"; return; fi
  if have_jq; then
    # Both config levels, with the rule that resolves the ticket in wf-lib.sh
    # (the project's working copy, never a per-ticket choice): the status line
    # and the guard must bind the ticket `context` finds.
    if [ -f "$WS_LIB" ]; then
      p="$(cd "$dir" 2>/dev/null && bash "$WS_LIB" config-main .ticket_pattern 2>/dev/null)"
    else
      cfg="$(ws_config_file "$dir")"
      [ -n "$cfg" ] && p="$(jq -r '.ticket_pattern // empty' "$cfg" 2>/dev/null)"
    fi
    [ -z "$p" ] && [ -f "$WF_HOME/config.json" ] &&
      p="$(jq -r '.ticket_pattern // empty' "$WF_HOME/config.json" 2>/dev/null)"
  fi
  printf '%s' "${p:-[A-Z][A-Z0-9]+-[0-9]+}"
}

# The first ticket key in a string, upper case. Only a whole key: not one
# inside a longer run of letters and digits, as in a UUID folder
# (622bb075-54e9-… is not BB075-54).
ws_key() {  # ws_key <text> <pattern>
  printf '%s' "$1" | grep -oiE "(^|[^[:alnum:]])($2)([^[:alnum:]]|\$)" | head -1 |
    sed -E 's/^[^[:alnum:]]//; s/[^[:alnum:]]$//' | tr '[:lower:]' '[:upper:]'
}

# A whole QUICK key in a string (QUICK-20261207-copy-fix), upper case. The
# generic pattern would cut it to QUICK-20261207; the same regex is
# WF_QUICK_RE in wf-lib.sh. Only the whole string: a folder or a branch.
ws_quick_key() {  # ws_quick_key <text>
  printf '%s' "$1" | grep -qiE '^QUICK-[0-9]{8}(-[a-z0-9]+)+$' || return 1
  printf '%s' "$1" | tr '[:lower:]' '[:upper:]'
}

# The ticket whose state records a branch, from the main checkout's ticket
# dirs (specs_root when set). Branches named <type>/<slug> — QUICK tickets,
# projects without a tracker — carry no key, and without this the guard and
# the status line lost their ticket. A default branch is no ticket's, though an
# old state may record it: every main clone would belong to that ticket.
ws_owner_of_branch() {  # ws_owner_of_branch <toplevel> <branch>
  local root f base
  have_jq || return 1
  case "$2" in ''|main|master|develop) return 1 ;; esac
  root="$(ws_tickets_root "$1")" || return 1
  # grep narrows the files to those naming the branch (this runs on every
  # status line); jq then checks the field, one file at a time, so a corrupt
  # state cannot hide the others.
  while IFS= read -r f; do
    [ "$(jq -r '.branch // empty' "$f" 2>/dev/null)" = "$2" ] || continue
    # Only on a match: reading the config is slow for a status line.
    base="$(cd "$1" 2>/dev/null && bash "$WS_LIB" config-main .base_branch 2>/dev/null)"
    [ "$base" = "$2" ] && return 1
    # base_branch may name its remote: upstream/trunk.
    case "$base" in */"$2") git -C "$1" remote 2>/dev/null | grep -qxF -- "${base%/"$2"}" && return 1 ;; esac
    basename "$(dirname "$f")" | tr '[:lower:]' '[:upper:]'
    return 0
  done < <(grep -lF -- "\"$2\"" "$root"/*/state.json 2>/dev/null)
  return 1
}

# The nearest existing directory of a path (a file about to be created has none).
ws_existing_dir() {
  local d="$1"
  [ -d "$d" ] || d="$(dirname "$d")"
  while [ -n "$d" ] && [ "$d" != "/" ] && [ ! -d "$d" ]; do d="$(dirname "$d")"; done
  printf '%s' "$d"
}

# The ticket a checkout belongs to. The worktree's own path first, read from its
# deepest folder that names a ticket (~/x/.worktrees/bc-1903/app → BC-1903):
# that folder is how the user files the work, and a slice branch such as
# bc-1903-bc-1922-cart names the subtask after the parent. Only the checkout's
# top level is read, never the folders inside the repository, where names like
# utf-8 or v2-3 would look like keys. Only the checkout's folder and the one
# above it: further up, a folder such as /private/tmp/claude-501 named a ticket
# for every checkout under it. Then the branch, first key in it, and last the
# ticket whose state records the branch.
ws_ticket_of() {
  local dir top pat seg key="" branch rest lvl=0
  dir="$(ws_existing_dir "${1:-$PWD}")"
  [ -n "$dir" ] || return 1
  top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || return 1
  pat="$(ws_pattern "$top")"
  rest="$top"
  while [ "$lvl" -lt 2 ] && [ -n "$rest" ] && [ "$rest" != "/" ] && [ "$rest" != "$HOME" ]; do
    seg="$(basename "$rest")"
    key="$(ws_quick_key "$seg" || ws_key "$seg" "$pat")"
    [ -n "$key" ] && break
    rest="$(dirname "$rest")"
    lvl=$((lvl + 1))
  done
  if [ -z "$key" ]; then
    branch="$(git -C "$top" branch --show-current 2>/dev/null)"
    # In wf_ticket_resolve's order: the ticket that records the branch (a
    # branch named <ticket>-<slug> after a QUICK ticket would read as a longer
    # QUICK key, and fix/copy-fix names none), then the slice, then the key in
    # the name.
    key="$(ws_owner_of_branch "$top" "$branch")"
    # A repo of a workspace on a feature branch (001-upload): the slice ticket
    # 001-<key>, as wf-lib.sh names it — the branch is the same in every repo.
    [ -z "$key" ] && key="$(ws_slice_of "$top" "$branch")"
    [ -z "$key" ] && key="$(ws_quick_key "$branch" || ws_key "$branch" "$pat")"
  fi
  [ -n "$key" ] || return 1
  printf '%s' "$key"
}

ws_slice_of() {  # ws_slice_of <toplevel> <branch>
  local cfg wskey num
  have_jq || return 1
  num="$(printf '%s' "$2" | grep -oE '^[0-9]{3,}-' | head -1)"
  [ -n "$num" ] || return 1
  cfg="$(ws_config_file "$1")" || return 1
  wskey="$(jq -r '.workspace.key // empty' "$cfg" 2>/dev/null)"
  [ -n "$wskey" ] || return 1
  # Upper case, like every ticket here: bind, allow and wait compare upper case.
  printf '%s%s' "$num" "$wskey" | tr '[:lower:]' '[:upper:]'
}

# ── Feature: the spec a ticket's tasks come from ──────────────────────────────
# A ticket may belong to a feature: the spec all its tasks come from
# (001-match-setup) or, in a project without specs, its tracker epic. It is
# `feature` in the ticket's state.json ({"key": "...", "name": "..."}, name
# optional), set with `feature`; a workspace slice NNN-<key> needs none, its
# spec folder is the feature. Short tasks have none, and show nothing.

ws_main_of() {  # ws_main_of <dir> → the main checkout
  local common
  common="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
  case "$common" in */.git) printf '%s' "${common%/.git}" ;; *) return 1 ;; esac
}

ws_abs() {  # ws_abs <path> <base>
  case "$1" in
    /*)    printf '%s' "$1" ;;
    "~"/*) printf '%s/%s' "$HOME" "${1#"~/"}" ;;
    *)     printf '%s/%s' "$2" "$1" ;;
  esac
}

# Where the ticket folders live: "specs_root" in the project config, else the
# main checkout's .claude/workflow (the same rule as wf-lib.sh wf_tickets_root).
ws_tickets_root() {  # ws_tickets_root <dir>
  local main cfg r=""
  main="$(ws_main_of "$1")" || return 1
  cfg="$(ws_config_file "$1")"
  [ -n "$cfg" ] && r="$(jq -r '.specs_root // empty' "$cfg" 2>/dev/null)"
  if [ -n "$r" ]; then ws_abs "$r" "$main"; else printf '%s/.claude/workflow' "$main"; fi
}

# A ticket's folder, spelled as on disk. Case is ignored: this script prints
# keys in upper case, while QUICK folders keep a lower-case slug.
ws_ticket_dir() {  # ws_ticket_dir <dir> <ticket>
  local root name
  [ -n "$2" ] || return 1
  root="$(ws_tickets_root "$1")" || return 1
  # The listing gives each folder's own spelling; testing "$root/$2" would
  # answer yes in any case on a case-insensitive disk (macOS). One grep, not a
  # loop: the status line runs this on every refresh.
  name="$(ls -1 "$root" 2>/dev/null | grep -ixF -- "$2" | head -1)"
  [ -n "$name" ] && [ -d "$root/$name" ] || return 1
  printf '%s' "$root/$name"
}

ws_feature_of() {  # ws_feature_of <dir> <ticket> → "<key>[ <name>]"
  local d f="" num key cfg ws main hits
  have_jq || return 1
  if d="$(ws_ticket_dir "$1" "$2")" && [ -f "$d/state.json" ]; then
    f="$(jq -r '.feature | if type == "object" and (.key // "") != ""
                then .key + (if (.name // "") != "" then " " + .name else "" end)
                else empty end' "$d/state.json" 2>/dev/null)"
  fi
  [ -n "$f" ] && { printf '%s' "$f"; return 0; }
  # A slice NNN-<key> of a workspace feature: the spec folder it comes from.
  num="$(printf '%s' "$2" | grep -oE '^[0-9]{3,}-' | tr -d -)"; [ -n "$num" ] || return 1
  cfg="$(ws_config_file "$1")" || return 1
  key="$(jq -r '.workspace.key // empty' "$cfg" 2>/dev/null)"
  [ -n "$key" ] && [ "$(printf '%s' "${2#*-}" | tr '[:lower:]' '[:upper:]')" = "$(printf '%s' "$key" | tr '[:lower:]' '[:upper:]')" ] || return 1
  ws="$(jq -r '.workspace.path // empty' "$cfg" 2>/dev/null)"; [ -n "$ws" ] || return 1
  main="$(ws_main_of "$1")" || return 1
  hits=( "$(ws_abs "$ws" "$main")"/specs/"$num"-*/ )
  [ ${#hits[@]} -eq 1 ] && [ -d "${hits[0]}" ] || return 1
  basename "${hits[0]}"
}

# feature [--ticket T] [<key> [name] | --clear]: show, set or clear the feature
# of this checkout's ticket.
cmd_feature() {
  local t="" d tmp
  [ "${1:-}" = "--ticket" ] && { t="${2:-}"; shift 2; }
  have_jq || { echo "wf-session: jq is required" >&2; return 1; }
  [ -n "$t" ] || t="$(ws_ticket_of "$PWD")" ||
    { echo "wf-session: this checkout names no ticket; pass --ticket <ticket>" >&2; return 1; }
  d="$(ws_ticket_dir "$PWD" "$t")" ||
    { echo "wf-session: $t has no workflow folder yet (wf-lib.sh context $t creates it)" >&2; return 1; }
  t="$(basename "$d")"   # the folder's own spelling
  case "${1:-}" in
    '')
      if ws_feature_of "$PWD" "$t" >/dev/null; then echo "$t ‹ $(ws_feature_of "$PWD" "$t")"; else echo "$t: no feature"; fi
      return 0 ;;
  esac
  [ -f "$d/state.json" ] || echo '{}' > "$d/state.json"
  tmp="$(mktemp)"
  if [ "$1" = "--clear" ]; then
    jq 'del(.feature)' "$d/state.json" > "$tmp"
  else
    jq --arg k "$1" --arg n "${2:-}" '.feature = ({key: $k} + (if $n != "" then {name: $n} else {} end))' "$d/state.json" > "$tmp"
  fi && mv "$tmp" "$d/state.json" || { rm -f "$tmp"; return 1; }
  if [ "$1" = "--clear" ]; then echo "$t: no feature"; else echo "$t ‹ $(ws_feature_of "$PWD" "$t")"; fi
}

# tickets [--feature <key or prefix>|none]: this project's tickets, with stage,
# branch and feature; filtered by feature, case ignored (001 matches
# 001-match-setup).
cmd_tickets() {
  local want="" root d t f st br
  [ "${1:-}" = "--feature" ] && want="$(printf '%s' "${2:-}" | tr '[:lower:]' '[:upper:]')"
  have_jq || { echo "wf-session: jq is required" >&2; return 1; }
  root="$(ws_tickets_root "$PWD")" || { echo "wf-session: not inside a git checkout" >&2; return 1; }
  for d in "$root"/*/; do
    [ -f "$d/state.json" ] || continue
    t="$(basename "$d")"
    f="$(ws_feature_of "$PWD" "$t" 2>/dev/null)" || f=""
    case "$want" in
      '') ;;
      NONE) [ -z "$f" ] || continue ;;
      *) case "$(printf '%s' "$f" | tr '[:lower:]' '[:upper:]')" in "$want"*) ;; *) continue ;; esac ;;
    esac
    st="$(jq -r '.stage // "-"' "$d/state.json" 2>/dev/null)"
    br="$(jq -r '.branch // "-"' "$d/state.json" 2>/dev/null)"
    printf '%-36s %-12s %-28s %s\n' "$t" "$st" "$br" "${f:+‹ $f}"
  done
}

ws_session_id() { printf '%s' "${WF_SESSION_ID:-${CLAUDE_CODE_SESSION_ID:-}}"; }
ws_session_file() { printf '%s/%s.json' "$SESS_DIR" "$1"; }

ws_bound() {  # ws_bound [session] → the session's ticket
  local s="${1:-$(ws_session_id)}" f
  [ -n "$s" ] && have_jq || return 1
  f="$(ws_session_file "$s")"
  [ -f "$f" ] || return 1
  jq -r '.ticket // empty' "$f" 2>/dev/null | grep . || return 1
}

ws_allowed() {  # ws_allowed <session> <ticket> → 0 if the session may touch it
  local f
  f="$(ws_session_file "$1")"
  [ -f "$f" ] || return 1
  jq -e --arg t "$2" '(.ticket == $t) or ((.also // []) | index($t))' "$f" >/dev/null 2>&1
}

ws_write_session() {  # ws_write_session <session> <jq filter> [args...]
  local s="$1" f tmp; shift
  mkdir -p "$SESS_DIR" 2>/dev/null || return 1
  f="$(ws_session_file "$s")"
  [ -f "$f" ] || printf '{}' > "$f"
  tmp="$(mktemp "$SESS_DIR/.tmp.XXXXXX")" || return 1
  if jq "$@" "$f" > "$tmp" 2>/dev/null; then mv "$tmp" "$f"; else rm -f "$tmp"; return 1; fi
}

ws_bind() {  # ws_bind <session> <ticket> <how>
  ws_write_session "$1" --arg t "$2" --arg how "$3" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '.ticket = $t | .bound_by = $how | .bound_at = $ts'
}

# ── waits ─────────────────────────────────────────────────────────────────────

ws_waits_read() { if [ -f "$WAITS" ]; then cat "$WAITS"; else printf '[]'; fi; }

ws_waits_write() {  # stdin → waits.json
  local tmp
  mkdir -p "$WF_HOME" 2>/dev/null || return 1
  tmp="$(mktemp "$WF_HOME/.waits.XXXXXX")" || return 1
  if jq . > "$tmp" 2>/dev/null; then mv "$tmp" "$WAITS"; else rm -f "$tmp"; return 1; fi
}

ws_print_waits() {  # stdin: array of waits
  jq -r '.[] | "#\(.id)  \(.waiter) waits on \(.on): \(.need)"
                + (if .session then "  (session \(.session))" else "" end)
                + "  since \(.created[0:10])"'
}

cmd_wait() {
  local on="" need="" session="" for="" id
  on="$(printf '%s' "${1:-}" | tr '[:lower:]' '[:upper:]')"; need="${2:-}"
  [ -n "$on" ] && [ -n "$need" ] || { echo "usage: wf-session.sh wait <ticket> <what is needed> [--session <name>] [--for <ticket>]" >&2; return 2; }
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --session) session="${2:-}"; shift 2 ;;
      --for)     for="$(printf '%s' "${2:-}" | tr '[:lower:]' '[:upper:]')"; shift 2 ;;
      *) shift ;;
    esac
  done
  [ -n "$for" ] || for="$(ws_bound 2>/dev/null)" || for=""
  [ -n "$for" ] || for="$(ws_ticket_of "$PWD" 2>/dev/null)" || for=""
  [ -n "$for" ] || { echo "Which ticket is waiting? Pass --for <ticket>." >&2; return 1; }
  [ "$for" != "$on" ] || { echo "$for cannot wait on itself." >&2; return 1; }
  id="$(ws_waits_read | jq '[.[].id] | (max // 0) + 1')"
  ws_waits_read | jq --argjson id "$id" --arg w "$for" --arg on "$on" --arg need "$need" \
    --arg s "$session" --arg sid "$(ws_session_id)" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '. + [{id:$id, waiter:$w, on:$on, need:$need,
           session:(if $s == "" then null else $s end),
           session_id:(if $sid == "" then null else $sid end),
           created:$ts, status:"open"}]' | ws_waits_write || return 1
  echo "#$id queued: $for waits on $on — $need"
  echo "When $on is done, its session runs: wf-session.sh done $id"
}

cmd_waiting() {
  local t
  t="$(printf '%s' "${1:-}" | tr '[:lower:]' '[:upper:]')"
  [ -n "$t" ] || t="$(ws_bound 2>/dev/null)" || t=""
  [ -n "$t" ] || t="$(ws_ticket_of "$PWD" 2>/dev/null)" || t=""
  [ -n "$t" ] || { echo "Which ticket? wf-session.sh waiting <ticket>" >&2; return 1; }
  ws_waits_read | jq --arg t "$t" '[.[] | select(.status == "open" and .on == $t)]' | ws_print_waits
}

cmd_done() {
  local id="${1:-}" note="${2:-}" w
  [ -n "$id" ] || { echo "usage: wf-session.sh done <id> [what was delivered]" >&2; return 2; }
  id="${id#\#}"
  w="$(ws_waits_read | jq -c --argjson id "$id" '.[] | select(.id == $id)')"
  [ -n "$w" ] || { echo "No wait #$id." >&2; return 1; }
  ws_waits_read | jq --argjson id "$id" --arg n "$note" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    'map(if .id == $id then .status = "done" | .done_at = $ts | .note = $n else . end)' | ws_waits_write || return 1
  printf '%s' "$w" | jq -r '"#\(.id) done: \(.waiter) was waiting on \(.on) for: \(.need)",
    (if .session then "Tell it: SendMessage to \"\(.session)\"."
     else "Tell it: SendMessage to the session of \(.waiter) (ListAgents names it; its name should be \(.waiter))." end)'
}

# ── status line ───────────────────────────────────────────────────────────────

# A colour per ticket, always the same one: picked from the key's checksum among
# backgrounds that keep white text readable.
ws_colour() {
  local palette=(25 28 54 88 94 130 31 90 22 60 124 166 57 23)
  local n
  n="$(printf '%s' "$1" | cksum | cut -d' ' -f1)"
  printf '%s' "${palette[$((n % ${#palette[@]}))]}"
}

cmd_statusline() {
  local input cwd sid name ticket bound top repo branch out c mine theirs feat
  input="$(cat)"
  have_jq || { printf '%s' "${PWD##*/}"; return 0; }
  cwd="$(printf '%s' "$input" | jq -r '.workspace.current_dir // .cwd // empty' 2>/dev/null)"
  sid="$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null)"
  name="$(printf '%s' "$input" | jq -r '.session_name // .session.name // empty' 2>/dev/null)"
  [ -n "$cwd" ] || cwd="$PWD"
  ticket="$(ws_ticket_of "$cwd" 2>/dev/null)" || ticket=""
  bound="$(ws_bound "$sid" 2>/dev/null)" || bound=""
  top="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)"
  if [ -n "$top" ]; then
    repo="$(basename "$top")"
    branch="$(git -C "$top" branch --show-current 2>/dev/null)"
    [ -n "$branch" ] || branch="$(git -C "$top" rev-parse --short HEAD 2>/dev/null)"
  else
    repo="$(basename "$cwd")"; branch=""
  fi

  local shown="${bound:-$ticket}"
  if [ -n "$shown" ]; then
    c="$(ws_colour "$shown")"
    out="$(printf '\033[1;97;48;5;%sm %s \033[0m' "$c" "$shown")"
  else
    out="$(printf '\033[2m no ticket \033[0m')"
  fi
  if [ -n "$shown" ]; then
    feat="$(ws_feature_of "$cwd" "$shown" 2>/dev/null)" || feat=""
    [ -n "$feat" ] && out="$out $(printf '\033[36m‹ %s\033[0m' "$feat")"
  fi
  out="$out $repo"
  [ -n "$branch" ] && out="$out $(printf '\033[2m%s\033[0m' "$branch")"
  if [ -n "$bound" ] && [ -n "$ticket" ] && [ "$ticket" != "$bound" ]; then
    out="$out $(printf '\033[1;33m⚠ this checkout is %s\033[0m' "$ticket")"
  fi
  if [ -n "$shown" ] && [ -n "$name" ] && [ "$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')" != "$shown" ]; then
    out="$out $(printf '\033[2m(/rename %s)\033[0m' "$shown")"
  fi
  if [ -n "$shown" ] && [ -f "$WAITS" ]; then
    mine="$(jq -r --arg t "$shown" '[.[] | select(.status=="open" and .waiter==$t) | .on] | unique | join(", ")' "$WAITS" 2>/dev/null)"
    theirs="$(jq -r --arg t "$shown" '[.[] | select(.status=="open" and .on==$t) | .waiter] | unique | join(", ")' "$WAITS" 2>/dev/null)"
    [ -n "$mine" ] && out="$out $(printf '\033[36m⏳ waits on %s\033[0m' "$mine")"
    [ -n "$theirs" ] && out="$out $(printf '\033[1;35m🔔 %s waits on this\033[0m' "$theirs")"
  fi
  printf '%s\n' "$out"

  # A status line that was there before (another tool's, such as an IDE that
  # reports through it) keeps running with the same input; whatever it prints
  # goes on the next line.
  local chain="$WF_HOME/statusline-chain" more
  if [ -s "$chain" ]; then
    more="$(ws_with_timeout 3 "$(cat "$chain")" "$input" 2>/dev/null)"
    [ -n "$more" ] && printf '%s\n' "$more"
  fi
  return 0
}

# Runs a shell command with the given input, killed after <secs>. macOS ships
# no `timeout`: calling it failed in silence and the previous status line
# (context, 5h and weekly usage) never showed. Uses timeout or gtimeout when
# installed, else a background sleeper that kills the command.
ws_with_timeout() {  # ws_with_timeout <secs> <command> <input>
  local secs="$1" cmd="$2" in="$3" t pid rc
  for t in timeout gtimeout; do
    if command -v "$t" >/dev/null 2>&1; then
      printf '%s' "$in" | "$t" "$secs" sh -c "$cmd"; return
    fi
  done
  # Job control (set -m) puts the command in a process group of its own, so the
  # sleeper kills it with everything it started: killing sh alone left its
  # children holding stdout, and the caller's $( ) waited for them anyway. The
  # input comes by redirection, not a pipe, so sh leads its group (in a pipe the
  # group is printf's); the sleeper's stdout goes to /dev/null so $( ) does not
  # wait for it either.
  (
    set -m
    sh -c "$cmd" <<< "$in" &
    pid=$!
    ( sleep "$secs"; kill -TERM -- "-$pid" 2>/dev/null ) >/dev/null 2>&1 &
    wait "$pid"; rc=$?
    kill $! 2>/dev/null
    exit "$rc"
  )
}

# ── main ──────────────────────────────────────────────────────────────────────

case "${1:-}" in
  ticket)     ws_ticket_of "${2:-$PWD}" && echo ;;
  statusline) cmd_statusline ;;
  bind)
    t="$(printf '%s' "${2:-}" | tr '[:lower:]' '[:upper:]')"; s="$(ws_session_id)"
    [ -n "$t" ] && [ -n "$s" ] || { echo "usage: wf-session.sh bind <ticket> (inside a Claude Code session)" >&2; exit 2; }
    ws_bind "$s" "$t" "bind" && echo "This session works on $t." ;;
  allow)
    t="$(printf '%s' "${2:-}" | tr '[:lower:]' '[:upper:]')"; s="$(ws_session_id)"
    [ -n "$t" ] && [ -n "$s" ] || { echo "usage: wf-session.sh allow <ticket> (inside a Claude Code session)" >&2; exit 2; }
    ws_write_session "$s" --arg t "$t" '.also = (((.also // []) + [$t]) | unique)' &&
      echo "This session may also change $t's checkouts." ;;
  whoami)
    s="$(ws_session_id)"; f="$(ws_session_file "$s")"
    if [ -n "$s" ] && [ -f "$f" ]; then jq -r '"ticket: \(.ticket // "none")" + (if (.also // []) != [] then "\nalso: \(.also | join(", "))" else "" end)' "$f"
    else echo "ticket: none (bound on the first change in a ticket's checkout, or with: wf-session.sh bind <ticket>)"; fi ;;
  wait)    shift; cmd_wait "$@" ;;
  waiting) shift; cmd_waiting "$@" ;;
  waits)   ws_waits_read | jq '[.[] | select(.status == "open")]' | ws_print_waits ;;
  done)    shift; cmd_done "$@" ;;
  feature) shift; cmd_feature "$@" ;;
  tickets) shift; cmd_tickets "$@" ;;
  *)
    echo "usage: wf-session.sh {statusline|ticket [dir]|bind <ticket>|allow <ticket>|whoami|wait <ticket> <need> [--session <name>] [--for <ticket>]|waiting [ticket]|waits|done <id> [note]|feature [--ticket T] [<key> [name]|--clear]|tickets [--feature <key>|none]}" >&2
    exit 2 ;;
esac
