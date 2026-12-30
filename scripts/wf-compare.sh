#!/bin/bash
#
# wf-compare — the record of comparing a ticket's spec with what its branch delivers.
#
# Whether the code does what the spec says is a judgement, and Claude makes it
# (guides/spec-comparison.md). This script keeps the result: what differs, what
# the user decided on it, and whether the code changed since.
#
# Usage (every subcommand prints the lines of status):
#   wf-compare.sh status [--branch B [--commit C]]
#   wf-compare.sh record <commit> [--missing S]... [--added S]... [--rewritten S]...
#                      record a comparison made at <commit>: the tip= read before
#                      comparing. With no difference, nothing differs.
#   wf-compare.sh decide "<type>: <summary>" done|backlog|accepted|withdrawn "<reason>"
#                      the decision on a difference, named as spec_open= printed it;
#                      the last one counts. done: completed, and a later comparison no
#                      longer names it. withdrawn: it was recorded wrongly, and naming
#                      it in a comparison opens it again.
#
# Lines: tip=, then
#   spec=full|quick|none|docs    what there is to compare with (docs: the branch
#                                changes only documentation)
#   spec_state=missing|current|expired
#   spec_commits=, spec_from=    when expired: commits with code or tests not compared,
#                                and where the compared state is; both empty when it is
#                                not in this history
#   spec_open=<type>: <summary>  one per difference with no decision
#
# Exit: 1 usage, unreadable record or write error, 2 no ticket or no git repo,
#       3 nothing to compare, or not a difference that can be decided so,
#       4 not here: base branch, detached HEAD, or a guessed ticket (pass WF_TICKET),
#       5 --branch or --commit not in this clone.
#
# The record is {ticket dir}/spec-checks.jsonl, append-only like reviews.jsonl. A
# difference stays open until it is decided: a comparison that does not name it
# does not close it.

SP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# wf-review.sh sources this file for sp_lines, with its own functions already there.
# shellcheck source=/dev/null
declare -F wr_context >/dev/null || . "$SP_DIR/wf-review.sh" || exit 1

# ---------------------------------------------------------------------------
# Rules: no git, no files
# ---------------------------------------------------------------------------

# One line and a bounded length: status prints one value per line, so a newline
# in a summary would forge another one.
SP_JQ_TEXT='
  def text: gsub("\\s+"; " ") | gsub("^ | $"; "") | .[0:300];
  def key: "\(.type): \(.summary | text | ascii_downcase)";'

# The lines of one repo and branch (stdin) folded into the last comparison and
# the differences, each with its decision ("" while open) and whether the last
# comparison names it. A rewritten one is only a note: it is never open.
sp_fold() {  # <repo> <branch>
  jq -cnR --arg repo "$1" --arg branch "$2" "$SP_JQ_TEXT"'
    def diff: type == "object" and (.type == "missing" or .type == "added") and (.summary | type) == "string";
    reduce (inputs | fromjson? | objects | select(.repo == $repo and .branch == $branch)) as $l
      ({at: null, diffs: []};
       if $l.kind == "compare" and ($l.commit | type) == "string" and ($l.code | type) == "string"
          and ($l.diffs | type) == "array" then
         .at = ($l | {commit, code}) | .diffs[].named = false
         | reduce ($l.diffs[] | select(diff)) as $d (.;
             ($d | key) as $k | ([.diffs[].key] | index($k)) as $i
             | if $i == null then
                 .diffs += [{key: $k, name: "\($d.type): \($d.summary | text)", decision: "", named: true}]
               else .diffs[$i].named = true
                 # Named again after being completed or withdrawn: it is there after all.
                 | if .diffs[$i].decision == "done" or .diffs[$i].decision == "withdrawn"
                   then .diffs[$i].decision = "" else . end
               end)
       elif $l.kind == "decide" and ($l | diff) and ($l.decision | type) == "string" then
         ($l | key) as $k
         | .diffs |= map(if .key == $k then .decision = $l.decision else . end)
       else . end)'
}

# What there is to compare with. Rows in order: a branch of only documentation
# has nothing to compare, and a ticket that escalated keeps its quick.md.
sp_kind() {  # <changes code 0|1> <has a full spec 0|1> <has a quick.md 0|1>
  if   [ "$1" -eq 0 ]; then echo docs
  elif [ "$2" -eq 1 ]; then echo full
  elif [ "$3" -eq 1 ]; then echo quick
  else                      echo none
  fi
}

sp_state() {  # <id compared, empty when never> <id now>
  if [ -z "$1" ]; then echo missing; elif [ "$1" = "$2" ]; then echo current; else echo expired; fi
}

# ---------------------------------------------------------------------------
# Git and files
# ---------------------------------------------------------------------------

# CODE_PATHS, and SP_BASE: the base the PR goes to, so the remote's copy when
# there is one. A local base that already took the branch, to try it, would hide
# what the branch changes. Which remote is never guessed from the commits: any of
# them may have taken the branch too. A fork names it: base_branch upstream/main.
sp_prepare() {
  wr_code_paths
  SP_BASE="$(wf_base_refs | grep -m1 '^refs/remotes/')" || SP_BASE="$BASE_REF"
}

sp_base() { git merge-base "$SP_BASE" "$1" 2>/dev/null || echo "$WR_EMPTY_TREE"; }
sp_code_id() {  # <commit>
  local id
  id="$(wr_content_id "$(sp_base "$1")" "$1" "${CODE_PATHS[@]}")" || return 1
  # Nothing left against the base: the SHA, which matches only itself. An empty
  # diff has the same id for every commit.
  [ "$id" != "$(git hash-object --stdin < /dev/null)" ] || id="$(git rev-parse "$1")"
  printf '%s' "$id"
}

sp_ticket_kind() {  # <commit>
  local base changed code=0 full=0 quick=0 d="${RECORD%/*}"
  base="$(sp_base "$1")"
  changed="$(git diff --name-only --no-renames --no-relative "$base" "$1" -- "${CODE_PATHS[@]}")" || return 1
  # No change at all is not "only documentation": the base already has the branch.
  [ -z "$changed" ] && [ -n "$(git diff --name-only --no-relative "$base" "$1" 2>/dev/null)" ] || code=1
  if [ -f "$d/refinement-summary.md" ] || [ -f "$d/plan.md" ] || wf_spec_dir "$TICKET" >/dev/null 2>&1; then full=1; fi
  [ ! -f "$d/quick.md" ] || quick=1
  sp_kind "$code" "$full" "$quick"
}

# Where the compared state is in TIP's history and how many commits with code or
# tests came after, as "<commit> <n>"; nothing when it is not there. After a
# rebase the commit is another one, so the branch's last ones are tried: few, as
# each costs a diff and the merge check waits for the answer.
SP_SCAN=20
sp_behind() {  # <commit compared> <id compared>
  local c n=0 not=()
  ! git rev-parse --verify --quiet "$SP_BASE^{commit}" >/dev/null || not=("^$SP_BASE")
  if in_history "$1"; then
    n="$(git rev-list --count --no-merges --full-history "$1..$TIP" "${not[@]}" -- "${CODE_PATHS[@]}")" || return 1
    echo "$1 $n"; return
  fi
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    [ "$(sp_code_id "$c" 2>/dev/null)" != "$2" ] || { echo "$c $n"; return; }
    n=$((n + 1))
  done <<< "$(git rev-list --no-merges --full-history -n "$SP_SCAN" "$TIP" "${not[@]}" -- "${CODE_PATHS[@]}")"
}

sp_load() {
  local record="${RECORD%/*}/spec-checks.jsonl"
  if [ ! -e "$record" ]; then record=/dev/null; elif [ ! -r "$record" ]; then return 1; fi
  SPEC="$(sp_fold "$REPO_NAME" "$BRANCH" < "$record")" && [ -n "$SPEC" ]
}

# The state of the comparison for the TIP of wr_context. Exit 1 when any of it
# cannot be read.
sp_lines() {
  local kind compared commit now state behind=""
  sp_prepare
  kind="$(sp_ticket_kind "$TIP")" || return 1
  echo "spec=$kind"
  case "$kind" in docs|none) return 0 ;; esac
  sp_load || return 1
  compared="$(jq -r '.at.code // ""' <<< "$SPEC")" && commit="$(jq -r '.at.commit // ""' <<< "$SPEC")" || return 1
  # The very commit compared needs no id, which changes when the base takes part of the branch.
  if [ "$commit" = "$TIP" ]; then now="$compared"; else now="$(sp_code_id "$TIP")" || return 1; fi
  state="$(sp_state "$compared" "$now")"
  echo "spec_state=$state"
  if [ "$state" = expired ]; then
    behind="$(sp_behind "$commit" "$compared")" || return 1
    printf 'spec_commits=%s\nspec_from=%s\n' "${behind#* }" "${behind% *}"
  fi
  jq -r '.diffs[] | select(.decision == "") | "spec_open=\(.name)"' <<< "$SPEC"
}

# ---------------------------------------------------------------------------
# Subcommands
# ---------------------------------------------------------------------------

cmd_status() {
  local lines
  lines="$(sp_lines)" || die 1 "the comparison of $TICKET could not be read"
  printf 'tip=%s\n%s\n' "$TIP" "$lines"
}

# wr_append writes the file RECORD names.
sp_append() { local RECORD="${RECORD%/*}/spec-checks.jsonl"; wr_append "$@"; }

cmd_record() {
  local commit="${1:-}" diffs='[]' code
  case "$commit" in ''|-*) die 1 "record needs the commit compared (status's tip=, read before comparing)" ;; esac
  shift
  while [ $# -gt 0 ]; do
    case "$1" in --missing|--added|--rewritten) ;; *) die 1 "unknown option '$1'" ;; esac
    [[ "${2:-}" =~ [^[:space:]] ]] || die 1 "$1 needs a summary"
    diffs="$(jq -c --arg t "${1#--}" --arg s "$2" "$SP_JQ_TEXT"'. + [{type: $t, summary: ($s | text)}]' <<< "$diffs")"
    shift 2
  done
  [ -n "$BRANCH" ] || die 4 "HEAD is detached: check out the ticket's branch first"
  [ "$BRANCH" != "$(wf_base)" ] || die 4 "'$BRANCH' is the base branch: compare on the ticket's branch"
  no_pointer
  in_history "$commit" || die 1 "'$commit' is not in the history of HEAD"
  sp_prepare
  case "$(sp_ticket_kind "$commit")" in
    docs) die 3 "the branch changes only documentation: there is nothing to compare" ;;
    none) die 3 "$TICKET has no refinement, plan or quick.md to compare with" ;;
    "")   die 1 "the branch's changes could not be read; nothing was recorded" ;;
  esac
  [ -z "$(git status --porcelain -- "${CODE_PATHS[@]}" 2>/dev/null)" ] ||
    echo "wf-compare: there are uncommitted changes, which this comparison does not cover" >&2
  code="$(sp_code_id "$commit")" || die 1 "the branch's changes could not be read; nothing was recorded"
  sp_append compare "$commit" "$(jq -cn --arg c "$code" --argjson d "$diffs" '{code: $c, diffs: $d}')"
  cmd_status
}

cmd_decide() {
  local own found
  [ $# -eq 3 ] && [[ "$3" =~ [^[:space:]] ]] || die 1 'decide needs "<type>: <summary>", a decision and a reason'
  case "$2" in done|backlog|accepted|withdrawn) ;; *) die 1 "a decision is done, backlog, accepted or withdrawn" ;; esac
  no_pointer
  sp_load || die 1 "the comparison of $TICKET could not be read"
  own="$(jq -cn --arg n "$1" --arg d "$2" --arg r "$3" "$SP_JQ_TEXT"'
    ($n | index(":") // 0) as $i
    | {type: ($n[:$i] | text | ascii_downcase), summary: ($n[$i + 1:] | text), decision: $d, reason: ($r | text)}')"
  found="$(jq -r --argjson own "$own" "$SP_JQ_TEXT"'
    ($own | key) as $k | .diffs[] | select(.key == $k) | .named' <<< "$SPEC")"
  [ -n "$found" ] || die 3 "no difference '$1'. Recorded:
$(jq -r '.diffs[] | "  \(.name)\(if .decision == "" then "" else " (\(.decision))" end)"' <<< "$SPEC")"
  # Said before the code exists, it would let the merge pass with it missing.
  [ "$2" != done ] || [ "$found" = false ] ||
    die 3 "the last comparison still names it: commit what completes it and compare again first"
  sp_append decide "$TIP" "$own"
  cmd_status
}

# Sourced by wf-review.sh, and by its tests for the rules above.
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0

die() { local c="$1"; shift; echo "wf-compare: $*" >&2; exit "$c"; }
CMD="${1:-}"; [ $# -gt 0 ] && shift
case "$CMD" in
  status)        wr_context "$@"; cmd_status ;;
  record|decide) wr_context; "cmd_$CMD" "$@" ;;
  *) echo "usage: wf-compare.sh status|record|decide (see the header of this file)" >&2; exit 1 ;;
esac
