# Architecture

## Overview

`claude-workflow` is a two-layer system:

1. **Workflow commands** (`~/.claude/commands/wf-*.md`) — orchestrate the development lifecycle, language-agnostic
2. **Language agents** (`~/.claude/agents/`) — domain experts for specific stacks, invoked on demand

Both layers only load context when invoked — no baseline token cost.

## Component types

### Slash commands (skill-style)
Run in the main conversation context. Used for stages that need multi-turn dialogue and accumulated session context.

`/wf`, `/wf-init`, `/wf-refine`, `/wf-implement`, `/wf-test`, `/wf-commit`, `/wf-deploy`, `/wf-retro`, `/wf-improve`, `/wf-mr-desc`, `/wf-jira`

`/wf-deploy` is toolchain-agnostic: it detects CI vs local from what's present in the repo and reads the branch model from `config.json`. When a project lacks CI, protected branches, versioning, or a documented rollback, it names the specific risk and offers to set it up before deploying. Projects with a specific toolchain override it with a local `.claude/commands/wf-deploy.md` — see `docs/examples/wf-deploy-fastlane.md`.

### Slash commands (agent-style)
Run in the main context, but internally spawn a subagent via the `Agent` tool for isolated execution. The subagent writes output to `.claude/workflow/` files; the command reads and presents the result.

`/wf-analyze`, `/wf-review-plan`, `/wf-validate`, `/wf-mr-review`

These four are the only commands that spawn an `Agent` — the rest run entirely in the main context. That's also why per-stage model routing isn't a thing here: the commands that would benefit from a cheaper model have no Agent to route, and the four that do are the judgment-heavy ones.

`/wf-mr-review` delegates the generic pass (correctness bugs, simplification, reuse, efficiency) to `/code-review high` before spawning its own agent, and keeps for itself only what a generic reviewer can't do: contrast against `plan.md` and the acceptance criteria, `related_projects` contracts verified against the other repo's real source, the repo's written architecture and scaffolding rules (read from the target branch, following `CLAUDE.md`/`AGENTS.md` pointers to the files that hold them), and registered tech debt.

### Model selection

The four Agent-spawning commands pass `model` explicitly, resolved by `wf-lib.sh model <stage>`. They used to pass nothing, so the agent inherited the session's model — which made `plan.md`, the artifact every later stage consumes, a product of whatever the session happened to be set to. The same ticket analysed on two different days could get two different qualities of plan for a reason invisible in the output.

| Stage | Model | Why |
|---|---|---|
| `analyze`, `review-plan` | `opus` | They decide *what* gets built and whether it holds up. Everything downstream is only as good as they are |
| `validate`, `mr-review` | `opus` | They catch what implementation got wrong. If execution ever runs on a smaller model, these are the last thing to weaken — cheapening both ends at once turns a cost decision into a quality one without anyone noticing |

Three further pieces of work are delegated to an Agent specifically so they *can* be routed:

| Delegated step | Model | Why |
|---|---|---|
| `wf-mr-desc` Step 2 — writing the description | `sonnet` | Fixed template, structured input, no open-ended judgment |
| `wf-commit` Step 4 — generating the message | `sonnet` | A diff to a Conventional Commits string: transformation with a checkable shape |
| `wf-test` Step 3 — writing the tests | the stack's testing agent (`rn-testing`, `ml-testing`), else `sonnet` | Pattern-following against sister tests; Step 5 runs them |

These three used to run inline in the session, which had a second cost beyond the model: the plan, the refinement and the full diff were loaded into the session's context for work that never needed to be there. Delegating routes them *and* frees that context.

In each case the judgment half stays in the session — deciding which gaps matter, adjusting the wording with the user, confirming before committing. The split is between deciding and producing, not between important and unimportant.

Each delegating step also names the failure to watch for, because a smaller model fails quietly here: a description that reads well but misstates *why*, or a test that passes while asserting nothing. Both are input problems more often than model problems, and the instruction is to fix the prompt before reaching for a stronger model.

The remaining commands run entirely in the user's session and have no model to set: a command cannot change the model of the session running it.

`wf-implement` is the one that stays. Making it an Agent would cost the checkpoints, debug mode and interactivity that are the stage. Instead it *advises*: `wf-lib.sh implement-advice` reads `complexity.json` and the ticket state and recommends a model, which the user may act on or ignore. The rule is conservative — approved plan, score ≤ 3 and a sister feature to follow recommends the smaller model; anything missing recommends staying strong, because advising a downgrade on a plan that was never verified is the worse failure. It reads only structured data: a recommendation derived from a regex over `review-findings.md` would be wrong in unpredictable ways, and this one has to be trustworthy or ignored.

It then emits `implement_started` with `model_recommended` and `model_used`. **`model_used` is self-reported** — no environment variable exposes the session's model, so it is the one field in the system a script cannot verify. `wf-stats.sh models` compares re-entries to `implement` by model, *restricted to strong plans*: the unconditional aggregate mixes hard tickets implemented on a small model against advice, which buries the signal the query exists to find.

That closes the loop on the premise the whole assignment rests on. "A smaller model is fine when the analysis was strong" is a claim, and these events are what make it checkable rather than believed.

Override per project with a `models` block in `config.json`, or per invocation with `WF_MODEL`. An unknown model name falls back to `opus` with a warning rather than being passed through, since a typo would otherwise route a stage somewhere unintended.

Language agents are tiered by what the task demands, not uniformly:

| Model | Agents | Why |
|---|---|---|
| `opus` | `typescript-architect`, `rn-architect`, `react-architect`, `ml-architect` | Open-ended design with no single correct answer, and later code is written against their output |
| `sonnet` | the other 11 | Bounded work against a known stack with a checkable result: a stack trace has a cause, a test passes or not, a layout works or not. Sonnet is *adequate* here, which is a different claim from cheap |

All 15 declared `sonnet` before this — uniformity that read as a decision but was a default nobody revisited.

### Language agents
Invoked by workflow commands (or directly by the user) for domain-specific decisions. They have no project-specific context by default — that lives in per-project `.claude/agents/` overrides.

## State management

Multi-ticket: the root state only tracks which ticket is active, everything else is per-ticket.

| Layer | Storage | Scope |
|---|---|---|
| In-stage tracking | `TodoWrite` | Current command execution |
| Active-ticket pointer | `.claude/workflow/state.json` → `{ "activeTicket": "BC-XXXX" }` | Persists across commands within a project |
| Per-ticket state | `.claude/workflow/{ticketId}/state.json` | Stage, progress, saved branch, optional `notes` (retroactive tickets) |
| Cross-session artifacts | `.claude/workflow/{ticketId}/plan.md`, `refinement-summary.md`, `review-findings.md` | Handoff between stages, scoped to one ticket |
| Review rounds | `.claude/workflow/{ticketId}/reviews.jsonl` | Append-only, one ticket: what `wf-review.sh` recorded as reviewed, per repo and branch, and the merges the user accepted in the chat (`accept` lines). Not in `state.json`, which loses concurrent writes |
| Spec comparison | `.claude/workflow/{ticketId}/spec-checks.jsonl` | Append-only, one ticket: each comparison of the spec with a branch (the commit, an id of its code and tests, the differences) and what the user decided on each. `wf-review.sh status` prints its state, so one `state_id` and one yes cover both records |
| Historical log | `~/.claude/workflow/flow-history.json` | Cross-project, used by retrospective and by contract-risk checks in `wf-analyze` |
| Telemetry | `~/.claude/workflow/events.jsonl` | Append-only, cross-project, never pruned |
| Workflow changelog | `~/.claude/workflow/improvements.md` | Every change applied to the workflow, with its evidence (brainstorm §0) |
| Source-of-truth pointer | `~/.claude/workflow/config.json` → `repo_path` | Where `/wf-retro` and `/wf-improve` write their changes |

Every subcommand's "Paso 0" reads `activeTicket` from the root file, then reads/writes its per-ticket state under `.claude/workflow/{ticketId}/`.

**Retroactive tickets:** when a ticket is activated with implementation commits already on the branch but no `plan.md`, per-ticket `state.json` starts at stage `"implement"` with a `notes` field summarizing what was done and why there's no formal plan. Commands that normally require `plan.md`/`refinement-summary.md` (`wf-validate`, `wf-mr-desc`, `wf-mr-review`) fall back to reading `notes` instead of blocking.

## Handoff between stages

All stage handoffs happen through files in `.claude/workflow/{ticketId}/`:

```
/wf-refine  → writes → refinement-summary.md
/wf-analyze → reads  → refinement-summary.md
            → writes → plan.md
            → asks for expected execution order/race cases when effects read/write the same
              shared-storage key (race conditions only show up at runtime otherwise)
            → verifies related_project contracts (greps sibling repo path from config.json,
              cross-checks flow-history.json) when the diff touches shared state
/wf-review-plan → reads  → plan.md + refinement-summary.md
                → writes → review-findings.md
                → blocks approval if a shared-state risk was flagged but not verified
/wf-implement → reads → plan.md + review-findings.md
/wf-validate  → reads → plan.md (for diff context, against merge-base(HEAD, base) — not a plain
                two-dot diff, which breaks silently if base advanced past the fork point)
              → same related_project verification gate as review-plan
              → REQUIERE CAMBIOS gives a per-finding picker (implement/ignore/tech-debt) instead
                of all-or-nothing; the decided list flows to wf-implement, which skips its own
                "¿Arrancamos?" checkpoint when arriving pre-decided
/wf-test      → adds a manual-verification checklist item, gated on user confirmation, when a
                related_project risk exists (no in-repo test can confirm external-system behavior)
/wf-mr-review → reads → plan.md + refinement-summary.md (injects into agent prompt)
              → diffs against merge-base(HEAD, base); same related_project verification gate
fixes of a review → guides/review-rounds.md: commit, /code-review of the increment, repeat
              → writes → reviews.jsonl (through wf-review.sh)
before a merge → guides/spec-comparison.md: spec (refinement + plan, or quick.md) against the branch
              → writes → spec-checks.jsonl (through wf-compare.sh); wf-merge-check.sh reads both
/wf-mr-desc   → reads → plan.md + refinement-summary.md
              → diffs against merge-base(HEAD, base)
```

The Memory system is **not** used for workflow state — it's unreliable across project directory switches. It's only used for global path registry (external project paths).

## Checkpoint model

Each stage has checkpoints at different risk levels:

| Stage | Checkpoint type |
|---|---|
| `wf-analyze` | Soft — shows analysis, asks if correct before proceeding |
| `wf-review-plan` | **Hard block** — explicit "sí" required before implementation; also blocks on unverified shared-state risk |
| `wf-implement` | Before each file group (high-risk changes) — skipped on explicit invocation or when arriving with a pre-decided finding list from `wf-validate`, never for a redesign of a lock or race |
| `wf-validate` | After each iteration — per-finding picker (implement/ignore/tech-debt) instead of all-or-nothing; also blocks on unverified shared-state risk |
| `wf-test` | After gap analysis — confirms before writing tests; adds manual-verification item for unverified external-project risk |

### Runtime validation

`wf-validate`'s `📱 Runtime` is the only validation that doesn't reason about the diff — it observes the app running, via the `metro` MCP for React Native or `claude-in-chrome` for web. It runs in the **main context**, not inside the Agent, because subagents have no guaranteed MCP access.

It exists for a class of defect a diff can't show: an ordering between effects, state left inconsistent on returning to a screen, a request fired twice. `wf-analyze` approximates this by asking the user for the expected execution order; this looks directly.

Declared as a hypothesis (`docs/plan-harness-migration.md` Fase 3), not grounded in data. If it doesn't surface defects the other validators miss within 15-20 tickets, it comes out. When no MCP is available, it reports that it couldn't verify rather than passing silently.

Before adding a validation guard for a value, `wf-implement` greps all call sites of that value first — a guard added to only one of several call sites is a common miss (e.g. BC-1529's `isValidDate` gap, present in 4 places but found across two review rounds instead of one).

## Telemetry (hook layer)

`hooks/wf-telemetry.sh` is installed to `~/.claude/hooks/` and registered in `~/.claude/settings.json` on four events. It appends to `~/.claude/workflow/events.jsonl`. Design and event schema: `docs/brainstorm-metrics-and-complexity.md`.

| Hook | Mode | Captures |
|---|---|---|
| `UserPromptSubmit` | `prompt` | typed `/wf-*` → `stage_start`, or `stage_reentry` with `iteration_n` |
| `PostToolUse` | `tool` | a stage Claude starts through the Skill tool → the same two events, skipped when nothing happened since that stage opened (the typed command, already counted) and for subagents; per-stage `tool_calls`; `plan_edit` when `plan.md` is written at `review-plan` or later (plan churn) |
| `Stop` | `stop` | per-stage `turns` |
| `SessionEnd` | `session-end` | flushes `stage_end` with `turns`, `tool_calls`, `duration_s` |

Stage entry counts are persisted to the **ticket's** `state.json` under `iterations`, so a ticket re-analyzed days later still counts as a re-entry — session-scoped counting would undercount exactly the long-running tickets that matter most. The hook merges that key with `jq` and refuses to write if the file doesn't parse, so command-managed fields (`stage`, `branch`, `notes`, `subtasks`) are never lost.

With no `activeTicket`, or an unparseable ticket state, it falls back to session-scoped counting and stamps `"scope": "session"` on the event — the count is still emitted, but marked as unreliable rather than silently wrong. Turn and tool-call counters remain per-session in `~/.claude/workflow/sessions/{session_id}.json`, deleted on `SessionEnd`.

This layer is mechanical only — it cannot know *why* a stage was re-entered. Semantic events (`finding`, `complexity_estimate`, `scope_drift`) are emitted by the `wf-*` commands themselves and carry `"source": "command"`. The `source` field is what makes it possible to detect gaps: a hook-recorded `stage_reentry` with no command-recorded `finding` explaining it means the cause was lost. `wf-stats.sh coverage` reports exactly that number.

### Semantic events

Commands emit them through `wf-event.sh`, never by writing JSON themselves. Handing the model a JSON object to assemble in a prompt is the same prose-as-rule pattern this migration removes, and it fails silently: one malformed line breaks every later query, and nothing surfaces it until the stats come back wrong.

| Command | Emits | Carries |
|---|---|---|
| `wf-analyze` | `complexity_estimate` | §5.2 rubric score + per-dimension breakdown; the *estimated* half of the pair |
| `wf-review-plan` | `finding` × N | `stage_origin`, `detected_by` |
| `wf-validate` | `finding` × N, `finding_decision` | the picker's implement/ignore/tech-debt outcome |
| `wf-test` | `finding` × N | coverage gaps, usually originating in `refine`/`analyze` |
| `wf-mr-review` | `finding` × N, `mr_opened` | MR weight, prod vs tests separately |
| `wf-retro` | `ticket_closed` | real iterations + `complexity_actual`; the *actual* half of the pair |

Two fields carry most of the value and cannot be reconstructed afterwards:

- **`stage_origin`** — where the defect was *introduced*, not where it surfaced. A missing guard caused by an incomplete plan originates in `analyze`, even though the symptom is in the code. Getting this wrong turns the leak metric into noise.
- **`detected_by`** — `gate` if a workflow command found it, `user` if the person did. A rising `user` share means the gates are degrading; marking user-found defects as `gate` hides precisely that.

`complexity_estimate` without a matching `ticket_closed` is decorative: calibration is the difference between the two, so `wf-retro` closing the pair is what makes the rubric improvable rather than merely present.

The script never blocks: missing `jq`, missing `state.json`, or malformed input all exit 0 silently. Losing an event is acceptable; interrupting a work session is not.

Non-stage commands (`/wf`, `/wf-init`, `/wf-jira`, `/wf-improve`) emit nothing.

## Project-level overrides

Projects can override global agents by placing agent files in `.claude/agents/`. Claude Code will prefer the project-local agent when both exist.

```
.claude/
├── agents/
│   └── rn-architect.md   ← overrides ~/.claude/agents/rn-architect.md
│                            with project-specific context
└── workflow/
    ├── project.json       ← the project's shared config, versioned (at the project root only)
    ├── config.json        ← this repo's own config: stack, DoD, checks, related projects
    ├── state.json         ← current workflow state
    ├── refinement-summary.md
    ├── plan.md
    └── review-findings.md
```

## Shared scripts

Installed to `~/.claude/scripts/`; commands invoke them by fixed path. Each replaces prose that was duplicated across commands and re-interpreted on every run.

| Script | Replaces | Notes |
|---|---|---|
| `wf-lib.sh` | The "Paso 0 — Identificar ticket activo" block, copied verbatim in 8 commands | `context`, `enter-stage`, `set-state`, `base`, `model`, `commits`, `related-check`, `repo-check`, `relocate`, `config` (both config levels merged), `config-main`, `project-root`, `project-check`, `project-files`. `enter-stage` **and** `set-state stage` validate against the single stage vocabulary — a name that reaches state.json by either door fails loudly instead of silently breaking the iteration count (H12) |
| `wf-diff.sh` | The merge-base explanation, duplicated in 4 commands | Resolves the fork point against the *tightest* of `<base>` and `origin/<base>`; `--fetch` refreshes the remote-tracking ref first. Also handles the uncommitted-working-tree case, and `--weight` for review load (prod, tests and docs counted separately, docs being `*.md`, and the text and diagram formats under `docs/` (`.mdx`, `.rst`, `.adoc`, `.txt`, `.svg`, `.puml`, `.mmd`, `.drawio`), unless `weight_docs` in the config says otherwise; commits, uncommitted edits and untracked files, through a throwaway copy of the index; `--committed` for what an MR will hold) |
| `wf-checks.sh` | DoD items that a command can answer exactly | Runs `checks` from the project config (either level). `/wf-validate` runs it *before* spawning an agent — a linter answers "any console.log?" exactly and for free |
| `wf-review.sh` | Asking the user whether the fixes of a review were reviewed | The record of the review rounds: range of the next review, rounds done, go on or stop, and the last reviewed commit after a rebase. The rule is `guides/review-rounds.md` |
| `wf-compare.sh` | Asking the user whether the ticket delivers what its spec says | The record of comparing them: what there is to compare with, whether code or tests changed since, and the differences not decided. The judgement is Claude's; the rule is `guides/spec-comparison.md` |
| `wf-event.sh` | "Append this JSON object to `events.jsonl`" as a prompt instruction | Builds the line with `jq` from named flags, filling `ts`/`project`/`ticket`/`stage`/`source` from state. Rejects unknown events and missing required fields |
| `wf-stats.sh` | Reasoning over the raw log by hand | One subcommand per §10 question, so a proposal can cite the query that produced it |
| `wf-board.sh` (+ `wf-board.py`, `wf_board_*.py`) | Reading every backlog and ticket by hand to see what is blocked | Bash gathers the files, git facts and config into a manifest; `wf-board.py` turns it into the board model with the pure `wf_board_*` modules, and renders it into `~/.claude/workflow/templates/wf-board.html`. The page is written to `~/.claude/workflow/boards/`, never into a repo |
| `wf-deps.py` (+ `wf_deps_*.py`) | Running each package manager by hand and reading its own report format | One reader per ecosystem (`wf_deps_node.py`, `_php`, `_python`) turns the lock file, `audit` and the registry into the same facts; `_model`, `_lock` and `_pyrules` hold the pure rules. What could not be read is `null` with its reason, never an empty list. Never installs and never writes in a project |
| `wf-sessions.sh` (+ `wf-sessions.py`) | Finding each session in `~/.claude/projects` and resuming it by id | Reads the transcripts and the running sessions, keeps no state: transcripts with close mtimes were closed together. Reopens them with `osascript`, in iTerm2 when installed (a window per project, whose id is kept only during the run) or else Terminal, in batches sized by `wf-resources.sh`. `on <ticket> [path]` names the other open sessions tied to a ticket or standing in its worktree |
| `wf-clean.sh` (+ `wf-clean.py`, `wf_clean_*.py`) | Checking by hand, before deleting a worktree, whether its branch was merged and what would be lost | `_git`, `_host` and `_files` read facts; `_rules` decides, pure, and is tested without git. Doubt never reads as merged: what cannot be told leaves the row in use or to look at. `_look` puts the facts of a repo together; `_remove` is the only one that deletes, through git commands that refuse when the target moved since it was judged, so there is no lock. State only while a removal is halfway: `wf-clean` in the worktree's git dir and `branch.<name>.wf-clean`. Replaced files are kept in `<git common dir>/wf-clean/backups` |
| `wf_sessions_open.py` | — | What wf-sessions and wf-clean share: which sessions are open, in which folder and on which ticket, and what a transcript says |
| `wf-update.sh` | Finding a checkout on `main` to pull and run `install.sh` from | Installs `origin/main` from a temporary detached worktree. An installed file whose content no commit of `main` had is a conflict: exit 3, nothing installed; `--replace` saves it first |

### Stage vocabulary, and the two names that are not stages

`WF_STAGES` in `wf-lib.sh` is the single source of truth. `enter-stage` and `set-state stage` both
validate against it and suggest the closest match on a near-miss, comparing with separators stripped
so `testing`→`test` and `mrreview`→`mr-review`.

`wf_model` validates differently on purpose: it resolves the model **first** and judges the name
only if nothing claimed it. `commit` carries a model default without being a pipeline stage —
`/wf-commit` is a command, not something `state.json` tracks — so checking against `WF_STAGES` alone
rejects it. The three outcomes are distinct: a resolved model (exit 0), a real stage that spawns no
Agent and therefore has none (exit 1, silent), and a name that exists nowhere (exit 2, loud). The
first two used to be indistinguishable from outside, which let a stage silently fall back to the
session's model.

### Which repo a ticket belongs to

Each repo runs its own workflow — its own `.claude/workflow/`, `config.json`, base branch and
checks. A ticket therefore belongs in the workflow of the repo whose code it changes; filed
anywhere else, its state is in one tree and its code in another, and `branch`, `diff`, `base` and
`checks` all describe the wrong repo without saying so.

A ticket may declare `"repo": "<name>"` in its state. When it names something other than the current
project, `context` warns and `enter-stage` refuses, pointing at `wf-lib.sh relocate <ticket>`, which
moves the directory and hands the active-ticket pointer over. A `repo` that is not in
`related_projects` is refused on that ground alone: the workflow does not drive a repo the config has
no record of.

The check identifies the current project by its `origin` remote, so **it is inert in a checkout with
no origin** — deliberately, because the alternative is accusing a ticket of being misfiled on no
evidence. A repo without a remote gets no protection here.

### The project config: two levels

Documents and the shared config live per project, never per repo (`guides/documentation.md`).
The project root is `workspace.path` (its main checkout; a sub-folder of a repo stays a
sub-folder), else the repo's own main checkout; its `.claude/workflow/project.json` is versioned
there. `wf_config` is the one read path: the project file as the base, the repo's `config.json`
on top, deep-merged in one `jq` call (arrays whole, `null` unsets), with the backlog keys
(`tech_debt_log`, `backlog.files`) taken from the project alone and `workspace` from the repo
alone. Reads are silent; `wf_project_check`, which `context` and `/wf` run, says what is in use
and everything wrong with it.

Which copy: the main checkout's by default. A linked worktree, or the main checkout on a branch
other than the base (whose default is then the base's committed blob), may hold one that differs;
the ticket chooses it with `project_config: "branch"` in its `state.json`. The pure rule is
`_wf_project_pick`. Resolving the ticket reads the config under a *bootstrap rule* (the working
file at the project root, no blob, no choice) so the choice cannot decide which ticket it belongs
to, and so the status line and the guard (`config-main`) bind the ticket `context` finds, except one
recorded on a default branch, which only `context` takes from there. Location
facts are cached per process by `$PWD`, the copy in use by `$PWD` and ticket; content is never
cached except a blob's text, immutable by sha.

### `related_projects`

Entries are local checkouts addressed by a path relative to the project root: `{name, path,
description?}`. Not URLs. The field exists so a later stage can Grep/Read the other project's real
source instead of assuming its behaviour, and a URL cannot be read from disk — which is why
`related-check` rejects a non-object entry or one with no `path` rather than skipping it. A skipped
entry made a broken config indistinguishable from an empty one, and the stages that consume the
field read `.path`, found nothing, and carried on as if there were nothing to verify.

`related_projects` is a repo key: each repo names the checkouts its own code talks to, resolved
from its main checkout. It does not describe the project; the project is its workspace, and the
repos of a workspace find each other through its registry. A shared list can still be set in
`project.json` and a repo's own array replaces it whole.

`/wf-analyze` resolves these contracts once into `{workflowDir}/contracts.md`, recording both sides
with `file:line`; `review-plan`, `mr-review` and `validate` read that file instead of re-deriving it.

`wf_base` is the clearest case for why this matters: it used to be different prose in four files, one of which hardcoded `develop` regardless of the project's actual base branch.

### Workspaces: the project root, and one slice per repo

Every project has a workspace: the folder its documents and `project.json` live in, a repo of its
own, a folder that is not git, or, for a single-repo project, the repo itself. A repo points to it
with `"workspace": {"path": "../.."}` in its own `config.json`; that is all the project level
needs, and `workspace-check` reports such a workspace as `(project only: no Spec Kit, no slices)`.

On top of that, a workspace may be a Spec Kit repo that specifies features across repos.
A feature that spans repos is specified once, in a **workspace repository** — a Spec Kit repo with
`specs/NNN-feature/{spec,plan,tasks}.md` and a registry of its repos and contracts — and built as one
**slice** per repo, in merge order, contract owner first. Each slice runs that repo's own workflow:
its own `config.json`, base branch, checks and MR. The workflow does not drive several repos from
one place; it makes each repo's workflow aware that its ticket is part of a larger feature.

A repo joins slices with a `key` as well: `"workspace": {"path": "../..", "key": "fe"}`. The key is
the repo's name in the workspace registry and plans. From there:

- **Ticket.** The feature branch `NNN-name` is the same in every repo, so the branch alone cannot
  say which slice a checkout is; the key from config does: ticket `NNN-<key>`, source `slice`. The
  ticket directories stay in each repo — `specs_root` is not shared — because two slices record
  the same branch, and a shared root would let one repo's `state` lookup find the other's ticket.
- **Input.** `wf-lib.sh slice` prints the spec's location and only this repo's slice of `plan.md`
  and `tasks.md` (the `Slice …` heading naming `` `NNN-key` ``). `/wf-refine` writes the
  refinement from it instead of refining again; analyze, review-plan and mr-review check against
  it. The spec is the source of truth: a deviation goes back to the workspace, so every slice sees it.
- **Order.** `enter-stage implement` warns when the slice's *Depends on* names a slice the plan's
  *Delivery tracking* does not record as merged. It warns and never blocks: the table may be stale.
  `context` warns when the spec is not on the workspace's main branch yet.
- **Delivery.** For a slice, the plan's *Delivery tracking* is the tracker: `tracker-notice` asks to
  set the slice's row (in progress, in review with the MR, merged) instead of moving a tracker
  ticket, and `tracker-done` records it as for any ticket. A slice ticket is never a tracker key.
  The workspace is another git repo, so that edit is committed there.

`wf-lib.sh workspace-check` (run inside `context`) verifies the path resolves and, when there is a
`key`, that it is a Spec Kit workspace whose registry (`.specify/memory/registry.md` or `repos.md`)
lists the key.

Not covered yet: a machine-readable delivery file (`delivery.json`, as booking-center-specs keeps),
and a slice that also has a tracker ticket of its own.

## The review-plan gate

`hooks/wf-gate.sh` (`PreToolUse`) is the first mechanism in the system that can block. `wf-review-plan.md` says "NUNCA pasar a implementación sin respuesta explícita" — that's an instruction, obeyed nearly always. The hook enforces it: while a ticket sits at `stage: review-plan` without `approved: true`, edits to code are recorded or refused.

It deliberately breaks `wf-telemetry.sh`'s "never interrupt" principle, so its blast radius is contained by design — hooks live in the global `settings.json` and run in *every* project:

1. Exits silently when the repo has no `.claude/workflow/state.json`.
2. Fails **open** on any error (no `jq`, corrupt JSON, no git). Blocking because of a bug is worse than not blocking.
3. Ships in `observe` mode: emits `gate_would_block` to `events.jsonl` without preventing anything. `WF_GATE=enforce` turns on blocking; `off` disables it.

**Blocking is verified, not assumed** (2026-08-10). The unit tests only prove the script returns 2; whether the harness *honors* that was an open question. Confirmed end to end: with a ticket at `stage: review-plan` and `approved: false`, a `Write` to a non-excluded path was refused by the harness with the hook's stderr surfaced as the tool error. So `enforce` is a real gate, not a decorative one.

It stays in `observe` regardless until real `gate_would_block` events show it fires where intended and nowhere else — the risk was never that it fails to block, it's that it blocks the wrong thing across every project on the machine.

Artifacts of the workflow itself (`.claude/**`, `docs/**`, `*.md`) are always allowed — adjusting the plan during its own review is the work of that stage, not an escape from it.

## Install circuit

`install.sh` copies repo → `~/.claude/`. The reverse direction does not exist, so anything edited under `~/.claude/` is lost on the next install. Two commands used to edit there (`/wf-retro`, `/wf-improve`), which is how `wf-commit.md` and `wf-deploy.md` ended up installed with no source in the repo.

The circuit is now closed in three places:

| Mechanism | What it guarantees |
|---|---|
| `repo_path` in the global config, merged on every install (not skipped when the file exists), always the main checkout — from a worktree, the git common dir without `/.git`, the rule of `ws_main_of` and `wf_main_root` | `/wf-retro` and `/wf-improve` know where the source lives and edit there, then reinstall; a worktree's path would vanish with its ticket |
| An install stops off `main`: a work branch, or HEAD ahead of or behind the local `origin/main` ref (no fetch). It asks `[y/N]` in a terminal and exits 2 without one; `--force` / `WF_INSTALL_FORCE=1` skip it | An install mirrors the checkout, so one from a work branch would drop from the `CLAUDE.md` block and from `~/.claude/` whatever only main has. `/wf-retro` and `/wf-improve` report the exit 2 instead of forcing |
| `install.sh --check` | Reports drift without writing: differing files, missing files (the page templates under `~/.claude/workflow/templates/` included), and `wf-*` installed with no source in the repo |
| The `CLAUDE.md` block is regenerated between its markers on every install | The global command list can't go stale forever. Content outside the markers is never touched |

Every workflow change is recorded in `~/.claude/workflow/improvements.md` with its evidence. Per brainstorm §0: no evidence, no change.

### Versioning

`VERSION` + `CHANGELOG.md` + a git tag per release. Semver applies to the **workflow contract**: the commands, the config schema, and the scripts commands invoke by fixed path. A major bump means an existing project's `config.json` needs attention.

`install.sh` stamps `installed_version` and `installed_commit` into the global config. They separate the failure modes the file comparison can't tell apart:

| Signal | Means | Told by |
|---|---|---|
| commits in `installed_commit..origin/main` that touch installed files | `main` has something new; without the commit, a newer `VERSION` there | `wf_version_notice` |
| `installed_version` ≠ `VERSION` | edited or pulled the repo, never reinstalled; or the checkout is behind what `/wf-update` installed | `install.sh --check` |
| `HEAD` behind `@{u}` | someone pushed, never pulled | `install.sh --check` |

`wf_version_notice` in `wf-lib.sh` never looks at the checkout: `/wf-update` installs `origin/main` without moving it, so comparing with it offered an older version. Every stage command that starts with an active ticket gets it through `context`, which calls it first. `/wf` and `/wf-refine` run *before* a ticket exists — `context` exits 1 there — so they call `version-notice` directly. Between them that covers every way into the pipeline, which is the property that matters: the entry point is exactly where a stale install is still cheap to fix.

It was a `SessionStart` hook first, which would have covered every project on the machine. That doesn't work, and the failure is worth recording: **the hook fires — confirmed with a logging probe — but its stdout never reaches the terminal.** A notice nobody sees is not a notice, and depending on the model to relay what it read in context is the prose-as-mechanism pattern this system exists to remove. Moving it into `context` costs coverage outside the workflow and buys a notice that is actually visible.

It keeps the containment rules the hook had: no network call on the path (the `git fetch` is backgrounded at most once a day and only local refs are read), no output unless there is an action to take, silent and exit 0 on every error — including a `repo_path` that no longer exists.

`install.sh --check` reports its two signals on demand, and there it *does* fetch synchronously — an explicit check can afford to wait.

Note this is distinct from `improvements.md`: that records individual workflow changes with their evidence and lives per-machine; `CHANGELOG.md` records releases and lives in the repo.

`tests/test-install.sh` exercises all three against a sandbox `HOME`, so the real `~/.claude` is never touched: clean install, drift detection, `repo_path` merged into a pre-existing config, `CLAUDE.md` regenerated without disturbing content outside the markers, third-party hooks in `settings.json` surviving reinstall, the off-main guard (branch, detached HEAD, ahead, behind, the terminal prompt through `script`, a copy inside another repository) on a git sandbox, and `repo_path` from a worktree.

## `AGENTS.md`

`/wf-init` offers to generate an `AGENTS.md` at the project root alongside `config.json`. They're not redundant: `config.json` is this system's format, `AGENTS.md` is what other tools read (Cursor, Codex, Copilot). The commands section is generated from `checks`, so both stay on the same real commands — an `AGENTS.md` with invented commands is worse than none. If the file already exists, `/wf-init` offers to update it rather than overwrite.

## Adding new agents

1. Create the agent file in the appropriate `agents/` subdirectory
2. Add the agent name to the `install.sh` copy step (it uses `find`, so no change needed)
3. Reference the agent in the relevant workflow command if it should be auto-suggested
4. Run `install.sh` to deploy
