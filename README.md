# claude-workflow

Automation system for the full development cycle in Claude Code. It covers everything from refining a ticket to reviewing the MR, with specialized agents per tech stack.

## Goal

One person runs several projects in parallel, each with its own Claude sessions, stepping in only
for decisions, with no important defect escaping and no finding lost.

- **User:** a developer who runs several projects at once (own and client work) with Claude Code.
  The workflow is installed once for all of them; config and sessions are per project and per repo.
- **Signals:** times the user had to ask for a step that should have run by itself (not measured
  yet); important defects found after the merge (not measured yet); iterations per ticket
  (recorded in `~/.claude/workflow/events.jsonl`).
- **What it does not do:** decide scope, priority or a merge for the user; run work unattended
  across projects; replace the project's tracker or CI.

Pending work is in [docs/backlog.md](docs/backlog.md).

## Installation

```bash
git clone <repo-url> ~/claude-workflow
chmod +x ~/claude-workflow/install.sh
~/claude-workflow/install.sh
```

This installs:
- `wf-*` commands into `~/.claude/commands/` (available in any project)
- Language agents into `~/.claude/agents/`
- Base config into `~/.claude/workflow/`
- A reference to the system in `~/.claude/CLAUDE.md`

To reinstall after changing the repo:
```bash
~/claude-workflow/install.sh
```

Install from `main`, level with `origin/main`. From a work branch, or a `main` ahead of or behind origin, `install.sh` explains what would be lost and asks before installing; without a terminal it installs nothing and exits 2. `--force` or `WF_INSTALL_FORCE=1` skip the check. Run from a worktree, it still records the main checkout as `repo_path`.

---

## Usage

### Full flow from scratch

The entry point is always `/wf`. It detects which stage you're in from what you describe:

```
/wf I have ticket BC-1429, we need to add a date filter to the bookings list
→ detects: Refinement
→ runs: /wf-refine

/wf the plan is ready, it's already been reviewed
→ detects: Implementation
→ runs: /wf-implement
```

### Calling a stage directly

You can also invoke each command directly if you already know what you need:

| Command | When to use it |
|---|---|
| `/wf-discover` | *(Trial)* Before the cycle, when you have a direction and not a ticket ("the match screens need work"): an area agent audits what exists, looks at comparable products and proposes three variants — safe, ambitious, disruptive — in `docs/discovery/`; you choose or mix them; the `product-owner` shapes the choice into a backlog item or a `/speckit-specify` input. Areas: `ux` today; `arch`, `platform` and `ml` planned — see `docs/plan-discovery.md` |
| `/wf-quick` | A small, well-understood change (a bug with a clear repro, a copy or style fix): triage against three criteria (no risk surface, ≤ 100 production lines / 3 files by default via `quick` in `config.json`, unambiguous behaviour), a short `quick.md` written before the code, the fix with a regression test, the project's checks, and the documents the change leaves outdated. Escalates to `/wf-refine` with `quick.md` as input when it outgrows the track |
| `/wf-refine` | Starting a new feature or ticket |
| `/wf-analyze` | When you need the technical plan |
| `/wf-review-plan` | To verify the plan before writing code |
| `/wf-implement` | To implement (also handles bugs/debugging) |
| `/wf-validate` | Post-implementation, before tests (includes a runtime validator over MCP) |
| `/wf-test` | To write tests, update the documents the change leaves outdated and run the pre-MR checklist |
| `/wf-test-env` | To test the running change like a QA with database access — in a test environment, the local stack or, read-only by default, production: a plan of cases to approve, data and permissions prepared with a way back, the browser with screenshots, and a numbered report by severity; then fixes and verification if asked. `--explain` and `--step` narrate it like `/wf-demo`. What each environment is comes from the project's `.claude/workflow/test-profile.md` |
| `/wf-commit` | To generate the commit message with ticket context |
| `/wf-deploy` | For commit+push, release branch and deploy |
| `/wf-mr-desc` | To generate the MR description |
| `/wf-mr-review` | To review an MR, code or spec, with the mode detected from the changed files (`--spec` / `--code` force it; `--followup <MR>`: check the answers to your own comments; `--followup --code-review <MR>`: also check the new commits for bugs) |
| `/wf-retro` | When closing a ticket, to extract lessons learned |
| `/wf-jira` | To generate or enrich a Jira ticket |
| `/wf-daily` | To get what to say at the daily (with the technical decisions and captures to show, when there are any), or to record a note or a capture for it |
| `/wf-board` | To see the project's tasks as a read-only board in the browser: what is in progress, blocked, ready, to decide or parked, what frees the most, and a roadmap by lane, read from its markdown backlogs and wf tickets across the workspace's repos. To reprioritise, ask to edit the backlog; the board never writes (`guides/backlog.md`) |
| `/wf-deps` | To know how far the dependencies of one or more projects can be updated: what is behind or vulnerable, what can move now, what needs care, what is blocked and by what, and whether the tests would notice a break. Node (npm, pnpm), PHP (Composer, in Docker when there is no PHP) and Python. Read-only: it ends in a plan of batches and tickets |
| `/wf-sessions` | To see your Claude Code sessions by project, and to reopen the ones you closed together, for example before a reboot: in iTerm2 (a window per project, a tab per session) or, without it, each in its own Terminal window, a few at a time. Without opening Claude first: `~/.claude/scripts/wf-sessions.sh restore --dry-run`, then without `--dry-run` (macOS; `--app terminal` or `--app iterm` picks one) |
| `/wf-clean` | To see the worktrees tickets left behind: which are merged with nothing pending, which need a look and why (commits after the PR, a `.env` edited there, somebody else's commits on the remote), and which are in use. With your yes it removes the worktree and its local and remote branches: once for all the merged ones, one by one for the rest, and an edited `.env` can be copied to the main checkout first. Merges are asked to `gh` or `glab`, so squashes count too. Also offered after a merge |
| `/wf-update` | To install the latest `main` of this repo in one step, for example after a merge. It works in a temporary worktree, so it does not matter which branch your checkouts are on, and it asks only when an installed file holds something `main` never had (edited by hand, or from a branch not merged) |
| `/wf-ready` | To take a ticket's MRs out of draft and announce them in the team's chat, one short line per MR |
| `/wf-demo` | To show a change live, step by step and only its main flows, narrated like test-in-env's `--explain --step` (banner, chat line and Seguir/Repetir/Saltar/Parar buttons per step); `--voice` says it aloud into a call for someone who cannot see the screen, `--listen` takes spoken commands ("Cristina, seguí"), `--run` goes straight through |

### Quick flow (small changes)

```
/wf-quick   → triage (3 criteria) → quick.md → CHECKPOINT → fix + regression test → checks → docs
     ↓                       ↘ outgrows it (size, risk surface, open question) → /wf-refine
/wf-commit → /wf-deploy or /wf-mr-desc
```

### Typical flow

```
/wf-refine   → defines scope and DoD
     ↓
/wf-analyze  → explores the codebase, generates plan.md
     ↓
/wf-review-plan  → verifies the plan → CHECKPOINT (explicit approval)
     ↓
/wf-implement    → implements in groups, with checkpoints
     ↓
/wf-validate     → (optional) validation gate per category
     ↓
/wf-test         → tests + pre-MR checklist
     ↓
/wf-test-env     → (optional) the running change, tested like a QA in an environment
     ↓
/wf-mr-desc  → MR description
/wf-mr-review → code review
     ↓
/wf-retro    → (optional) retrospective → improves the workflow
```

### Runtime validation

`/wf-validate` proposes the checks of `guides/checks.md` that apply to what the diff touches (the interface, an endpoint, stored data, permissions, personal data, a translated text, a contract, a call to another system, a new dependency), and offers a `📱 Runtime` validation alongside them. It brings the app up over MCP (`metro` for React Native, `claude-in-chrome` for web), navigates to the affected screen and observes state, network and console.

It's for what a diff can't show: an ordering between effects, state left inconsistent when returning to a screen, a request that fires twice. It requires the app to be running — if no MCP is available it says so, rather than declaring validated something it never observed.

### Code review

`/wf-mr-review` delegates the generic pass to `/code-review high` (bugs, simplification, reuse, efficiency) and keeps what no generic reviewer can do: contrasting against `plan.md` and the acceptance criteria, contracts with `related_projects` verified against the other repo's actual code, and the repo's written architecture and scaffolding rules (layers, folders, naming, reuse first, ADRs), each finding citing the rule it breaks. In a Spec Kit repo, an MR that only changes specs is reviewed with a spec checklist instead: the Constitution Check against what the plan actually does, agreement between every artefact (the untouched ones too), the plan's claims checked against the real code, one owner per contract, and the other open MRs that touch the same spec or contract.

### Review rounds

What gets fixed after a review is reviewed too, without asking: each round fixes, commits and runs `/code-review` on only what changed since the last reviewed commit. Two rounds by default, up to four while something important keeps turning up. It stops to ask when the same lock or race needs a second fix, when a fix would change what was agreed, or at the fourth round, and asks once at the end for the push and the merge. `wf-review.sh status` shows the record; the rule is in `guides/review-rounds.md`. Before `gh pr merge` or `glab mr merge` runs, `hooks/wf-merge-check.sh` reads that record for the PR's branch and asks when the cycle is open, a commit or an important finding is left, no review is recorded, or the PR cannot be resolved (`WF_MERGE_CHECK=ask|observe|off`).

What the ticket's spec promises is compared with what the branch delivers before the merge. Claude does it (`guides/spec-comparison.md`) against the refinement and the plan, or `quick.md` on the quick track, and `wf-compare.sh` keeps the result. Something missing, or added without approval, is yours to decide: complete it, move it to the backlog or accept it. When only the described solution changed, Claude corrects the spec and says so in one line. The same hook asks, in the same dialog, when the spec was not compared, when code or tests changed since, or when a difference is not decided. A branch that changes only documentation (`weight_docs`) is not asked about.

### Debug mode

`/wf-implement` automatically detects when there's a bug or error:

```
/wf-implement there's a 500 on the login endpoint when the email doesn't exist
→ debug mode activated
→ diagnosis first, then a plan, then a checkpoint before touching code
```

---

## Language agents

Agents are domain experts invoked on demand. They don't load context automatically — zero cost in projects that don't use them.

### React Native

| Agent | When to use |
|---|---|
| `rn-architect` | Component design, structure, refactors |
| `rn-debugger` | Errors in hooks, sagas, components (JS/TS) |
| `rn-performance` | Re-renders, memoization, FlatList, selectors |
| `rn-testing` | Unit tests (slices), integration tests (sagas) |
| `rn-uiux` | Layout, styling, accessibility, StyleSheet |
| `rn-bridge` | Native crashes (iOS/Android), NativeModules |

### React

| Agent | When to use |
|---|---|
| `react-architect` | Components, hooks, state management, Next.js |

### Shared

| Agent | When to use |
|---|---|
| `typescript-architect` | Complex types, generics, Zod, narrowing |
| `backend-api` | REST contract design, auth, responses |

### Python

| Agent | When to use |
|---|---|
| `python-architect` | FastAPI, Pydantic, async, project structure |

### Laravel / PHP

| Agent | When to use |
|---|---|
| `laravel-architect` | Controllers, services, Eloquent, Form Requests |

### ML / CV

| Agent | When to use |
|---|---|
| `ml-architect` | Inference pipeline design, component interfaces, model adapters, event-driven ML systems |
| `ml-evaluator` | Ground truth comparison, detection/tracking metrics, failure cases, threshold tuning |
| `ml-testing` | Testing ML pipelines without GPU, `MockModelBackend`, event contract tests, fixture-based tests |
| `cv-engineer` | Video/frame processing, object detection/tracking, trajectory analysis, camera calibration |

### Team (trial)

**On trial** — kept only if they pass the gate in `docs/plan-discovery.md`. They complement wf; none replaces a stage. They report to the session, which is the developer and the only one that writes code.

| Agent | When to use |
|---|---|
| `discovery-ux` | Launched by `/wf-discover ux`: audit of screens and flows, comparable products, three variants |
| `product-owner` | Shape an idea or a discovery proposal (problem, value, scope, acceptance criteria), prioritize across lanes, accept a delivery |
| `project-manager` | Status across repos (backlog, branches, MRs, wf state), sequencing, blockers, the single next step. Inside one project; `/pm` stays the cross-client layer |

The user's role: co-creator in discovery, sponsor who approves scope and priority, and the one who accepts the delivery. The why and the versions ahead: `docs/plan-discovery.md`.

**Decision tree for RN:**
```
Is it a crash with a native stack trace (Swift/Kotlin)?  → rn-bridge
Is it a JS error in hooks, sagas, or components?         → rn-debugger
Is it a structure or design problem?                     → rn-architect
Is it slowness or re-renders?                            → rn-performance
Is it visual, layout, or styling?                        → rn-uiux
Is it tests?                                             → rn-testing
```

---

## Per-project configuration

Two levels, both optional, read merged by every command (`wf-lib.sh config <key>`):

- **`<project root>/.claude/workflow/project.json`** — what the project's repos share, versioned in
  its workspace (for a single-repo project, the repo itself): `tracker`, `ticket_pattern`,
  `language`, `models`, `ready`, `backlog`, `tech_debt_log`, `prod_hosts`…
- **`.claude/workflow/config.json`** in each repo — its own: `stack`, `checks`, `base_branch`,
  `worktree`, `related_projects`, `workspace`…

The repo's file sits on top and may override any key (deeply: one leaf of `tracker` is enough;
`null` unsets one) except the backlog keys, which come from the project alone once it has a
`project.json`. The main checkout's copy is read; a branch or worktree whose copy differs is told
and the ticket can choose it. Which key goes where, and where documents go:
`guides/documentation.md`. A repo's config:

```json
{
  "stack": "React Native + TypeScript",
  "base_branch": "develop",
  "language": "en",
  "related_projects": ["backend-project-name"],
  "checks": {
    "lint": "npm run lint",
    "types": "tsc --noEmit",
    "test": "npm test"
  },
  "dod_checklist": [
    "Tests written and passing",
    "i18n keys added"
  ],
  "tech_debt_log": "docs/tech-debt.md"
}
```

The commands read the config to adapt the DoD, know about related projects and understand the stack. `/wf-init` generates it by detecting all of this from the project, and offers the `project.json` with the shared keys. A command reads keys with `wf-lib.sh config`, never by opening `config.json`: a key in `project.json` is invisible to the file.

**`workspace`** — the project's workspace, where its documents and `project.json` live: `{"path": "../.."}`, relative to the repo's main checkout (a repo key only: it locates the project). With a `key`, for a Spec Kit workspace that specifies features across repos and splits each into one slice per repo: `{"path": "../..", "key": "fe"}`, this repo's key in its registry. The feature branch `001-name` then resolves to the slice ticket `001-fe`, `/wf-refine` starts from that slice of the workspace plan, and the plan's *Delivery tracking* takes the tracker's place. See `docs/architecture.md` → *Workspaces*.

**`worktree`** — what a ticket's worktree needs that git does not bring: `{"copy": [".env", "ios/config.xcconfig"], "install": "pnpm install --frozen-lockfile"}`. `wf-lib.sh worktree-new <ticket>` copies the untracked files under each `copy` path from the main checkout when they are absent, and `--install` runs `install` in the worktree with `WF_MAX_WORKERS` exported (`/wf` does it in the background). List config files, not dependency or data folders: they are copied file by file.

**`branch_pattern`** / **`branch_pattern_no_key`** — how `wf-lib.sh branch-name` names a ticket's branch, with `{ticket}`, `{slug}` and `{type}`: `branch_pattern` for tickets with a tracker key (default `{ticket}-{slug}`), `branch_pattern_no_key` for QUICK tickets and projects without a tracker (default `{type}/{slug}`).

**`backlog`** — the files `/wf-board` reads: `{"files": ["docs/backlog.md", {"path": "docs/BACKLOG.md", "lane": "research"}]}`, paths from the project root (the repo's main checkout when there is no `project.json`). Without it the board looks in `docs/backlog/*.md`, `docs/backlog.md`, `docs/BACKLOG.md` and `BACKLOG.md`; `tech_debt_log`, when the file exists, is read as one more. `lanes` (lane → % of time) in the project root's config draws the roadmap's shares. The format, a heading per task with `Status`, `Horizon`, `Lane` and `Depends on`, or the checkbox lists of a lab notebook read as they are, is in `guides/backlog.md`. The page goes to `~/.claude/workflow/boards/<project>-<hash>.html`, never into a repo, in the global `language` if set, else the one most repos use.

`/wf-init` also offers to generate an **`AGENTS.md`** at the root. It isn't redundant with `config.json`: the latter is this system's format, while `AGENTS.md` is the one other tools read (Cursor, Codex, Copilot). The commands come from `checks`, so both files point at the same real commands.

**`checks` vs `dod_checklist`.** Every DoD item that can be expressed as a command should live in `checks`. `/wf-validate` runs them **before** launching an agent: if the linter fails, there's no point spending an agent to opine on the same thing, with a chance of a false positive on top. `dod_checklist` is left for what genuinely requires judgment.

**`models`.** Which model runs each delegated piece of work.

`analyze`, `review-plan`, `validate` and `mr-review` default to `opus` — they decide what gets built and catch what the implementation got wrong. Writing it down is the point: without it the agent inherits whatever your session is set to, so the quality of `plan.md` would depend on an unrelated toggle.

`mr-desc`, `commit` and `test` default to `sonnet`. Those three are delegated to an Agent on purpose: writing an MR description, a commit message or a test against an agreed gap is bounded work with a checkable result, and moving it out of the session also stops the full diff from occupying your context window. The deciding half of each — which gaps matter, adjusting the wording, confirming the commit — stays with you.

`WF_MODEL=opus` overrides everything for one invocation.

`/wf-implement` can't be routed — it runs in your session, and the checkpoints and back-and-forth are the point of the stage. So it advises instead: at Step 0 it tells you whether the plan is solid enough to implement on a smaller model (approved, complexity ≤ 3, sister feature found) and leaves the switch to you. It records which model actually did the work, so `wf-stats.sh models` can answer whether the smaller model cost re-entries — comparing only tickets that had a strong plan, since mixing in the hard ones buries the answer.

**`language`.** The language the commands address you in (`en` by default; set `"es"` for Spanish). It governs only what's spoken on screen — **everything written to disk is always in English**, regardless of this value: commit messages, plan.md, code, docs. The two are separate on purpose: a conversation has one reader, while a file gets read by other people and other tools long after the session ends. The one exception is `/wf-board`'s page, which has one reader too: it lives outside every repo, on this machine, and follows `language` in the global `~/.claude/workflow/config.json` when that is set, else the language most of its repos use. So does `/wf-board`'s chat. The global key is read by `/wf-board` only; every other command uses the project's.

**`base_branch`.** Each command used to resolve it on its own, and `/wf-refine` had `develop` hardcoded, which broke in any repo on `main`.

If a change touches state shared with a `related_project` (e.g. an object in sessionStorage that an external repo also reads), `wf-analyze` greps that project's local path to confirm the real behavior instead of assuming it, and `wf-review-plan`/`wf-validate`/`wf-mr-review` block the "APPROVED" if that verification wasn't done.

### A ticket's feature

A ticket can belong to a **feature**: the spec all its tasks come from (`specs/001-match-setup`) or, in a project without specs, its tracker epic. The status line shows it next to the ticket, `AUTH-1 ‹ 001-match-setup`, so with several sessions open you can tell which feature each one is on. Short tasks have none and show nothing extra.

- A workspace slice (`001-fe`) needs nothing: its spec folder is its feature.
- Any other ticket gets it once, from its checkout: `wf-session.sh feature 001-match-setup`, or `wf-session.sh feature BC-1100 "Checkout redesign"` for an epic. Use `--ticket <ticket>` from elsewhere, and `feature --clear` to drop it. `/wf-refine` asks for it when the project has specs, and `/wf-quick` and `/wf-jira` record the epic of a Jira issue.
- `wf-session.sh tickets` lists the project's tickets with stage, branch and feature. `--feature 001` filters by feature (a prefix is enough), and `--feature none` lists the tickets that have no feature.

It is stored as `feature` in the ticket's `state.json`.

### Ready tabs

With several sessions open, the tab of one that waits for you is marked. When Claude finishes a turn or asks for something, `hooks/wf-ready.sh` rings the terminal bell and, in Terminal.app, puts 🟢 at the start of the tab title. While that tab is out of sight the mark blinks 🟢/⚪; once you look at it, it stays still, and the next prompt clears it. `install.sh` registers it; there is nothing to set up.

To change it, add `ready` to the global `~/.claude/workflow/config.json` (every key is optional):

```json
{
  "ready": {
    "enabled": true,
    "tab_mark": true,
    "mark": "🟢",
    "mark_off": "⚪",
    "blink_secs": 900
  }
}
```

| Key | Default | What it does |
|---|---|---|
| `enabled` | `true` | `false` turns the whole hook off, bell included |
| `tab_mark` | `true` | `false` keeps the bell and leaves the tab title alone |
| `mark` / `mark_off` | `🟢` / `⚪` | The two states of the blink |
| `blink_secs` | `900` | How long it blinks if you never look at the tab; `0` for a steady mark |

The bell can also bounce or badge Terminal's Dock icon: Terminal → Settings → Profiles → Advanced → Bell. If you hear two sounds, untick *Audible bell* there. Terminal.app cannot colour a tab, so the title is the most visible mark it allows. In other terminals only the bell rings.

### Agents with project context

To override a global agent with project-specific context, create `.claude/agents/rn-architect.md` (or whichever applies) in the project. Claude Code will use the local one instead of the global one.

---

## Workflow state

It supports multiple tickets in parallel. The root state only records which one is active; each ticket has its own folder:

```
.claude/workflow/
├── state.json                    ← { "activeTicket": "BC-XXXX" }
├── BC-XXXX/
│   ├── state.json                ← current stage, progress, saved branch
│   ├── refinement-summary.md     ← output of /wf-refine
│   ├── plan.md                   ← output of /wf-analyze
│   ├── review-findings.md        ← output of /wf-review-plan
│   ├── reviews.jsonl             ← review rounds: what was reviewed (wf-review.sh)
│   └── spec-checks.jsonl         ← the spec compared with what was delivered (wf-compare.sh)
└── BC-YYYY/
    └── state.json
```

`/wf` with no arguments shows a dashboard with every active ticket and its stage:
```
📋 Tickets:
  BC-XXXX  [stage]   ✅ [completed]   🎯 ← active
  BC-YYYY  [stage]   ✅ [completed]
```

To change the active ticket:
```
/wf BC-YYYY
```

To start from scratch (deletes the root `state.json`):
```
/wf reset
```

**Retroactive ticket:** if you activate a ticket that already has code commits on the branch but no `plan.md` (a ticket created after implementing), `/wf` offers to skip refine/analyze/review-plan instead of forcing the full flow — it asks for confirmation and starts directly at `implement`/`validate`.

**Branch mismatch:** if the current branch doesn't match the active ticket, `/wf` doesn't just warn — it offers to `git checkout` the branch saved from a previous session, or to create a new one (`{ticketId}-{slug}` from the base branch), with confirmation before running anything.

**Ticket in a worktree:** when the ticket's code is in a worktree, or this checkout holds other work and a worktree is created, `/wf`, `/wf-quick`, `/wf-refine` and `/wf-implement` offer two exits: continue in this session, by typing the `/cd <path>` they show, or open another one there. A session that already works on another ticket is not moved. `~/.claude/scripts/wf-sessions.sh on <ticket>` says which other open sessions are on a ticket.

---

## Continuous improvement

The system improves itself via `/wf-retro` and `/wf-improve`:

1. Analyzes the session (rework, friction, iterations)
2. Cross-references the history in `~/.claude/workflow/flow-history.json`
3. Proposes concrete changes to the commands
4. Applies the changes with your approval

### What the data says

The commands record semantic events via `wf-event.sh` as they run: which defect appeared, which stage originated it, who caught it, what was decided. `wf-stats.sh` queries them:

```bash
~/.claude/scripts/wf-stats.sh              # summary
~/.claude/scripts/wf-stats.sh origins      # which stage originates the most defects?
~/.claude/scripts/wf-stats.sh leak         # how long does each one take to be caught?
~/.claude/scripts/wf-stats.sh detection    # are the gates degrading?
~/.claude/scripts/wf-stats.sh categories   # what repeats across 3+ tickets?
~/.claude/scripts/wf-stats.sh coverage     # is the log losing causes?
```

Two things the script does on purpose: it **always shows the sample size**, and it **refuses to conclude below 3 tickets** — it prints the numbers with an explicit warning instead of a conclusion. A percentage over 2 tickets is noise, and presenting it bare invites acting on it.

`coverage` is the one that audits the log itself: a re-entry recorded by the hook with no `finding` explaining it means the cause was lost. That number is the reason for having two capture layers.

**Wait until you have data.** At the time of writing, `events.jsonl` is empty — telemetry fills itself in as you run stages. Wiring `/wf-retro` to queries over an empty file would give a worse result than its current session analysis.

**The repo is the source of truth.** Changes are applied to `{repo_path}/commands/`, recorded with their evidence in `~/.claude/workflow/improvements.md`, and only then reinstalled. `repo_path` is written by `install.sh` into the global config.

Never edit `~/.claude/commands/` directly: it's an installation target and every change made there is lost on the next `install.sh` run.

To verify that the repo and the installed copy match:
```bash
~/claude-workflow/install.sh --check
```

---

## Versions

`VERSION` holds the current one, `CHANGELOG.md` records what changed in each. Versioning is semver applied to the *workflow contract* — commands, config schema, and the scripts commands call — so a major bump means an existing project's `config.json` needs attention.

`install.sh` stamps `installed_version` and `installed_commit` into the global config, which is what makes it possible to tell "`main` has something new" from "I'm up to date" without any network call.

**You get told automatically**, at the top of any `/wf-*` command:

```
$ /wf-analyze
⬆️  claude-workflow v0.5.2 available (v0.5.0 installed), 12 new commit(s) in main
   → /wf-update

ticket=MA-812  stage=analyze  base=development
```

It compares what is installed with `origin/main`, which is what `/wf-update` installs, whatever branch the checkout is on, and counts only the commits that touch installed files. An edit in the repo not reinstalled yet is told by `install.sh --check`, not here.

It never makes a network call on that path — the `git fetch` is spawned in the background at most once a day, and only local refs are read, so a slow or unreachable remote can never hold up a command. It prints nothing when there's nothing to do, stays silent on every error, and honors `WF_VERSION_CHECK=off`.

> This started as a `SessionStart` hook, so it would show up in every project. That doesn't work: the hook fires — verified with a logging probe — but its stdout never reaches the terminal. The tradeoff is deliberate: you only see the notice while actually using the workflow, and in exchange it's a notice you can actually see.

For the full picture on demand:
```bash
~/claude-workflow/install.sh --check     # files, version, and status vs origin
```

---

## Repo structure

```
claude-workflow/
├── README.md
├── VERSION             ← current version, stamped into the global config on install
├── CHANGELOG.md        ← what changed in each release
├── install.sh          ← installs; `--check` reports divergences without writing
├── commands/           ← the wf-* commands
├── hooks/
│   ├── wf-telemetry.sh ← mechanical capture of the cycle → events.jsonl
│   ├── wf-gate.sh      ← the review-plan checkpoint, as a mechanism
│   ├── wf-prod-guard.sh ← asks before a request that writes, from page JavaScript or to a production host
│   └── wf-merge-check.sh ← asks before merging a PR whose review or spec comparison is incomplete
├── agents/
│   ├── react-native/   ← rn-architect, rn-debugger, rn-performance, rn-testing, rn-uiux, rn-bridge
│   ├── react/          ← react-architect
│   ├── python/         ← python-architect
│   ├── laravel/        ← laravel-architect
│   ├── shared/         ← typescript-architect, backend-api
│   └── ml/             ← ml-architect, ml-evaluator, ml-testing, cv-engineer
├── scripts/            ← wf-lib, wf-diff, wf-checks, wf-event, wf-stats, wf-resources, wf-clip, wf-review, wf-compare,
│                          wf-board (+ wf_board_*.py: the board's pure rules), wf-deps (+ wf_deps_*.py),
│                          wf-sessions, wf-clean (+ wf_clean_*.py), wf-update
├── templates/          ← installed to ~/.claude/workflow/templates: backlog.md, wf-board.html
├── tests/
│   ├── test-install.sh ← validates install.sh against a sandbox HOME
│   ├── test-scripts.sh ← validates the scripts and the gate against a temp repo
│   ├── test-review.sh  ← validates wf-review (`test-review.sh <section>` runs one)
│   ├── test-compare.sh ← validates wf-compare, the spec against what was delivered
│   ├── test-events.sh  ← validates wf-event and the 7 wf-stats queries
│   ├── test-deps.sh    ← validates wf-deps against temp projects and fake package managers
│   ├── test-board.sh   ← validates wf-board against temp workspaces (runs board_rules_test.py)
│   ├── test-clean.sh   ← validates wf-clean against throwaway repos and fake gh/glab (runs clean_rules_test.py)
│   ├── test-clean-remove.sh ← what wf-clean removes and copies: targets that move, runs cut halfway
│   ├── test-sessions.sh ← validates wf-sessions against invented transcripts, opening no window
│   └── test-session.sh ← validates wf-session and its hook
├── config/
│   └── workflow.json   ← global config template (repo_path)
└── docs/
    ├── architecture.md ← system design
    ├── brainstorm-metrics-and-complexity.md
    ├── plan-harness-migration.md   ← migration to a harness layer (in progress)
    ├── plan-model-routing.md       ← per-stage/per-agent model routing (done, 0.8.0)
    └── examples/       ← reference per-project overrides
```
