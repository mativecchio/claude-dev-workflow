#!/bin/bash
#
# wf-merge-check — asks before merging a PR whose review is incomplete, or whose
# ticket's spec was not compared with what it delivers.
#
#   PreToolUse (Bash)
#     For each `gh pr merge` / `glab mr merge` the command runs, it finds the
#     PR's head branch (gh/glab for a number or a URL), reads that branch's
#     review record (wf-review.sh status --branch) and asks the user when
#     something is missing: the cycle is still open, commits are not reviewed,
#     important findings are open or were left at the close, or no review is
#     recorded. The same question says when the spec was not compared, when code
#     changed since, and which differences are not decided (wf-compare.sh).
#     A PR it cannot resolve asks too: it is not known what is merged.
#     In dontAsk mode no dialog appears, so it denies with the reason and the
#     `wf-review.sh accept-merge` command the model runs after the user's yes in
#     the chat; a merge whose record state has that yes passes.
#
#   PostToolUse (Bash)
#     A merge that ran after this hook asked records merge_accepted (how=dialog).
#     Claude Code runs PostToolUse only for a command that succeeded, so a yes
#     to a merge that then failed records nothing: nothing was merged.
#
# Events (~/.claude/workflow/events.jsonl): merge_ask, merge_accepted,
# merge_check_skipped {cause}. Fail-open: an internal error lets the merge pass,
# records merge_check_skipped, and exits 0. An unwritable events.jsonl never
# stops an ask.
# WF_MERGE_CHECK=ask (default) | observe (records only) | off
# WF_MERGE_CHECK_TIMEOUT: seconds gh/glab may take (default 5)

MODE="${WF_MERGE_CHECK:-ask}"
case "$MODE" in off) exit 0 ;; observe) ;; *) MODE=ask ;; esac
INPUT="$(cat)"
# Every Bash call comes through here: anything without the word leaves at once,
# and anything whose command names no PR or MR merge right after.
# Loose on purpose: a quote or a backslash may split the word (mer''ge).
printf '%s' "$INPUT" | grep -Eq 'm.{0,8}e.{0,8}r.{0,8}g.{0,8}e' || exit 0
command -v jq >/dev/null 2>&1 || exit 0
jget() { printf '%s' "$INPUT" | jq -r "$1 // empty" 2>/dev/null; }
CMD="$(jget 'select(.tool_name == "Bash") | .tool_input.command')"
# Loose on purpose: quotes and line continuations are the parser's to read.
BARE="${CMD//$'\\\n'/}"; BARE="${BARE//[\'\"\\]/}"
[[ "$BARE" == *merge* && ( "$BARE" == *pr* || "$BARE" == *mr* ) ]] || exit 0

IFS=$'\t' read -r EVENT USE_ID CWD PMODE < <(printf '%s' "$INPUT" |
  jq -r '[.hook_event_name, .tool_use_id, .cwd, .permission_mode] | map(. // "-") | @tsv' 2>/dev/null)
for v in EVENT USE_ID CWD PMODE; do [ "${!v}" = "-" ] && printf -v "$v" ''; done
[ -n "$CWD" ] || CWD="$PWD"
WF_HOME="${WF_HOME:-$HOME/.claude/workflow}"
EVENTS="$WF_HOME/events.jsonl"

record() {  # record <event> <ticket> <data-json>
  mkdir -p "$WF_HOME" 2>/dev/null
  { jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg project "$PROJECT" \
      --arg ticket "$2" --arg event "$1" --argjson data "$3" \
      '{ts:$ts, project:(if $project == "" then null else $project end),
        ticket:(if $ticket == "" then null else $ticket end), subtask:null, stage:null,
        source:"hook", event:$event, data:$data}' >> "$EVENTS"; } 2>/dev/null
}

PROJECT="$(basename "$(git -C "$CWD" rev-parse --path-format=absolute --git-common-dir 2>/dev/null | sed 's#/\.git$##')" 2>/dev/null)"

# ── PostToolUse: the merge ran; it was accepted if this hook had asked ────────
if [ "$EVENT" = "PostToolUse" ]; then
  [ -n "$USE_ID" ] && [ -r "$EVENTS" ] || exit 0
  tail -n 500 "$EVENTS" 2>/dev/null | jq -c --arg id "$USE_ID" \
      'select(.event == "merge_ask" and .data.tool_use_id == $id and .data.decision == "ask")' 2>/dev/null |
    tail -n 1 | while IFS= read -r line; do
      t="$(printf '%s' "$line" | jq -r '.ticket // empty')"
      record merge_accepted "$t" "$(printf '%s' "$line" | jq -c '.data | {pr, branch, repo, tool_use_id, how: "dialog"}')"
    done
  exit 0
fi
[ "$EVENT" = "PreToolUse" ] || exit 0

# The command may merge: from here every way out unchecked is recorded.
bail() {  # bail <cause>: the hook cannot do its check, so the merge passes
  record merge_check_skipped "" "$(jq -cn --arg c "$1" --arg id "$USE_ID" '{cause:$c, tool_use_id:$id}')"
  exit 0
}
SCRIPTS="$(cd "$(dirname "$0")/../scripts" 2>/dev/null && pwd)" || bail "no scripts folder beside the hook"
[ -f "$SCRIPTS/wf-merge-rules.sh" ] && [ -f "$SCRIPTS/wf-session.sh" ] || bail "wf-merge-rules.sh or wf-session.sh is missing"
# shellcheck source=../scripts/wf-merge-rules.sh
. "$SCRIPTS/wf-merge-rules.sh" || bail "wf-merge-rules.sh could not be loaded"
# Read only in part: the merges it found are still checked, and asked about.
RAW="$(wm_merge_calls "$CMD" 2>/dev/null)" || { [ -n "$RAW" ] || bail "the command could not be read"; PARTIAL=1; }
# A tab is whitespace to read, which would merge empty fields: \037 is not.
CALLS="$(printf '%s' "$RAW" | tr '\t' '\037')"
[ -n "$CALLS" ] || exit 0
WS_LIB="$SCRIPTS/wf-lib.sh"
# Only the functions (ws_with_timeout): wf-session.sh's main part runs on its argument.
eval "$(sed -n '/^# ── main/q;p' "$SCRIPTS/wf-session.sh")" 2>/dev/null || bail "wf-session.sh could not be loaded"
TIMEOUT="${WF_MERGE_CHECK_TIMEOUT:-5}"
STATUS_TIMEOUT="${WF_MERGE_CHECK_STATUS_TIMEOUT:-20}"   # tests shorten it

skipped() {  # skipped <cause>: the merge passes unchecked; uses the loop's call
  record merge_check_skipped "$ticket" "$(jq -cn --arg c "$1" --arg pr "$target" --arg b "$branch" \
    --arg r "$repo" --arg tool "$tool" --arg id "$USE_ID" \
    '{cause:$c, pr:$pr, branch:$b, repo:$r, tool:$tool, tool_use_id:$id}')"
}

# Whether -R or a URL names this checkout's repository.
same_repo() {  # same_repo <dir> <owner/repo>
  local r="${2%.git}" u
  while IFS= read -r u; do
    u="${u%.git}"
    case "$u" in *"/$r"|*":$r") return 0 ;; esac
  done < <(git -C "$1" remote -v 2>/dev/null | awk '{print $2}' | sort -u)
  [ "$(basename "$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null | sed 's#/\.git$##')")" = "${r##*/}" ]
}

# The head of a PR, from gh or glab: prints "<branch> <sha>", or an unresolvable
# reason on stderr and returns 1.
pr_head() {  # pr_head <tool> <dir> <target> <repo>
  local tool="$1" dir="$2" target="$3" repo="$4" cmd out err rc first
  command -v "$tool" >/dev/null 2>&1 || { echo "$tool is not installed" >&2; return 1; }
  err="$(mktemp 2>/dev/null)" || { echo "no temporary file" >&2; return 1; }
  cmd="cd $(printf '%q' "$dir") && $(printf '%q ' "$tool")"
  if [ "$tool" = gh ]; then cmd="$cmd pr view $(printf '%q' "$target") --json headRefName,headRefOid"
  else cmd="$cmd mr view $(printf '%q' "$target") -F json"; fi
  [ -n "$repo" ] && cmd="$cmd -R $(printf '%q' "$repo")"
  out="$(ws_with_timeout "$TIMEOUT" "$cmd 2>$(printf '%q' "$err")" "" 2>/dev/null)"; rc=$?
  first="$(head -n 1 "$err" 2>/dev/null)"; rm -f "$err"
  if [ "$rc" -eq 124 ] || [ "$rc" -eq 143 ]; then echo "$tool did not answer in ${TIMEOUT} s" >&2; return 1; fi
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 4 ] || printf '%s' "$first" | grep -qi 'auth login\|not logged\|authenticat'; then
      echo "$tool is not authenticated" >&2
    else echo "$tool could not resolve it: ${first:-exit $rc}" >&2; fi
    return 1
  fi
  if [ "$tool" = gh ]; then out="$(printf '%s' "$out" | jq -r '"\(.headRefName // "") \(.headRefOid // "")"' 2>/dev/null)"
  else out="$(printf '%s' "$out" | jq -r '"\(.source_branch // "") \(.sha // "")"' 2>/dev/null)"; fi
  case "$out" in " "*|"") echo "$tool gave no head branch for it" >&2; return 1 ;; esac
  printf '%s' "$out"
}

ERRF="$(mktemp 2>/dev/null)" || bail "no temporary file"
trap 'rm -f "$ERRF"' EXIT
ASKS=""; ACCEPT=""; NOTES=()
while IFS=$'\037' read -r -u 3 tool dir target repo; do
  unsure=""; [ -n "${PARTIAL:-}" ] && unsure="what the rest of the command does"
  [ "$repo" = "?" ] && { unsure="which repository it merges in"; repo=""; }
  [ "$dir" = "?" ] && { unsure="in which directory it runs"; dir=""; }
  case "$dir" in "") dir="$CWD" ;; "~") dir="$HOME" ;; "~/"*) dir="$HOME/${dir#"~/"}" ;; /*) ;; *) dir="$CWD/$dir" ;; esac
  noun="PR"; sub="pr"; [ "$tool" = glab ] && { noun="MR"; sub="mr"; }
  kind="$(wm_target_kind "$target")"; urlrepo=""
  case "$kind" in url*) urlrepo="${kind#*$'\t'}"; kind=url ;; esac
  what="the $noun of the current branch"; [ -n "$target" ] && what="$noun $target"
  branch=""; tip=""; gaps=""

  if [ -n "$unsure" ]; then
    gaps="it is not known $unsure: the command is too involved to tell what is merged. Run the merge as a command of its own (cd <checkout> && $tool $sub merge <number>, or with -R) to have it checked"
  elif ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
    gaps="it is not known what is merged: $dir is not a git checkout"
  elif [ -n "$repo$urlrepo" ] && ! same_repo "$dir" "${repo:-$urlrepo}"; then
    gaps="it is a $noun of ${repo:-$urlrepo}, whose review record is not in this checkout"
  else
    case "$kind" in
      current)
        branch="$(git -C "$dir" branch --show-current 2>/dev/null)"
        [ -n "$branch" ] || gaps="no branch is checked out: it is not known which $noun is merged" ;;
      branch)
        if git check-ref-format --branch "$target" >/dev/null 2>&1; then branch="$target"
        else gaps="'$target' is not a branch name: it is not known what is merged"; fi ;;
      number|url)
        if head="$(pr_head "$tool" "$dir" "$target" "$repo" 2>"$ERRF")"; then
          branch="${head% *}"; tip="${head#* }"
          git -C "$dir" cat-file -e "$tip^{commit}" 2>/dev/null ||
            gaps="its head ${tip:0:7} is not in this clone: it cannot be told what was reviewed"
        else
          gaps="it could not be resolved ($(cat "$ERRF")): it is not known what is merged"
        fi ;;
      *) gaps="'$target' is not a $noun number, URL or branch: it is not known what is merged" ;;
    esac
  fi
  [ -n "$branch" ] && what="$what (branch $branch)"

  ticket=""; state_id=""
  if [ -z "$gaps" ]; then
    ticket="$(cd "$dir" && bash "$SCRIPTS/wf-lib.sh" ticket-of-branch "$branch" 2>/dev/null)"; ticket="${ticket%% *}"
    args=(status --branch "$branch"); [ -n "$tip" ] && args+=(--commit "$tip")
    out="$(ws_with_timeout "$STATUS_TIMEOUT" "cd $(printf '%q' "$dir") && bash $(printf '%q ' "$SCRIPTS/wf-review.sh" "${args[@]}") 2>/dev/null" "" 2>/dev/null)"; rc=$?
    get() { printf '%s\n' "$out" | sed -n "s/^$1=//p" | head -n 1; }
    case "$rc" in
      0)
        if [ "$(get branch)" != "$branch" ]; then
          gaps="the review record of $branch could not be read (wf-review.sh may be older than this hook)"
        elif [ -z "$(get cycle)" ] || ! [[ "$(get unreviewed)$(get important)$(get after_close)" =~ ^[0-9]+$ ]]; then
          skipped "unexpected status output"; continue
        else
          gaps="$(printf '%s\n' "$out" | wm_gaps)"; state_id="$(get state_id)"
          if spec="$(printf '%s\n' "$out" | wm_spec_gaps)"; then
            [ -z "$spec" ] || gaps="${gaps:+$gaps
}$spec"
          else skipped "the comparison with the spec could not be read"; fi
          # A yes recorded in the chat stands in for the dialog only where there
          # is none: anywhere else the user is asked, whoever recorded it.
          if [ -n "$gaps" ] && [ "$PMODE" = dontAsk ] && [ -n "$state_id" ] && printf '%s\n' "$out" | grep -qx "accepted=$state_id"; then
            record merge_accepted "$ticket" "$(jq -cn --arg pr "$target" --arg b "$branch" --arg r "$repo" --arg id "$USE_ID" \
              '{pr:$pr, branch:$b, repo:$r, tool_use_id:$id, how:"chat"}')"
            continue
          fi
        fi ;;
      2) gaps="branch $branch names no ticket: no review or comparison with its spec is recorded for it (its ticket's state has to record it: see guides/ticket-resolution.md)" ;;
      5) gaps="branch $branch or its head is not in this clone: it cannot be told what was reviewed" ;;
      124|143) skipped "wf-review.sh status did not answer in $STATUS_TIMEOUT s"; continue ;;
      *) skipped "wf-review.sh status exited $rc"; continue ;;
    esac
  fi
  [ -n "$gaps" ] || continue

  decision="ask"; [ "$MODE" = observe ] && decision="observe"
  [ "$decision" = ask ] && [ "$PMODE" = "dontAsk" ] && decision="deny"
  record merge_ask "$ticket" "$(printf '%s\n' "$gaps" | jq -Rn --arg pr "$target" --arg b "$branch" --arg r "$repo" \
      --arg tool "$tool" --arg mode "$MODE" --arg d "$decision" --arg id "$USE_ID" --arg pm "$PMODE" \
      '{pr:$pr, branch:$b, repo:$r, tool:$tool, reasons:[inputs], mode:$mode, decision:$d,
        tool_use_id:$id, permission_mode:$pm}')"
  ASKS="${ASKS:+$ASKS

}$(printf '%s\n' "$gaps" | wm_reason "$what")"
  if [ -n "$state_id" ]; then
    NOTES+=("cd $(printf '%q' "$dir") && ~/.claude/scripts/wf-review.sh accept-merge --branch $(printf '%q' "$branch")${tip:+ --commit $tip} --state $state_id${target:+ --pr $(printf '%q' "$target")}")
  fi
  ACCEPT="$decision"
done 3<<< "$CALLS"

[ -n "$ASKS" ] && [ "$MODE" = ask ] || exit 0
if [ "$ACCEPT" = deny ]; then
  why="$ASKS

No permission dialog appears in this mode, so the merge was stopped. Tell the user what is missing and ask whether to merge anyway."
  if [ ${#NOTES[@]} -gt 0 ]; then
    why="$why Only after their yes in the chat, record it and run the merge again:"
    for n in "${NOTES[@]}"; do why="$why
  $n"; done
  else
    why="$why What is merged cannot be checked, so a yes cannot be recorded: the user merges it themselves."
  fi
  jq -cn --arg r "$why" '{hookSpecificOutput:{hookEventName:"PreToolUse", permissionDecision:"deny", permissionDecisionReason:$r}}'
else
  jq -cn --arg r "$ASKS" '{hookSpecificOutput:{hookEventName:"PreToolUse", permissionDecision:"ask", permissionDecisionReason:$r}}'
fi
exit 0
