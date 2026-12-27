#!/bin/bash
#
# wf-update — installs the latest origin/main of claude-workflow into ~/.claude.
#
#   wf-update.sh             say what changes, install it and verify
#   wf-update.sh --replace   the same, replacing the conflicting files too, after
#                            the user agreed; each is saved first
#
# It works in a temporary worktree of origin/main, so no checkout changes branch
# and it does not matter which ticket the main checkout is on. A conflict is an
# installed file about to be replaced that no commit of main ever had: edited in
# ~/.claude by hand, or installed from a branch not merged yet.
#
# Exit: 0 installed, 1 failed, 3 conflicts (nothing installed).

CLAUDE="$HOME/.claude"
WF="$CLAUDE/workflow"
TMP=""; REPO=""; SAVED=""

cleanup() {
  if [ -n "$TMP" ]; then
    git -C "$REPO" worktree remove --force "$TMP/claude-workflow" >/dev/null 2>&1
    rmdir "$TMP" 2>/dev/null
  fi
  # Last: with the output pipe closed, this ends the script. Also when it failed halfway.
  [ -z "$SAVED" ] || echo "Previous versions saved in $SAVED"
}

die() { echo "wf-update: $1" >&2; exit 1; }

# Where install.sh puts a file of the repo; nothing for one it does not install.
target() {
  case "$1" in
    commands/*.md)             echo "$CLAUDE/$1" ;;
    agents/*.md)               echo "$CLAUDE/agents/$(basename "$1")" ;;
    hooks/*.sh)                echo "$CLAUDE/$1" ;;
    scripts/*.sh|scripts/*.py) echo "$CLAUDE/$1" ;;
    guides/*.md|templates/*)   echo "$WF/$1" ;;
  esac
}

# Whether some commit of main had this very content. -m: a merge can produce a
# content that neither side had.
in_main() {
  local blob
  blob="$(git hash-object --no-filters "$1")" && [ -n "$blob" ] || die "could not read $1; nothing installed"
  [ -n "$(git -C "$REPO" log -1 -m --format=%h --find-object="$blob" origin/main 2>/dev/null)" ]
}

# The section of CLAUDE.md as install.sh has it, and as it finds it there: a
# marker counts anywhere in its line.
section() { sed -n '/^<!-- claude-workflow -->$/,/^<!-- \/claude-workflow -->$/p'; }
installed_section() { sed -n '/<!-- claude-workflow -->/,/<!-- \/claude-workflow -->/p' "$CLAUDE/CLAUDE.md" 2>/dev/null; }

section_in_main() {  # section_in_main <section>
  local c
  while IFS= read -r c; do
    [ "$(git -C "$REPO" show "$c:install.sh" 2>/dev/null | section)" = "$1" ] && return 0
  done < <(git -C "$REPO" log -m --format=%H origin/main -- install.sh | uniq)
  return 1
}

# Keeps a copy of a file about to be replaced, in one folder per run.
save() {  # save <file> <its path under ~/.claude>
  [ -n "$SAVED" ] || { mkdir -p "$WF/backups" && SAVED="$(mktemp -d "$WF/backups/update-$(date +%Y%m%d-%H%M%S)-XXXX")"; } || return 1
  mkdir -p "$(dirname "$SAVED/$2")" && cp -p "$1" "$SAVED/$2"
}

# Prints what --check found, and fails, unless the only differences are commands
# main does not have: install.sh leaves those alone, so they are only named.
verify() {  # verify <checkout>
  local out
  out="$(bash "$1/install.sh" --check 2>&1)" && return 0
  printf '%s\n' "$out" | grep '✗ orphan'
  if ! printf '%s\n' "$out" | grep -q '✗ orphan' || printf '%s\n' "$out" | grep '✗' | grep -qv '✗ orphan'; then
    printf '%s\n' "$out"; return 1
  fi
}

# One function, read whole before it runs: the install replaces this very file.
main() {
  local replace=0 new f t old changed=0 conflicts=()
  case "${1:-}" in '') ;; --replace) replace=1 ;; *) die "usage: wf-update.sh [--replace]" ;; esac
  command -v jq >/dev/null 2>&1 || die "jq is required"
  REPO="$(jq -r '.repo_path // empty' "$WF/config.json" 2>/dev/null)"
  [ -n "$REPO" ] && f="$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null)" && [ -n "$f" ] ||
    die "repo_path in $WF/config.json names no git checkout; run install.sh from the repo once"
  # A copy inside another repository would fetch and install from that one.
  [ "$f" -ef "$REPO" ] ||   # not the names: macOS takes any case
    die "repo_path in $WF/config.json is not the top of a git checkout; run install.sh from the repo once"
  cd "$REPO" || die "cannot enter $REPO"   # git needs a folder that exists
  git -C "$REPO" fetch --quiet origin +main:refs/remotes/origin/main || die "could not fetch origin/main; nothing installed"

  trap cleanup EXIT; trap 'exit 1' INT TERM
  TMP="$(mktemp -d)" || die "no temporary folder"
  new="$TMP/claude-workflow"
  git -C "$REPO" worktree add --quiet --detach "$new" origin/main || die "could not check out origin/main"

  echo "Latest main: $(git -C "$new" log -1 --format='%h %s')"
  while IFS= read -r f; do
    t="$(target "$f")"; [ -n "$t" ] || continue
    if [ ! -f "$t" ]; then echo "  new      $f"
    elif cmp -s "$new/$f" "$t"; then continue
    elif in_main "$t"; then echo "  updated  $f"
    else echo "  CONFLICT $f"; conflicts+=("$t"); fi
    changed=$((changed + 1))
  done < <(git -C "$new" ls-files)
  old="$(installed_section)"
  if [ "$old" != "$(section < "$new/install.sh")" ]; then
    changed=$((changed + 1))
    if [ -z "$old" ] || section_in_main "$old"; then echo "  updated  the section of CLAUDE.md"
    else echo "  CONFLICT the section of CLAUDE.md"; conflicts+=("$CLAUDE/CLAUDE.md"); fi
  fi
  # Still installed: what install.sh does, such as the hooks in settings.json, may have changed.
  [ "$changed" -gt 0 ] || echo "  no file changes"

  if [ ${#conflicts[@]} -gt 0 ]; then
    if [ "$replace" = 0 ]; then
      echo "Nothing installed: main never had what these files hold, and it would be lost:"
      printf '  %s\n' "${conflicts[@]}"
      exit 3
    fi
    for t in "${conflicts[@]}"; do
      save "$t" "${t#"$CLAUDE/"}" || die "could not save $t; nothing installed"
    done
  fi

  [ ! -f "$CLAUDE/settings.json" ] || save "$CLAUDE/settings.json" settings.json || die "could not save settings.json; nothing installed"
  # --force: install.sh asks for a checkout on main, and this one is origin/main.
  f="$(WF_REPO_PATH="$REPO" bash "$new/install.sh" --force </dev/null 2>&1)" || { printf '%s\n' "$f" >&2; die "install.sh failed"; }
  printf '%s\n' "$f" | grep '⚠'
  old="$SAVED/settings.json"
  if [ -n "$SAVED" ] && [ -f "$old" ]; then
    if [ "$(jq -S . "$old" 2>/dev/null)" = "$(jq -S . "$CLAUDE/settings.json" 2>/dev/null)" ]; then
      rm -f "${SAVED:?}/settings.json"; rmdir "$SAVED" 2>/dev/null && SAVED=""
    else echo "  updated  settings.json (hooks or status line)"; fi
  fi
  verify "$new" || die "installed, but the check above found differences"
  echo "Installed and verified."
  exit 0
}

main "$@"
