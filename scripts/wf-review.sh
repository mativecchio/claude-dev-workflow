#!/bin/bash
#
# wf-review — the record of a ticket's review rounds, and what follows from it.
#
# After fixing what a review found, nothing reviewed the fixes unless the user
# asked, and each fix round had been bringing new defects. The cycle is in
# guides/review-rounds.md; this script holds the part with one exact answer:
# what is already reviewed, which range comes next, and whether to go on.
#
# Usage (every subcommand prints key=value lines):
#   wf-review.sh start <source> [--commit C] [findings] [--race NAME]...
#                        open a cycle at the commit the review ran on (HEAD by
#                        default). On an open cycle it only adds findings and races.
#                        source: mr-review | code-review | validate | user
#   wf-review.sh next    what to do now: state=review|fix|end|stop|none|closed
#                        (to= and range= only on review; minor= lines on end)
#   wf-review.sh round <commit> [findings] [--race NAME]... [--inline]
#                        record a review of the range that ended at <commit>
#   wf-review.sh close <reason> [--left "important|minor: summary"]...
#                        reason: done | same-race | scope | round-limit | checks
#   wf-review.sh status [--branch B [--commit C]]
#                        the record, for a person or another script; with --branch,
#                        the record of branch B (checked out or not) up to C, by
#                        default B's tip. Always prints branch=, tip= and state_id=,
#                        and the spec_* lines of wf-compare.sh, so state_id covers them.
#   wf-review.sh accept-merge --branch B --state ID [--pr N] [--commit C]
#                        record the user's yes to merge B in the state ID that status
#                        printed (the merge check's chat path); refused when the
#                        record or the tip changed since.
#
#   findings: --important "file:line summary"  --minor "file:line summary"
#   --race: the short name of a lock or race found and about to be fixed
#
# Exit: 1 usage or write error, 2 no ticket or no git repo, 3 no open cycle,
#       4 not here: base branch, detached HEAD, or a guessed ticket (pass WF_TICKET),
#       5 --branch or --commit not in this clone, 6 accept-merge on a changed state.
#
# The record is {ticket dir}/reviews.jsonl, append-only: several sessions may
# write it, and state.json loses concurrent writes. A duplicate line is harmless
# because reading collapses it, and a broken one is skipped, so a damaged record
# means more is reviewed, never less.

WR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
. "$WR_DIR/wf-lib.sh" || exit 1

die() { local c="$1"; shift; echo "wf-review: $*" >&2; exit "$c"; }

# ---------------------------------------------------------------------------
# Rules: no git, no files
# ---------------------------------------------------------------------------

# Whether two points hold the same change of the branch. With the same merge
# base their trees answer exactly; after a rebase or a merge of the base only
# `content` can.
WR_JQ_SAME='
  def same($a; $b):
    $a.commit == $b.commit
    or (if $a.base == $b.base then $a.tree == $b.tree else $a.content == $b.content end);'

# The lines of one repo and branch (stdin) folded into the state of its cycle.
wr_fold() {  # <repo> <branch>
  jq -cnR --arg repo "$1" --arg branch "$2" "$WR_JQ_SAME"'
    def point: {commit, base, tree, content, adate};
    def norm: ascii_downcase | gsub("\\s+"; " ") | gsub("^ | $"; "");
    def items: map(select(type == "object" and (.severity | type) == "string"
                          and (.summary | type) == "string"));
    # A line of the wrong shape (written by hand, or by another version) is skipped.
    def valid: (.kind == "start" or .kind == "round" or .kind == "close" or .kind == "accept")
      and (.commit | type) == "string"
      and (.content | type) == "string"
      and all(.findings, .races, .left; . == null or type == "array");
    def add_races($l): reduce ([($l.races // [])[] | strings | norm | select(. != "")] | unique[]) as $r (.;
      ([.races[] | select(.name == $r)]) as $known
      | if ($known | length) == 0 then .
        elif $l.kind == "start" and any($known[]; same(.at; $l)) then .
        else .repeated = true end
      | .races += [{name: $r, at: ($l | point)}]);
    def add_findings($l): .findings += (($l.findings // [] | items) - .findings);
    # Minor findings of every line of the cycle: the ones not fixed go to --left.
    def add_minors($l): .minors += ([$l.findings // [] | items | .[] | select(.severity != "important")] - .minors);
    reduce (inputs | fromjson? | objects | select(valid)
            | select(.repo == $repo and .branch == $branch)) as $l
      ({cycle: "none", source: "", rounds: 0, inline: 0, repeated: false, findings: [], minors: [],
        left: [], reason: "", races: [], anchor: null, first: null, reviewed: null, closed_at: null,
        accepted: []};
       if $l.kind == "start" and .cycle == "open" then add_findings($l) | add_minors($l) | add_races($l)
       elif $l.kind == "start" then
         .cycle = "open" | .source = $l.source | .rounds = 0 | .inline = 0 | .repeated = false
         | .closed_at = null
         | .findings = ($l.findings // [] | items) | .minors = [] | .left = [] | .reason = ""
         | .anchor = ($l | point) | .first = (.first // .anchor) | add_minors($l) | add_races($l)
       elif $l.kind == "round" and .cycle == "open" then
         # Nothing new since the last line (the start included): not a review of a fix.
         if same(.anchor; $l) then .
         else .rounds += 1 | (if $l.by == "inline" then .inline += 1 else . end)
           | .findings = ($l.findings // [] | items) | add_minors($l)
           | .anchor = ($l | point) | .reviewed = .anchor | add_races($l) end
       elif $l.kind == "close" and .cycle == "open" then
         # A close leaves every important finding still open unless --left names
         # it, with any severity: its exact summary, or the summary followed by
         # " (" (a false positive goes as "minor: <its summary> (not a bug: why)").
         # A close cannot make one vanish.
         .cycle = "closed" | .reason = $l.reason | .left = ($l.left // [] | items)
         | .left as $named
         | .left += [.findings[] | select(.severity == "important")
                     | select((.summary | norm) as $s | all($named[]; (.summary | norm) as $n | ($n == $s or ($n | startswith($s + " ("))) | not))]
         | .closed_at = ($l | point)
       # A yes to merge holds for the exact state it was given in: state_id says which.
       elif $l.kind == "accept" and ($l.state | type) == "string" then .accepted += [$l.state]
       else . end)'
}

# What an open cycle does next, as "<state> <reason>". Rows in order.
wr_decide() {  # <rounds> <important> <minor> <new 0|1> <repeated race 0|1>
  local r="$1" imp="$2" min="$3" new="$4" rep="$5"
  if   [ "$rep" -eq 1 ];                              then echo "stop same-race"
  elif [ "$r" -ge 4 ] && [ "$imp" -gt 0 ];            then echo "stop round-limit"
  elif [ "$r" -ge 2 ] && [ "$imp" -eq 0 ];            then echo "end clean"
  elif [ "$new" -eq 1 ];                              then echo "review unreviewed"
  elif [ "$r" -eq 0 ] || [ $((imp + min)) -gt 0 ];    then echo "fix findings"
  else                                                     echo "end empty"
  fi
}

# ---------------------------------------------------------------------------
# Git
# ---------------------------------------------------------------------------

# Everything the branch changes up to a commit, as one id that survives a rebase:
# hunk positions and blob ids are left out, and every setting that could change
# the text of a diff is fixed. Exit 1 when git fails: hashing what a failed diff
# printed would give every commit the same id, and an unreviewed one would match.
wr_content_id() (  # <merge base> <commit> [pathspec]...
  set -o pipefail
  git diff --no-ext-diff --no-textconv --no-color --no-renames --no-relative --binary \
      -U3 --inter-hunk-context=0 --diff-algorithm=myers --src-prefix=a/ --dst-prefix=b/ \
      "$1" "$2" -- "${@:3}" |
    LC_ALL=C sed -e '/^index /d' -e 's/^@@ .*/@@/' | git hash-object --stdin
)

wr_point() {  # <commit>: {commit, base, tree, content, adate}
  local c mb content=""
  c="$(git rev-parse --verify --quiet "$1^{commit}")" || return 1
  mb="$(git merge-base "$BASE_REF" "$c" 2>/dev/null)"
  # Never empty: two empty ids would compare as equal. The SHA matches only itself.
  if [ -n "$mb" ]; then content="$(wr_content_id "$mb" "$c" 2>/dev/null)" || content=""; fi
  jq -cn --arg c "$c" --arg b "$mb" --arg t "$(git rev-parse "$c^{tree}")" --arg i "${content:-$c}" \
    --arg d "$(git log -1 --format=%at "$c")" '{commit: $c, base: $b, tree: $t, content: $i, adate: $d}'
}

WR_EMPTY_TREE=4b825dc642cb6eb9a060e54bf8d69288fbee4904

# CODE_PATHS: the pathspecs of everything but documentation and the tickets' folders.
# The project's config is next to those folders and counts: it says what the checks run.
wr_code_paths() {
  local pat
  CODE_PATHS=(':/' ':(top,exclude,glob)**/.claude/workflow/*/**')
  while IFS= read -r pat; do
    [ -n "$pat" ] && CODE_PATHS+=(":(top,exclude)$pat")
  done <<< "$(wf_docs_patterns)"
}

# Where a recorded point is in TIP's history, as "<commit> <basis>".
# A rebase keeps the author date, so commits with the recorded one are tried
# first; then at most WR_SCAN others, newest first (a squash changes the date),
# so a long branch does not pay one diff per commit on every call.
WR_SCAN=100
wr_resolve() {  # <point>
  local sha content adate mb c cmb cid cands
  sha="$(jq -r '.commit' <<< "$1")"; content="$(jq -r '.content' <<< "$1")"; adate="$(jq -r '.adate // ""' <<< "$1")"
  if git merge-base --is-ancestor "$sha" "$TIP" 2>/dev/null; then echo "$sha commit"; return; fi
  mb="$(git merge-base "$BASE_REF" "$TIP" 2>/dev/null)"
  if [ -n "$mb" ]; then
    cands="$(git log --format='%at %H' "$BASE_REF..$TIP" 2>/dev/null |
      awk -v d="$adate" -v n="$WR_SCAN" '$1 == d { print $2; next } { o[++k] = $2 }
        END { for (i = 1; i <= k && i <= n; i++) print o[i] }')"
    for c in $cands; do
      cmb="$(git merge-base "$BASE_REF" "$c" 2>/dev/null)" || continue
      cid="$(wr_content_id "$cmb" "$c" 2>/dev/null)" || continue
      if [ "$cid" = "$content" ]; then echo "$c equivalent"; return; fi
    done
  fi
  # Neither: the whole branch, from the empty tree when there is no base.
  echo "${mb:-$WR_EMPTY_TREE} branch"
}

# ---------------------------------------------------------------------------
# Record
# ---------------------------------------------------------------------------

# TIP is the commit the record is read against: HEAD, or with --branch the tip
# of another branch (a PR's head), so the merge check can read a branch that is
# not checked out. TICKET then comes from that branch alone.
wr_context() {  # [--branch B [--commit C]]
  local want="" at="" r
  while [ $# -gt 0 ]; do
    case "$1" in
      --branch|--commit)
        { [ $# -ge 2 ] && [ -n "$2" ]; } || die 1 "$1 needs a value"
        if [ "$1" = "--branch" ]; then want="$2"; else at="$2"; fi
        shift 2 ;;
      *) die 1 "unknown option '$1'" ;;
    esac
  done
  [ -z "$at" ] || [ -n "$want" ] || die 1 "--commit needs --branch"
  command -v jq >/dev/null 2>&1 || die 1 "jq not available: the review record cannot be read"
  git rev-parse --verify --quiet HEAD >/dev/null 2>&1 || die 2 "not a git repo, or it has no commits"
  wf_config_prime
  if [ -n "$want" ]; then
    git check-ref-format --branch "$want" >/dev/null 2>&1 || die 1 "'$want' is not a branch name"
    if [ -n "$at" ]; then
      TIP="$(git rev-parse --verify --quiet "$at^{commit}")" || die 5 "commit '$at' is not in this clone"
    else
      TIP="$(git rev-parse --verify --quiet "refs/heads/$want^{commit}")" ||
        TIP="$(git rev-parse --verify --quiet "refs/remotes/$(git remote | head -1)/$want^{commit}")" ||
        die 5 "branch '$want' is not in this clone"
    fi
    REPO_NAME="$(basename "$(wf_main_root)")"
    r="$(wf_ticket_of_branch "$want")" || die 2 "branch '$want' names no ticket: there is no record to use"
    TICKET="${r%% *}"; TICKET_SOURCE="${r##* }"; BRANCH="$want"
  else
    TIP="$(git rev-parse HEAD)"
    TICKET="$(wf_ticket)" || die 2 "no ticket for this checkout: there is no record to use"
    TICKET_SOURCE="$(wf_ticket_source)"
    BRANCH="$(git branch --show-current)"
  fi
  REPO_NAME="$(basename "$(wf_main_root)")"
  BASE_REF="$(bash "$WR_DIR/wf-diff.sh" --base --branch "$TIP" 2>/dev/null | sed -n 's/^base_ref=//p')"
  # Not wf_dir: reading a record must not create the ticket's folder.
  RECORD="$(wf_tickets_root)/$TICKET/reviews.jsonl"
}

wr_load() {
  if [ -e "$RECORD" ]; then
    [ -r "$RECORD" ] || die 1 "cannot read $RECORD"
    STATE="$(wr_fold "$REPO_NAME" "$BRANCH" < "$RECORD")"
  else
    STATE="$(wr_fold "$REPO_NAME" "$BRANCH" < /dev/null)"
  fi
  [ -n "$STATE" ] || die 1 "cannot read $RECORD"
}

st() { jq -r "$1" <<< "$STATE"; }

wr_append() {  # <kind> <commit> <own fields>
  local point line
  point="$(wr_point "$2")" || die 1 "'$2' is not a commit"
  line="$(jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg kind "$1" --arg repo "$REPO_NAME" \
    --arg branch "$BRANCH" --argjson point "$point" --argjson own "$3" \
    '{ts: $ts, kind: $kind, repo: $repo, branch: $branch} + $point + $own')"
  [ -n "$line" ] || die 1 "could not build the line; nothing was recorded"
  # The folder of the record's ticket, not wf_dir's: with --branch it is another one.
  mkdir -p "$(dirname "$RECORD")" 2>/dev/null || die 1 "cannot create the ticket's folder; nothing was recorded"
  { printf '%s\n' "$line" >> "$RECORD"; } 2>/dev/null || die 1 "cannot write $RECORD; nothing was recorded"
}

# Appends {severity, summary} to a JSON list; one short line per finding.
add_item() {  # <list> <severity> <summary>
  jq -c --arg s "$2" --arg t "$3" \
    '. + [{severity: $s, summary: ($t | gsub("\\s+"; " ") | gsub("^ | $"; "") | .[0:300])}]' <<< "$1"
}

in_history() { git merge-base --is-ancestor "$1" "$TIP" 2>/dev/null; }

# ---------------------------------------------------------------------------
# Subcommands
# ---------------------------------------------------------------------------

# FROM and BASIS: the last commit a round covered, in any cycle of the branch;
# with none, the commit of its first start. Commits made between two cycles are
# after it, so they are reviewed too.
load_from() {
  local p r
  p="$(st '.reviewed // .first // empty | tojson')"
  FROM=""; BASIS=""; COMMITS=0
  [ -n "$p" ] || return 0
  r="$(wr_resolve "$p")"; FROM="${r%% *}"; BASIS="${r##* }"
  if [ "$FROM" = "$WR_EMPTY_TREE" ]; then COMMITS="$(git rev-list --count "$TIP")"
  else COMMITS="$(git rev-list --count "$FROM..$TIP")"; fi
}

print_next() {
  local new=0 head to cycle reason rounds rep imp min races same d state
  wr_load
  head="$(wr_point "$TIP")"; to="$TIP"
  # One read of the state: each jq is a process, and next runs all the time.
  { read -r cycle; read -r reason; read -r rounds; read -r rep; read -r imp; read -r min; read -r races; read -r same; } < <(
    jq -r --argjson head "$head" "$WR_JQ_SAME"'
      .cycle, .reason, .rounds, (if .repeated then 1 else 0 end),
      ([.findings[] | select(.severity == "important")] | length),
      ([.findings[] | select(.severity != "important")] | length),
      ([.races[].name] | unique | join(", ")),
      (.anchor != null and same(.anchor; $head))' <<< "$STATE")
  [ -n "$cycle" ] && [ -n "$rounds" ] && [ -n "$imp" ] && [ -n "$min" ] && [ -n "$same" ] ||
    die 1 "cannot read the state of $RECORD"
  if [ "$cycle" != "open" ]; then
    printf 'state=%s\nreason=%s\nknown_races=%s\n' "$cycle" "$reason" "$races"
    return
  fi
  [ "$same" = "true" ] || new=1
  d="$(wr_decide "$rounds" "$imp" "$min" "$new" "$rep")"; state="${d%% *}"; reason="${d#* }"
  load_from
  printf 'state=%s\nreason=%s\nrounds=%s\nfrom=%s\ncommits=%s\nbasis=%s\nknown_races=%s\n' \
    "$state" "$reason" "$rounds" "$FROM" "$COMMITS" "$BASIS" "$races"
  # The range only when there is one to review: a round recorded at the wrong
  # moment would review nothing.
  [ "$state" = "review" ] && printf 'to=%s\nrange=%s\n' "$to" "$FROM..$to"
  case "$state" in
    fix|stop) st '.findings[] | "finding=\(.severity): \(.summary)"' ;;
    end)      st '.minors[] | "minor=\(.summary)"' ;;
  esac
}

# The options start and round share: FINDINGS, RACES, INLINE and COMMIT.
parse_opts() {  # <options allowed besides findings and races> <args>...
  local allowed=" $1 "; shift
  FINDINGS='[]'; RACES='[]'; INLINE=0; COMMIT=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --important|--minor|--race|--commit)
        { [ $# -ge 2 ] && [ -n "$2" ]; } || die 1 "$1 needs a value"
        case "$1" in
          --race)   RACES="$(jq -c --arg r "$2" '. + [$r | gsub("\\s+"; " ")]' <<< "$RACES")" ;;
          --commit) case "$allowed" in *" $1 "*) COMMIT="$2" ;; *) die 1 "unknown option $1" ;; esac ;;
          *)        FINDINGS="$(add_item "$FINDINGS" "${1#--}" "$2")" ;;
        esac
        shift 2 ;;
      --inline)
        case "$allowed" in *" $1 "*) INLINE=1 ;; *) die 1 "unknown option $1" ;; esac
        shift ;;
      *) die 1 "unknown option '$1'" ;;
    esac
  done
}

# A ticket guessed from the pointer may be another one's: a cycle on a branch that
# names no ticket needs WF_TICKET=<ticket> on every call.
no_pointer() {
  [ "$TICKET_SOURCE" != "pointer" ] ||
    die 4 "no ticket in this branch ($TICKET is only the last active one): pass WF_TICKET=<ticket> on every call"
}

cmd_start() {
  local source="${1:-}"
  case "$source" in mr-review|code-review|validate|user) shift ;; *) die 1 "start needs mr-review, code-review, validate or user" ;; esac
  parse_opts "--commit" "$@"
  [ -n "$BRANCH" ] || die 4 "HEAD is detached: check out the ticket's branch first"
  [ "$BRANCH" != "$(wf_base)" ] || die 4 "'$BRANCH' is the base branch: a cycle runs on the ticket's branch"
  no_pointer
  COMMIT="${COMMIT:-HEAD}"
  in_history "$COMMIT" || die 1 "'$COMMIT' is not in the history of HEAD"
  wr_append start "$COMMIT" "$(jq -cn --arg s "$source" --argjson f "$FINDINGS" --argjson r "$RACES" \
    '{source: $s, findings: $f, races: $r}')"
  print_next
}

cmd_round() {
  local commit="${1:-}" by=code-review before
  case "$commit" in ''|-*) die 1 "round needs the commit the reviewed range ended at (next's to=)" ;; esac
  shift; parse_opts "--inline" "$@"
  no_pointer
  wr_load
  [ "$(st .cycle)" = "open" ] || die 3 "no open cycle: run start first"
  in_history "$commit" || die 1 "'$commit' is not in the history of HEAD: run next and review its range"
  [ "$INLINE" -eq 1 ] && by=inline
  before="$(st .rounds)"
  wr_append round "$commit" "$(jq -cn --arg b "$by" --argjson f "$FINDINGS" --argjson r "$RACES" \
    '{by: $b, findings: $f, races: $r}')"
  wr_load
  [ "$(st .rounds)" != "$before" ] || echo "wf-review: nothing changed since the last line: no new round" >&2
  print_next
}

cmd_close() {
  local reason="${1:-}" left='[]' sev
  case "$reason" in done|same-race|scope|round-limit|checks) shift ;; *) die 1 "close needs done, same-race, scope, round-limit or checks" ;; esac
  while [ $# -gt 0 ]; do
    { [ "$1" = "--left" ] && [ $# -ge 2 ]; } || die 1 "unknown option '$1'"
    sev="${2%%:*}"
    case "$sev" in important|minor) ;; *) die 1 "--left needs \"important: summary\" or \"minor: summary\"" ;; esac
    left="$(add_item "$left" "$sev" "${2#*:}")"; shift 2
  done
  no_pointer
  wr_load
  [ "$(st .cycle)" = "open" ] || die 3 "no open cycle"
  wr_append close "$TIP" "$(jq -cn --arg r "$reason" --argjson l "$left" '{reason: $r, left: $l}')"
  cmd_status
}

# Commits after the close of the cycle: the ones the user was not shown at its end.
# One that touches only documentation does not count: deferring a difference with
# the spec writes it in the backlog, after the close.
after_close() {
  local p r
  p="$(st '.closed_at // empty | tojson')"
  [ -n "$p" ] || { echo 0; return; }
  r="$(wr_resolve "$p")"; r="${r%% *}"
  if [ "$r" = "$WR_EMPTY_TREE" ]; then r="$TIP"; else r="$r..$TIP"; fi
  wr_code_paths
  # A pattern git refuses must not read as "nothing after the close".
  git rev-list --count --full-history "$r" -- "${CODE_PATHS[@]}" 2>/dev/null || git rev-list --count "$r"
}

# The record's lines; state_id fingerprints them (accepted= aside), so a yes
# given for one state is not taken for another: a new commit changes tip=, a
# new review line changes the rest.
status_lines() {
  local spec
  wr_load; load_from
  # reviewed: only what a round covered, never the commit of a start.
  # important: what is still open, or what was left once closed.
  # On basis=branch nothing reviewed was found: FROM is the merge base, not a review.
  [ "$BASIS" = "branch" ] && FROM=""
  printf 'branch=%s\ntip=%s\n' "$BRANCH" "$TIP"
  jq -r --arg from "$FROM" --arg basis "$BASIS" --arg n "$COMMITS" --arg ac "$(after_close)" '
    "cycle=\(.cycle)", "source=\(.source)", "rounds=\(.rounds)", "inline=\(.inline)",
    "reviewed=\(if .reviewed then $from else "" end)", "basis=\($basis)", "unreviewed=\($n)",
    "after_close=\($ac)",
    "important=\([(if .cycle == "closed" then .left else .findings end)[]
                   | select(.severity == "important")] | length)",
    "reason=\(.reason)", "races=\([.races[].name] | unique | join(", "))",
    (.left[] | "left=\(.severity): \(.summary)"),
    (if .cycle == "open" then .minors[] | "minor=\(.summary)" else empty end)' <<< "$STATE" || return 1
  # Whole or not at all, and never the end of status: the review's lines still count.
  # shellcheck source=/dev/null
  spec="$(. "$WR_DIR/wf-compare.sh" 2>/dev/null && sp_lines 2>/dev/null)" || spec="spec=error"
  printf '%s\n' "$spec"
}

cmd_status() {
  local lines
  lines="$(status_lines)" || exit $?
  printf '%s\n' "$lines"
  printf 'state_id=%s\n' "$(printf '%s' "$lines" | cksum | cut -d' ' -f1)"
  wr_load   # status_lines ran in a subshell: its STATE is not this one
  st '.accepted[] | "accepted=\(.)"'
}

cmd_accept_merge() {
  local state="" pr="" lines id
  while [ $# -gt 0 ]; do
    case "$1" in
      --state|--pr) { [ $# -ge 2 ] && [ -n "$2" ]; } || die 1 "$1 needs a value"
                    if [ "$1" = "--state" ]; then state="$2"; else pr="$2"; fi; shift 2 ;;
      *) die 1 "unknown option '$1'" ;;
    esac
  done
  [ -n "$state" ] || die 1 "accept-merge needs --state <state_id> (from status)"
  lines="$(status_lines)" || exit $?
  id="$(printf '%s' "$lines" | cksum | cut -d' ' -f1)"
  [ "$id" = "$state" ] || die 6 "the record or the tip changed since the user was asked: ask again"
  wr_append accept "$TIP" "$(jq -cn --arg s "$state" --arg p "$pr" '{state: $s, pr: $p}')"
  echo "accepted=$state"
}

# Sourced by its tests for the rules above.
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0

CMD="${1:-}"; [ $# -gt 0 ] && shift
case "$CMD" in
  start|round|close) wr_context; "cmd_$CMD" "$@" ;;
  next)              wr_context; print_next ;;
  status)            wr_context "$@"; cmd_status ;;
  accept-merge)
    # --branch and --commit are the context's; the rest are accept-merge's.
    CTX=(); REST=()
    while [ $# -gt 0 ]; do
      case "$1" in --branch|--commit) CTX+=("$1" "${2:-}"); shift; [ $# -gt 0 ] && shift ;;
                   *) REST+=("$1"); shift ;; esac
    done
    [ ${#CTX[@]} -gt 0 ] || die 1 "accept-merge needs --branch <branch>"
    wr_context "${CTX[@]}"; cmd_accept_merge "${REST[@]}" ;;
  *) echo "usage: wf-review.sh start|next|round|close|status|accept-merge (see the header of this file)" >&2; exit 1 ;;
esac
