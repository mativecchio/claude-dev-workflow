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
#   wf-review.sh round <commit> [findings] [--race NAME]... [--inline]
#                        record a review of the range that ended at <commit>
#   wf-review.sh close <reason> [--left "important|minor: summary"]...
#                        reason: done | same-race | scope | round-limit | checks
#   wf-review.sh status  the record, for a person or another script
#
#   findings: --important "file:line summary"  --minor "file:line summary"
#   --race: the short name of a lock or race found and about to be fixed
#
# Exit: 1 usage or write error, 2 no ticket or no git repo, 3 no open cycle,
#       4 a cycle cannot start here (base branch, detached HEAD, guessed ticket).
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
    def point: {commit, base, tree, content};
    def norm: ascii_downcase | gsub("^\\s+|\\s+$"; "");
    def add_races($l): reduce (($l.races // [])[] | norm) as $r (.;
      ([.races[] | select(.name == $r)]) as $known
      | if ($known | length) == 0 then .
        elif $l.kind == "start" and any($known[]; same(.at; $l)) then .
        else .repeated = true end
      | .races += [{name: $r, at: ($l | point)}]);
    def add_findings($l): .findings += (($l.findings // []) - .findings);
    reduce (inputs | fromjson? | objects
            | select(.repo == $repo and .branch == $branch)) as $l
      ({cycle: "none", source: "", rounds: 0, inline: 0, repeated: false, findings: [],
        left: [], reason: "", races: [], anchor: null, first: null, reviewed: null};
       if $l.kind == "start" and .cycle == "open" then add_findings($l) | add_races($l)
       elif $l.kind == "start" then
         .cycle = "open" | .source = $l.source | .rounds = 0 | .inline = 0 | .repeated = false
         | .findings = ($l.findings // []) | .left = [] | .reason = ""
         | .anchor = ($l | point) | .first = (.first // .anchor) | add_races($l)
       elif $l.kind == "round" and .cycle == "open" then
         if .rounds > 0 and same(.anchor; $l) then .
         else .rounds += 1 | (if $l.by == "inline" then .inline += 1 else . end)
           | .findings = ($l.findings // [])
           | .anchor = ($l | point) | .reviewed = .anchor | add_races($l) end
       elif $l.kind == "close" and .cycle == "open" then
         .cycle = "closed" | .reason = $l.reason | .left = ($l.left // [])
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
# the text of a diff is fixed.
wr_content_id() {  # <merge base> <commit>
  git diff --no-ext-diff --no-textconv --no-color --no-renames --no-relative --binary \
      -U3 --inter-hunk-context=0 --diff-algorithm=myers --src-prefix=a/ --dst-prefix=b/ \
      "$1" "$2" -- |
    LC_ALL=C sed -e '/^index /d' -e 's/^@@ .*/@@/' | git hash-object --stdin
}

wr_point() {  # <commit>: {commit, base, tree, content}
  local c mb content
  c="$(git rev-parse --verify --quiet "$1^{commit}")" || return 1
  mb="$(git merge-base "$BASE_REF" "$c" 2>/dev/null)"
  # Never empty: two empty ids would compare as equal.
  if [ -n "$mb" ]; then content="$(wr_content_id "$mb" "$c")"; else content="$c"; fi
  jq -cn --arg c "$c" --arg b "$mb" --arg t "$(git rev-parse "$c^{tree}")" --arg i "${content:-$c}" \
    '{commit: $c, base: $b, tree: $t, content: $i}'
}

# Where a recorded point is in HEAD's history, as "<commit> <basis>".
wr_resolve() {  # <point>
  local sha content mb c cmb
  sha="$(jq -r '.commit' <<< "$1")"; content="$(jq -r '.content' <<< "$1")"
  if git merge-base --is-ancestor "$sha" HEAD 2>/dev/null; then echo "$sha commit"; return; fi
  mb="$(git merge-base "$BASE_REF" HEAD 2>/dev/null)"
  for c in $(git rev-list "$BASE_REF..HEAD" 2>/dev/null); do
    cmb="$(git merge-base "$BASE_REF" "$c" 2>/dev/null)" || continue
    if [ "$(wr_content_id "$cmb" "$c")" = "$content" ]; then echo "$c equivalent"; return; fi
  done
  # Neither: the whole branch, from its first commit when there is no base.
  echo "${mb:-$(git rev-list --max-parents=0 HEAD | tail -1)} branch"
}

# ---------------------------------------------------------------------------
# Record
# ---------------------------------------------------------------------------

wr_context() {
  command -v jq >/dev/null 2>&1 || die 1 "jq not available: the review record cannot be read"
  git rev-parse --verify --quiet HEAD >/dev/null 2>&1 || die 2 "not a git repo, or it has no commits"
  wf_config_prime
  TICKET="$(wf_ticket)" || die 2 "no ticket for this checkout: there is no record to use"
  REPO_NAME="$(basename "$(wf_main_root)")"
  BRANCH="$(git branch --show-current)"
  BASE_REF="$(bash "$WR_DIR/wf-diff.sh" --base 2>/dev/null | sed -n 's/^base_ref=//p')"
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
  wf_dir >/dev/null || die 1 "cannot create the ticket's folder; nothing was recorded"
  { printf '%s\n' "$line" >> "$RECORD"; } 2>/dev/null || die 1 "cannot write $RECORD; nothing was recorded"
}

# Appends {severity, summary} to a JSON list; one short line per finding.
add_item() {  # <list> <severity> <summary>
  jq -c --arg s "$2" --arg t "$3" \
    '. + [{severity: $s, summary: ($t | gsub("\\s+"; " ") | gsub("^ | $"; "") | .[0:300])}]' <<< "$1"
}

in_history() { git merge-base --is-ancestor "$1" HEAD 2>/dev/null; }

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
  COMMITS="$(git rev-list --count "$FROM..HEAD")"
}

print_next() {
  local new=0 head to cycle reason rounds rep imp min races same d state
  wr_load
  head="$(wr_point HEAD)"; to="$(git rev-parse HEAD)"
  # One read of the state: each jq is a process, and next runs all the time.
  { read -r cycle; read -r reason; read -r rounds; read -r rep; read -r imp; read -r min; read -r races; read -r same; } < <(
    jq -r --argjson head "$head" "$WR_JQ_SAME"'
      .cycle, .reason, .rounds, (if .repeated then 1 else 0 end),
      ([.findings[] | select(.severity == "important")] | length),
      ([.findings[] | select(.severity != "important")] | length),
      ([.races[].name] | unique | join(", ")),
      (.anchor != null and same(.anchor; $head))' <<< "$STATE")
  if [ "$cycle" != "open" ]; then
    printf 'state=%s\nreason=%s\nknown_races=%s\n' "$cycle" "$reason" "$races"
    return
  fi
  [ "$same" = "true" ] || new=1
  d="$(wr_decide "$rounds" "$imp" "$min" "$new" "$rep")"; state="${d%% *}"; reason="${d#* }"
  load_from
  printf 'state=%s\nreason=%s\nrounds=%s\nfrom=%s\nto=%s\nrange=%s\ncommits=%s\nbasis=%s\nknown_races=%s\n' \
    "$state" "$reason" "$rounds" "$FROM" "$to" "$FROM..$to" "$COMMITS" "$BASIS" "$races"
  case "$state" in fix|stop) st '.findings[] | "finding=\(.severity): \(.summary)"' ;; esac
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
          --race)   RACES="$(jq -c --arg r "$2" '. + [$r]' <<< "$RACES")" ;;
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

cmd_start() {
  local source="${1:-}" src
  case "$source" in mr-review|code-review|validate|user) shift ;; *) die 1 "start needs mr-review, code-review, validate or user" ;; esac
  parse_opts "--commit" "$@"
  [ -n "$BRANCH" ] || die 4 "HEAD is detached: check out the ticket's branch first"
  [ "$BRANCH" != "$(wf_base)" ] || die 4 "'$BRANCH' is the base branch: a cycle runs on the ticket's branch"
  src="$(wf_ticket_source)"
  [ "$src" != "pointer" ] || die 4 "no ticket in this branch ($TICKET is only the last active one): pass WF_TICKET=<ticket>"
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
  wr_load
  [ "$(st .cycle)" = "open" ] || die 3 "no open cycle: run start first"
  in_history "$commit" || die 1 "'$commit' is not in the history of HEAD: run next and review its range"
  [ "$INLINE" -eq 1 ] && by=inline
  before="$(st .rounds)"
  wr_append round "$commit" "$(jq -cn --arg b "$by" --argjson f "$FINDINGS" --argjson r "$RACES" \
    '{by: $b, findings: $f, races: $r}')"
  wr_load
  [ "$(st .rounds)" != "$before" ] || echo "wf-review: that change was already reviewed: no new round" >&2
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
  wr_load
  [ "$(st .cycle)" = "open" ] || die 3 "no open cycle"
  wr_append close HEAD "$(jq -cn --arg r "$reason" --argjson l "$left" '{reason: $r, left: $l}')"
  cmd_status
}

cmd_status() {
  wr_load; load_from
  # reviewed: only what a round covered, never the commit of a start.
  # important: what is still open, or what was left once closed.
  jq -r --arg from "$FROM" --arg basis "$BASIS" --arg n "$COMMITS" '
    "cycle=\(.cycle)", "source=\(.source)", "rounds=\(.rounds)", "inline=\(.inline)",
    "reviewed=\(if .reviewed then $from else "" end)", "basis=\($basis)", "unreviewed=\($n)",
    "important=\([(if .cycle == "closed" then .left else .findings end)[]
                   | select(.severity == "important")] | length)",
    "reason=\(.reason)", "races=\([.races[].name] | unique | join(", "))",
    (.left[] | "left=\(.severity): \(.summary)")' <<< "$STATE"
}

# Sourced by its tests for the rules above.
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0

CMD="${1:-}"; [ $# -gt 0 ] && shift
case "$CMD" in
  start|round|close) wr_context; "cmd_$CMD" "$@" ;;
  next)              wr_context; print_next ;;
  status)            wr_context; cmd_status ;;
  *) echo "usage: wf-review.sh start|next|round|close|status (see the header of this file)" >&2; exit 1 ;;
esac
