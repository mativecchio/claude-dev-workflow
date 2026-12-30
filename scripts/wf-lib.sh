#!/bin/bash
#
# wf-lib — shared workflow functions.
#
# Replaces the prose repeated across the wf-*.md commands. "Step 0 — Identify
# the active ticket" was copied verbatim into 8 files: changing anything there
# meant touching all 8 and remembering every one of them.
#
# Usage from a command:
#   source ~/.claude/scripts/wf-lib.sh
#   TICKET="$(wf_ticket)" || exit 1
#   DIR="$(wf_dir)"
#
# PRINCIPLE: degrade, don't break. A function that can't resolve something
# returns empty and exits != 0; it never leaves state half-written.

WF_STAGES="quick refine analyze review-plan implement validate test mr-desc mr-review retro"

# ---------------------------------------------------------------------------
# Project context
# ---------------------------------------------------------------------------

wf_repo_root() {
  git rev-parse --show-toplevel 2>/dev/null || pwd
}

# The main checkout of the repo, shared by all its worktrees. The workflow lives
# there: .claude/workflow is gitignored, so a worktree resolved through its own
# top level had no config and no state, and work done in a worktree had to be
# recorded in the main checkout by hand. With a directory, the main checkout of
# the repo that contains it (a directory outside git is its own answer).
wf_main_root() {
  local common
  if [ -n "${1:-}" ]; then
    common="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || { printf '%s' "$1"; return; }
    case "$common" in
      */.git) printf '%s' "${common%/.git}" ;;
      *)      git -C "$1" rev-parse --show-toplevel 2>/dev/null || printf '%s' "$1" ;;
    esac
    return
  fi
  common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || { wf_repo_root; return; }
  case "$common" in
    */.git) printf '%s' "${common%/.git}" ;;
    *)      wf_repo_root ;;
  esac
}

wf_workflow_root() { printf '%s/.claude/workflow' "$(wf_main_root)"; }

# A path from config.json, made absolute: as written when absolute, under $HOME
# for ~/..., else relative to the main checkout. Every path key resolves here
# (workspace.path, specs_root, related_projects, backlog files), so a worktree
# at any depth reads the same files as the main checkout. It does not check
# that the path exists: each caller decides what a missing path means. A second
# argument replaces the main checkout as the base of a relative path (a
# registry's paths are relative to its workspace).
wf_resolve_path() {
  local p="${1:-}"
  [ -n "$p" ] || return 1
  case "$p" in
    /*)    printf '%s' "$p" ;;
    "~"/*) printf '%s/%s' "$HOME" "${p#"~/"}" ;;
    *)     printf '%s/%s' "${2:-$(wf_main_root)}" "$p" ;;
  esac
}

# Where the ticket directories live. Defaults to the workflow root; "specs_root"
# in config.json moves them (absolute, ~/..., or relative to the main checkout),
# e.g. to a checkout of a central specs repository. Directories are keyed by
# ticket, never by project, so one ticket that spans repos has one home.
wf_tickets_root() {
  local r
  r="$(wf_config '.specs_root')"
  if [ -n "$r" ]; then wf_resolve_path "$r"; else wf_workflow_root; fi
}

wf_ticket_pattern() {
  local p
  p="$(wf_config '.ticket_pattern')"
  printf '%s' "${p:-[A-Z][A-Z0-9]+-[0-9]+}"
}

# The ticket this checkout is working on, and how it was found, as
# "<ticket> <source>". In order:
#   arg      WF_TICKET (the command was given the ticket)
#   state    a ticket whose state.json records the current branch
#   branch   the ticket key in the branch name (fix/MA-801 → MA-801)
#   pointer  activeTicket in the root state.json — the last resort
# The branch is read from git, so it is always current; the pointer is a memory
# written earlier and goes stale the moment someone switches branch or opens a
# worktree. It used to be the only source, so two tickets in parallel overwrote
# each other's pointer and a command could write into the wrong ticket silently.
wf_ticket_resolve() {
  local t branch f
  if [ -n "${WF_TICKET:-}" ]; then printf '%s arg' "$WF_TICKET"; return 0; fi
  command -v jq >/dev/null 2>&1 || return 1
  local _WF_CFG_BOOT=1
  branch="$(git branch --show-current 2>/dev/null)"
  if [ -n "$branch" ] && wf_ticket_of_branch "$branch"; then return 0; fi
  f="$(wf_workflow_root)/state.json"
  [ -f "$f" ] || return 1
  t="$(jq -r '.activeTicket // empty' "$f" 2>/dev/null)"
  [ -n "$t" ] || return 1
  printf '%s pointer' "$t"
}

# The ticket a branch belongs to, as "<ticket> <source>", from the branch alone:
# never WF_TICKET nor the pointer, so it answers for a branch that is not the
# one checked out (the merge check asks it about a PR's head branch).
#   state    a ticket whose state.json records the branch
#   slice    a workspace repo on the feature branch NNN-name: NNN-<key>
#   branch   the ticket key in the branch name (fix/MA-801 → MA-801)
# Exit 1 when the branch names no ticket.
wf_ticket_of_branch() {
  local branch="$1" t key wskey
  [ -n "$branch" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  # The ticket is always found under the bootstrap rule (the working project.json
  # at the project root, never a copy a ticket chose, nor the base's blob): its
  # own choice of copy cannot decide which ticket it is.
  local _WF_CFG_BOOT=1
  if t="$(wf_branch_owner "$branch")"; then printf '%s state' "$t"; return 0; fi
  # The branch is the same in every repo of the feature, so the key (which repo
  # this is) comes from config.
  wskey="$(wf_config '.workspace.key')"
  if [ -n "$wskey" ]; then
    key="$(printf '%s' "$branch" | grep -oE '^[0-9]{3,}-' | head -1)"
    if [ -n "$key" ]; then printf '%s%s slice' "$key" "$wskey"; return 0; fi
  fi
  key="$(printf '%s' "$branch" | grep -oE "$(wf_ticket_pattern)" | head -1)"
  if [ -n "$key" ]; then printf '%s branch' "$key"; return 0; fi
  return 1
}

# The ticket alone. Empty + exit 1 if there is none: the caller decides whether
# to ask the user or carry on without a ticket.
wf_ticket() {
  local r
  r="$(wf_ticket_resolve)" || return 1
  printf '%s' "${r%% *}"
}

wf_ticket_source() {
  local r
  r="$(wf_ticket_resolve)" || return 1
  printf '%s' "${r##* }"
}

# The active ticket's directory, created if it doesn't exist.
wf_dir() {
  local t d
  t="$(wf_ticket)" || return 1
  d="$(wf_tickets_root)/$t"
  mkdir -p "$d" 2>/dev/null || return 1
  printf '%s' "$d"
}

# ---------------------------------------------------------------------------
# Ticket keys and branch names
# ---------------------------------------------------------------------------

# A ticket without a tracker: QUICK-<date>-<slug>. The same rule is in
# wf-session.sh (ws_quick_key); a bare QUICK-<date> is not a ticket.
WF_QUICK_RE='^QUICK-[0-9]{8}(-[a-z0-9]+)+$'

# The canonical form of a ticket key, or exit 1. Pure: the pattern and the
# workspace key are passed in. Tracker keys are upper-cased when the upper-case
# form still matches the pattern; QUICK keys keep a lower-case slug, as their
# folders do; slices take the config's case. Anything path-like is refused, so a
# key can become a folder name.
_wf_key_normalise() {  # <input> <pattern> <workspace key>
  local in="$1" pat="$2" wskey="$3" up
  case "$in" in ''|*/*|*..*|.*|*' '*|*"$(printf '\t')"*) return 1 ;; esac
  if printf '%s' "$in" | grep -qiE "$WF_QUICK_RE"; then
    printf 'QUICK%s' "$(printf '%s' "${in#?????}" | tr '[:upper:]' '[:lower:]')"; return 0
  fi
  # QUICK-<date> alone would match the default tracker pattern.
  printf '%s' "$in" | grep -qiE '^QUICK-' && return 1
  if [ -n "$wskey" ] && printf '%s' "$in" | grep -qiE "^[0-9]{3,}-${wskey}\$"; then
    printf '%s-%s' "${in%%-*}" "$wskey"; return 0
  fi
  printf '%s' "$in" | grep -qiE "^(${pat})\$" || return 1
  up="$(printf '%s' "$in" | tr '[:lower:]' '[:upper:]')"
  if printf '%s' "$up" | grep -qE "^(${pat})\$"; then printf '%s' "$up"; else printf '%s' "$in"; fi
}

wf_ticket_key() {
  local k
  k="$(_wf_key_normalise "${1:-}" "$(wf_ticket_pattern)" "$(wf_workspace_key)")" || {
    echo "wf-lib: '${1:-}' is not a ticket key (a tracker key such as MA-123, QUICK-YYYYMMDD-<slug>, or a workspace slice NNN-<key>)" >&2
    return 1; }
  printf '%s' "$k"
}

# Whether a ticket has a key in a tracker. QUICK tickets, workspace slices and
# projects with "tracker": {"kind": "none"} have none: their branches cannot be
# named after the key.
_wf_has_tracker_key() {
  local t="$1"
  case "$t" in QUICK-*) return 1 ;; esac
  wf_slice_number "$t" >/dev/null 2>&1 && return 1
  [ "$(wf_config '.tracker.kind')" = "none" ] && return 1
  printf '%s' "$t" | grep -qiE "^($(wf_ticket_pattern))\$"
}

# Up to five words of a description, as a branch segment. Users write in
# Spanish: accents are transliterated (corrección → correccion), not dropped
# into a dash. -c drops what has no ASCII form (an emoji, CJK): without it macOS
# iconv stops at the first such character and the rest of the name is lost.
_wf_slug() {
  local s
  s="$(printf '%s' "$1" | iconv -c -f UTF-8 -t ASCII//TRANSLIT 2>/dev/null)"
  [ -n "$s" ] || s="$1"
  printf '%s' "$s" | LC_ALL=C tr -d "\"'^\`~?" | LC_ALL=C tr '[:upper:]' '[:lower:]' |
    LC_ALL=C tr -cs '[:alnum:]' '-' | sed -E 's/^-+//; s/-+$//' | cut -d- -f1-5
}

# Literal replacement of {ticket}, {slug} and {type}: nothing is evaluated.
_wf_expand_pattern() {  # <pattern> <ticket> <slug> <type>
  local p="$1"
  p="${p//\{ticket\}/$2}"; p="${p//\{slug\}/$3}"; p="${p//\{type\}/$4}"
  printf '%s' "$p"
}

# A name git accepts as a branch, unchanged: check-ref-format expands @{-1} to
# the previous branch, and a quote would break the JSON it is written into.
_wf_valid_branch() {
  case "$1" in ''|-*|*\"*|*@\{*) return 1 ;; esac
  [ "$(git check-ref-format --branch "$1" 2>/dev/null)" = "$1" ]
}

# The first ticket, other than <except>, whose state records <branch>. Case is
# ignored in <except>: keys arrive normalised, folders keep the spelling they
# were created with (ma-14).
wf_branch_owner() {  # <branch> [except]
  local b="${1:-}" ex f t
  ex="$(printf '%s' "${2:-}" | tr '[:lower:]' '[:upper:]')"
  [ -n "$b" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  for f in "$(wf_tickets_root)"/*/state.json; do
    [ -f "$f" ] || continue
    t="$(basename "$(dirname "$f")")"
    [ -n "$ex" ] && [ "$(printf '%s' "$t" | tr '[:lower:]' '[:upper:]')" = "$ex" ] && continue
    if [ "$(jq -r '.branch // empty' "$f" 2>/dev/null)" = "$b" ]; then printf '%s' "$t"; return 0; fi
  done
  return 1
}

# The one naming rule for a ticket's branch. With a tracker key:
# branch_pattern (default {ticket}-{slug}); without one: branch_pattern_no_key
# (default {type}/{slug}). A workspace slice uses its feature's branch, the same
# in every repo. A name another ticket records, or one that already exists in
# git with no ticket behind it (a teammate's branch), is refused: the ticket
# would start on someone else's work.
wf_branch_name() (
  usage='usage: wf-lib.sh branch-name <ticket> "<description>" [type]'
  [ -n "${1:-}" ] || { echo "$usage" >&2; exit 1; }
  cd "$(wf_main_root)" || exit 1
  t="$(wf_ticket_key "$1")" || exit 1
  type="${3:-feat}"
  printf '%s' "$type" | grep -qE '^[a-z]+$' ||
    { echo "wf-lib: type '$type' must be lower-case letters (feat, fix, chore…)" >&2; exit 1; }
  if wf_slice_number "$t" >/dev/null; then
    d="$(wf_spec_dir "$t")" || exit 1
    printf '%s\n' "$(basename "$d")"; exit 0
  fi
  slug="$(_wf_slug "${2:-}")"
  [ -n "$slug" ] || { echo "wf-lib: the description gives no name; $usage" >&2; exit 1; }
  if _wf_has_tracker_key "$t"; then
    key=branch_pattern; p="$(wf_config '.branch_pattern')"; [ -n "$p" ] || p='{ticket}-{slug}'
  else
    key=branch_pattern_no_key; p="$(wf_config '.branch_pattern_no_key')"; [ -n "$p" ] || p='{type}/{slug}'
  fi
  name="$(_wf_expand_pattern "$p" "$t" "$slug" "$type")"
  _wf_valid_branch "$name" || { echo "wf-lib: '$name' (from $key) is not a valid branch name" >&2; exit 1; }
  if owner="$(wf_branch_owner "$name" "$t")"; then
    echo "wf-lib: $name is $owner's branch; give another description" >&2; exit 1
  fi
  if [ -z "$(wf_branch_owner "$name")" ]; then
    r="$(_wf_remote "$name")"
    if git show-ref --verify -q "refs/heads/$name" ||
       { [ -n "$r" ] && git show-ref --verify -q "refs/remotes/$r/$name"; }; then
      echo "wf-lib: $name already exists in git and no ticket records it; give another description, or, if it is $t's, record it: WF_TICKET=$t wf-lib.sh set-state branch '\"$name\"'" >&2
      exit 1
    fi
  fi
  printf '%s\n' "$name"
)

# ---------------------------------------------------------------------------
# Remotes and refs
# ---------------------------------------------------------------------------

# The remote a branch lives on, as git itself picks it: the branch's upstream,
# checkout.defaultRemote, origin, else the only remote. Empty exit 1 if none.
_wf_remote() {  # [branch]
  local r=""
  if [ -n "${1:-}" ]; then
    r="$(git config --get "branch.$1.remote" 2>/dev/null)"
    [ "$r" = "." ] && r=""   # a local upstream is not a remote
  fi
  [ -n "$r" ] || r="$(git config --get checkout.defaultRemote 2>/dev/null)"
  if [ -z "$r" ]; then
    if git remote 2>/dev/null | grep -qx origin; then r=origin
    elif [ "$(git remote 2>/dev/null | wc -l | tr -d ' ')" = 1 ]; then r="$(git remote)"; fi
  fi
  [ -n "$r" ] || return 1
  printf '%s' "$r"
}

# A branch as a ref to start from: the local branch first (it may hold unpushed
# work), else <remote>/<name> as of the last fetch. Exit 1 when neither exists.
_wf_ref() {  # <name> [remote]
  local n="${1:-}" r="${2:-}"
  [ -n "$n" ] || return 1
  if git show-ref --verify -q "refs/heads/$n" 2>/dev/null; then printf '%s' "$n"; return 0; fi
  [ -n "$r" ] || r="$(_wf_remote "$n")" || return 1
  git show-ref --verify -q "refs/remotes/$r/$n" 2>/dev/null || return 1
  printf '%s/%s' "$r" "$n"
}

# The remote a base_branch written as <remote>/<name> names. Exit 1 when it is a
# plain branch (release/1.x, with no remote called release) or anything else.
_wf_base_named_remote() {  # <base_branch as configured>
  local r="${1%%/*}"
  [ "$r" != "$1" ] || return 1
  git show-ref --verify -q "refs/heads/$1" 2>/dev/null && return 1
  git remote 2>/dev/null | grep -qxF -- "$r" || return 1
  printf '%s' "$r"
}

# The remote whose copy of the base (a plain branch name) to compare with: the
# one git would use, as long as that copy is on disk; else origin, else any
# remote that has it. The config can name a remote this repo lacks (a global
# checkout.defaultRemote). With "fetch", a preferred remote never fetched is
# asked for the base first, so an older copy elsewhere does not win; when it does
# not answer, using another's is said. With no copy anywhere, the first
# configured one, to fetch from. Exit 1 if none.
_wf_base_remote() {  # <base> [fetch]
  local b="${1:-}" r pref first="" frc=0
  pref="$(_wf_remote "$b")"
  if [ "${2:-}" = fetch ] && [ -n "$pref" ] && git remote 2>/dev/null | grep -qxF -- "$pref" &&
     ! git show-ref --verify -q "refs/remotes/$pref/$b" 2>/dev/null; then
    _wf_fetch_branch "$b" "$pref"; frc=$?
  fi
  for r in "$pref" origin $(git remote 2>/dev/null); do
    [ -n "$r" ] || continue
    if git show-ref --verify -q "refs/remotes/$r/$b" 2>/dev/null; then
      [ "$frc" != 1 ] || echo "⚠ using $r/$b instead of $pref's, which may be newer" >&2
      printf '%s' "$r"; return 0
    fi
    [ -n "$first" ] || ! git remote 2>/dev/null | grep -qxF -- "$r" || first="$r"
  done
  [ -n "$first" ] || return 1
  printf '%s' "$first"
}

# What to leave out to count a branch's own commits: `^<ref>` for the local base
# and for its remote's, one per line, for `git rev-list|log --stdin`. Both, since
# either may be behind the other. A base that is no branch name (a tag, a sha) is left out as the commit it names. Exit 1 when nothing matches.
_wf_not_base() {  # <base>
  local b="${1:-}" r found=1
  [ -n "$b" ] || return 1
  if r="$(_wf_base_named_remote "$b")"; then b="${b#"$r"/}"
  else r="$(_wf_base_remote "$b")"; fi
  if git show-ref --verify -q "refs/heads/$b" 2>/dev/null; then
    printf '^refs/heads/%s\n' "$b"; found=0
  fi
  if [ -n "$r" ] && git show-ref --verify -q "refs/remotes/$r/$b" 2>/dev/null; then
    printf '^refs/remotes/%s/%s\n' "$r" "$b"; found=0
  fi
  if [ "$found" = 1 ] && r="$(git rev-parse --verify -q "$b^{commit}" 2>/dev/null)"; then
    printf '^%s\n' "$r"; found=0
  fi
  return "$found"
}

# The refs of the base, one per line: what _wf_not_base leaves out. The remote's,
# when there is one, is the only one that proves a merge others can see.
wf_base_refs() { _wf_not_base "$(wf_base)" | sed 's/^^//'; }

# git on the network without ever waiting on a prompt: a Bash call that asks
# for a password just hangs.
_wf_git_net() {
  ( export GIT_TERMINAL_PROMPT=0
    if [ -z "${GIT_SSH_COMMAND:-}" ] && [ -z "$(git config --get core.sshCommand 2>/dev/null)" ]; then
      export GIT_SSH_COMMAND="ssh -o BatchMode=yes"
    fi
    git "$@" )
}

# Refreshes <remote>/<name>. 0 fetched; 2 not on the remote, or no remote (an
# expected outcome, silent); 1 the remote could not be reached (warns: the
# refs used next may be stale). The refspec is explicit because a single-branch
# clone's plain `git fetch <remote> <b>` writes only FETCH_HEAD.
_wf_fetch_branch() {  # <name> [remote]
  local n="$1" r="${2:-}" rc
  [ -n "$r" ] || r="$(_wf_remote "$n")" || return 2
  _wf_git_net ls-remote --exit-code --heads "$r" "refs/heads/$n" >/dev/null 2>&1; rc=$?
  [ "$rc" = 2 ] && return 2
  if [ "$rc" = 0 ] && _wf_git_net fetch -q --no-tags "$r" "+refs/heads/$n:refs/remotes/$r/$n" >/dev/null 2>&1; then
    return 0
  fi
  echo "⚠ could not reach $r; $n may be stale" >&2
  return 1
}

# Where a new branch starts. A fetch never moves the local base, so after a
# successful one the remote's base is the fresh one: it is used unless the
# local base has commits the remote lacks. Without a fetch, the local base.
_wf_base_start() {  # <base> <fetch rc> [remote]
  local b="$1" rc="$2" r="${3:-}" rref
  [ -n "$r" ] || r="$(_wf_remote "$b")"
  if [ "$rc" = 0 ] && [ -n "$r" ] && git show-ref --verify -q "refs/remotes/$r/$b"; then
    rref="$r/$b"
    if ! git show-ref --verify -q "refs/heads/$b" ||
       git merge-base --is-ancestor "refs/heads/$b" "$rref" 2>/dev/null; then
      printf '%s' "$rref"; return 0
    fi
    git merge-base --is-ancestor "$rref" "refs/heads/$b" 2>/dev/null ||
      echo "⚠ local $b and $rref have diverged; starting from local $b" >&2
    printf '%s' "$b"; return 0
  fi
  _wf_ref "$b" "$r"
}

# The ref a new branch is cut from, after refreshing the base from its remote:
# the same for a worktree and for a branch in this checkout. "offline" skips the
# fetch when the remote is already known not to answer.
wf_base_start() {  # [offline]
  local b r rc=1
  b="$(wf_base)"
  # upstream/main names whose main: never the local one, which may follow another.
  if r="$(_wf_base_named_remote "$b")"; then
    [ "${1:-}" = offline ] || _wf_fetch_branch "${b#"$r"/}" "$r"
    git show-ref --verify -q "refs/remotes/$b" && { printf '%s' "$b"; return 0; }
    echo "wf-lib: base $b not found on $r" >&2; return 1
  fi
  if [ "${1:-}" = offline ]; then r="$(_wf_base_remote "$b")"
  else r="$(_wf_base_remote "$b" fetch)"; _wf_fetch_branch "$b" "$r"; rc=$?; fi
  _wf_base_start "$b" "$rc" "$r" && return 0
  # A tag or a sha: there is nothing to refresh, start from it as given.
  git rev-parse --verify -q "$b^{commit}" >/dev/null 2>&1 && { printf '%s' "$b"; return 0; }
  echo "wf-lib: base $b not found locally or on ${r:-any remote}" >&2; return 1
}

# ---------------------------------------------------------------------------
# Worktrees
# ---------------------------------------------------------------------------

# The checkout a ticket's code is in. In order: a worktree filed under
# .worktrees/<ticket>/ (how worktree-new and the user file it, and what
# wf-session.sh trusts most; detached ones included), the worktree on the branch
# the ticket's state records, the one whose branch carries its key. A worktree
# whose folder is gone is never returned. Empty + exit 1 when none matches.
wf_worktree() {
  local t branch
  t="${1:-}"
  [ -n "$t" ] || t="$(wf_ticket)" || return 1
  branch="$(jq -r '.branch // empty' "$(wf_tickets_root)/$t/state.json" 2>/dev/null)"
  git worktree list --porcelain 2>/dev/null | awk '
    function flush() { if (wt != "" && !gone) print wt "\t" b; wt = ""; b = ""; gone = 0 }
    /^worktree / { flush(); wt = substr($0, 10); next }
    /^branch /   { b = substr($0, 8); sub("^refs/heads/", "", b); next }
    /^prunable/  { gone = 1; next }
    END { flush() }' |
  {
    tl="$(printf '%s' "$t" | tr '[:upper:]' '[:lower:]')"
    by_path=""; by_state=""; by_key=""
    while IFS="$(printf '\t')" read -r wt b; do
      [ -d "$wt" ] || continue
      if [ -z "$by_path" ] && [ "$(basename "$(dirname "$(dirname "$wt")")")" = ".worktrees" ] &&
         [ "$(basename "$(dirname "$wt")" | tr '[:upper:]' '[:lower:]')" = "$tl" ]; then by_path="$wt"; fi
      if [ -z "$by_state" ] && [ -n "$branch" ] && [ "$b" = "$branch" ]; then by_state="$wt"; fi
      if [ -z "$by_key" ] && [ -n "$b" ] && printf '%s' "$b" | grep -qE "(^|[^A-Za-z0-9])$t([^0-9]|$)"; then by_key="$wt"; fi
    done
    for r in "$by_path" "$by_state" "$by_key"; do
      [ -n "$r" ] && { printf '%s' "$r"; exit 0; }
    done
    exit 1
  }
}

_wf_gitdir() { git -C "$1" rev-parse --absolute-git-dir 2>/dev/null; }

# Setup state of a worktree, kept in its own git dir (never in the tree):
# "ready", "installed" (installed, a copy still missing) or "pending".
wf_worktree_marker() { local g; g="$(_wf_gitdir "$1")" || return 1; printf '%s/wf-setup' "$g"; }
_wf_install_lock()   { local g; g="$(_wf_gitdir "$1")" || return 1; printf '%s/wf-install.lock' "$g"; }

# The lock is a symlink whose target is "<pid> <epoch>": creating it is atomic
# and carries its owner, so no other process ever sees a lock without one.

# The pid of a live install holding the worktree's lock, or exit 1.
_wf_install_running() {
  local l v pid
  l="$(_wf_install_lock "$1")" || return 1
  v="$(readlink "$l" 2>/dev/null)" || return 1
  pid="${v%% *}"
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$pid" 2>/dev/null || return 1
  printf '%s' "$pid"
}

# Takes the install lock: 0 taken; 1 another install is running; 2 the lock
# cannot be created; 4 a stale lock is being cleared, or a cleanup guard was
# left behind. Two installs started at once cannot both win. A lock whose
# process is gone is stale, and only the process holding the cleanup guard (a
# directory: mkdir is atomic) removes it, after reading it again under the
# guard. Nobody else removes a lock but its owner, so the stale lock read there
# is still the one removed, and a lock taken meanwhile is live and stays. The
# guard never expires on its own: any expiry would let two processes hold it.
# HUP, INT and TERM remove it; it is held for milliseconds, so one is left only
# by SIGKILL, a crash, or a signal in the instant between mkdir and held=1 (or
# held=0 and rmdir), and the message names it for the user to remove. The lock
# stores $$, which in a subshell is still the pid of the shell running
# wf-lib.sh: the script's own process when run as a command, but the user's
# shell when sourced (see the ticket's tech debt).
_wf_install_take() (  # a subshell: its traps never touch the caller's
  l="$(_wf_install_lock "$1")" || exit 2
  # A directory there is a lock of the earlier format, never released: ln -s
  # would create the link inside it and "succeed".
  [ -d "$l" ] && [ ! -L "$l" ] && rm -rf "$l"
  ln -s "$$ $(date +%s)" "$l" 2>/dev/null && exit 0
  if pid="$(_wf_install_running "$1")"; then
    echo "⚠ install running (pid $pid) in $1" >&2; exit 1
  fi
  g="$l.cleanup"
  # held is 1 only while this process owns the guard: a signal removes the
  # guard only then, never one another process took after ours was released.
  held=0
  for sig in HUP INT TERM; do
    trap '[ "$held" = 1 ] && rmdir "$g" 2>/dev/null; exit '"$(( 128 + $(kill -l "$sig") ))" "$sig"
  done
  if mkdir "$g" 2>/dev/null; then
    held=1
    if v="$(readlink "$l" 2>/dev/null)" && [ -n "$v" ] && ! _wf_install_running "$1" >/dev/null; then
      rm -f "$l"
    fi
    held=0
    rmdir "$g" 2>/dev/null
  fi
  ln -s "$$ $(date +%s)" "$l" 2>/dev/null && exit 0
  if pid="$(_wf_install_running "$1")"; then
    echo "⚠ install running (pid $pid) in $1" >&2; exit 1
  fi
  if [ -d "$g" ]; then
    echo "⚠ a stale install lock is being cleared in $1; run it again. If it says this again, no install is running: remove $g" >&2
    exit 4
  fi
  exit 2
)

# wf-resources.sh without BASH_SOURCE, which is empty when this file is
# sourced from zsh.
_wf_resources_bin() {
  local d src=""
  [ -n "${BASH_SOURCE[0]:-}" ] && src="$(dirname "${BASH_SOURCE[0]}")"
  for d in "${WF_SCRIPTS_DIR:-}" "$src" "$HOME/.claude/scripts"; do
    [ -n "$d" ] && [ -f "$d/wf-resources.sh" ] && { printf '%s/wf-resources.sh' "$d"; return 0; }
  done
  return 1
}

# Copies the untracked files under each worktree.copy path of the main
# checkout, each only when nothing is at its place in the worktree. Tracked
# files are never candidates, so another ticket's uncommitted edits in the main
# checkout cannot leak in; "only when absent" makes a rerun complete a failed
# copy without overwriting what the worktree changed. Exit 1 if any failed.
_wf_worktree_copy() {  # <main> <wt>, run from the main checkout
  local main="$1" wt="$2" p f lst rc=0
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    lst="$(mktemp)" || return 1
    if ! git -C "$main" ls-files -z -o -- "$p" > "$lst" 2>/dev/null; then
      echo "⚠ worktree.copy entry $p is not a path in the repo" >&2; rc=1; rm -f "$lst"; continue
    fi
    while IFS= read -r -d '' f; do
      case "$f" in */) echo "⚠ skipped $f: a nested repository" >&2; continue ;; esac
      { [ -e "$wt/$f" ] || [ -L "$wt/$f" ]; } && continue
      { mkdir -p "$(dirname "$wt/$f")" && cp -P "$main/$f" "$wt/$f"; } 2>/dev/null ||
        { echo "⚠ could not copy $f into $wt" >&2; rc=1; }
    done < "$lst"
    rm -f "$lst"
  done < <(wf_config '.worktree.copy[]?' 2>/dev/null)
  return "$rc"
}

# Brings a worktree to ready, doing only what is missing: copies, then the
# install (only with <install>=1, under the lock). Exit 0 ready, 3 not ready
# (each reason on stderr, with the command that completes it). Config is the
# main checkout's, wherever this runs.
wf_worktree_setup() (  # <ticket> <worktree> <install 0|1>
  t="$1"; wt="$2"; install="${3:-0}"
  main="$(cd "$wt" 2>/dev/null && wf_main_root)" || { echo "wf-lib: $wt is not a checkout" >&2; exit 1; }
  cd "$main" || exit 1
  marker="$(wf_worktree_marker "$wt")" || { echo "⚠ cannot find the git dir of $wt" >&2; exit 3; }
  state="$(cat "$marker" 2>/dev/null)"
  copied=1; _wf_worktree_copy "$main" "$wt" || copied=0
  cmd="$(wf_config '.worktree.install')"
  installed=0; running=0; failed=0; attempted=0; cleared=0
  if [ -z "$cmd" ]; then installed=1
  else
    case "$state" in ready|installed) installed=1 ;; esac
  fi
  if [ "$installed" = 0 ] && [ "$install" = 1 ]; then
    _wf_install_take "$wt"; lk=$?
    # Interrupted while taking it: its trap removed the guard and exited
    # 128+signal. A worktree with no marker yet still gets "pending", or it
    # would pass for one set up by hand.
    if [ "$lk" -ge 128 ]; then
      case "$(cat "$marker" 2>/dev/null)" in ready|installed|pending) ;;
        *) printf 'pending\n' > "$marker" 2>/dev/null ;; esac
      exit "$lk"
    fi
    if [ "$lk" = 0 ]; then
      attempted=1
      trap 'rm -f "$(_wf_install_lock "$wt")"' EXIT
      trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM
      workers=""
      if bin="$(_wf_resources_bin)"; then workers="$("$bin" workers 2>/dev/null)"; fi
      case "$workers" in ''|*[!0-9]*)
        echo "⚠ resource budget not found; installing with 1 worker" >&2; workers=1 ;;
      esac
      if ( cd "$wt" && WF_MAX_WORKERS="$workers" bash -c "$cmd" ) >&2; then installed=1
      else failed=1; echo "⚠ install failed in $wt ($cmd)" >&2; fi
      rm -f "$(_wf_install_lock "$wt")"; trap - EXIT
    elif [ "$lk" = 1 ]; then running=1
    elif [ "$lk" = 4 ]; then cleared=1   # its own message says what to do
    else echo "⚠ cannot create the install lock in $(dirname "$marker")" >&2
    fi
  elif [ "$installed" = 0 ] && _wf_install_running "$wt" >/dev/null; then
    running=1
    echo "⚠ install running (pid $(_wf_install_running "$wt")) in $wt" >&2
  fi
  # An install that finished while this ran (another process held the lock)
  # wrote its own marker: read it again, so its "ready" is not overwritten with
  # the "pending" read at the start. Only a failed install of ours downgrades.
  if [ "$installed" = 0 ] && [ "$failed" = 0 ]; then
    case "$(cat "$marker" 2>/dev/null)" in ready|installed) installed=1; running=0 ;; esac
  fi
  if [ "$installed" = 1 ] && [ "$copied" = 1 ]; then new=ready
  elif [ "$installed" = 1 ]; then new=installed   # only a copy is missing
  else new=pending; fi
  # "pending" is written by the call that creates the marker (or finds one it
  # cannot read) or by an install of ours that failed; any other call leaves a
  # marker alone, so it
  # cannot overwrite the "ready" of an install that finishes while it runs.
  cur="$(cat "$marker" 2>/dev/null)"
  if [ "$new" != pending ] || [ "$attempted" = 1 ] ||
     case "$cur" in ready|installed|pending) false ;; *) true ;; esac; then
    tmp="$marker.$$"
    { printf '%s\n' "$new" > "$tmp" && mv -f "$tmp" "$marker"; } 2>/dev/null || {
      rm -f "$tmp" 2>/dev/null
      echo "⚠ cannot write the setup marker in $(dirname "$marker")" >&2; exit 3; }
  fi
  [ "$new" = ready ] && exit 0
  again="wf-lib.sh worktree-new $t"
  [ "$installed" = 0 ] && [ "$running" = 0 ] && again="$again --install"
  if [ "$installed" = 0 ] && [ "$running" = 0 ] && [ "$cleared" = 0 ]; then
    echo "⚠ $t: install pending in $wt — run: $again" >&2
  elif [ "$copied" = 0 ]; then
    echo "⚠ $t: setup incomplete in $wt — fix the copy above, then run: $again" >&2
  fi
  exit 3
)

# What `wf-lib.sh worktree` adds on stderr about a worktree that is not ready.
# Hand-made worktrees have no marker and stay silent.
_wf_setup_notice() {  # <ticket> <worktree>
  local m pid
  if pid="$(_wf_install_running "$2")"; then echo "⚠ $1: install running (pid $pid) in $2" >&2; return 0; fi
  m="$(wf_worktree_marker "$2")" || return 0
  case "$(cat "$m" 2>/dev/null)" in
    pending)   echo "⚠ $1: install pending in $2 — run: wf-lib.sh worktree-new $1 --install" >&2 ;;
    installed) echo "⚠ $1: setup incomplete in $2 — run: wf-lib.sh worktree-new $1" >&2 ;;
  esac
  return 0
}

_wf_record_branch() {  # <ticket> <branch>
  WF_TICKET="$1" wf_set_state branch "$(jq -n --arg b "$2" '$b')" 2>/dev/null ||
    echo "⚠ could not record the branch of $1 ($2); its worktree is still found by its folder" >&2
}

# Finds or creates the ticket's worktree, then brings it to ready (setup runs
# on every path: fresh, rerun, interrupted). Prints the path on stdout and
# nothing else. Exit 0 ready, 3 created but not ready (copy failed, install
# pending or running), 1 refused, nothing created. Config, base and state are
# the main checkout's, wherever it runs. Config.json:
#   "worktree": { "copy": [".env", "ios/config.xcconfig"], "install": "pnpm install" }
# The install runs only with --install, with WF_MAX_WORKERS exported: in a
# Bash call it would outlive the timeout, so /wf runs it in the background.
wf_worktree_new() (
  t=""; branch=""; install=0
  usage="usage: wf-lib.sh worktree-new <ticket> [branch] [--install]"
  for a in "$@"; do
    case "$a" in
      --install) install=1 ;;
      -*) echo "wf-lib: unknown option $a; $usage" >&2; exit 1 ;;
      *) if [ -z "$t" ]; then t="$a"
         elif [ -z "$branch" ]; then branch="$a"
         else echo "wf-lib: too many arguments; $usage" >&2; exit 1; fi ;;
    esac
  done
  [ -n "$t" ] || { echo "$usage" >&2; exit 1; }
  main="$(wf_main_root)"; cd "$main" || exit 1
  t="$(wf_ticket_key "$t")" || exit 1
  if [ -n "$branch" ] && ! _wf_valid_branch "$branch"; then
    echo "wf-lib: '$branch' is not a branch name" >&2; exit 1
  fi
  recorded="$(jq -r '.branch // empty' "$(wf_tickets_root)/$t/state.json" 2>/dev/null)"

  if wt="$(wf_worktree "$t")"; then
    cur="$(git -C "$wt" branch --show-current 2>/dev/null)"
    if [ -n "$branch" ] && [ "$branch" != "$cur" ]; then
      echo "wf-lib: $t already has a worktree on ${cur:-a detached HEAD} ($wt), not on $branch" >&2; exit 1
    fi
    # The main checkout is where the copies come from: nothing to set up.
    [ "$wt" = "$main" ] && { printf '%s\n' "$wt"; exit 0; }
    if [ -n "$cur" ]; then
      if [ -z "$recorded" ]; then _wf_record_branch "$t" "$cur"
      elif [ "$recorded" != "$cur" ]; then
        echo "⚠ $t records branch $recorded, but its worktree $wt is on $cur; the state is kept" >&2
      fi
    fi
    printf '%s\n' "$wt"
    wf_worktree_setup "$t" "$wt" "$install"; exit $?
  fi

  [ -n "$branch" ] || branch="$recorded"
  [ -n "$branch" ] || {
    echo "wf-lib: $t records no branch; name one with: wf-lib.sh worktree-new $t \"\$(wf-lib.sh branch-name $t \"<description>\")\"" >&2
    exit 1; }
  if owner="$(wf_branch_owner "$branch" "$t")"; then
    echo "wf-lib: $branch is $owner's branch; give $t another one" >&2; exit 1
  fi
  repo="$(basename "$main")"; parent="$(dirname "$main")/.worktrees/$t"; dest="$parent/$repo"
  porcelain="$(git worktree list --porcelain 2>/dev/null)"
  # Registered but deleted by hand: git refuses to add on that path until pruned.
  if [ ! -e "$dest" ] && printf '%s\n' "$porcelain" | awk -v s="/.worktrees/$t/$repo" '
       BEGIN { s = tolower(s) }
       /^worktree / { p = tolower(substr($0, 10)); if (substr(p, length(p) - length(s) + 1) == s) f = 1 }
       END { exit !f }'; then
    git worktree prune 2>/dev/null || echo "⚠ git worktree prune failed" >&2
    porcelain="$(git worktree list --porcelain 2>/dev/null)"
  fi
  [ -e "$dest" ] && {
    echo "wf-lib: $dest already exists and is not $t's worktree; move it or pick another ticket" >&2; exit 1; }
  where="$(printf '%s\n' "$porcelain" | awk -v b="branch refs/heads/$branch" '
    /^worktree / { wt = substr($0, 10) }  $0 == b { print wt; exit }')"
  [ -n "$where" ] && {
    echo "wf-lib: $branch is checked out in $where; switch that checkout off it, or give $t another branch" >&2; exit 1; }

  track=""
  _wf_fetch_branch "$branch"; brc=$?
  if git show-ref --verify -q "refs/heads/$branch"; then
    set -- "$dest" "$branch"
  elif r="$(_wf_remote "$branch")" && git show-ref --verify -q "refs/remotes/$r/$branch"; then
    # Tracking set by hand: --track refuses a ref outside the fetch refspec
    # (a single-branch clone), and the branch must still track its remote.
    set -- --no-track -b "$branch" "$dest" "$r/$branch"; track="$r"
  else
    if [ "$brc" = 1 ]; then start="$(wf_base_start offline)"; else start="$(wf_base_start)"; fi || exit 1
    set -- --no-track -b "$branch" "$dest" "$start"
  fi
  mkdir -p "$parent" 2>/dev/null || { echo "wf-lib: cannot create $parent" >&2; exit 1; }
  git worktree add -q "$@" >&2 || {
    rmdir "$parent" 2>/dev/null
    echo "wf-lib: could not create the worktree of $t on $branch" >&2; exit 1; }
  # Recorded before the slow part, so an interrupted setup leaves a ticket
  # that finds its worktree (the folder finds it too).
  if [ -n "${track:-}" ]; then
    git config "branch.$branch.remote" "$track" && git config "branch.$branch.merge" "refs/heads/$branch" ||
      echo "⚠ could not set $branch to track $track/$branch" >&2
  fi
  _wf_record_branch "$t" "$branch"
  printf '%s\n' "$dest"
  wf_worktree_setup "$t" "$dest" "$install"
)

# Whether this checkout is busy with other work, so that switching its branch
# for <ticket> would carry that work along. Prints "busy <owner|none> <reason>"
# (exit 0) or "free" (exit 1); exit 2 when it cannot tell. Busy: uncommitted
# changes (untracked included, .claude/ excluded), or — off the base branch —
# commits ahead of base; whether the branch is another ticket's, nobody's, or a
# detached HEAD. The ticket's own checkout is never busy for it.
wf_checkout_busy() (
  [ -n "${1:-}" ] || { echo "usage: wf-lib.sh checkout-busy <ticket>" >&2; exit 2; }
  top="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 2
  cd "$top" || exit 2
  want="$(cd "$(wf_main_root)" && wf_ticket_key "$1" 2>/dev/null)" || want="$1"
  dirty="$(git status --porcelain -- . ':(exclude).claude' 2>/dev/null)" || exit 2
  unset WF_TICKET
  r="$(wf_ticket_resolve 2>/dev/null)"; owner=none
  case "${r##* }" in state|slice|branch) owner="${r%% *}" ;; esac
  lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
  [ "$(lc "$owner")" = "$(lc "$want")" ] && { echo free; exit 1; }
  cur="$(git branch --show-current 2>/dev/null)"; base="$(wf_base)"
  local_base="$base"; r="$(_wf_base_named_remote "$base")" && local_base="${base#"$r"/}"
  if [ -n "$cur" ] && [ "$cur" = "$local_base" ]; then
    [ -n "$dirty" ] && { echo "busy none uncommitted changes"; exit 0; }
    echo free; exit 1
  fi
  [ -n "$dirty" ] && { echo "busy $owner uncommitted changes"; exit 0; }
  if not="$(_wf_not_base "$base")"; then
    n="$(printf '%s\n' "$not" | git rev-list --count --stdin HEAD 2>/dev/null)"
    case "$n" in ''|*[!0-9]*) n=0 ;; esac
    [ "$n" -gt 0 ] && { echo "busy $owner $n commits ahead of $base"; exit 0; }
  else
    echo "⚠ base $base not found; only uncommitted changes checked" >&2
  fi
  echo free; exit 1
)

# Files outside the ticket's spec. Reads the file table of quick.md (## Files)
# or plan.md (## Files to modify/create): the first backticked path of each row.
# Paths are relative to the checkout; an entry ending in / covers a directory.
# Workflow artifacts, docs and tests are never out of scope. Prints one line per file
# outside the list and exits 1; exits 0 when all are inside or the spec lists
# no files (nothing to compare against).
wf_scope_check() {
  local t d spec listed="" f rel root out=""
  t="$(wf_ticket)" || return 0
  d="$(wf_tickets_root)/$t"
  for spec in "$d/plan.md" "$d/quick.md"; do
    [ -f "$spec" ] || continue
    listed="$(awk '
      /^## Files( to modify\/create)?[[:space:]]*$/ { s = 1; next }
      /^## / { s = 0 }
      s && /^\|/ { if (match($0, /`[^`]+`/)) print substr($0, RSTART + 1, RLENGTH - 2) }' "$spec")"
    [ -n "$listed" ] && break
  done
  [ -n "$listed" ] || return 0
  root="$(wf_repo_root)"
  for f in "$@"; do
    rel="${f#"$root"/}"
    case "$rel" in
      .claude/*|*.md|docs/*|*/__tests__/*|__tests__/*|*/tests/*|tests/*|*/test/*|test/*|*.test.*|*.spec.*|*_test.*) continue ;;
    esac
    if ! printf '%s\n' "$listed" | awk -v f="$rel" '
        $0 == f { found = 1 }
        /\/$/ && index(f, $0) == 1 { found = 1 }
        END { exit !found }'; then
      out="$out$rel
"
    fi
  done
  [ -n "$out" ] || return 0
  printf '%s' "$out"
  return 1
}

# The files that are documentation, one glob per line: `weight_docs` in the
# config, or a default list ([] when nothing is). A * also matches a /, and a
# folder is written docs/*, never docs or docs/.
wf_docs_patterns() {
  local docs
  docs="$(wf_config '.weight_docs[]?' 2>/dev/null)"
  [ -n "$docs" ] || [ "$(wf_config '.weight_docs | type' 2>/dev/null)" = "array" ] ||
    docs=$'*.md\ndocs/*.mdx\ndocs/*.rst\ndocs/*.adoc\ndocs/*.txt\ndocs/*.svg\ndocs/*.puml\ndocs/*.mmd\ndocs/*.drawio'
  printf '%s' "$docs"
}

# The project config. A checkout's own .claude/workflow/config.json when it has
# one, else the main checkout's. A config committed to the repo differs per
# branch, and a worktree must read the one of the branch it is on: reading the
# main checkout's made a worktree on release/mobile-0.1 miss the "workspace"
# entry that only that branch had yet (PadelVision fe). A config that is not
# committed exists only in the main checkout, so worktrees still find it there.
wf_config_file() {
  local f
  f="$(wf_repo_root)/.claude/workflow/config.json"
  [ -f "$f" ] || f="$(wf_workflow_root)/config.json"
  printf '%s' "$f"
}

# ---------------------------------------------------------------------------
# Project config: <project root>/.claude/workflow/project.json
# ---------------------------------------------------------------------------
#
# Two levels behind one read path. The project config holds what every repo of
# a project shares (tracker, ticket pattern, language, the backlog); the repo's
# config.json above sits on top and may override any key except the backlog
# keys, which come from the project alone. Before this every repo kept a full
# config of its own and they drifted: PadelVision's three repos disagreed on
# whether they had a workspace, so the backlog path depended on the branch.
# The rule and the keys: guides/documentation.md.
#
# Which copy is read (decided with the user on 2026-12-17): the main checkout's
# by default. A linked worktree, or the main checkout on a branch other than
# the base (whose default is then the base's committed copy), may hold one that
# differs: the session is told and the ticket can choose it with
# "project_config": "branch" in its state.json.
#
# Reading the choice resolves the ticket, which reads the config: nested reads
# under _WF_CFG_BOOT=1 use the bootstrap rule (the working file at the project
# root, no base blob, no choice), and never touch the cache below.
#
# Cache, per process: the location record keyed by $PWD (_WF_CFG_*), the copy in
# use keyed by "$PWD|$WF_TICKET" (_WF_USE_KEY). Only locations and states are
# cached, never content: every read opens the file (or the blob, immutable by
# sha). wf_config_prime fills them in the calling shell, so the $(...) subshells
# every read runs in inherit them; a key mismatch recomputes without caching.

# The project root. Without workspace.path in the repo's config, this repo's main
# checkout. With it, the main checkout of that directory's repo plus the
# directory's place inside it, so a workspace that is a sub-folder of a repo
# stays that sub-folder (Proyecto Clientes/ is itself a repo: a client's
# workspace under it is not the whole folder). A directory outside git is its
# own root. Read from the repo file only, never through wf_config: the project
# cannot locate itself. Exit 2 with the tried path when it does not resolve.
wf_project_root() {
  local f p abs top main
  f="$(wf_config_file)"
  p=""
  [ -f "$f" ] && command -v jq >/dev/null 2>&1 &&
    p="$(jq -r '.workspace.path // empty | strings' "$f" 2>/dev/null)"
  if [ -z "$p" ]; then wf_main_root; return 0; fi
  abs="$(wf_resolve_path "$p")"
  [ -d "$abs" ] || { printf '%s' "$abs"; return 2; }
  if ! top="$(git -C "$abs" rev-parse --show-toplevel 2>/dev/null)"; then
    (cd "$abs" 2>/dev/null && pwd)
    return 0
  fi
  abs="$(cd "$abs" 2>/dev/null && pwd -P)"
  main="$(wf_main_root "$abs")"
  printf '%s%s' "$main" "${abs#"$top"}"
}

# Is this file (or blob:<sha>) a JSON object? Exit 0 yes, 1 absent, 2 unusable
# with the reason on stdout.
_wf_json_check() {
  local src="$1" err rc
  case "$src" in
    blob:*)
      if [ -n "${_WF_CFG_BLOBTEXT:-}" ]; then
        err="$(printf '%s' "$_WF_CFG_BLOBTEXT" | jq -e 'type == "object"' 2>&1 >/dev/null)"; rc=$?
      else
        err="$(git cat-file blob "${src#blob:}" 2>&1 | jq -e 'type == "object"' 2>&1 >/dev/null)"; rc=$?
      fi ;;
    *)
      [ -e "$src" ] || return 1
      [ -r "$src" ] || { printf 'permission denied'; return 2; }
      [ -s "$src" ] || { printf 'empty file'; return 2; }
      err="$(jq -e 'type == "object"' "$src" 2>&1 >/dev/null)"; rc=$? ;;
  esac
  [ "$rc" -eq 0 ] && return 0
  err="$(printf '%s' "$err" | head -1)"
  printf '%s' "${err:-not a JSON object}"
  return 2
}

# The pure rule: which copy to read. <default: none|ok|bad> <other: none|same|ok|bad>
# <choice: main|branch|""> → "<use> <flag>", use one of none default other
# broken-default broken-other, flag one of differs chosen -.
_wf_project_pick() {
  local d="$1" o="$2" c="${3:-}" flag=-
  case "$o" in
    ok|bad)
      if [ "$c" = branch ]; then
        if [ "$o" = ok ]; then echo "other chosen"; else echo "broken-other chosen"; fi
        return 0
      fi
      flag=differs ;;
  esac
  case "$d" in
    ok)  echo "default $flag" ;;
    bad) echo "broken-default $flag" ;;
    *)   echo "none $flag" ;;
  esac
}

# Location facts, cached by $PWD. Never runs under the bootstrap rule. A process
# is assumed to stay on one branch: one that checks out another must clear
# _WF_CFG_KEY and _WF_USE_KEY.
_wf_project_sources() {
  [ -z "${_WF_CFG_BOOT:-}" ] || return 1
  [ -n "${_WF_CFG_KEY:-}" ] && [ "$_WF_CFG_KEY" = "$PWD" ] && return 0
  local root rc main here f cur base="" ref sha d="" o="" dst=none ost=none
  local reason="" oreason="" mode=plain bootf="" r
  root="$(wf_project_root)"; rc=$?
  if [ "$rc" -ne 0 ] || [ -z "$root" ]; then
    mode=unresolved; dst=bad; reason="workspace.path does not resolve ($root)"
  else
    f="$root/.claude/workflow/project.json"
    d="$f"
    _wf_json_check "$f" >/dev/null && bootf="$f"
    main="$(wf_main_root)"
    if [ "$root" = "$main" ]; then
      here="$(wf_repo_root)"
      if [ "$here" != "$main" ]; then
        mode=worktree; o="$here/.claude/workflow/project.json"
      elif cur="$(git branch --show-current 2>/dev/null)" && [ -n "$cur" ]; then
        base="$(_WF_CFG_BOOT=1 _WF_CFG_BOOT_READY=1 _WF_CFG_BOOT_FILE="$bootf" wf_base)"
        if [ "$cur" != "$base" ]; then
          if ref="$(_wf_ref "$base")"; then
            mode=offbase; o="$f"
            sha="$(git rev-parse -q --verify "$ref:.claude/workflow/project.json" 2>/dev/null)"
            if [ -n "$sha" ]; then d="blob:$sha"; else d=""; fi
          else
            mode=nocompare
          fi
        fi
      fi
    fi
    # A blob is immutable by its sha: read it once, check and compare its text,
    # and keep it, so every later read costs one jq.
    _WF_CFG_BLOBTEXT=""
    case "$d" in blob:*) _WF_CFG_BLOBTEXT="$(git cat-file blob "${d#blob:}" 2>/dev/null)" ;; esac
    if [ -n "$d" ]; then
      r="$(_wf_json_check "$d")"
      case $? in 0) dst=ok ;; 1) dst=none; d="" ;; *) dst=bad; reason="$r" ;; esac
    fi
    if [ -n "$o" ]; then
      if [ ! -e "$o" ]; then o=""
      elif [ "$dst" != none ] && case "$d" in
             blob:*) [ "$_WF_CFG_BLOBTEXT" = "$(cat "$o" 2>/dev/null)" ] ;;
             *)      cmp -s "$d" "$o" ;;
           esac; then ost=same
      else
        oreason="$(_wf_json_check "$o")"
        case $? in 0) ost=ok ;; *) ost=bad ;; esac
      fi
    fi
  fi
  _WF_CFG_ROOT="$root"; _WF_CFG_MODE="$mode"; _WF_CFG_BASE="$base"
  _WF_CFG_DEFAULT="$d"; _WF_CFG_DSTATE="$dst"; _WF_CFG_REASON="$reason"
  _WF_CFG_OTHER="$o"; _WF_CFG_OSTATE="$ost"; _WF_CFG_OREASON="$oreason"
  _WF_CFG_BOOTFILE="$bootf"; _WF_CFG_REPO="$(wf_config_file)"
  [ "$dst" = ok ] || _WF_CFG_BLOBTEXT=""
  _WF_CFG_KEY="$PWD"
}

# The copy in use (_WF_CFG_USE: a file, blob:<sha>, or empty for none), keyed by
# "$PWD|$WF_TICKET". The ticket's choice is read only when the copies differ,
# from its state.json directly (wf_dir would mkdir it), under the bootstrap rule.
_wf_project_resolve() {
  local k="$PWD|${WF_TICKET:-}" choice="" t="" v pick
  [ -n "${_WF_USE_KEY:-}" ] && [ "$_WF_USE_KEY" = "$k" ] && [ "${_WF_CFG_KEY:-}" = "$PWD" ] && return 0
  _wf_project_sources || return 1
  case "$_WF_CFG_OSTATE" in
    ok|bad)
      choice=main
      t="$(_WF_CFG_BOOT=1 wf_ticket 2>/dev/null)"
      if [ -n "$t" ]; then
        v="$(jq -r '.project_config // empty' "$(_WF_CFG_BOOT=1 wf_tickets_root)/$t/state.json" 2>/dev/null)"
        [ "$v" = branch ] && choice=branch
      fi ;;
  esac
  pick="$(_wf_project_pick "$_WF_CFG_DSTATE" "$_WF_CFG_OSTATE" "$choice")"
  _WF_CFG_PICK="${pick%% *}"; _WF_CFG_FLAG="${pick##* }"; _WF_CFG_TICKET="$t"
  case "$_WF_CFG_PICK" in
    default) _WF_CFG_USE="$_WF_CFG_DEFAULT" ;;
    other)   _WF_CFG_USE="$_WF_CFG_OTHER" ;;
    *)       _WF_CFG_USE="" ;;
  esac
  _WF_USE_KEY="$k"
}

# Fills the cache in the calling shell. Call it after sourcing, and again after
# changing WF_TICKET or the directory.
wf_config_prime() { _wf_project_resolve 2>/dev/null || true; }

# The project file the bootstrap rule reads: the working file at the project
# root, when it is a JSON object.
_wf_project_boot_file() {
  local root f
  if [ -n "${_WF_CFG_BOOT_READY:-}" ]; then printf '%s' "${_WF_CFG_BOOT_FILE:-}"; return 0; fi
  if [ -n "${_WF_CFG_KEY:-}" ] && [ "$_WF_CFG_KEY" = "$PWD" ]; then printf '%s' "${_WF_CFG_BOOTFILE:-}"; return 0; fi
  root="$(wf_project_root 2>/dev/null)" || return 0
  f="$root/.claude/workflow/project.json"
  _wf_json_check "$f" >/dev/null && printf '%s' "$f"
  return 0
}

# The merge, verbatim from design decision D3. A missing file slurps to [], so
# both levels default to {}; with a project in use the repo's backlog keys are
# dropped (a "backlog" that is not an object is dropped whole, on either side:
# in the repo it would replace the project's, in the project every backlog
# filter would fail and the read would print nothing), and the
# project's "workspace" too (it cannot locate itself). Arrays are replaced
# whole; a repo "key": null unsets a project key (// empty below).
_WF_MERGE='($p[0] // {}) as $P | ($r[0] // {}) as $R
| if $hasp then ($P | del(.workspace)
                 | if has("backlog") and (.backlog | type) != "object" then del(.backlog) else . end)
               * ($R | del(.tech_debt_log)
                 | if (.backlog | type) == "object" then del(.backlog.files)
                   elif has("backlog") then del(.backlog) else . end)
  else $R end
| '

_wf_config_read() {  # <filter> <project: file|blob:sha|""> <repo file|/dev/null> <hasp>
  case "$2" in
    blob:*)
      if [ -n "${_WF_CFG_BLOBTEXT:-}" ] && [ "$2" = "${_WF_CFG_DEFAULT:-}" ]; then
        printf '%s' "$_WF_CFG_BLOBTEXT"
      else git cat-file blob "${2#blob:}" 2>/dev/null; fi |
        jq -rn --slurpfile p /dev/stdin --slurpfile r "$3" --argjson hasp "$4" "$_WF_MERGE$1 // empty" 2>/dev/null ;;
    "") jq -rn --slurpfile p /dev/null --slurpfile r "$3" --argjson hasp "$4" "$_WF_MERGE$1 // empty" 2>/dev/null ;;
    *)  jq -rn --slurpfile p "$2" --slurpfile r "$3" --argjson hasp "$4" "$_WF_MERGE$1 // empty" 2>/dev/null ;;
  esac
}

# Reads a key from both levels merged. Usage: wf_config '.base_branch'
# Exit 1 when neither level exists or there is no jq; silent on every problem:
# wf_project_check is where they are told.
wf_config() {
  local filter="${1:-.}" repo pf="" hasp=false
  command -v jq >/dev/null 2>&1 || return 1
  if [ -n "${_WF_CFG_KEY:-}" ] && [ "$_WF_CFG_KEY" = "$PWD" ]; then repo="$_WF_CFG_REPO"
  else repo="$(wf_config_file)"; fi
  if [ -n "${_WF_CFG_BOOT:-}" ]; then pf="$(_wf_project_boot_file)"
  else _wf_project_resolve 2>/dev/null; pf="${_WF_CFG_USE:-}"
  fi
  [ -f "$repo" ] || [ -n "$pf" ] || return 1
  [ -n "$pf" ] && hasp=true
  [ -f "$repo" ] || repo=/dev/null
  local rc
  _wf_config_read "$filter" "$pf" "$repo" "$hasp"; rc=$?
  # A file that changed since it was checked (a checkout rewriting it) is jq's
  # exit 2: the repo alone beats every key read empty. A filter error (5) is
  # the caller's, and a retry would print a second, different answer.
  [ "$rc" -eq 2 ] && [ "$hasp" = true ] || return "$rc"
  _wf_config_read "$filter" "" "$repo" false
}

# Every on-disk copy of the project config, one per line: the project root's
# and, when the project is this repo, this checkout's. For the production guard,
# which takes the union of their hosts: no git blob, no choice, no ticket.
wf_project_files() {
  local root f g
  root="$(wf_project_root 2>/dev/null)" || return 0
  f="$root/.claude/workflow/project.json"
  [ -f "$f" ] && printf '%s\n' "$f"
  if [ "$root" = "$(wf_main_root)" ]; then
    g="$(wf_repo_root)/.claude/workflow/project.json"
    [ "$g" != "$f" ] && [ -f "$g" ] && printf '%s\n' "$g"
  fi
  return 0
}

_wf_project_label() {  # <file|blob:sha>: how a copy is named in a message
  case "$1" in blob:*) printf '%s:.claude/workflow/project.json' "$_WF_CFG_BASE" ;; *) printf '%s' "$1" ;; esac
}

# Says what the project config is and everything wrong with it, the one place
# that does (every read is silent). Stdout, one key per line (paths may hold
# spaces): project=<path|none>, project_root=<root>, project_status=<none|ok|
# other|differs|broken>. Warnings on stderr. Exit 1 when broken.
wf_project_check() {
  local file=none status shown repo keys verb base_copy guide="~/.claude/workflow/guides/documentation.md"
  _wf_project_resolve || return 0
  if [ "$_WF_CFG_MODE" = unresolved ]; then
    printf 'project=none\nproject_root=%s\nproject_status=broken\n' "$_WF_CFG_ROOT"
    printf '\xe2\x9a\xa0 project.json cannot be located: %s\n   Using this repo'\''s config alone; no backlog path is guessed.\n' "$_WF_CFG_REASON" >&2
    return 1
  fi
  if [ "$_WF_CFG_MODE" = offbase ]; then base_copy="$_WF_CFG_BASE's committed copy"
  else base_copy="the main checkout's"; fi
  case "$_WF_CFG_PICK" in
    default|other) file="$(_wf_project_label "$_WF_CFG_USE")"; status=ok ;;
    broken-default) file="$(_wf_project_label "$_WF_CFG_DEFAULT")"; status=broken ;;
    broken-other) file="$_WF_CFG_OTHER"; status=broken ;;
    *) status=none ;;
  esac
  [ "$_WF_CFG_PICK" = other ] && status=other
  [ "$_WF_CFG_FLAG" = differs ] && [ "$status" != broken ] && status=differs
  printf 'project=%s\nproject_root=%s\nproject_status=%s\n' "$file" "$_WF_CFG_ROOT" "$status"

  if [ "$_WF_CFG_MODE" = nocompare ]; then
    printf '\xe2\x93\x98 cannot compare project.json with %s: no such ref; reading this checkout'\''s\n' "$_WF_CFG_BASE" >&2
  fi
  case "$_WF_CFG_FLAG" in
    differs)
      if [ "$_WF_CFG_DSTATE" = none ]; then shown="$base_copy, which has none"
      else shown="$base_copy ($(_wf_project_label "$_WF_CFG_DEFAULT"))"; fi
      if [ -n "$_WF_CFG_TICKET" ]; then
        printf '\xe2\x9a\xa0 this checkout'\''s project.json (%s) differs from %s; %s uses the latter.\n   Ask the user which one this ticket should use; for this checkout'\''s: WF_TICKET=%s wf-lib.sh set-state project_config '\''"branch"'\''\n' \
          "$_WF_CFG_OTHER" "$shown" "$_WF_CFG_TICKET" "$_WF_CFG_TICKET" >&2
      else
        printf '\xe2\x9a\xa0 this checkout'\''s project.json (%s) differs from %s; the default is used.\n   Resolve the ticket (wf-lib.sh context <ticket>) to choose.\n' \
          "$_WF_CFG_OTHER" "$shown" >&2
      fi ;;
    chosen)
      printf '\xe2\x93\x98 %s uses this checkout'\''s project.json (project_config=branch in its state).\n' "$_WF_CFG_TICKET" >&2 ;;
  esac
  case "$_WF_CFG_PICK" in
    none)
      [ "$_WF_CFG_FLAG" = differs ] ||
        printf '\xe2\x93\x98 no project.json at %s/.claude/workflow/: this repo'\''s config is used alone. Per-project docs and shared config: %s\n' "$_WF_CFG_ROOT" "$guide" >&2 ;;
    broken-default|broken-other)
      printf '\xe2\x9a\xa0 project.json at %s cannot be read: %s\n   Using this repo'\''s config alone; no backlog path is guessed.\n' \
        "$file" "$([ "$_WF_CFG_PICK" = broken-other ] && printf '%s' "$_WF_CFG_OREASON" || printf '%s' "$_WF_CFG_REASON")" >&2
      return 1 ;;
  esac
  [ -n "$_WF_CFG_USE" ] || return 0
  repo="$(wf_config_file)"
  if [ -f "$repo" ]; then
    keys="$(jq -r '[(if has("tech_debt_log") then "tech_debt_log" else empty end),
      (if (.backlog | type) == "object" and (.backlog | has("files")) then "backlog.files" else empty end)]
      | join(", ")' "$repo" 2>/dev/null)"
    verb=is; case "$keys" in *,*) verb=are ;; esac
    [ -n "$keys" ] &&
      printf '\xe2\x9a\xa0 %s in %s %s ignored: %s owns the backlog. Move them there (paths relative to %s).\n' \
        "$keys" "$repo" "$verb" "$file" "$_WF_CFG_ROOT" >&2
  fi
  if [ "$(_wf_config_read '$P | has("backlog") and (.backlog | type) != "object"' "$_WF_CFG_USE" /dev/null false)" = true ]; then
    printf '\xe2\x9a\xa0 "backlog" in %s is not an object, so it is ignored: write {"files": [...]}.\n' "$file" >&2
  fi
  if [ "$(_wf_config_read '$P | has("workspace")' "$_WF_CFG_USE" /dev/null false)" = true ]; then
    printf '\xe2\x9a\xa0 "workspace" in %s is ignored: it locates the project, so it belongs in each repo'\''s config.json.\n' "$file" >&2
  fi
  return 0
}

# What repo a checkout actually is, taken from its origin remote. Two callers
# need this and they need the same answer: verifying a related_project points
# where it claims, and telling whether a ticket is filed under the project whose
# code it changes. Empty exit 1 when there is no origin — identity unknown, which
# callers must treat as "cannot tell", never as "mismatch".
wf_repo_slug() {
  local dir="${1:-}" url slug
  [ -n "$dir" ] || dir="$(wf_repo_root)"
  url="$(git -C "$dir" remote get-url origin 2>/dev/null)" || return 1
  [ -n "$url" ] || return 1
  slug="${url##*/}"
  printf '%s' "${slug%.git}"
}

# Absolute path of a related_project by name. Empty exit 1 if it is not listed
# or has no path.
wf_related_path() {
  local want="${1:-}" n i name p abs
  [ -n "$want" ] || return 1
  # Relative to the main checkout, like "workspace" and "specs_root": from a
  # worktree elsewhere on disk, ../sibling points at nothing.
  n="$(wf_config '.related_projects | length')"
  case "$n" in ''|*[!0-9]*) return 1 ;; esac
  i=0
  while [ "$i" -lt "$n" ]; do
    name="$(wf_config ".related_projects[$i].name")"
    p="$(wf_config ".related_projects[$i].path")"
    i=$((i + 1))
    [ "$name" = "$want" ] || continue
    [ -n "$p" ] || return 1
    abs="$(wf_resolve_path "$p")"
    # Collapse the ../ so the path in an error message is one the reader can
    # paste, not main/../other.
    if [ -d "$abs" ]; then abs="$(cd "$abs" 2>/dev/null && pwd)" || return 1; fi
    printf '%s' "$abs"
    return 0
  done
  return 1
}

# Verifies that every related_projects[].path in the project config resolves to
# a real directory. A broken path never fails loudly — it silently degrades the
# cross-repo contract check into second-hand guessing. That is exactly how the
# "verifying related_projects is mandatory" rule was defeated: the rule fired,
# the path did not resolve, and the claim was accepted from notes anyway.
# Prints one line per entry; returns 1 if any path is broken.
wf_related_projects_check() {
  local root n i idx name p abs want slug kind bad=0
  root="$(wf_main_root)"
  n="$(wf_config '.related_projects | length')" || return 0
  case "$n" in ''|*[!0-9]*) return 0 ;; esac
  [ "$n" -eq 0 ] && return 0
  i=0
  while [ "$i" -lt "$n" ]; do
    kind="$(wf_config ".related_projects[$i] | type")"
    name="$(wf_config ".related_projects[$i].name" 2>/dev/null)"
    p="$(wf_config ".related_projects[$i].path" 2>/dev/null)"
    i=$((i + 1))

    # A malformed entry used to be skipped in silence, which made a broken
    # config indistinguishable from an empty one: the stages that consume this
    # field read .path, found nothing, and carried on as if there were nothing
    # to verify. Entries are local checkouts addressed by a path relative to
    # this project; a URL cannot be read from disk, so it verifies nothing.
    if [ "$kind" != "object" ]; then
      printf '\xe2\x9a\xa0 related_projects[%s] is a %s, not an object.\n   Entries are {\"name\": \"...\", \"path\": \"../relative/path\"} pointing at a LOCAL checkout.\n   A repository URL belongs in its own field, not here - it cannot be read from disk.\n' \
        "$((i - 1))" "${kind:-malformed}" >&2
      bad=1
      continue
    fi
    if [ -z "$p" ]; then
      printf '\xe2\x9a\xa0 related_project %s has no \"path\".\n   Without a path relative to this project nothing can be verified against it; give it one or drop the entry.\n' \
        "${name:-"[$((i - 1))]"}" >&2
      bad=1
      continue
    fi
    case "$p" in /*) abs="$p" ;; *) abs="$root/$p" ;; esac
    if [ -d "$abs" ]; then
      # Existing is not the same as correct. A path can resolve to some other
      # checkout entirely and every cross-repo claim made against it is then
      # confidently wrong, with nothing to signal it. Compare the checkout's
      # origin remote against the expected repo name; `remote` in config.json
      # overrides when the directory or the remote is named differently.
      idx=$((i - 1))
      want="$(wf_config ".related_projects[$idx].remote")"
      [ -n "$want" ] || want="$name"
      slug="$(wf_repo_slug "$abs")"
      if [ -z "$slug" ]; then
        printf 'related_project=%s:%s (not a git checkout - identity unverified)\n' "${name:-?}" "$p"
      else
        if [ -n "$want" ] && [ "$slug" != "$want" ]; then
          printf '\xe2\x9a\xa0 related_project %s -> %s resolves to a DIFFERENT repo: origin is %s, expected %s.\n   Either the path or the name is wrong. Do not make claims about %s from this checkout.\n' \
            "${name:-?}" "$p" "$slug" "$want" "${name:-?}" >&2
          bad=1
        else
          printf 'related_project=%s:%s\n' "${name:-?}" "$p"
        fi
      fi
    else
      printf '\xe2\x9a\xa0 related_project %s -> %s DOES NOT RESOLVE (%s).\n   Fix config.json before making ANY claim about that repo.\n' \
        "${name:-?}" "$p" "$abs" >&2
      bad=1
    fi
  done
  return "$bad"
}

# ---------------------------------------------------------------------------
# Workspace slices
# ---------------------------------------------------------------------------
#
# A feature that spans repos is specified once, in a workspace repository (a
# Spec Kit repo: specs/NNN-feature/{spec,plan,tasks}.md, .specify/memory/), and
# built as one slice per repo, each with that repo's own workflow. A repo joins
# a workspace with "workspace": {"path": "../..", "key": "fe"} in config.json:
# the path to the workspace checkout (relative to the main checkout) and the
# key the workspace's registry and plans use for this repo. The feature branch
# NNN-name is the same in every repo; the slice ticket is NNN-<key>.
#
# Before this, a slice reached a repo by pasting its section of the plan into
# /wf-refine, and the ticket could not be resolved from the branch at all: the
# default ticket pattern matches neither 001-name nor 001-fe (PadelVision).

wf_workspace_root() {
  local p abs
  p="$(wf_config '.workspace.path')"
  [ -n "$p" ] || return 1
  abs="$(wf_resolve_path "$p")"
  [ -d "$abs" ] || { printf '%s' "$abs"; return 2; }
  (cd "$abs" 2>/dev/null && pwd)
}

wf_workspace_key() { wf_config '.workspace.key'; }

# The repo's backlog files, one per line: <absolute path>\t<source>\t<lane>.
# Source is "config" (backlog.files: a path, a list of paths or {"path", "lane"}),
# "tech_debt_log" (one more backlog file, when it exists: /wf-init proposes the
# key for any repo with docs/, so a log never written is not a missing backlog),
# or "convention": the usual places that exist, read unless backlog.files lists
# the repo's backlog. A file listed in backlog.files is printed even when it is
# missing, so the caller can say so. Each file once. Paths resolve like
# workspace.path: from a worktree at any depth they name the main checkout's
# files (PadelVision WS-9: "../../docs/backlog/api.md" pointed elsewhere from a
# worktree). With a project config in use the keys are the project's and
# resolve against the project root, where the conventions are looked for too.
wf_backlog_files() {
  local main listed p lane f
  _wf_project_resolve 2>/dev/null
  if [ -n "${_WF_CFG_USE:-}" ]; then main="$_WF_CFG_ROOT"; else main="$(wf_main_root)"; fi
  listed="$(wf_config '(.backlog.files | if type == "string" then [.] elif type == "array" then . else [] end)[]
    | if type == "object" then [(.path // "" | tostring), (.lane // "" | tostring)] else [tostring, ""] end
    | select(.[0] != "") | @tsv')"
  {
    printf '%s\n' "$listed" | while IFS="$(printf '\t')" read -r p lane; do
      [ -n "$p" ] && printf '%s\tconfig\t%s\n' "$(wf_resolve_path "$p" "$main")" "$lane"
    done
    p="$(wf_config '.tech_debt_log')"
    if [ -n "$p" ]; then
      f="$(wf_resolve_path "$p" "$main")"
      [ -f "$f" ] && printf '%s\ttech_debt_log\t\n' "$f"
    fi
    if [ -z "$listed" ]; then
      for f in "$main"/docs/backlog/*.md "$main/docs/backlog.md" "$main/docs/BACKLOG.md" "$main/BACKLOG.md"; do
        [ -f "$f" ] && [ "$(basename "$f")" != "README.md" ] && printf '%s\tconvention\t\n' "$f"
      done
    fi
  } | awk -F'\t' '!seen[$1]++'
}

# The repos a Spec Kit workspace's registry lists, one per line: <key>\t<absolute
# path>. The table is found by its header, not by position: PadelVision's
# registry holds three tables, and only one has both "Key" and "Path" (the
# others carry backticked keys too, which a loose match took for repos). Only
# the first such table is read; cells lose their backticks; a path is relative
# to the workspace. A registry with no Path column lists no repos and says so.
wf_registry_repos() {
  local ws="${1:-}" reg out rc=1
  [ -n "$ws" ] || ws="$(wf_workspace_root 2>/dev/null)" || ws="$(wf_main_root)"
  for reg in "$ws/.specify/memory/registry.md" "$ws/.specify/memory/repos.md"; do
    [ -f "$reg" ] || continue
    out="$(awk '
      function cell(s) { gsub(/`/, "", s); gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
      /^[ \t]*\|/ {
        line = $0; sub(/[ \t]*\|?[ \t]*$/, "|", line); n = split(line, F, "|")   # trailing | optional
        if (!intable) {                     # a header row
          intable = 1; kc = 0; pc = 0
          for (i = 2; i < n; i++) { h = tolower(cell(F[i])); if (h == "key") kc = i; if (h == "path") pc = i }
          if (kc) haskey = 1
          next
        }
        if ($0 ~ /^[ \t]*\|[ \t:|-]*$/) next   # the separator row
        if (kc && pc && !done) { k = cell(F[kc]); p = cell(F[pc]); if (k != "" && p != "") print k "\t" p }
        next
      }
      { if (intable && kc && pc) done = 1; intable = 0 }
      END { if (intable && kc && pc) done = 1; if (!done) exit (haskey ? 3 : 1) }
    ' "$reg")"; rc=$?
    if [ "$rc" -eq 3 ]; then
      printf '\xe2\x9a\xa0 %s has no Path column: its repos cannot be located.\n' "$reg" >&2
      return 3
    fi
    [ "$rc" -eq 0 ] || continue
    printf '%s\n' "$out" | while IFS="$(printf '\t')" read -r k p; do
      [ -n "$k" ] || continue
      printf '%s\t%s\n' "$k" "$(wf_resolve_path "$p" "$ws")"
    done
    return 0
  done
  return 1
}

# Is this ticket a slice of a workspace feature? Prints its number (001).
wf_slice_number() {
  local t key
  key="$(wf_workspace_key)"; [ -n "$key" ] || return 1
  t="${1:-}"; [ -n "$t" ] || t="$(wf_ticket)" || return 1
  printf '%s' "$t" | grep -qE "^[0-9]{3,}-${key}\$" || return 1
  printf '%s' "${t%%-*}"
}

# Verifies the workspace entry: the path resolves and, when it names slices (a
# "key"), it is a Spec Kit workspace whose registry knows the key. A workspace
# with no Spec Kit and no key is a project root only (its project.json, its
# documents): fine. Silent when the repo has no workspace.
wf_workspace_check() {
  local ws rc key reg
  key="$(wf_workspace_key)"
  [ -n "$(wf_config '.workspace')" ] || return 0
  ws="$(wf_workspace_root)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    printf '\xe2\x9a\xa0 workspace -> %s DOES NOT RESOLVE. Fix "workspace.path" in config.json.\n' "${ws:-"(no path)"}" >&2
    return 1
  fi
  if [ ! -d "$ws/specs" ] && [ ! -d "$ws/.specify" ]; then
    if [ -z "$key" ]; then
      printf 'workspace=%s (project only: no Spec Kit, no slices)\n' "$ws"
      return 0
    fi
    printf '\xe2\x9a\xa0 workspace key %s names slices, but %s has neither specs/ nor .specify/: not a Spec Kit workspace, so no slice can be resolved.\n' "'$key'" "$ws" >&2
    return 1
  fi
  if [ -z "$key" ]; then
    printf '\xe2\x9a\xa0 workspace has no "key": the slice ticket (NNN-<key>) cannot be named.\n' >&2
    return 1
  fi
  for reg in "$ws/.specify/memory/registry.md" "$ws/.specify/memory/repos.md"; do
    [ -f "$reg" ] || continue
    if ! grep -q "\`$key\`" "$reg"; then
      printf '\xe2\x9a\xa0 workspace key %s is not in %s: plans name repos by their registry key.\n' "'$key'" "$reg" >&2
      return 1
    fi
  done
  printf 'workspace=%s key=%s\n' "$ws" "$key"
}

# The workspace feature directory of a slice ticket: specs/NNN-*/.
wf_spec_dir() {
  local n ws d found="" count=0
  n="$(wf_slice_number "${1:-}")" || return 1
  ws="$(wf_workspace_root)" || return 1
  for d in "$ws"/specs/"$n"-*/; do
    [ -d "$d" ] || continue
    found="${d%/}"; count=$((count + 1))
  done
  if [ "$count" -ne 1 ]; then
    [ "$count" -eq 0 ] && printf '\xe2\x9a\xa0 no feature %s in %s/specs/: specify it in the workspace first.\n' "$n" "$ws" >&2
    [ "$count" -gt 1 ] && printf '\xe2\x9a\xa0 more than one feature numbered %s in %s/specs/.\n' "$n" "$ws" >&2
    return 1
  fi
  printf '%s' "$found"
}

# One slice's section of a workspace document: the heading "Slice …" that names
# the ticket (`001-fe`), down to the next heading of the same or a higher level.
# Falls back to a Slice heading naming the key alone (`fe`).
wf_slice_section() {
  local file="$1" t="$2" key="$3"
  [ -f "$file" ] || return 1
  awk -v t="\`$t\`" -v k="\`$key\`" '
    function lvl(s) { match(s, /^#+/); return RLENGTH }
    { lines[NR] = $0 }
    END {
      for (pass = 1; pass <= 2 && !start; pass++)
        for (i = 1; i <= NR; i++)
          if (lines[i] ~ /^#+ Slice/ && index(lines[i], pass == 1 ? t : k)) { start = i; break }
      if (!start) exit 1
      L = lvl(lines[start])
      for (i = start; i <= NR; i++) {
        if (i > start && lines[i] ~ /^#+ / && lvl(lines[i]) <= L) break
        print lines[i]
      }
    }' "$file"
}

# Everything a slice ticket needs from the workspace, ready to read: where the
# spec is, the slice of plan.md and the slice of tasks.md.
wf_slice() {
  local t d key plan tasks
  t="${1:-}"; [ -n "$t" ] || t="$(wf_ticket)" || return 1
  d="$(wf_spec_dir "$t")" || return 1
  key="$(wf_workspace_key)"
  plan="$d/plan.md"; tasks="$d/tasks.md"
  printf 'spec_dir=%s\nspec=%s\n' "$d" "$d/spec.md"
  printf '\n===== plan.md — slice %s =====\n' "$t"
  wf_slice_section "$plan" "$t" "$key" || printf '(plan.md has no slice for %s%s)\n' "$t" "$([ -f "$plan" ] || echo ': no plan.md yet')"
  printf '\n===== tasks.md — slice %s =====\n' "$t"
  wf_slice_section "$tasks" "$t" "$key" || printf '(tasks.md has no slice for %s%s)\n' "$t" "$([ -f "$tasks" ] || echo ': no tasks.md yet')"
}

# The slice's row number in the plan (the N of "Slice N").
wf_slice_index() {
  local t d
  t="${1:-}"; [ -n "$t" ] || t="$(wf_ticket)" || return 1
  d="$(wf_spec_dir "$t" 2>/dev/null)" || return 1
  wf_slice_section "$d/plan.md" "$t" "$(wf_workspace_key)" 2>/dev/null | head -1 |
    grep -oE 'Slice [0-9]+' | grep -oE '[0-9]+'
}

# The state of slice N in the plan's "## Delivery tracking" table (last column).
wf_delivery_state() {
  local plan="$1" n="$2"
  awk -v n="$n" '
    /^## Delivery tracking/ { s = 1; next }
    /^## / { s = 0 }
    s && /^\|/ {
      c = split($0, f, "|"); x = f[2]; gsub(/[[:space:]]/, "", x)
      if (x == n) { st = f[c - 1]; gsub(/^[[:space:]]+|[[:space:]]+$/, "", st); print st; exit }
    }' "$plan"
}

# The slices this one depends on that the plan does not record as merged.
# Prints one line per pending slice; exits 1 when there is any.
wf_slice_deps() {
  local t d plan deps n st out=""
  t="${1:-}"; [ -n "$t" ] || t="$(wf_ticket)" || return 0
  d="$(wf_spec_dir "$t" 2>/dev/null)" || return 0
  plan="$d/plan.md"
  deps="$(wf_slice_section "$plan" "$t" "$(wf_workspace_key)" 2>/dev/null |
    grep -iE '\*\*Depends on\*\*' | grep -oiE 'slice [0-9]+' | grep -oE '[0-9]+' | sort -u)"
  for n in $deps; do
    st="$(wf_delivery_state "$plan" "$n")"
    printf '%s' "$st" | tr '[:upper:]' '[:lower:]' | grep -qE '^merged' && continue
    out="${out}slice $n (${st:-no row in Delivery tracking})
"
  done
  [ -n "$out" ] || return 0
  printf '%s' "$out"
  return 1
}

# Is the feature's spec on the workspace's main line? The workspace rule is to
# merge the spec before slice 1 starts, so every repo builds from the same one.
# Prints the main branch's name and exits 1 when it is not there yet.
wf_spec_merged() {
  local d ws rel b
  d="$(wf_spec_dir "${1:-}" 2>/dev/null)" || return 0
  ws="$(wf_workspace_root)" || return 0
  rel="${d#"$ws"/}"
  for b in main master; do
    git -C "$ws" rev-parse --verify -q "$b" >/dev/null 2>&1 || continue
    [ -n "$(git -C "$ws" ls-tree "$b" -- "$rel/plan.md" 2>/dev/null)" ] && return 0
    printf '%s' "$b"; return 1
  done
  return 0
}

# Resolves a ticket's commits from git rather than from a stored hash. Hashes
# written into state.json or a doc die on the first rebase and leave the reader
# with a pointer to nothing, even though the content shipped unchanged under a
# new hash. Never store a hash: resolve it here at read time.
wf_commits() {
  local t not
  t="${1:-}"
  [ -n "$t" ] || t="$(wf_ticket)" || return 1
  [ -n "$t" ] || return 1
  not="$(_wf_not_base "$(wf_base)")" || return 1
  printf '%s\n' "$not" | git log --format='%h %s' --grep="$t" --stdin HEAD 2>/dev/null
}

# The project's base branch. Precedence: config > existing branch > main.
# This used to be prose ("develop/main/master, depending on the project") that
# the model re-resolved on every run, and wf-refine hardcoded develop outright.
wf_base() {
  local b
  b="$(wf_config '.base_branch')"
  if [ -n "$b" ]; then printf '%s' "$b"; return 0; fi
  for b in develop main master; do
    if _wf_ref "$b" >/dev/null; then
      printf '%s' "$b"; return 0
    fi
  done
  printf 'main'
}

# The language the commands address the user in. Artifacts written to disk
# (plan.md, commit messages, code, docs) are always English regardless of this;
# this only governs what gets spoken on screen.
#
# Set it per project with "language": "es" in .claude/workflow/config.json.
wf_language() {
  local l
  l="$(wf_config '.language')"
  [ -n "$l" ] && printf '%s' "$l" || printf 'en'
}

# The model a stage's Agent should run on.
#
# Only the four stages that spawn an Agent have a model to choose. The rest run
# in the user's session, where the model is the user's to pick — a command
# cannot change the model of the session running it.
#
# Why this exists at all: those four commands used to pass no model, so their
# agent inherited the session's. That made plan.md — the artifact every later
# stage consumes — a product of whatever the session happened to be set to. The
# same ticket analysed on two different days could get two different qualities
# of plan for a reason invisible in the output.
#
# The defaults encode a principle, not a budget: analysis and verification carry
# the judgment the whole cycle rests on, so they get the strongest model. Where
# a smaller model appears elsewhere in this system it is because it is adequate
# for that task, never because it is cheaper.
#
# Override per project with a "models" block in config.json, or per invocation
# with WF_MODEL.
# analyze/review-plan decide what gets built; validate/mr-review catch what the
# implementation got wrong, so they are the last thing to weaken. mr-desc/commit/
# test cover bounded transformation with a checkable result — sonnet is the
# adequate model there, not merely the cheaper one.
WF_MODEL_DEFAULTS="analyze:opus review-plan:opus validate:opus mr-review:opus mr-desc:sonnet commit:sonnet test:sonnet"
WF_VALID_MODELS="opus sonnet haiku fable"

wf_model() {
  local stage="$1" m d
  [ -n "$stage" ] || return 1


  if [ -n "${WF_MODEL:-}" ]; then m="$WF_MODEL"
  else
    m="$(wf_config ".models[\"$stage\"]" 2>/dev/null)"
    if [ -z "$m" ]; then
      for d in $WF_MODEL_DEFAULTS; do
        case "$d" in "$stage:"*) m="${d#*:}"; break ;; esac
      done
    fi
  fi
  # Resolve first, judge after. An empty result is the correct answer for the
  # stages that run in the user's own session (refine, implement, retro), and
  # the WRONG answer for a name that does not exist at all — the two used to be
  # indistinguishable from outside: same empty output, same exit 1.
  #
  # The check is "did anything claim this name", not "is it a stage": `commit`
  # carries a model default without being a pipeline stage, because /wf-commit
  # is a command and not something state.json tracks. Validating against
  # WF_STAGES alone rejected it.
  if [ -z "$m" ]; then
    wf_is_stage "$stage" || { wf_reject_stage "$stage"; return 2; }
    return 1
  fi

  # A typo here would silently route a stage somewhere unintended, so an unknown
  # model falls back to the default rather than being passed through.
  case " $WF_VALID_MODELS " in
    *" $m "*) printf '%s' "$m" ;;
    *) echo "wf-lib: unknown model '$m' for stage '$stage', using opus" >&2
       printf 'opus' ;;
  esac
}

# Whether the plan is solid enough to implement on a smaller model.
#
# The thesis this supports: invest heavily in analysis, and with a strong plan
# the implementation does not need the same model. `wf-implement` runs in the
# user's session, so nothing here can switch anything — the recommendation is
# mechanical, the decision is the user's.
#
# It reads only structured data (complexity.json, state.json). Parsing prose out
# of review-findings.md was the obvious alternative and was rejected: a
# recommendation derived from a regex over markdown would be wrong in ways
# nobody could predict, and this one has to be trustworthy or ignored.
#
# Conservative by construction: anything missing or unreadable means "stay on
# the strong model". The failure mode of advising a downgrade on a plan that was
# never verified is worse than the cost of not advising one.
wf_implement_advice() {
  local d c points sister approved rec reason
  d="$(wf_dir)" || return 1
  c="$d/complexity.json"

  points=""; sister=""
  if [ -f "$c" ] && command -v jq >/dev/null 2>&1; then
    points="$(jq -r '.points // empty' "$c" 2>/dev/null)"
    sister="$(jq -r '.dimensions.sister_feature.value // empty' "$c" 2>/dev/null)"
  fi
  approved="$(wf_state '.approved' 2>/dev/null)"

  rec="opus"
  if [ -z "$points" ]; then
    reason="no complexity estimate — /wf-analyze did not record one"
  elif [ "$approved" != "true" ]; then
    reason="the plan is not approved yet"
  elif [ "$sister" = "none" ]; then
    reason="no sister feature: there is no pattern in the codebase to follow"
  elif [ "$points" -gt 3 ] 2>/dev/null; then
    reason="complexity $points — above the threshold where a plan carries the work"
  else
    rec="sonnet"
    reason="complexity $points, sister feature found, plan approved"
  fi

  printf 'recommended_model=%s\nreason=%s\n' "$rec" "$reason"
  if [ "$rec" = "sonnet" ]; then
    printf '\n📋 %s.\n   → Sonnet is adequate here. Switch with /model sonnet.\n\n' "$reason"
  else
    printf '\n📋 %s.\n   → Stay on the strong model for this one.\n\n' "$reason"
  fi
}

# ---------------------------------------------------------------------------
# Update notice
# ---------------------------------------------------------------------------
#
# This lived in a SessionStart hook first. The hook fired correctly — verified
# with a logging probe — but its stdout never reached the terminal, so the whole
# point was lost: an update notice nobody sees is not a notice. Worse, relying on
# it meant depending on the model to relay what it saw in context, which is the
# prose-as-mechanism pattern this system moves away from.
#
# Here it runs inside `context`, so it lands in a Bash result the user actually
# reads, and costs nothing in projects that never invoke the workflow.
#
# Same discipline as before: never a network call on this path (the fetch is
# spawned in the background at most once a day and only local refs are read),
# never any output unless there is an action to take, and silent on every error.
#
# It compares what is installed with origin/main, which is what /wf-update
# installs, and never with the checkout: that one stays where it was, and
# comparing with it offered the older version right after an update.
wf_version_notice() {
  [ "${WF_VERSION_CHECK:-on}" = "off" ] && return 0
  command -v jq >/dev/null 2>&1 || return 0

  local cfg="$HOME/.claude/workflow/config.json"
  local cache="$HOME/.claude/workflow/.version-check"
  local repo installed commit latest now last tmp new="" msg=""
  # What install.sh installs, as target() of wf-update.sh knows it too.
  local shipped="VERSION install.sh commands agents hooks scripts guides templates"
  [ -f "$cfg" ] || return 0

  repo="$(jq -r '.repo_path // empty' "$cfg" 2>/dev/null)"
  [ -n "$repo" ] && [ -d "$repo/.git" ] || return 0

  now="$(date +%s)"; last=0
  [ -f "$cache" ] && last="$(jq -r '.last_fetch // 0' "$cache" 2>/dev/null)"
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  if [ $(( now - last )) -gt 86400 ]; then
    (
      git -C "$repo" fetch --quiet origin +main:refs/remotes/origin/main 2>/dev/null
      tmp="$(mktemp)" || exit 0
      if jq -cn --argjson last "$now" '{last_fetch:$last}' > "$tmp" 2>/dev/null; then
        mv "$tmp" "$cache" 2>/dev/null || rm -f "$tmp"
      else rm -f "$tmp"; fi
    ) >/dev/null 2>&1 &
  fi

  installed="$(jq -r '.installed_version // empty' "$cfg" 2>/dev/null)"
  commit="$(jq -r '.installed_commit // empty' "$cfg" 2>/dev/null)"
  latest="$(git -C "$repo" show refs/remotes/origin/main:VERSION 2>/dev/null | tr -d '[:space:]')"
  [ -n "$installed" ] && [ -n "$latest" ] || return 0

  # Only commits that touch what install.sh installs: a backlog edit is no update.
  # Nor is a change and its revert, which leave the same files.
  if [ -n "$commit" ]; then
    # shellcheck disable=SC2086 # a list of paths
    new="$(git -C "$repo" rev-list --count "$commit..refs/remotes/origin/main" -- $shipped 2>/dev/null)"
    # shellcheck disable=SC2086
    git -C "$repo" diff --quiet "$commit" refs/remotes/origin/main -- $shipped 2>/dev/null && new=0
  fi
  # The version is named only when it is newer, compared number by number.
  if [ "$latest" != "$installed" ] && [ "$new" != 0 ] &&
     [ "$(printf '%s\n' "$installed" "$latest" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" = "$latest" ]; then
    msg="⬆️  claude-workflow v$latest available (v$installed installed)"
  fi
  # Braces around a name before a non-ASCII character: bash 3.2 reads its bytes as part of the name.
  if [ "${new:-0}" -gt 0 ]; then
    if [ -n "$msg" ]; then msg="${msg}, $new new commit(s) in main"
    else msg="⬆️  claude-workflow: $new new commit(s) in main"; fi
  fi
  [ -z "$msg" ] || msg="$msg
   → /wf-update"

  [ -n "$msg" ] || return 0
  printf '%s\n\n' "$msg"
}

# ---------------------------------------------------------------------------
# Ticket state
# ---------------------------------------------------------------------------

wf_state() {
  local d
  d="$(wf_dir)" || return 1
  [ -f "$d/state.json" ] || return 1
  jq -r "${1:-.} // empty" "$d/state.json" 2>/dev/null
}

# Refuses a write whose ticket comes only from the activeTicket pointer when it
# may be another session's: this worktree is filed under another name
# (.worktrees/<ticket>/<repo>), the ticket records a branch (not this one, or it
# would have been found by it), or the write is the branch itself, which would
# make the pointer's guess a recorded fact. A worktree filed under the pointer's
# own ticket confirms it.
wf_pointer_write_check() {  # <key> <json value>
  local r t dir name rec why
  r="$(wf_ticket_resolve)" || return 0     # no ticket: wf_dir fails on its own
  [ "${r##* }" = pointer ] || return 0
  t="${r%% *}"
  dir="$(dirname "$(wf_repo_root)")"; name="$(basename "$dir")"
  rec="$(jq -r '.branch // empty' "$(wf_tickets_root)/$t/state.json" 2>/dev/null)"
  if [ "$(basename "$(dirname "$dir")")" = ".worktrees" ]; then
    [ "$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')" = "$(printf '%s' "$t" | tr '[:lower:]' '[:upper:]')" ] && return 0
    why="this worktree is filed under $name"
  elif [ -n "$rec" ]; then why="it records branch '$rec', not this checkout's"
  elif [ "$1" = branch ]; then why="that does not say whose branch this is"
  else return 0; fi
  printf "wf-lib: nothing written: %s is only the activeTicket pointer, and %s.\n   Name the ticket: WF_TICKET=<ticket> wf-lib.sh set-state %s '%s'\n" \
    "$t" "$why" "$1" "$2" >&2
  return 1
}

# Writes a key, preserving the rest of the file.
# Usage: wf_set_state approved true   |   wf_set_state branch '"MA-123-fix"'
wf_set_state() {
  local d f tmp key="$1" val="$2" bare
  [ -n "$key" ] || return 1
  # enter-stage guards the front door; without this, any caller can write an
  # arbitrary string straight into .stage through here and bypass it entirely.
  if [ "$key" = "stage" ]; then
    bare="${val%\"}"; bare="${bare#\"}"
    wf_is_stage "$bare" || { wf_reject_stage "$bare"; return 1; }
  fi
  wf_pointer_write_check "$key" "$val" || return 1
  d="$(wf_dir)" || return 1
  f="$d/state.json"
  [ -f "$f" ] || echo '{}' > "$f"
  jq -e . "$f" >/dev/null 2>&1 || return 1   # never overwrite a corrupt state
  tmp="$(mktemp)" || return 1
  if jq --arg k "$key" --argjson v "$val" '.[$k] = $v' "$f" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
    mv "$tmp" "$f"; return 0
  fi
  rm -f "$tmp"; return 1
}

# Records entry into a stage: writes stage and appends to completed, preserving
# branch, notes, iterations, subtasks and approved.
#
# This used to be a prose instruction that only wf-refine and /wf honored (H11),
# with a vocabulary that didn't match the consumers' (H12). Here the vocabulary
# is validated: an invalid stage fails loudly instead of being written and
# silently breaking the counts.
# True if the name is one of the pipeline's stages.
# The repo a ticket's code lives in, declared as "repo" in its state. Empty for
# every ticket that does not say — which is the normal case and means "this one".
wf_ticket_repo() {
  local d
  d="$(wf_dir 2>/dev/null)" || return 1
  [ -f "$d/state.json" ] || return 1
  jq -r '.repo // empty' "$d/state.json" 2>/dev/null
}

# A ticket belongs in the workflow directory of the repo whose code it changes.
# That repo is where its base branch, its checks and its config.json are; filing
# it elsewhere leaves the state in one tree and the code in another, and every
# git-facing answer — branch, diff, base, checks — then describes the wrong repo
# without saying so. This is not multi-repo support: each repo already runs its
# own workflow. It is the guard that keeps a ticket in the right one.
#
# Returns 0 when the ticket is here, declares nothing, or identity cannot be
# established. Returns 1 with an actionable message otherwise.
wf_ticket_repo_check() {
  local want here t abs
  want="$(wf_ticket_repo 2>/dev/null)" || return 0
  [ -n "$want" ] || return 0

  here="$(wf_repo_slug)" || return 0     # no origin: cannot tell, do not accuse
  [ -n "$here" ] || return 0
  [ "$want" = "$here" ] && return 0

  t="$(wf_ticket 2>/dev/null)"
  if abs="$(wf_related_path "$want")"; then
    printf '\xe2\x9a\xa0 ticket %s declares repo %s but this project is %s.\n' "$t" "'$want'" "'$here'" >&2
    printf '   Its code is in %s, so its workflow belongs there too. Move it with:\n     wf-lib.sh relocate %s\n' "$abs" "$t" >&2
    printf '   Until then branch, diff, base and checks resolved here all describe the wrong repo.\n' >&2
  else
    printf '\xe2\x9a\xa0 ticket %s declares repo %s, which is neither this project (%s) nor a\n' "$t" "'$want'" "'$here'" >&2
    printf '   related_project in config.json. Add it there with its path, or fix .repo.\n' >&2
    printf '   The workflow will not drive a repo it has no record of.\n' >&2
  fi
  return 1
}

# Rewrites a JSON file through jq atomically. Never leaves the temp file behind
# and never reports a success it did not achieve — wf_set_state and
# wf_enter_stage already do this inline; this is the same contract for callers
# that need it more than once.
wf_json_update() {
  local f="$1" tmp rc=1
  shift
  [ -f "$f" ] || return 1
  tmp="$(mktemp)" || return 1
  if jq "$@" "$f" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
    mv "$tmp" "$f" && rc=0
  fi
  [ -f "$tmp" ] && rm -f "$tmp"
  return "$rc"
}

# Moves a ticket's workflow directory to the repo its code lives in and points
# the active-ticket pointers at the result. Only the location was wrong, so the
# ticket's own state is carried over untouched.
wf_relocate_ticket() {
  local t src want abs dest here_root there_root fail=0
  t="${1:-}"
  [ -n "$t" ] || t="$(wf_ticket)" || { echo "wf-lib: no ticket given and none active" >&2; return 1; }
  here_root="$(wf_workflow_root)"
  src="$here_root/$t"
  [ -d "$src" ] || { echo "wf-lib: no ticket directory at $src" >&2; return 1; }

  want="$(jq -r '.repo // empty' "$src/state.json" 2>/dev/null)"
  [ -n "$want" ] || { echo "wf-lib: $t declares no .repo — nothing to relocate" >&2; return 1; }
  [ "$want" != "$(wf_repo_slug)" ] || { echo "wf-lib: $t already belongs to this project" >&2; return 1; }

  abs="$(wf_related_path "$want")" || {
    echo "wf-lib: repo '$want' is not a related_project with a path in config.json — add it first" >&2; return 1; }
  [ -d "$abs/.git" ] || [ -f "$abs/.git" ] || { echo "wf-lib: $abs is not a git checkout" >&2; return 1; }

  there_root="$abs/.claude/workflow"
  dest="$there_root/$t"
  [ -e "$dest" ] && { echo "wf-lib: $dest already exists — resolve by hand, refusing to merge" >&2; return 1; }

  mkdir -p "$there_root" || return 1
  mv "$src" "$dest" || return 1

  # The move already happened, so from here a failure cannot be undone by
  # returning early: say exactly what is left half-done instead of reporting a
  # success that did not occur.
  printf 'moved %s -> %s\n' "$src" "$dest"

  # Drop the pointer here only if it named the ticket that just left.
  if [ -f "$here_root/state.json" ] && [ "$(jq -r '.activeTicket // empty' "$here_root/state.json" 2>/dev/null)" = "$t" ]; then
    if ! wf_json_update "$here_root/state.json" 'del(.activeTicket)'; then
      printf 'wf-lib: could not clear activeTicket in %s — it still names %s, which has moved. Fix it by hand.\n' \
        "$here_root/state.json" "$t" >&2
      fail=1
    fi
  fi

  # Adopt it there, preserving whatever else that state file holds.
  [ -f "$there_root/state.json" ] || echo '{}' > "$there_root/state.json"
  if wf_json_update "$there_root/state.json" --arg t "$t" '.activeTicket = $t'; then
    printf 'active ticket in %s is now %s\n' "$abs" "$t"
  else
    printf 'wf-lib: %s moved but %s could not be updated — set activeTicket to %s there by hand.\n' \
      "$t" "$there_root/state.json" "$t" >&2
    fail=1
  fi

  [ "$fail" -eq 0 ] || return 1
  printf 'run the workflow for %s from %s from now on\n' "$t" "$abs"
}

wf_is_stage() {
  case " $WF_STAGES " in *" ${1:-} "*) return 0 ;; *) return 1 ;; esac
}

# Rejects an unknown stage, pointing at the closest real one. Stage names reach
# state.json from several directions and a near-miss (`testing` for `test`) is
# not a harmless typo: it silently routes the stage to "no model", which is
# indistinguishable from a stage that legitimately spawns no Agent, so the Agent
# ends up inheriting the session's model — the exact failure wf_model exists to
# prevent.
wf_reject_stage() {
  local stage="$1" v hint="" norm vnorm
  # Compare with separators stripped so mrreview/mr_review reach mr-review, and
  # allow either side to extend the other so testing reaches test.
  norm="$(printf '%s' "$stage" | tr -d '_ -' | tr '[:upper:]' '[:lower:]')"
  for v in $WF_STAGES; do
    vnorm="$(printf '%s' "$v" | tr -d '_-')"
    case "$norm" in "$vnorm"*|*"$vnorm") hint="  Did you mean '$v'?"; break ;; esac
  done
  echo "wf-lib: invalid stage '$stage' (valid: $WF_STAGES)$hint" >&2
  return 1
}

wf_enter_stage() {
  local stage="$1" d f tmp
  [ -n "$stage" ] || return 1

  wf_is_stage "$stage" || { wf_reject_stage "$stage"; return 1; }
  # Refuse to advance a ticket whose code is not in this repo: every later step
  # of the stage would read the wrong tree.
  wf_ticket_repo_check || return 1

  d="$(wf_dir)" || return 1
  f="$d/state.json"
  [ -f "$f" ] || echo '{}' > "$f"
  jq -e . "$f" >/dev/null 2>&1 || return 1

  tmp="$(mktemp)" || return 1
  if jq --arg s "$stage" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
        .stage = $s
      | .completed = ((.completed // []) + [$s] | unique)
      | .started_at //= $ts
      | .updated_at = $ts
     ' "$f" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
    mv "$tmp" "$f"
    printf '%s' "$stage"
    return 0
  fi
  rm -f "$tmp"; return 1
}

# ---------------------------------------------------------------------------
# Tracker status
# ---------------------------------------------------------------------------
#
# The ticket's status in the tracker has to follow the work: in progress when
# the code starts, in review when the MR opens, onward when it merges. The
# commands said so in prose and it was skipped anyway (PrositeMobile MA-801 and
# MA-803 stayed in To-DO through merge and deploy). A hook cannot do it: hooks
# have no MCP, and putting a tracker token in a script is worse than the gap.
# So the reminder comes out of the very command that marks the moment —
# enter-stage, and the deploy/merge steps — and stays until it is recorded.
#
# Events: start, review, merged, deployed. Their statuses come from
# "tracker": {"transitions": {"start": "In Progress", ...}} in config.json.
WF_TRACKER_EVENTS="start review merged deployed"

wf_tracker_status() {
  wf_config ".tracker.transitions[\"${1:-}\"]"
}

# Prints what to move and how to record it, once per ticket and event. Silent
# for an event already recorded, a ticket with no tracker key (QUICK-…), or a
# project that set "tracker": {"kind": "none"}.
wf_tracker_notice() {
  local ev="${1:-}" t st done
  case " $WF_TRACKER_EVENTS " in *" $ev "*) ;; *) echo "wf-lib: unknown tracker event '$ev' (valid: $WF_TRACKER_EVENTS)" >&2; return 1 ;; esac
  t="$(wf_ticket)" || return 0
  case "$t" in QUICK-*) return 0 ;; esac
  done="$(wf_state ".tracker[\"$ev\"]" 2>/dev/null)"
  [ -n "$done" ] && return 0
  # A workspace slice is tracked in its feature's plan, not in a tracker: its
  # ticket (001-fe) is no tracker key, and the plan's Delivery tracking is what
  # the other slices and the end-to-end check read.
  if wf_slice_number "$t" >/dev/null; then
    local d n row
    d="$(wf_spec_dir "$t" 2>/dev/null)" || return 0
    n="$(wf_slice_index "$t")"; row="${n:+slice $n}"
    case "$ev" in
      start)    st="in progress" ;;
      review)   st="in review — with the MR link" ;;
      merged)   st="merged" ;;
      *)        return 0 ;;
    esac
    printf '\xf0\x9f\x93\x8c Set %s to "%s" in %s/plan.md → Delivery tracking (workspace repo: commit it there), then record it:\n   wf-lib.sh tracker-done %s\n' \
      "${row:-the $t row}" "$st" "$d" "$ev"
    return 0
  fi
  [ "$(wf_config '.tracker.kind')" = "none" ] && return 0
  st="$(wf_tracker_status "$ev")"
  if [ -n "$st" ]; then
    printf '\xf0\x9f\x93\x8c Move %s to "%s" in the tracker now (tracker.transitions.%s), then record it:\n   wf-lib.sh tracker-done %s\n' "$t" "$st" "$ev" "$ev"
  else
    printf '\xf0\x9f\x93\x8c Move %s to its "%s" status in the tracker now, then record it: wf-lib.sh tracker-done %s\n   Name the status once in config.json: "tracker": {"transitions": {"%s": "<status>"}}\n' "$t" "$ev" "$ev" "$ev"
  fi
}

# Records that the ticket was moved for an event, so the notice stops.
wf_tracker_done() {
  local ev="${1:-}" d f st ts
  case " $WF_TRACKER_EVENTS " in *" $ev "*) ;; *) echo "wf-lib: unknown tracker event '$ev' (valid: $WF_TRACKER_EVENTS)" >&2; return 1 ;; esac
  d="$(wf_dir)" || return 1
  f="$d/state.json"
  [ -f "$f" ] || echo '{}' > "$f"
  st="$(wf_tracker_status "$ev")"
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  wf_json_update "$f" --arg e "$ev" --arg ts "$ts" --arg st "$st" \
    '.tracker = ((.tracker // {}) + {($e): $ts}) | if $st != "" then .tracker_status = $st else . end'
}

# ---------------------------------------------------------------------------
# CLI: lets it be used without sourcing — `wf-lib.sh ticket`, `wf-lib.sh base`, etc.
# ---------------------------------------------------------------------------
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  # Locate the project config once for this process (the hot paths skip it:
  # they read without the choice).
  case "${1:-}" in
    ''|config-main|project-files|project-root|version-notice|resolve-path|branch-name|\
    ticket|ticket-source|ticket-of-branch|tickets-root|main-root|\
    remote-of|install-running) ;;   # hooks call these on every tool use; the last two read no config
    context) _wf_project_sources 2>/dev/null || true ;;   # the choice waits for the ticket
    *) wf_config_prime ;;
  esac
  case "${1:-}" in
    ticket)      wf_ticket ;;
    ticket-source) wf_ticket_source ;;
    ticket-of-branch) wf_ticket_of_branch "${2:-}" ;;
    tickets-root) wf_tickets_root ;;
    main-root)   wf_main_root ;;
    resolve-path) shift; wf_resolve_path "${1:-}" ;;
    backlog-files) wf_backlog_files ;;
    registry-repos) shift; wf_registry_repos "${1:-}" ;;
    worktree)
      t="${2:-}"; [ -n "$t" ] || t="$(wf_ticket)" || exit 1
      wt="$(wf_worktree "$t")" || exit 1
      printf '%s' "$wt"; _wf_setup_notice "$t" "$wt" ;;
    worktree-new) shift; wf_worktree_new "$@" ;;
    branch-name) shift; wf_branch_name "$@" ;;
    checkout-busy) wf_checkout_busy "${2:-}" ;;
    scope-check) shift; wf_scope_check "$@" ;;
    dir)         wf_dir ;;
    base)        wf_base ;;
    base-start)  wf_base_start ;;
    base-refs)   wf_base_refs ;;
    remote-of)   _wf_remote "${2:-}" ;;
    install-running) _wf_install_running "${2:-.}" ;;
    language)    wf_language ;;
    model)       wf_model "$2" ;;
    implement-advice) wf_implement_advice ;;
    config)      wf_config "${2:-.}" ;;
    config-main) _WF_CFG_BOOT=1; wf_config "${2:-.}" ;;
    project-root) wf_project_root ;;
    project-check) wf_project_check ;;
    project-files) wf_project_files ;;
    commits)     wf_commits "${2:-}" ;;
    related-check) wf_related_projects_check ;;
    repo-check)  wf_ticket_repo_check ;;
    relocate)    wf_relocate_ticket "${2:-}" ;;
    state)       wf_state "${2:-.}" ;;
    set-state)   wf_set_state "$2" "$3" ;;
    enter-stage)
      wf_enter_stage "$2" || exit 1
      # The code starts here: the tracker should say so. On stderr, so the
      # stage name stays the only thing on stdout.
      case "$2" in quick|implement) wf_tracker_notice start >&2 ;; esac
      # A slice that builds on another slice's contract should start once that
      # one is merged. Warns, never blocks: the plan's table may simply be stale.
      pending=""
      [ "$2" = "implement" ] && { pending="$(wf_slice_deps)" || true; }
      if [ -n "$pending" ]; then
        printf '\xe2\x9a\xa0 %s depends on slices the plan does not record as merged:\n%s\n   Check Delivery tracking before building on their contracts.\n' \
          "$(wf_ticket)" "$(printf '%s' "$pending" | sed 's/^/   - /')" >&2
      fi
      ;;
    workspace)   wf_workspace_root ;;
    workspace-check) wf_workspace_check ;;
    spec-dir)    wf_spec_dir "${2:-}" ;;
    slice)       wf_slice "${2:-}" ;;
    slice-deps)  wf_slice_deps "${2:-}" ;;
    tracker-notice) wf_tracker_notice "${2:-}" ;;
    tracker-done)   wf_tracker_done "${2:-}" ;;
    version-notice) wf_version_notice ;;
    context)
      # Printed before the ticket lookup on purpose: a stale install is worth
      # knowing about even in a project with no active ticket, where the lookup
      # below exits 1.
      wf_version_notice
      # `context <ticket>` names the ticket explicitly; it wins over the branch.
      [ -n "${2:-}" ] && export WF_TICKET="$2" && wf_config_prime
      # Everything a command needs at startup, in one call.
      r="$(wf_ticket_resolve)" || {
        echo "❌ No ticket: branch '$(git branch --show-current 2>/dev/null)' names none and no ticket records it. Ask the user which ticket, then run: wf-lib.sh context <TICKET>" >&2
        exit 1; }
      t="${r%% *}"; src="${r##* }"
      export WF_TICKET="$t"
      wf_config_prime   # the copy in use is per ticket: keep the reads below cached
      st="$(wf_state '.stage')"
      cur="$(git branch --show-current 2>/dev/null)"
      printf 'ticket=%s\nticket_source=%s\ndir=%s\nbase=%s\nstage=%s\nbranch=%s\nworktree=%s\nlang=%s\nmodel=%s\n' \
        "$t" "$src" "$(wf_dir)" "$(wf_base)" "$st" "$cur" "$(wf_repo_root)" "$(wf_language)" "$(wf_model "$st" 2>/dev/null)"
      # The pointer is a memory, not a fact about this checkout: say so, so the
      # ticket is confirmed instead of assumed.
      if [ "$src" = "pointer" ]; then
        printf '\xe2\x9a\xa0 ticket %s comes from the activeTicket pointer: branch %s names no ticket and no ticket records it.\n   Confirm with the user that the work is for %s before writing anything.\n' \
          "$t" "'$cur'" "$t" >&2
      fi
      # A ticket recorded on another branch: this checkout is not where its code is.
      tb="$(wf_state '.branch' 2>/dev/null)"
      if [ -n "$tb" ] && [ -n "$cur" ] && [ "$tb" != "$cur" ]; then
        wt="$(wf_worktree "$t" 2>/dev/null)"
        printf '\xe2\x9a\xa0 ticket %s records branch %s, but this checkout is on %s.%s\n' \
          "$t" "'$tb'" "'$cur'" "${wt:+ Its worktree is $wt — run the workflow from there.}" >&2
      fi
      wf_ticket_repo_check || true
      wf_is_stage "$st" || printf '\xe2\x9a\xa0 stage %s is not a pipeline stage, so no model can be resolved for it and any Agent would inherit the session model. Fix it with: WF_TICKET=%s wf-lib.sh set-state stage %s\n' \
        "'$st'" "$t" "'<one of: $WF_STAGES>'" >&2
      # A broken related_projects path has to surface at startup, not three
      # stages later when a cross-repo claim is already in a document.
      wf_related_projects_check || true
      wf_workspace_check || true
      wf_project_check || true
      # A workspace slice: say where its spec is, and whether it is merged.
      if wf_slice_number "$t" >/dev/null; then
        if sd="$(wf_spec_dir "$t")"; then
          printf 'slice=%s\nspec_dir=%s\n' "$(wf_slice_index "$t")" "$sd"
          if mb="$(wf_spec_merged "$t")"; then :; else
            printf '\xe2\x9a\xa0 the spec of %s is not on %s of the workspace yet. Merge it before building the slice, so every repo builds from the same spec.\n' "$t" "$mb" >&2
          fi
        fi
      fi
      ;;
    *)
      echo "usage: wf-lib.sh {ticket|ticket-source|ticket-of-branch <branch>|tickets-root|main-root|resolve-path <p>|backlog-files|registry-repos [workspace]|worktree [ticket]|worktree-new <ticket> [branch] [--install]|branch-name <ticket> <description> [type]|checkout-busy <ticket>|scope-check <files>|dir|base|base-start|base-refs|remote-of [branch]|install-running [worktree]|language|model <stage>|implement-advice|config <path>|config-main <path>|project-root|project-check|project-files|commits [ticket]|related-check|workspace|workspace-check|spec-dir [ticket]|slice [ticket]|slice-deps [ticket]|repo-check|relocate [ticket]|state <path>|set-state <k> <v>|enter-stage <s>|tracker-notice <event>|tracker-done <event>|context [ticket]}" >&2
      exit 1 ;;
  esac
fi
