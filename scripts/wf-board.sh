#!/bin/bash
#
# The task board of one project: what is in progress, blocked, ready, to decide
# or parked, read from its markdown backlogs and its wf tickets. Read-only: it
# never changes a backlog or a ticket. Format: guides/backlog.md.
#
# This script gathers the inputs (the scope, the backlog files, the ticket
# states, git) into a manifest; wf-board.py reads the files and applies the
# rules. Every effect lives here, no rule about entries does.
#
# Usage:
#   wf-board.sh [--no-open] [dir]   write the page to ~/.claude/workflow/boards/<project>.html
#                                   and open it; the path is the last line on stdout
#   wf-board.sh --json [dir]        the board model as JSON instead (dir: where to run from;
#                                   cwd by default)
#
# The page is written outside every repo, whole or not at all (a temporary file
# in the same folder, then mv): two runs at once leave the last one's page.
#
# Environment (tests): WF_BOARD_NOW sets the generated-at stamp; WF_BOARD_OPENER
# replaces the browser opener (open on macOS, xdg-open elsewhere).

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HERE/wf-lib.sh"
USAGE="Usage: wf-board.sh [--json | --no-open] [dir]"

die() { printf 'wf-board: %s\n' "$1" >&2; exit "${2:-1}"; }

lib() {  # <dir> <wf-lib command...>: run wf-lib.sh from that directory
  local d="$1"; shift
  (cd "$d" 2>/dev/null && bash "$LIB" "$@")
}

# Manifest parts, one JSON object per line, slurped at the end.
TMP=""
warn() {  # <kind> [key value]...
  local kind="$1"; shift
  jq -nc --arg kind "$kind" --args '$ARGS.positional as $a
    | reduce range(0; $a | length; 2) as $i ({kind: $kind}; .[$a[$i]] = $a[$i + 1])' "$@" \
    >> "$TMP/warnings"
}

config_of() { printf '%s/.claude/workflow/config.json' "$1"; }

cfg() {  # <repo> <jq filter>: a key of the repo's config, both levels merged (the
  # project's project.json under the repo's config.json); empty when missing or invalid
  lib "$1" config "$2" 2>/dev/null
}

# What git says about one repo's ticket branches, as raw facts; the rule that
# turns them into "finished" is wf_board_tickets.py's. Per repo: every local and
# remote branch, listed once; the base's tip (the remote's when the local base is
# behind it: a merge on the host counts before anyone pulls); and the base's
# first-parent line. Per ticket: one jq read and, when the branch exists, one
# merge-base and one lookup. Writes one line per ticket to $TMP/tickets.tsv:
# <state> <repo> <exists> <ancestor> <first_parent>, each fact true, false or
# null (git could not tell).
sha_of() {  # <full ref>: its sha from $TMP/refs; exit 1 when it is not there
  awk -v r="$1" '$1 == r { print $2; f = 1; exit } END { exit !f }' "$TMP/refs"
}

# A branch's sha: the local one, else the one on the remote git would pick or on
# the base's. Exit 2 when only another remote has it: it may be an open branch or a
# copy left behind after a merge, and git cannot tell which. Exit 1 when none has it.
branch_sha() {  # <repo> <branch> <the base's remote>
  local repo="$1" b="$2" r
  sha_of "refs/heads/$b" && return 0
  for r in "$(lib "$repo" remote-of "$b")" "$3"; do
    [ -n "$r" ] && sha_of "refs/remotes/$r/$b" && return 0
  done
  while IFS= read -r r; do
    sha_of "refs/remotes/$r/$b" && return 2
  done < <(git -C "$repo" remote 2>/dev/null)
  return 1
}

ticket_facts() {  # <repo>
  local repo="$1" base ref home="" bsha="" rsha="" s br sha found ex an fp git_ok=1
  git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || git_ok=""
  : > "$TMP/fp"
  if [ -n "$git_ok" ]; then
    git -C "$repo" for-each-ref --format='%(refname) %(objectname)' refs/heads refs/remotes > "$TMP/refs" 2>/dev/null
    base="$(lib "$repo" base)"
    # A base written as <remote>/<name> is never the local <name>, which may follow
    # another remote: base-refs prints it too, and it does not match here.
    while IFS= read -r ref; do
      case "$ref" in
        "refs/heads/$base") bsha="$(sha_of "$ref")" ;;
        refs/remotes/*) rsha="$(sha_of "$ref")"; home="${ref#refs/remotes/}"
          if [ "$home" = "$base" ]; then home="${base%%/*}"; else home="${home%"/$base"}"; fi ;;
      esac
    done < <(lib "$repo" base-refs 2>/dev/null)
    if [ -z "$bsha" ] || { [ -n "$rsha" ] && git -C "$repo" merge-base --is-ancestor "$bsha" "$rsha" 2>/dev/null; }; then
      bsha="$rsha"
    fi
    [ -n "$bsha" ] && git -C "$repo" rev-list --first-parent "$bsha" > "$TMP/fp" 2>/dev/null
  fi
  for s in "$(lib "$repo" tickets-root)"/*/state.json; do
    [ -f "$s" ] || continue
    br="$(jq -r '.branch // empty | tostring' "$s" 2>/dev/null)"
    ex=null; an=null; fp=null
    if [ -n "$br" ] && [ -n "$git_ok" ]; then
      sha="$(branch_sha "$repo" "$br" "$home")"; found=$?
      if [ -z "$sha" ]; then ex=false
      else
        ex=true
        if [ -n "$bsha" ]; then
          if git -C "$repo" merge-base --is-ancestor "$sha" "$bsha" 2>/dev/null; then an=true; else an=false; fi
          if grep -qxF "$sha" "$TMP/fp"; then fp=true; else fp=false; fi
        fi
        # Only on another remote: a merge into the base is proof, anything else is not.
        [ "$found" -ne 2 ] || [ "$an/$fp" = true/false ] || an=null
      fi
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$s" "$repo" "$ex" "$an" "$fp" >> "$TMP/tickets.tsv"
  done
}

SEEN=""
# One repo of the scope: a label hint always; its config, backlog files and
# tickets the first time its real path is seen.
add_repo() {  # <path> <label source> <label> [has_registry]
  local path="$1" src="$2" label="$3" reg="${4:-false}" real f lane source line
  if [ ! -d "$path" ]; then
    warn repo_missing repo "$label" path "$path"
    return
  fi
  real="$(cd "$path" && pwd -P)"
  jq -nc --arg p "$real" --arg s "$src" --arg v "$label" --argjson r "$reg" \
    '{path: $p, hints: [{source: $s, value: $v}], has_registry: $r}' >> "$TMP/repos"
  case "
$SEEN
" in *"
$real
"*) return ;; esac
  SEEN="$SEEN
$real"

  f="$(config_of "$real")"
  if [ -f "$f" ] && ! jq empty "$f" >/dev/null 2>&1; then
    warn bad_config repo "$label" file "$f"
  fi
  jq -nc --arg p "$real" --arg l "$(cfg "$real" .language)" --arg k "$(cfg "$real" .workspace.key)" \
    --arg d "$(basename "$real")" \
    '{path: $p, language: $l, hints: ([if $k != "" then {source: "workspace_key", value: $k} else empty end]
       + [{source: "dir", value: $d}]), has_registry: false}' >> "$TMP/repos"

  lib "$real" backlog-files | while IFS="$(printf '\t')" read -r line source lane; do
    [ -n "$line" ] || continue
    jq -nc --arg p "$line" --arg s "$source" --arg l "$lane" --arg r "$real" \
      '{path: $p, source: $s, lane: $l, found_in: $r}' >> "$TMP/files"
  done

  ticket_facts "$real"
}

related_of() {  # <repo>: its related_projects, as label hints
  local repo="$1" name p
  cfg "$repo" '.related_projects[]? | select((.path // "") != "")
    | [(.name // "" | if . == "" then null else . end) // (.path | rtrimstr("/") | split("/") | last), .path] | @tsv' |
  while IFS="$(printf '\t')" read -r name p; do
    [ -n "$p" ] || continue
    printf '%s\t%s\n' "$name" "$(lib "$repo" resolve-path "$p")"
  done
}

root_lanes() {  # <root>: backlog.lanes of the root's config, {} when missing or not an object
  local l
  l="$(cfg "$1" '.backlog.lanes | if type == "object" then . else {} end | tojson')"
  [ -n "$l" ] || l='{}'
  printf '%s' "$l"
}

project_warning() {  # <root>: a project.json that cannot be read shows on the page
  local out f
  out="$(lib "$1" project-check 2>/dev/null)"
  printf '%s\n' "$out" | grep -qx 'project_status=broken' || return 0
  f="$(printf '%s\n' "$out" | sed -n 's/^project=//p' | head -1)"
  [ -n "$f" ] && [ "$f" != none ] || f="$(printf '%s\n' "$out" | sed -n 's/^project_root=//p' | head -1)/.claude/workflow/project.json"
  warn bad_config repo "$(basename "$1")" file "$f"
}

collect() {  # <dir>: writes the manifest to stdout
  local dir="$1" main root ws rc key p regs regrc f
  main="$(lib "$dir" main-root)"
  main="$(cd "$main" && pwd -P)"
  root="$main"
  ws="$(lib "$main" workspace)"; rc=$?
  case "$rc" in
    0) root="$(cd "$ws" && pwd -P)" ;;
    2) warn workspace_missing path "$ws" ;;
  esac

  project_warning "$root"
  regs="$(lib "$root" registry-repos "$root" 2>/dev/null)"; regrc=$?
  if [ "$regrc" -eq 3 ]; then
    f="$root/.specify/memory/registry.md"; [ -f "$f" ] || f="$root/.specify/memory/repos.md"
    warn registry_no_path file "$f"
  fi
  if [ "$regrc" -eq 0 ]; then add_repo "$root" dir "$(basename "$root")" true
  else add_repo "$root" dir "$(basename "$root")"
  fi
  # Process substitution, not a pipe: add_repo must run in this shell to keep SEEN.
  while IFS="$(printf '\t')" read -r key p; do
    [ -n "$key" ] && add_repo "$p" registry "$key"
  done < <(printf '%s\n' "$regs")
  while IFS="$(printf '\t')" read -r key p; do add_repo "$p" related "$key"; done < <(related_of "$root")
  if [ "$main" != "$root" ]; then
    add_repo "$main" dir "$(basename "$main")"
    while IFS="$(printf '\t')" read -r key p; do add_repo "$p" related "$key"; done < <(related_of "$main")
  fi

  jq -Rs 'split("\n") | map(select(. != "") | split("\t")
    | {state: .[0], repo: .[1], exists: (.[2] | fromjson), ancestor: (.[3] | fromjson),
       first_parent: (.[4] | fromjson)})' "$TMP/tickets.tsv" > "$TMP/tickets.json"
  jq -n \
    --arg root "$root" --arg project "$(basename "$root")" \
    --arg now "${WF_BOARD_NOW:-$(date '+%Y-%m-%dT%H:%M:%S%z')}" \
    --arg lang "$(jq -r '.language // empty' "$HOME/.claude/workflow/config.json" 2>/dev/null)" \
    --argjson lanes "$(root_lanes "$root")" \
    --slurpfile repos "$TMP/repos" --slurpfile files "$TMP/files" \
    --slurpfile tickets "$TMP/tickets.json" --slurpfile warnings "$TMP/warnings" \
    '{root: $root, project: $project, generated_at: $now, global_language: $lang, lanes: $lanes,
      repos: $repos, files: $files, tickets: $tickets[0], warnings: $warnings}'
}

template_of() {  # the page template: the repo's when run from it, else the installed one
  local t
  for t in "$HERE/../templates/wf-board.html" "$HERE/../workflow/templates/wf-board.html"; do
    [ -f "$t" ] && { printf '%s' "$t"; return 0; }
  done
  return 1
}

opener() {
  if [ -n "${WF_BOARD_OPENER:-}" ]; then printf '%s' "$WF_BOARD_OPENER"
  elif [ "$(uname)" = "Darwin" ]; then printf 'open'
  else printf 'xdg-open'
  fi
}

page_name() {  # <project> <root>: the folder's name, plus a hash of the whole path so that
  # two projects in folders of the same name (~/a/app, ~/b/app) never share a page
  local name sum
  name="$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_')"
  sum="$(printf '%s' "$2" | cksum | cut -d' ' -f1)"
  printf '%s-%08x' "${name:-board}" "$sum"
}

write_page() {  # <model> <project> <root>: render, write atomically, print the path
  local tpl dir out tmp
  tpl="$(template_of)" || die "the page template is missing: reinstall with install.sh"
  dir="$HOME/.claude/workflow/boards"
  mkdir -p "$dir" 2>/dev/null || die "cannot create $dir"
  out="$dir/$(page_name "$2" "$3").html"
  tmp="$(mktemp "$out.XXXXXX")" || die "cannot write in $dir"
  printf '%s' "$tmp" > "$TMP/page"     # for the EXIT trap: this runs in a subshell
  if ! python3 -I -B "$HERE/wf-board.py" render "$1" "$tpl" > "$tmp"; then
    rm -f "$tmp"; die "wf-board.py failed; the previous page is kept"
  fi
  chmod 644 "$tmp"
  mv -f "$tmp" "$out" || { rm -f "$tmp"; die "cannot write $out"; }
  printf '%s' "$out"
}

main() {
  local json="" no_open="" dir="" out o
  while [ $# -gt 0 ]; do
    case "$1" in
      --json) json=1 ;;
      --no-open) no_open=1 ;;
      -h|--help) echo "$USAGE"; exit 0 ;;
      -*) die "unknown option $1. $USAGE" 2 ;;
      *) [ -z "$dir" ] || die "$USAGE" 2; dir="$1" ;;
    esac
    shift
  done
  dir="${dir:-$PWD}"
  [ -d "$dir" ] || die "not a directory: $dir. $USAGE" 2
  command -v jq >/dev/null 2>&1 || die "jq is required"
  command -v python3 >/dev/null 2>&1 || die "python3 is required"

  TMP="$(mktemp -d "${TMPDIR:-/tmp}/wf-board.XXXXXX")" || die "cannot create a temporary folder"
  trap '[ -f "$TMP/page" ] && rm -f "$(cat "$TMP/page")"; rm -rf "$TMP"' EXIT
  trap 'exit 130' INT TERM
  : > "$TMP/repos"; : > "$TMP/files"; : > "$TMP/tickets.tsv"; : > "$TMP/warnings"
  collect "$dir" > "$TMP/manifest.json" || die "could not collect the board's inputs"
  python3 -I -B "$HERE/wf-board.py" model "$TMP/manifest.json" > "$TMP/model.json" ||
    die "wf-board.py failed"
  jq -r '.warnings[] | "⚠ " + .kind + ": " + ([to_entries[] | select(.key != "kind")
         | "\(.key)=\(.value | if type == "string" then . else tojson end)"] | join(" "))' \
    "$TMP/model.json" >&2
  if [ -n "$json" ]; then
    cat "$TMP/model.json"
    return 0
  fi
  out="$(write_page "$TMP/model.json" "$(jq -r .project "$TMP/manifest.json")" \
    "$(jq -r .root "$TMP/manifest.json")")" || exit 1
  jq -r '.counts | "\(.open) open · \(.doing) in progress · \(.ready) ready · \(.blocked) blocked · \(.needs_user) need you · \(.done) done"' \
    "$TMP/model.json"
  if [ -z "$no_open" ]; then
    o="$(opener)"
    if ! command -v "$o" >/dev/null 2>&1 || ! "$o" "$out" >/dev/null 2>&1; then
      echo "Could not open a browser. Open it: file://$out"
    fi
  fi
  printf '%s\n' "$out"
}

main "$@"
