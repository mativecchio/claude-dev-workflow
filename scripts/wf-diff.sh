#!/bin/bash
#
# wf-diff — the feature's diff, computed correctly, in one place.
#
# Replaces the paragraph repeated across wf-validate, wf-mr-review and
# wf-mr-desc explaining why not to use `base..HEAD`. The reason is real:
# if someone advances the base with a pull --ff-only after the branch was
# created, the naive diff shows other people's changes as if they were the
# feature's. The correct rule is to diff against merge-base(HEAD, base).
#
# merge-base alone is not enough, and this is the part that kept biting:
# it must be taken against the *tightest* base ref available. A local base
# branch that has fallen behind origin yields a fork point EARLIER than the
# real one, and every commit that entered the branch from origin between the
# two shows up as if the feature had written it. Measured on a real branch
# with a local base 12 commits behind: 31 files / 1165 lines / 20 commits
# against the local ref, versus 4 files / 685 lines / 8 commits against
# origin's — two unrelated tickets swept in. So: compute the merge-base
# against both `<base>` and `<remote>/<base>` (the remote git itself would use
# for the base, usually origin), and keep whichever is a descendant of the other.
#
# Usage:
#   wf-diff.sh              full diff
#   wf-diff.sh --stat       summary
#   wf-diff.sh --files      paths only (feeds scope drift)
#   wf-diff.sh --log        the branch's commits
#   wf-diff.sh --base       prints the base ref used, the merge-base and the range
#   wf-diff.sh --weight     production, test and docs weight (brainstorm §6). Like --size
#                           and --quick, it weighs the whole change: commits,
#                           uncommitted edits and untracked files (with --branch,
#                           that branch's commits only).
#   wf-diff.sh --size       the weight against the MR size limit: production lines
#                           and files vs `mr_size` in config.json (400 lines, 10
#                           files by default). Exit 3 when over, 0 otherwise.
#
# Optional: --branch <branch> to diff another branch instead of HEAD.
# Optional: --fetch  refresh <remote>/<base> before resolving. Only updates the
#           remote-tracking ref — it never touches the working tree or a local
#           branch, so it is safe to run while someone is working in the repo.
# Optional: --committed  weigh the commits only: what an MR will hold, without
#           what is still in the working tree.

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
[ -f "$DIR/wf-lib.sh" ] && . "$DIR/wf-lib.sh" && wf_config_prime

MODE="${1:---full}"
REF="HEAD"; DO_FETCH=0; COMMITTED=0; prev=""
for a in "$@"; do
  [ "$a" = "--fetch" ] && DO_FETCH=1
  [ "$a" = "--committed" ] && COMMITTED=1
  [ "$prev" = "--branch" ] && [ -n "$a" ] && REF="$a"
  prev="$a"
done

git rev-parse --git-dir >/dev/null 2>&1 || { echo "wf-diff: not a git repo" >&2; exit 1; }

BASE="$(wf_base 2>/dev/null)"
[ -n "$BASE" ] || BASE="main"
FETCH=""; [ "$DO_FETCH" -eq 1 ] && FETCH=fetch
# A base_branch such as upstream/main names its remote: no other copy is used.
if NAMED="$(_wf_base_named_remote "$BASE")"; then REMOTE="$NAMED"; BASE="${BASE#"$NAMED"/}"
else REMOTE="$(_wf_base_remote "$BASE" "$FETCH")"; fi
[ -n "$REMOTE" ] || REMOTE="origin"

HAS_REMOTE=0
git show-ref --verify --quiet "refs/remotes/$REMOTE/$BASE" 2>/dev/null && HAS_REMOTE=1

if [ "$DO_FETCH" -eq 1 ]; then
  # Explicit refspec on purpose: this updates refs/remotes/<remote>/<base> and
  # nothing else. No local branch moves, no merge, no working-tree change.
  if git fetch --quiet "$REMOTE" "+refs/heads/$BASE:refs/remotes/$REMOTE/$BASE" 2>/dev/null; then
    HAS_REMOTE=1
  elif [ "$HAS_REMOTE" -eq 1 ]; then
    # Keep the ref we already have: falling back to the local base here would
    # reintroduce the very fork-point bug --fetch exists to avoid. But the
    # refresh was asked for and did not happen, so the base may be behind.
    printf 'wf-diff: git fetch failed (offline or no access) — using the %s ref already on disk, which may be stale.\n' "$REMOTE/$BASE" >&2
  else
    printf 'wf-diff: git fetch failed and there is no %s ref — falling back to the local %s branch, which may give a fork point that is too early.\n' "$REMOTE/$BASE" "$BASE" >&2
  fi
fi

MB_LOCAL=""
[ -n "$NAMED" ] && [ "$HAS_REMOTE" -eq 1 ] || MB_LOCAL="$(git merge-base "$REF" "$BASE" 2>/dev/null)"
MB_REMOTE=""
[ "$HAS_REMOTE" -eq 1 ] && MB_REMOTE="$(git merge-base "$REF" "$REMOTE/$BASE" 2>/dev/null)"

# Keep the later fork point. A stale local base gives an ancestor of the real
# one, which is precisely how other tickets' merged commits leak into the diff.
BASE_REF="$BASE"
if [ -n "$MB_LOCAL" ] && [ -n "$MB_REMOTE" ] && [ "$MB_LOCAL" != "$MB_REMOTE" ]; then
  if git merge-base --is-ancestor "$MB_LOCAL" "$MB_REMOTE" 2>/dev/null; then
    MB="$MB_REMOTE"; BASE_REF="$REMOTE/$BASE"
    printf 'wf-diff: local %s is behind %s — using %s as the base (local would add %s unrelated commit(s) to this diff)\n' \
      "$BASE" "$REMOTE/$BASE" "$REMOTE/$BASE" "$(git rev-list --count "$MB_LOCAL..$MB_REMOTE" 2>/dev/null)" >&2
  else
    MB="$MB_LOCAL"
  fi
elif [ -n "$MB_REMOTE" ] && [ -z "$MB_LOCAL" ]; then
  MB="$MB_REMOTE"; BASE_REF="$REMOTE/$BASE"
else
  MB="$MB_LOCAL"
fi

if [ "$HAS_REMOTE" -eq 0 ] && [ "$DO_FETCH" -eq 0 ]; then
  printf 'wf-diff: no %s ref — the base is the local branch only. Run with --fetch if this repo has a remote.\n' "$REMOTE/$BASE" >&2
fi

# No merge-base (nonexistent base) or no commits of our own: the work is in the
# working tree. That case was described in prose in wf-validate and resolved at
# the model's discretion.
if [ -z "$MB" ] || [ "$MB" = "$(git rev-parse "$REF" 2>/dev/null)" ]; then
  RANGE=""
else
  RANGE="$MB..$REF"
fi

run_diff() {
  if [ -n "$RANGE" ]; then git diff "$@" "$RANGE"; else git diff "$@" HEAD; fi
}

# The numbers behind the weight: the branch's commits plus whatever is still in
# the working tree, since the size is asked for while the change is being written.
# Untracked files only show in a diff once the index knows them, so they are added
# (-N: path only, no content) to a throwaway copy of the index, never the user's.
# The workflow's own files are not part of the change.
# Prints added, deleted and the real path, one file per line: without -z git quotes
# a name with an accent and writes a rename as `a/{old => new}`, and no pattern
# matches either. With -z a rename has an empty path, then the old and new names.
numstat() (
  set -o pipefail
  git diff -z --ignore-all-space --find-renames --numstat "$1" -- \
    ':/' ':(top,exclude,glob)**/.claude/workflow/**' |
    while IFS=$'\t' read -r -d '' add del path; do
      [ -n "$path" ] || { IFS= read -r -d '' path; IFS= read -r -d '' path; }
      printf '%s\t%s\t%s\n' "$add" "$del" "${path//$'\n'/ }"
    done
)

weight_stats() {
  local tmp idx f
  if [ "$REF" != "HEAD" ] || [ "$COMMITTED" -eq 1 ]; then
    numstat "${RANGE:-$REF..$REF}"
    return
  fi
  tmp="$(mktemp -d)" || return 1
  idx="$(git rev-parse --git-path index)"
  [ -f "$idx" ] && cp "$idx" "$tmp/index"
  (
    cd "$(git rev-parse --show-toplevel)" || exit 1
    export GIT_INDEX_FILE="$tmp/index"
    git ls-files -z --others --exclude-standard -- . ':(exclude,glob)**/.claude/**' |
      while IFS= read -r -d '' f; do
        case "$f" in */) continue ;; esac      # another repository inside this one
        # git diff dies on a file it cannot read, and the weight would be 0.
        if [ -r "$f" ] || [ -L "$f" ]; then printf '%s\0' "$f"
        else printf 'wf-diff: cannot read %s — not weighed.\n' "$f" >&2; fi
      done > "$tmp/untracked"
    [ -s "$tmp/untracked" ] && GIT_LITERAL_PATHSPECS=1 \
      git add -N --pathspec-from-file="$tmp/untracked" --pathspec-file-nul 2>/dev/null
    numstat "${MB:-HEAD}" > "$tmp/stats"
  ) && cat "$tmp/stats" || {
    echo "wf-diff: the working tree could not be read — weighing the commits only." >&2
    numstat "${RANGE:-HEAD..HEAD}"
  }
  rm -rf "$tmp"
}

case "$MODE" in
  --full)  run_diff ;;
  --stat)  run_diff --stat ;;
  --files) run_diff --name-only ;;
  --log)
    if [ -n "$RANGE" ]; then git log --oneline "$RANGE"; else echo "(no commits on top of $BASE)"; fi ;;
  --base)
    printf 'base=%s\nbase_ref=%s\nmerge_base=%s\nrange=%s\n' "$BASE" "$BASE_REF" "${MB:-none}" "${RANGE:-working-tree}" ;;
  --weight|--size|--quick)
    # Review weight, not raw lines: renames and whitespace don't count, and
    # tests are counted separately so good coverage isn't penalized. Fixtures
    # and stories go with the tests; translations and generated files are left
    # out, since nobody reviews them line by line. Documentation is counted
    # apart too: `weight_docs` in the config replaces which files are docs, for
    # a project whose .md files are the product ([] when nothing is docs).
    EXCL="$(wf_config '.weight_exclude[]?' 2>/dev/null)"
    [ -n "$EXCL" ] || EXCL=$'*.lock\npackage-lock.json\nyarn.lock\npnpm-lock.yaml\n*.snap\ndist/*\nbuild/*\n*.generated.*\n*/locales/*\n*/locale/*\n*.po\n*.mo'
    DOCS="$(wf_config '.weight_docs[]?' 2>/dev/null)"
    [ -n "$DOCS" ] || [ "$(wf_config '.weight_docs | type' 2>/dev/null)" = "array" ] ||
      DOCS=$'*.md\ndocs/*.mdx\ndocs/*.rst\ndocs/*.adoc\ndocs/*.txt\ndocs/*.svg\ndocs/*.puml\ndocs/*.mmd\ndocs/*.drawio'
    STATS="$(weight_stats)"
    prod=0; tests=0; docs=0; prod_files=0
    while IFS=$'\t' read -r add del path; do
      [ -n "$path" ] || continue
      skip=0
      while IFS= read -r pat; do
        [ -n "$pat" ] || continue
        # shellcheck disable=SC2254
        case "$path" in $pat) skip=1; break ;; esac
      done <<< "$EXCL"
      [ "$skip" -eq 1 ] && continue
      [ "$add" = "-" ] && continue          # binary
      while IFS= read -r pat; do
        [ -n "$pat" ] || continue
        # shellcheck disable=SC2254
        case "$path" in $pat) skip=1; break ;; esac
      done <<< "$DOCS"
      [ "$skip" -eq 1 ] && { docs=$((docs + add + del)); continue; }
      # A .md is a test for a whole folder name, never for a word in its path:
      # commands/wf-test.md and specs/001-login/spec.md can be the product. A
      # project with test data under another name lists it in `weight_exclude`,
      # repeating the defaults it still wants: the key replaces them.
      kind="$path"
      case "/$path" in
        */test/*.md|*/tests/*.md|*/__tests__/*.md|*/spec/*.md|*/testdata/*.md|*/test-data/*.md|*/test_data/*.md|\
        */fixtures/*.md|*/__fixtures__/*.md|*/test-fixtures/*.md) kind=test ;;
        *.md) kind=product ;;
      esac
      case "$kind" in
        *test*|*spec*|*__tests__*|*fixtures*|*.stories.*) tests=$((tests + add + del)) ;;
        *) prod=$((prod + add + del)); prod_files=$((prod_files + 1)) ;;
      esac
    done <<< "$STATS"
    if [ "$MODE" = "--weight" ]; then
      printf 'weight_prod=%s\nweight_tests=%s\nweight_docs=%s\n' "$prod" "$tests" "$docs"
      exit 0
    fi
    if [ "$MODE" = "--quick" ]; then
      # What still fits the quick track (/wf-quick): a fix small enough that a
      # short quick.md documents it fully. Over it, the change escalates to the
      # full flow instead of growing undocumented decisions.
      max_lines="$(wf_config '.quick.max_prod_lines // empty' 2>/dev/null)"; max_lines="${max_lines:-100}"
      max_files="$(wf_config '.quick.max_prod_files // empty' 2>/dev/null)"; max_files="${max_files:-3}"
    else
      # The size a reviewer can hold in their head. Over it, the user is asked
      # whether to split the MR; it is a warning, never a stop (/wf-deploy).
      max_lines="$(wf_config '.mr_size.max_prod_lines // empty' 2>/dev/null)"; max_lines="${max_lines:-400}"
      max_files="$(wf_config '.mr_size.max_prod_files // empty' 2>/dev/null)"; max_files="${max_files:-10}"
    fi
    over=false
    { [ "$prod" -gt "$max_lines" ] || [ "$prod_files" -gt "$max_files" ]; } && over=true
    printf 'weight_prod=%s\nfiles_prod=%s\nweight_tests=%s\nweight_docs=%s\nmax_prod_lines=%s\nmax_prod_files=%s\nover=%s\n' \
      "$prod" "$prod_files" "$tests" "$docs" "$max_lines" "$max_files" "$over"
    [ "$over" = "true" ] && exit 3
    exit 0 ;;
  *)
    echo "usage: wf-diff.sh [--full|--stat|--files|--log|--base|--weight|--size|--quick] [--branch <branch>] [--fetch] [--committed]" >&2
    exit 1 ;;
esac
