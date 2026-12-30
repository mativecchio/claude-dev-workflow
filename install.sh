#!/bin/bash

# claude-workflow — install script
# Copies commands and agents into ~/.claude/ for global use

set -e

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
CLAUDE_DIR="$HOME/.claude"
COMMANDS_DIR="$CLAUDE_DIR/commands"
AGENTS_DIR="$CLAUDE_DIR/agents"
WORKFLOW_DIR="$CLAUDE_DIR/workflow"
HOOKS_DIR="$CLAUDE_DIR/hooks"
SCRIPTS_DIR="$CLAUDE_DIR/scripts"
SETTINGS="$CLAUDE_DIR/settings.json"
CLAUDE_MD="$CLAUDE_DIR/CLAUDE.md"
VERSION="$(cat "$REPO_DIR/VERSION" 2>/dev/null | tr -d '[:space:]')"
[ -n "$VERSION" ] || VERSION="0.0.0"

CHECK=0
FORCE="${WF_INSTALL_FORCE:-0}"
for arg in "$@"; do
  case "$arg" in
    --check) CHECK=1 ;;
    --force) FORCE=1 ;;
  esac
done

# Only treat REPO_DIR as a git checkout when it is the top of one: a copy of
# the repo unpacked inside some other repository must not inherit its branch.
IN_GIT=0
if command -v git >/dev/null 2>&1; then
  TOP="$(git -C "$REPO_DIR" rev-parse --show-toplevel 2>/dev/null || true)"
  [ -n "$TOP" ] && [ "$TOP" -ef "$REPO_DIR" ] && IN_GIT=1
fi

# The checkout `repo_path` must name. From a linked worktree
# (.worktrees/<ticket>/claude-workflow) that is the main checkout, found the way
# ws_main_of (wf-session.sh) and wf_main_root (wf-lib.sh) find it: the common
# git dir without /.git. A worktree is removed when its ticket ends, and
# /wf-retro and /wf-improve would be left editing a folder that is gone.
MAIN_DIR="$REPO_DIR"
if [ "$IN_GIT" = 1 ]; then
  GIT_DIR_ABS="$(git -C "$REPO_DIR" rev-parse --path-format=absolute --git-dir 2>/dev/null || true)"
  GIT_COMMON="$(git -C "$REPO_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  if [ -n "$GIT_COMMON" ] && [ "$GIT_DIR_ABS" != "$GIT_COMMON" ]; then
    case "$GIT_COMMON" in
      */.git) MAIN_DIR="${GIT_COMMON%/.git}" ;;
      # A separate git dir does not name its checkout; wf-update.sh knows it.
      *) MAIN_DIR="${WF_REPO_PATH:-$REPO_DIR}" ;;
    esac
  fi
fi

# --- --check mode: report divergences without writing anything -------------
# The repo is the source of truth. /wf-retro and /wf-improve edit the repo and
# reinstall; this mode verifies that discipline hasn't been broken.
if [ "$CHECK" = 1 ]; then
  echo "🔍 Comparing repo vs installed..."
  DIVERGENCES=0

  for f in "$REPO_DIR/commands/"*.md; do
    b="$(basename "$f")"
    if [ ! -f "$COMMANDS_DIR/$b" ]; then
      echo "  ✗ missing from install: $b"
      DIVERGENCES=$((DIVERGENCES + 1))
    elif ! diff -q "$f" "$COMMANDS_DIR/$b" >/dev/null 2>&1; then
      echo "  ✗ differs: $b"
      DIVERGENCES=$((DIVERGENCES + 1))
    fi
  done

  # Installed wf-* commands with no origin in the repo: the failure mode that
  # left wf-commit and wf-deploy orphaned.
  for f in "$COMMANDS_DIR/"wf-*.md; do
    [ -e "$f" ] || continue
    b="$(basename "$f")"
    if [ ! -f "$REPO_DIR/commands/$b" ]; then
      echo "  ✗ orphan (installed with no origin in the repo): $b"
      DIVERGENCES=$((DIVERGENCES + 1))
    fi
  done

  while IFS= read -r f; do
    b="$(basename "$f")"
    if [ ! -f "$AGENTS_DIR/$b" ] || ! diff -q "$f" "$AGENTS_DIR/$b" >/dev/null 2>&1; then
      echo "  ✗ agent differs or is missing: $b"
      DIVERGENCES=$((DIVERGENCES + 1))
    fi
  done < <(find "$REPO_DIR/agents" -name "*.md")

  for h in "$REPO_DIR/hooks/"*.sh; do
    [ -e "$h" ] || continue
    b="$(basename "$h")"
    if [ ! -f "$HOOKS_DIR/$b" ] || ! diff -q "$h" "$HOOKS_DIR/$b" >/dev/null 2>&1; then
      echo "  ✗ hook differs or is missing: $b"
      DIVERGENCES=$((DIVERGENCES + 1))
    fi
  done

  for s in "$REPO_DIR/scripts/"*.sh "$REPO_DIR/scripts/"*.py; do
    [ -e "$s" ] || continue
    b="$(basename "$s")"
    if [ ! -f "$SCRIPTS_DIR/$b" ] || ! diff -q "$s" "$SCRIPTS_DIR/$b" >/dev/null 2>&1; then
      echo "  ✗ script differs or is missing: $b"
      DIVERGENCES=$((DIVERGENCES + 1))
    fi
  done

  for g in "$REPO_DIR/guides/"*.md; do
    [ -e "$g" ] || continue
    b="$(basename "$g")"
    if [ ! -f "$WORKFLOW_DIR/guides/$b" ] || ! diff -q "$g" "$WORKFLOW_DIR/guides/$b" >/dev/null 2>&1; then
      echo "  ✗ guide differs or is missing: $b"
      DIVERGENCES=$((DIVERGENCES + 1))
    fi
  done

  for t in "$REPO_DIR/templates/"*; do
    [ -e "$t" ] || continue
    b="$(basename "$t")"
    if [ ! -f "$WORKFLOW_DIR/templates/$b" ] || ! diff -q "$t" "$WORKFLOW_DIR/templates/$b" >/dev/null 2>&1; then
      echo "  ✗ template differs or is missing: $b"
      DIVERGENCES=$((DIVERGENCES + 1))
    fi
  done

  # Version state. The file comparison above answers "is what I edited
  # installed?"; this answers "is what I have the newest there is?" — a repo
  # that was never pulled looks perfectly in sync to every check above.
  V_REPO="$(cat "$REPO_DIR/VERSION" 2>/dev/null | tr -d '[:space:]')"
  echo ""
  # Without jq the installed version is unknowable. Reporting a divergence here
  # would be a false alarm, and letting the substitution fail under `set -e`
  # aborts the whole check with no message and exit 127 — the worst outcome,
  # since a machine missing jq is exactly the one that needs a clear diagnosis.
  if command -v jq >/dev/null 2>&1; then
    V_INST="$(jq -r '.installed_version // "unknown"' "$WORKFLOW_DIR/config.json" 2>/dev/null || echo unknown)"
    echo "🏷  version: repo $V_REPO / installed $V_INST"
    if [ -n "$V_REPO" ] && [ "$V_REPO" != "$V_INST" ]; then
      echo "  ✗ installed version does not match the repo"
      DIVERGENCES=$((DIVERGENCES + 1))
    fi
  else
    echo "🏷  version: repo $V_REPO / installed unknown"
    echo "  ⚠ jq is not installed — cannot read the installed version,"
    echo "    and the hooks exit without recording anything. brew install jq"
  fi

  if [ -d "$REPO_DIR/.git" ] && command -v git >/dev/null 2>&1; then
    git -C "$REPO_DIR" fetch --quiet origin 2>/dev/null || true
    BEHIND="$(git -C "$REPO_DIR" rev-list --count HEAD..@{u} 2>/dev/null || echo 0)"
    AHEAD="$(git -C "$REPO_DIR" rev-list --count @{u}..HEAD 2>/dev/null || echo 0)"
    case "$BEHIND" in ''|*[!0-9]*) BEHIND=0 ;; esac
    case "$AHEAD"  in ''|*[!0-9]*) AHEAD=0 ;; esac
    if [ "$BEHIND" -gt 0 ]; then
      echo "  ⬆️  $BEHIND commit(s) behind origin — git pull && ./install.sh"
    fi
    [ "$AHEAD" -gt 0 ] && echo "  ⬇️  $AHEAD local commit(s) not pushed"
    [ "$BEHIND" -eq 0 ] && [ "$AHEAD" -eq 0 ] && echo "  ✓ in sync with origin"
  fi

  if [ "$DIVERGENCES" -eq 0 ]; then
    echo ""
    echo "✅ No divergences — the repo and the installed copy match"
    exit 0
  fi
  echo ""
  echo "⚠️  $DIVERGENCES divergence(s). Run install.sh to sync,"
  echo "    or port back to the repo whatever was edited in $CLAUDE_DIR."
  exit 1
fi

# --- Installing from anything but main -------------------------------------
# An install mirrors the checkout: the CLAUDE.md block is regenerated from it,
# and commands and scripts that only main has are simply not copied. From a work
# branch, or a main that is behind or ahead of origin, that silently drops or
# adds what the checkout differs in. Compares against the local origin/main ref
# without fetching: wf-lib.sh refreshes it in the background once a day, and
# --check fetches when asked.
if [ "$IN_GIT" = 1 ] && [ "$FORCE" != 1 ]; then
  OFF_MAIN=""
  off_main() { OFF_MAIN="${OFF_MAIN:+$OFF_MAIN; }$1"; }
  BRANCH="$(git -C "$REPO_DIR" symbolic-ref --quiet --short HEAD 2>/dev/null || echo "a detached HEAD")"
  [ "$BRANCH" != "main" ] && off_main "the checkout is on $BRANCH, not main"
  if git -C "$REPO_DIR" rev-parse --verify --quiet refs/remotes/origin/main >/dev/null 2>&1; then
    COUNTS="$(git -C "$REPO_DIR" rev-list --left-right --count refs/remotes/origin/main...HEAD 2>/dev/null || echo "0 0")"
    BEHIND="${COUNTS%%[[:space:]]*}"; AHEAD="${COUNTS##*[[:space:]]}"
    case "$BEHIND" in ''|*[!0-9]*) BEHIND=0 ;; esac
    case "$AHEAD"  in ''|*[!0-9]*) AHEAD=0 ;; esac
    [ "$AHEAD" -gt 0 ]  && off_main "HEAD has $AHEAD commit(s) that are not in origin/main"
    [ "$BEHIND" -gt 0 ] && off_main "HEAD is $BEHIND commit(s) behind origin/main (git pull first)"
  fi
  if [ -n "$OFF_MAIN" ]; then
    {
      echo "⚠️  Not installing from main: $OFF_MAIN."
      echo "    Installing from here regenerates the CLAUDE.md block from this checkout,"
      echo "    dropping what only main has, and leaves out commands and scripts that"
      echo "    exist only on main."
      if [ "$MAIN_DIR" != "$REPO_DIR" ]; then
        echo "    This is a worktree; the main checkout is $MAIN_DIR"
        echo "    → $MAIN_DIR/install.sh (with main checked out there)"
      else
        echo "    Install from main, up to date with origin."
      fi
      echo "    To install from here anyway: --force or WF_INSTALL_FORCE=1."
    } >&2
    if [ -t 0 ]; then
      printf '    Install anyway? [y/N] ' >&2
      read -r ANSWER || ANSWER=""
      case "$ANSWER" in
        y|Y|yes|YES) ;;
        *) echo "    Nothing installed." >&2; exit 2 ;;
      esac
    else
      echo "    No terminal to confirm: nothing installed (exit 2)." >&2
      exit 2
    fi
  fi
fi

echo "📦 Installing claude-workflow from $REPO_DIR..."

# Create directories if they don't exist
mkdir -p "$COMMANDS_DIR"
mkdir -p "$AGENTS_DIR"
mkdir -p "$WORKFLOW_DIR"

# Copy wf-* commands
echo "→ Copying commands..."
cp "$REPO_DIR/commands/"*.md "$COMMANDS_DIR/"
echo "  ✓ $(ls "$REPO_DIR/commands/"*.md | wc -l | tr -d ' ') commands installed in $COMMANDS_DIR"

# Copy scripts (wf-lib, wf-diff, wf-checks): the commands call them by a fixed
# path, so they have to be installed before any command runs.
echo "→ Copying scripts..."
mkdir -p "$SCRIPTS_DIR"
cp "$REPO_DIR/scripts/"*.sh "$SCRIPTS_DIR/"
# The board's Python modules (wf-board.py and the pure wf_board_*.py it imports).
cp "$REPO_DIR/scripts/"*.py "$SCRIPTS_DIR/"
chmod +x "$SCRIPTS_DIR/"*.sh "$SCRIPTS_DIR/wf-board.py"
echo "  ✓ $(ls "$REPO_DIR/scripts/"*.sh "$REPO_DIR/scripts/"*.py | wc -l | tr -d ' ') scripts installed in $SCRIPTS_DIR"

# Copy guides: checklists several commands read at a fixed path, so one rule
# lives in one file instead of being copied into each command's prompt.
echo "→ Copying guides..."
mkdir -p "$WORKFLOW_DIR/guides"
cp "$REPO_DIR/guides/"*.md "$WORKFLOW_DIR/guides/"
echo "  ✓ $(ls "$REPO_DIR/guides/"*.md | wc -l | tr -d ' ') guides installed in $WORKFLOW_DIR/guides"

# Copy templates: files the commands copy or fill in (the empty backlog /wf-init
# offers, the page /wf-board writes), at a fixed path like the guides.
mkdir -p "$WORKFLOW_DIR/templates"
cp "$REPO_DIR/templates/"* "$WORKFLOW_DIR/templates/"
echo "  ✓ $(ls "$REPO_DIR/templates/" | wc -l | tr -d ' ') templates installed in $WORKFLOW_DIR/templates"

# Copy agents
echo "→ Copying agents..."
find "$REPO_DIR/agents" -name "*.md" -exec cp {} "$AGENTS_DIR/" \;
echo "  ✓ $(find "$REPO_DIR/agents" -name "*.md" | wc -l | tr -d ' ') agents installed in $AGENTS_DIR"

# Global config. `repo_path` is ALWAYS merged, not only when creating the file:
# leaving the config untouched meant every previous installation never got the
# key, and /wf-retro and /wf-improve need it to edit the repo instead of ~/.claude.
if [ ! -f "$WORKFLOW_DIR/config.json" ]; then
  cp "$REPO_DIR/config/workflow.json" "$WORKFLOW_DIR/config.json"
  echo "  ✓ Config initialized at $WORKFLOW_DIR/config.json"
fi

if command -v jq >/dev/null 2>&1 && jq -e . "$WORKFLOW_DIR/config.json" >/dev/null 2>&1; then
  TMP="$(mktemp)"
  # `projects` and `preferences` are dropped: they were dead from the start and
  # nothing has ever read them. `preferences.language` in particular became
  # actively misleading once `language` turned into a real per-project key, so a
  # stale global copy would read like it controls something. It doesn't.
  if jq --arg p "$MAIN_DIR" '.repo_path = $p | del(.projects, .preferences)' \
       "$WORKFLOW_DIR/config.json" > "$TMP" 2>/dev/null; then
    mv "$TMP" "$WORKFLOW_DIR/config.json"
    echo "  ✓ repo_path points to $MAIN_DIR"
  else
    rm -f "$TMP"
    echo "  ⚠ Could not write repo_path into the global config"
  fi
else
  echo "  ⚠ Global config.json missing or invalid — repo_path NOT configured."
  echo "    /wf-retro and /wf-improve will fall back to manual mode."
fi

# Initialize flow-history if it doesn't exist
if [ ! -f "$WORKFLOW_DIR/flow-history.json" ]; then
  echo '{"entries": []}' > "$WORKFLOW_DIR/flow-history.json"
  echo "  ✓ flow-history.json initialized"
fi

# Logbook of workflow changes (brainstorm §0 and §8): every applied change is
# recorded here with its evidence. Without this, the grounding rule has nowhere
# to be written down.
if [ ! -f "$WORKFLOW_DIR/improvements.md" ]; then
  cat > "$WORKFLOW_DIR/improvements.md" << 'IMPEOF'
# Improvements — logbook of workflow changes

> Rule (`docs/brainstorm-metrics-and-complexity.md` §0): no change is recorded
> here without its evidence. If the evidence can't be written down, the change
> isn't applied.

Format of each entry:

```
## [date] — [affected component]
**Change:** what was modified
**Evidence:** file:line, or the concrete query over events.jsonl
  (event category, number of tickets, period)
**Expected result:** which metric should move
```

---
IMPEOF
  echo "  ✓ improvements.md initialized"
fi

# --- Telemetry (docs/brainstorm-metrics-and-complexity.md §3.2) --------------
echo "→ Installing hooks..."
mkdir -p "$HOOKS_DIR"
cp "$REPO_DIR/hooks/wf-telemetry.sh" "$REPO_DIR/hooks/wf-gate.sh" "$REPO_DIR/hooks/wf-shape.sh" "$REPO_DIR/hooks/wf-daily-hook.sh" "$REPO_DIR/hooks/wf-prod-guard.sh" "$REPO_DIR/hooks/wf-session-guard.sh" "$REPO_DIR/hooks/wf-ready.sh" "$REPO_DIR/hooks/wf-merge-check.sh" "$HOOKS_DIR/"
chmod +x "$HOOKS_DIR/wf-telemetry.sh" "$HOOKS_DIR/wf-gate.sh" "$HOOKS_DIR/wf-shape.sh" "$HOOKS_DIR/wf-daily-hook.sh" "$HOOKS_DIR/wf-prod-guard.sh" "$HOOKS_DIR/wf-session-guard.sh" "$HOOKS_DIR/wf-ready.sh" "$HOOKS_DIR/wf-merge-check.sh"
# 0.5.1 shipped a SessionStart hook for the update notice. It fired, but its
# stdout never reached the terminal, so the notice moved into wf-lib.sh
# `context`. Remove the leftover from any machine that installed that version.
rm -f "$HOOKS_DIR/wf-version.sh"
touch "$WORKFLOW_DIR/events.jsonl"

if ! command -v jq >/dev/null 2>&1; then
  echo "  ⚠ jq is not installed — the hooks will exit without recording anything."
  echo "    Install it with: brew install jq"
else
  # Register the hooks in settings.json, preserving any that already exist.
  # Idempotent: any previous wf-telemetry entry is stripped first.
  [ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"

  if jq -e . "$SETTINGS" >/dev/null 2>&1; then
    PREV_SL="$(jq -r '.statusLine.command // empty' "$SETTINGS")"
    case "$PREV_SL" in
      ''|*wf-session.sh*) ;;
      *) printf '%s' "$PREV_SL" > "$WORKFLOW_DIR/statusline-chain"
         echo "  ✓ The previous status line keeps running after the ticket one ($WORKFLOW_DIR/statusline-chain)" ;;
    esac
    TMP="$(mktemp)"
    jq --arg h "$HOOKS_DIR/wf-telemetry.sh" --arg g "$HOOKS_DIR/wf-gate.sh" --arg s "$HOOKS_DIR/wf-shape.sh" --arg d "$HOOKS_DIR/wf-daily-hook.sh" --arg p "$HOOKS_DIR/wf-prod-guard.sh" --arg sg "$HOOKS_DIR/wf-session-guard.sh" --arg r "$HOOKS_DIR/wf-ready.sh" --arg mc "$HOOKS_DIR/wf-merge-check.sh" --arg sl "$SCRIPTS_DIR/wf-session.sh statusline" '
      def strip($needle):
        map(.hooks |= map(select((.command // "") | contains($needle) | not)))
        | map(select((.hooks | length) > 0));
      def add($cmd):
        . + [{hooks: [{type: "command", command: $cmd}]}];
      # Only for Bash calls: Claude Code does not even start the hook for the rest.
      def add_bash($cmd):
        . + [{matcher: "Bash", hooks: [{type: "command", command: $cmd}]}];

      .hooks                    //= {}
      | .hooks.UserPromptSubmit //= [] | .hooks.UserPromptSubmit |= (strip("wf-telemetry.sh") | add($h + " prompt")
                                                                 | strip("wf-session-guard.sh") | add($sg))
      | .hooks.PostToolUse      //= [] | .hooks.PostToolUse      |= (strip("wf-telemetry.sh") | add($h + " tool")
                                                                 | strip("wf-shape.sh")     | add($s)
                                                                 | strip("wf-merge-check.sh") | add_bash($mc))
      | .hooks.Stop             //= [] | .hooks.Stop             |= (strip("wf-telemetry.sh") | add($h + " stop")
                                                                 | strip("wf-daily-hook.sh") | add($d + " stop")
                                                                 | strip("wf-ready.sh")     | add($r + " stop"))
      | .hooks.Notification     //= [] | .hooks.Notification     |= (strip("wf-ready.sh")     | add($r + " notification"))
      | .hooks.SessionEnd       //= [] | .hooks.SessionEnd       |= (strip("wf-telemetry.sh") | add($h + " session-end")
                                                                 | strip("wf-daily-hook.sh") | add($d + " session-end"))
      | .hooks.PreCompact       //= [] | .hooks.PreCompact       |= (strip("wf-daily-hook.sh") | add($d + " pre-compact"))
      | .hooks.PreToolUse       //= [] | .hooks.PreToolUse       |= (strip("wf-gate.sh")      | add($g)
                                                                 | strip("wf-prod-guard.sh") | add($p)
                                                                 | strip("wf-session-guard.sh") | add($sg)
                                                                 | strip("wf-merge-check.sh") | add_bash($mc))
      # The ticket status line. One that was there before is kept running
      # behind it (statusline-chain, saved below).
      | .statusLine = {type: "command", command: $sl}
      | if has("hooks") and (.hooks | has("SessionStart"))
        then .hooks.SessionStart |= strip("wf-version.sh") else . end
      | if (.hooks.SessionStart // null) == [] then del(.hooks.SessionStart) else . end
    ' "$SETTINGS" > "$TMP" && mv "$TMP" "$SETTINGS"
    echo "  ✓ Hooks registered in $SETTINGS (existing hooks preserved)"
    echo "    wf-gate.sh stays in observe mode: it records what it would have"
    echo "    blocked without preventing anything. Enable it with WF_GATE=enforce"
    echo "    once the gate_would_block events confirm it fires where it should."
  else
    echo "  ⚠ $SETTINGS is not valid JSON — hooks NOT registered."
    echo "    Fix the file and run install.sh again"
  fi
fi

# Workflow section in the global CLAUDE.md.
#
# The block between the markers is REGENERATED on every install. The previous
# version skipped if the marker existed, so an old installation kept the command
# list from that moment forever — the same failure mode that left wf-commit and
# wf-deploy orphaned, in another channel. Anything outside the markers is never
# touched.
[ -f "$CLAUDE_MD" ] || touch "$CLAUDE_MD"

BLOCK="$(mktemp)"
cat > "$BLOCK" << 'EOF'
<!-- claude-workflow -->
## Dev Workflow System

Slash commands are available for the full development cycle. Use them whenever the user is working on a development task.

### Main flow
| Command | Purpose |
|---|---|
| `/wf` | Orchestrator — detects the stage and routes |
| `/wf-init` | Initializes the workflow in a project (once per repo) |
| `/wf-discover` | (Trial) Discovery before the cycle: an area agent audits, researches and proposes 3 variants; the user co-creates; the product-owner shapes the choice into a backlog item or spec input. Areas: ux (arch, platform, ml planned) |
| `/wf-quick` | Quick track for small changes: triage, short quick.md, fix + regression test, checks; escalates to the full flow when it outgrows it |
| `/wf-refine` | Clarify scope and DoD |
| `/wf-analyze` | Technical analysis → generates plan.md |
| `/wf-review-plan` | Verifies the plan against the real codebase |
| `/wf-implement` | Implementation with checkpoints |
| `/wf-validate` | Post-implementation validation gate |
| `/wf-test` | Tests and pre-MR checklist |
| `/wf-commit` | Commit message with ticket context |
| `/wf-deploy` | Commit+push, release branch and deploy |
| `/wf-mr-desc` | MR description |
| `/wf-mr-review` | Code review of the MR |
| `/wf-retro` | Retrospective and workflow improvement |
| `/wf-improve` | Record an observation, or review everything accumulated |
| `/wf-jira` | Generate or enrich a Jira ticket |
| `/wf-daily` | What to say at the daily, or record a note for it |
| `/wf-board` | Read-only task board of the project (backlogs + wf tickets) as a page; reprioritise by asking to edit the backlog |
| `/wf-deps` | Read-only dependency audit of one or more projects: what can be updated now, with care, or not yet and why, vulnerabilities, and whether the tests would notice |
| `/wf-sessions` | Claude Code sessions by project; reopens the ones closed together (a reboot), in iTerm2 (a window per project) or Terminal |
| `/wf-clean` | Cleans up the worktrees tickets left behind, and their branches: merged with nothing pending, to look at and why, or in use; removes only with the user's yes |
| `/wf-update` | Installs the latest main of claude-workflow and verifies it; asks only when it would replace a file main never had |
| `/wf-ready` | Take a ticket's MRs out of draft and announce them in the team's chat |
| `/wf-test-env` | Test a change running in an environment like a QA (plan, data with a way back, browser, report by severity), or validate it in production |
| `/wf-demo` | Live demo of a change, step by step, narrated like test-in-env's --explain --step; optional voice into a call (--voice) and spoken commands (--listen) |

### Available language agents
React Native: `rn-architect`, `rn-debugger`, `rn-performance`, `rn-testing`, `rn-uiux`, `rn-bridge`
React: `react-architect`
TypeScript: `typescript-architect`
Python: `python-architect`
Laravel: `laravel-architect`
ML / CV: `ml-architect`, `ml-evaluator`, `ml-testing`, `cv-engineer`
API: `backend-api`

### Team agents — TRIAL (complement wf, never replace a stage; kept only if they pass the gate in docs/plan-discovery.md)
- `discovery-ux` — proposes, launched by `/wf-discover ux`
- `product-owner` — the what and why: shapes proposals and ideas, acceptance criteria, priority across lanes (product, foundation, platform, research)
- `project-manager` — status across repos, sequencing, blockers, the single next step

Roles: the user co-creates in discovery, approves scope and priority, and accepts deliveries; the session is the developer and the only one that writes code. Agents report, they don't hand work to each other.

### Workflow state
Supports multiple tickets. The root state only records which one is active:
The ticket comes from the branch (`fix/BC-1234`, or the ticket whose state records the branch); `wf-lib.sh context` prints it with its source. Worktrees share the main checkout's workflow. See `~/.claude/workflow/guides/ticket-resolution.md`.
- `.claude/workflow/state.json` — `{ "activeTicket": "BC-XXXX" }`, a fallback for branches that name no ticket
- `.claude/workflow/{ticketId}/state.json` — stage, progress, branch
- `.claude/workflow/{ticketId}/` — refinement-summary.md, plan.md, review-findings.md
- `.claude/workflow/config.json` — this repo's config: stack, DoD, checks, related_projects
- `<project root>/.claude/workflow/project.json` — the project's shared config (tracker, language, backlog), versioned in its workspace; `wf-lib.sh config` reads both merged

Documents go per project, never per repo: before writing a backlog item, decision, spec or discovery note, see `~/.claude/workflow/guides/documentation.md`.

### Machine resources — do not saturate the box
Test suites and builds default to one worker per core, and running two or three of
them as background tasks at once locks the machine up. Before starting any suite,
build, install or long background command, read the budget:

```
~/.claude/scripts/wf-resources.sh          # human-readable
~/.claude/scripts/wf-resources.sh workers  # just the number
```

Then respect it:
- **Never exceed `WF_MAX_BACKGROUND` concurrent heavy background tasks** (suites,
  builds, installs, `pnpm install`, docker builds). Wait for one to finish before
  starting the next. Light commands (`git status`, `grep`, file reads) don't count.
- **Always cap the runner's workers at `WF_MAX_WORKERS`** instead of letting it
  pick: `vitest --maxWorkers=N` (any pool from Vitest 4 on; before 4, a project
  with `pool: 'forks'` needs `--poolOptions.forks.maxForks=N`), `jest --maxWorkers=N`, `pytest -n N`,
  `make -jN`, `cargo test -- --test-threads=N`.
- Re-read the budget when a run takes much longer than expected — it accounts for
  the load already on the machine, so it shrinks to 1 when the box is busy.
- A per-test timeout firing under parallel load is a **resource** symptom, not a
  broken test. Re-run that file on its own before treating it as a real failure.

### Pasting Markdown into Jira and other editors
Jira, Confluence, Google Docs and Slack keep pasted Markdown as literal text. When the
user has to paste a ticket, comment or document by hand, write it to a `.md` file and
copy it as rich text:

```
~/.claude/scripts/wf-clip.sh FILE                # whole file
~/.claude/scripts/wf-clip.sh --drop-title FILE   # without its first heading (Jira Summary)
```

The user then pastes with a plain Ctrl+V.

### Daily notes
`wf-daily-hook.sh` notes the session's milestones on its own (at the end, before a compaction,
and hourly), and `/wf-daily` turns them, Jira, the MRs and the commits into a brief stand-up
summary. A note the user asks for, a blocker that must not be missed, or a technical decision
the team should hear about (ending in `needs the team` when it should weigh in) is recorded by
hand, one line in English, ticket key first, without announcing it. A screenshot or GIF of a
visible change, for the team to see at the daily, goes with `show`, its line saying where it is,
what is on screen and what changed; when a capture of the old screen it replaces is already at
hand, `--before` adds it, never one taken only for this:

```
~/.claude/scripts/wf-daily.sh note done|plan|doubt|blocker|decision "BC-1234: what happened"
~/.claude/scripts/wf-daily.sh show [--before <old screen>] <file> "BC-1234: where, what is on screen, what changed"
```

### Reviewing your own fixes
After fixing findings of `/code-review`, `/wf-mr-review` or `/wf-validate` on the user's own ticket,
review the fixes without being asked: follow `~/.claude/workflow/guides/review-rounds.md` from
before the first fix. It commits each round by itself and asks once, at the end, before any push or
merge. `~/.claude/scripts/wf-review.sh next` says where an open cycle was left. Before asking for any
merge of a ticket, compare its spec with what was delivered: `~/.claude/workflow/guides/spec-comparison.md`.
`wf-merge-check.sh` asks when either record lacks something; when it stops the merge instead (no dialog
in that mode), run the `wf-review.sh accept-merge` it names only after the user's yes in the chat.

### After merging a ticket's PR
Whenever you merge one, asked in chat or by a command, offer to clean up its worktree and branches:
*After a merge* in `~/.claude/commands/wf-clean.md`. Never remove them without the user's yes.

### One session per ticket
Each Claude Code session works on one ticket. `wf-session-guard.sh` ties the session to the
ticket of the first checkout it changes, names the session after it, and asks before a change
in another ticket's checkout. The status line shows the ticket in a colour of its own. Never
make another ticket's change from here: queue what this ticket needs and tell that ticket's
session, whose name is its ticket (`SendMessage` to `"BC-1234"`; `ListAgents` if it is not
there). Before closing a slice, opening an MR or ending, check who waits on this ticket, and for
each wait the work satisfies, close it and send the message `done` prints:

```
~/.claude/scripts/wf-session.sh wait BC-1234 "what this ticket needs" --session <this session's name>
~/.claude/scripts/wf-session.sh waiting           # who waits on this session's ticket
~/.claude/scripts/wf-session.sh done <id> "what was delivered"
~/.claude/scripts/wf-session.sh allow BC-1234     # only after the user agreed to cross
```

A message from another session saying a wait is done means: pick that work back up.

### Improving the system
The source repo (`repo_path` in `~/.claude/workflow/config.json`) is the source of truth.
Never edit `~/.claude/commands/` directly — it's lost on the next install.
Check that they're in sync: `install.sh --check`. Install what was merged: `/wf-update`
<!-- /claude-workflow -->
EOF

if grep -q "<!-- claude-workflow -->" "$CLAUDE_MD" 2>/dev/null; then
  TMP="$(mktemp)"
  # Copies everything outside the block and injects the new version in its place.
  awk -v blockfile="$BLOCK" '
    /<!-- claude-workflow -->/ { while ((getline line < blockfile) > 0) print line; skip=1; next }
    /<!-- \/claude-workflow -->/ { skip=0; next }
    !skip { print }
  ' "$CLAUDE_MD" > "$TMP" && mv "$TMP" "$CLAUDE_MD"
  echo "  ✓ CLAUDE.md section regenerated"
else
  { echo ""; cat "$BLOCK"; } >> "$CLAUDE_MD"
  echo "  ✓ Section added to $CLAUDE_MD"
fi
rm -f "$BLOCK"

# What is installed, for the update notice (wf_version_notice) and --check. Last,
# so an install that stops half way is not recorded as done. `installed_commit`
# is exact, since VERSION moves far less often than main; a copy that is not a
# checkout has none, and an old one goes. Uncommitted edits are not in it.
if command -v jq >/dev/null 2>&1 && jq -e . "$WORKFLOW_DIR/config.json" >/dev/null 2>&1; then
  COMMIT=""
  [ "$IN_GIT" = 0 ] || COMMIT="$(git -C "$REPO_DIR" rev-parse --verify --quiet HEAD || true)"
  TMP="$(mktemp)"
  if jq --arg v "$VERSION" --arg c "$COMMIT" '.installed_version = $v | del(.installed_commit)
        | if $c == "" then . else .installed_commit = $c end' "$WORKFLOW_DIR/config.json" > "$TMP" 2>/dev/null; then
    mv "$TMP" "$WORKFLOW_DIR/config.json"
    echo "  ✓ installed version: $VERSION"
  else
    rm -f "$TMP"
    echo "  ⚠ Could not write the installed version into the global config"
  fi
fi

echo ""
echo "✅ claude-workflow installed successfully"
echo ""
echo "Available commands: /wf, /wf-init, /wf-quick, /wf-refine, /wf-analyze, /wf-review-plan,"
echo "  /wf-implement, /wf-validate, /wf-test, /wf-commit, /wf-deploy,"
echo "  /wf-mr-desc, /wf-mr-review, /wf-retro, /wf-improve, /wf-jira, /wf-daily,"
echo "  /wf-ready, /wf-demo, /wf-test-env, /wf-discover, /wf-board, /wf-deps, /wf-sessions,"
echo "  /wf-clean, /wf-update"
echo ""
echo "To set up a new project: run /wf-init from its root."
echo "To verify that repo and installation match: install.sh --check"
