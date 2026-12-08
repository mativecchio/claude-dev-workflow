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
#   wf-board.sh --json [dir]     the board model as JSON (dir: where to run from; cwd by default)
#
# Environment (tests): WF_BOARD_NOW sets the generated-at stamp.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HERE/wf-lib.sh"
USAGE="Usage: wf-board.sh --json [dir]"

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

cfg() {  # <repo> <jq filter>: a key of the repo's config; empty when missing or invalid
  local f; f="$(config_of "$1")"
  [ -f "$f" ] && jq -r "$2 // empty" "$f" 2>/dev/null
}

# Is the ticket's branch merged into the repo's base, or gone? Prints
# "<exists> <merged>", each true, false or null (git could not tell).
branch_state() {  # <repo> <branch> <stage>
  local repo="$1" br="$2" stage="$3" base ref bref
  git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || { echo "null null"; return 1; }
  if git -C "$repo" show-ref --verify --quiet "refs/heads/$br"; then ref="refs/heads/$br"
  elif git -C "$repo" show-ref --verify --quiet "refs/remotes/origin/$br"; then ref="refs/remotes/origin/$br"
  else echo "false null"; return 0
  fi
  base="$(lib "$repo" base)"
  if git -C "$repo" show-ref --verify --quiet "refs/heads/$base"; then bref="refs/heads/$base"
  elif git -C "$repo" show-ref --verify --quiet "refs/remotes/origin/$base"; then bref="refs/remotes/origin/$base"
  else echo "true null"; return 1
  fi
  # A branch with no commits of its own is an ancestor of its base too. So a
  # ticket still planning is never merged, and one in implement only when its
  # tip is not the base's (a fresh branch is the base's tip; a fast-forwarded
  # merge at a later stage is too, and that one did merge).
  case "$stage" in refine|analyze|review-plan|"") echo "true false"; return 0 ;; esac
  if [ "$stage" = implement ] &&
     [ "$(git -C "$repo" rev-parse "$ref")" = "$(git -C "$repo" rev-parse "$bref")" ]; then
    echo "true false"; return 0
  fi
  if git -C "$repo" merge-base --is-ancestor "$ref" "$bref" 2>/dev/null; then
    echo "true true"
  else
    echo "true false"
  fi
}

SEEN=""
# One repo of the scope: a label hint always; its config, backlog files and
# tickets the first time its real path is seen.
add_repo() {  # <path> <label source> <label> [has_registry]
  local path="$1" src="$2" label="$3" reg="${4:-false}" real f lane source line s br stage ex me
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

  for s in "$(lib "$real" tickets-root)"/*/state.json; do
    [ -f "$s" ] || continue
    br="$(jq -r '.branch // empty' "$s" 2>/dev/null)"
    stage="$(jq -r '.stage // empty' "$s" 2>/dev/null)"
    ex=null; me=null
    if [ -n "$br" ]; then
      read -r ex me <<EOF
$(branch_state "$real" "$br" "$stage")
EOF
      [ "$me" != null ] || [ "$ex" = false ] || warn git_unknown repo "$label" ticket "$(basename "$(dirname "$s")")"
    fi
    jq -nc --arg s "$s" --arg r "$real" --argjson e "$ex" --argjson m "$me" \
      '{state: $s, repo: $r, branch_exists: $e, branch_merged: $m}' >> "$TMP/tickets"
  done
}

related_of() {  # <repo>: its related_projects, as label hints
  local repo="$1" name p
  cfg "$repo" '.related_projects[]? | [.name // "", .path // ""] | @tsv' |
  while IFS="$(printf '\t')" read -r name p; do
    [ -n "$p" ] || continue
    printf '%s\t%s\n' "$name" "$(lib "$repo" resolve-path "$p")"
  done
}

lanes_of() {  # <root>: backlog.lanes of the root's config, {} when missing or not an object
  local f; f="$(config_of "$1")"
  jq -c '.backlog.lanes | if type == "object" then . else {} end' "$f" 2>/dev/null || echo '{}'
}

collect() {  # <dir>: writes the manifest to stdout
  local dir="$1" main root ws rc key p regs regrc
  main="$(lib "$dir" main-root)"
  main="$(cd "$main" && pwd -P)"
  root="$main"
  ws="$(lib "$main" workspace)"; rc=$?
  case "$rc" in
    0) root="$(cd "$ws" && pwd -P)" ;;
    2) warn workspace_missing path "$ws" ;;
  esac

  regs="$(lib "$root" registry-repos "$root" 2>/dev/null)"; regrc=$?
  [ "$regrc" -eq 3 ] && warn registry_no_path file "$root/.specify/memory/registry.md"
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

  jq -n \
    --arg root "$root" --arg project "$(basename "$root")" \
    --arg now "${WF_BOARD_NOW:-$(date '+%Y-%m-%dT%H:%M:%S%z')}" \
    --arg lang "$(jq -r '.language // empty' "$HOME/.claude/workflow/config.json" 2>/dev/null)" \
    --argjson lanes "$(lanes_of "$root")" \
    --slurpfile repos "$TMP/repos" --slurpfile files "$TMP/files" \
    --slurpfile tickets "$TMP/tickets" --slurpfile warnings "$TMP/warnings" \
    '{root: $root, project: $project, generated_at: $now, global_language: $lang, lanes: $lanes,
      repos: $repos, files: $files, tickets: $tickets, warnings: $warnings}'
}

main() {
  local json="" dir=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --json) json=1 ;;
      -h|--help) echo "$USAGE"; exit 0 ;;
      -*) die "unknown option $1. $USAGE" 2 ;;
      *) [ -z "$dir" ] || die "$USAGE" 2; dir="$1" ;;
    esac
    shift
  done
  [ -n "$json" ] || die "the page is not built yet; use --json. $USAGE" 2
  dir="${dir:-$PWD}"
  [ -d "$dir" ] || die "not a directory: $dir. $USAGE" 2
  command -v jq >/dev/null 2>&1 || die "jq is required"
  command -v python3 >/dev/null 2>&1 || die "python3 is required"

  TMP="$(mktemp -d "${TMPDIR:-/tmp}/wf-board.XXXXXX")" || die "cannot create a temporary folder"
  trap 'rm -rf "$TMP"' EXIT
  : > "$TMP/repos"; : > "$TMP/files"; : > "$TMP/tickets"; : > "$TMP/warnings"
  collect "$dir" > "$TMP/manifest.json" || die "could not collect the board's inputs"
  python3 -I -B "$HERE/wf-board.py" model "$TMP/manifest.json" > "$TMP/model.json" ||
    die "wf-board.py failed"
  jq -r '.warnings[] | "⚠ " + .kind + ": " + ([to_entries[] | select(.key != "kind")
         | "\(.key)=\(.value | if type == "string" then . else tojson end)"] | join(" "))' \
    "$TMP/model.json" >&2
  cat "$TMP/model.json"
}

main "$@"
