---
description: "Technical analysis of the codebase to plan the implementation. Runs in an isolated context via the Agent tool. Reads refinement-summary.md as input, generates plan.md as output."
allowed-tools: Read, Glob, Grep, Bash, Agent, TodoWrite
---

Your role is to prepare the technical analysis and launch a specialized agent to explore it in depth without polluting the main context.

## Step 0 — Ticket context

```bash
~/.claude/scripts/wf-lib.sh context          # ticket, dir, base, stage, branch, lang
~/.claude/scripts/wf-lib.sh enter-stage analyze
```

`context` creates the ticket's directory and returns `{ticketId}` and `{workflowDir}`. `enter-stage` records the entry while preserving `branch`, `notes`, `iterations` and `subtasks`, and validates the stage name against the system's single vocabulary.

If `context` fails, neither the branch nor any ticket's state names the ticket: ask "What's the ticket number? (e.g. BC-1234)" and retry with `wf-lib.sh context BC-XXXX` (`~/.claude/workflow/guides/ticket-resolution.md`).

**Language:** address the user in the language reported as `lang` by `context` (`en` by default). Everything written to a file — plan.md, design-decisions.md, code — is always in English.

## Step 1 — Gather context for the Agent

Read the following files (they'll be part of the Agent's prompt):
- `{workflowDir}/refinement-summary.md` → objective and DoD
- `.claude/workflow/config.json` → stack, related projects, DoD
- `CLAUDE.md` or `README.md` → project summary
- The project's top-level structure (a quick `ls`)
- `~/.claude/workflow/guides/responsibilities.md` → the design checks `R1`–`R7` the plan is built
  with, and the placement map they fall back on
- `~/.claude/workflow/guides/checks.md` → the catalogue of checks, picked by the surfaces the change
  touches; the plan answers the *Plan* part of each one that applies
- The repo's placement rules, if it has them: the architecture guidelines and ADRs that say where
  utils, hooks, components and adapters live (follow `CLAUDE.md`/`AGENTS.md` pointers to the file
  that holds them)

If `refinement-summary.md` doesn't exist, ask the user for a description of the task before continuing.

## Step 2 — Launch the analysis Agent

Use the **Agent tool** with the following prompt (interpolating the context you read):

**Pass `model` explicitly**, taking it from the `model=` line that `context` printed in Step 0 (or `~/.claude/scripts/wf-lib.sh model analyze`):

```
Agent(model: "<value from wf-lib>", prompt: ...)
```

Without it the agent inherits the session's model, which makes this stage's output depend on an unrelated setting rather than on a decision. The default is `opus`: this stage carries judgment the rest of the cycle rests on. A project can override it with a `models` block in `config.json`.


---
**AGENT PROMPT:**

You are a senior engineer doing the technical analysis to implement the following task.

**Task:** [contents of refinement-summary.md]

**Project stack:** [stack from the config]
**Working directory:** [cwd]
**Project summary:** [contents of CLAUDE.md/README.md]
**Responsibilities guide:** [contents of ~/.claude/workflow/guides/responsibilities.md]
**Checks catalogue:** [contents of ~/.claude/workflow/guides/checks.md]
**Placement rules of this repo:** [rule, one line — source path#section; or "none written"]

## Your analysis process

### 1. Find the "sister feature"
Search the codebase for an implementation similar to what needs to be done. If you find an analogous pattern, use it as the primary reference. Show the path you found.

### 2. Map the impact by layer
Identify which files/modules need to be touched in each layer:
- UI / components
- Hooks / services / business logic  
- State (Redux / Context / Zustand)
- API / endpoints
- Database / migrations
- Tests

### 3. Design the solution
Base it on the codebase's existing patterns (don't invent new conventions).

Then assign responsibilities with the guide's checks, before any file list is final:
- **Approach (R7):** state the approach in one line and the alternative you considered, with why
  you did not take it.
- **Per new or changed file (R1, R2):** its one responsibility. If a file would hold I/O, domain rules
  and parsing together, split it now. Keep the rules pure and the effects at the edges, so the rules
  can be tested without storage, network or a render.
- **Per new function (R3):** where it goes, by what it depends on, following the repo's placement
  rules first. Check the shared folders for an existing helper before adding one.
- **Per new hook or component (R4, R5):** its inputs. More than ~7, or callbacks of another unit, means
  it is driving that unit from outside: return data instead and let the owner apply it. A programmatic
  path (fill a form from data, restore state) does not go through the UI's event handlers.
- **Variants (R6):** a new variant of an existing piece extends it instead of copying it.

### 4. Surfaces and the checks they bring
Decide which surfaces of the checks catalogue the change touches (`ui`, `text`, `entry-point`, `data`,
`boundary`, `auth`, `personal-data`, `external-call`, `dependency`; `code` always), from what it changes, not from the folder it is
in. For every check that applies and has a *Plan* part, answer it in the plan: who may call a new
endpoint and what it rejects, what happens if this ships before its counterpart, how a list that
grows is bounded, which existing accessible component a new control reuses, who learns about a new failure, why a new
dependency is needed. A check with no
surface of the change is `N/A`, in one line with the reason.

### 4b. Decide every failure
For every new or changed call that leaves the code being changed — to the backend, another repo, a
third-party service, storage — decide what the code does when it is rejected (4xx), fails or does
not answer (5xx, timeout), returns an empty or unexpected body, and is cancelled or superseded by a
later call. Each cell says what happens (which message, what state is kept, whether it retries),
never "handled". Each row names the edge case of `refinement-summary.md` it implements; a row that
implements none is a behaviour nobody decided, so ask the user before writing it. Every row becomes
a test.

### 5. Identify risks
- Breaking changes to contracts
- Dependencies between subtasks
- Tech debt that must be recorded but NOT implemented now
- If the change reads state that anything else also writes (another process, session or async effect), or writes state that something else writes too or that the change itself writes from several processes, sessions or async effects — a file, a lock, a database row, shared storage — record it under *Risks and dependencies* in `plan.md`, one entry per piece of state: who writes it, what orders the change's writes against the other writers (the lock, queue or sequence that enforces it, or "nothing"), the possible races (a read before an unordered write included), and a tag: `concurrent-write` when the change writes it and nothing orders those writes against the other writers, `ordered-write` when something named does, `read` when the change only reads it. Step 3.5 scores from these tags.

### 6. Verify contracts with related projects (if applicable)
If the plan touches state, storage, or a contract that another project listed in `related_projects` (config.json) also reads/writes — e.g. shared sessionStorage, a field another repo also persists, an endpoint consumed by another frontend — **don't assume the behavior**: if that project has a local `path`, use Grep/Read to inspect its real source code (how it writes/reads that structure: merge or replace, which types, which format) before designing the solution. Treat the external project as a black box only if its `path` doesn't exist on disk or isn't accessible. Record in the plan what was confirmed this way (with file:line from the external repo) or what remains an unverified risk.

**A workspace slice** (`context` prints `slice=` and `spec_dir=`): the workspace plan already
decided the cross-repo part. Run `wf-lib.sh slice` and read the plan's *Contracts* table. The
contract changes, their owner and the merge order are settled there: this plan implements them
for this repo, citing the row it implements, and does not redesign them. The slice's *Approach*
and *Files likely touched* are the starting point — verify them against the code, and when the
code says otherwise, record the deviation in the plan and tell the user it has to go back to the
workspace spec. If this slice owns a contract, the plan includes updating its definition document.

Before assuming a risk is "can't be confirmed, it's an external repo", run something like:
```bash
grep -rln "<relevant key or symbol>" <path of the related_project>
```

### 7. Cross-reference the session history
Read `~/.claude/workflow/flow-history.json`. **If the `entries` array is empty, skip this step without comment** — that's the normal state until Phase 4 of `docs/plan-harness-migration.md` starts populating it, and it says nothing about this ticket.

If there are entries, look for ones whose `key_findings`/`anomalies` mention the same `related_projects` or the same kind of integration this ticket touches. If there are matches, cite them explicitly in the plan (risks section) — they're already-known bugs at that integration point, no need to rediscover them.

## Required output

Write TWO files in `{workflowDir}/`:

**`plan.md`** — only what the implementer needs to know:
```markdown
# Implementation plan — [task name]

## Reference sister feature
[path and brief description]

## Files to modify/create
| File | Change | Reason |
|---|---|---|

## Responsibilities
Approach: [one line] — alternative considered: [one line, and why not]

| File | Its one responsibility | New functions / hooks it holds | Why here (R3 or the repo rule, path#section) |
|---|---|---|---|

[hooks and components: their inputs, when there are more than a few]

## Failure handling
| Call | Rejected (4xx) | Fails or no answer | Empty or unexpected body | Cancelled or superseded | Implements (edge case) |
|---|---|---|---|---|---|

[or "No call leaves the code being changed"]

## Surfaces and checks
Surfaces: [code, ui, …]

| Check | How the plan answers it |
|---|---|

N/A: [checks with no surface of this change, and why]

## API contract (if applicable)
[endpoint, method, request/response]

## Contracts with related projects (if applicable)
[one line per contract, pointing at `contracts.md` for the evidence — or "no shared contracts"]

## Infrastructure
- [ ] [env var / migration / feature flag]

## Suggested implementation order
1. [step 1]
2. [step 2]

## Risks and dependencies
- [risk 1]
- [shared state, if any]: writers, what orders them, possible races — tag: concurrent-write | ordered-write | read

## Tech debt detected (do not implement)
- [debt 1]
```

**`contracts.md`** — written **only if `related_projects` is non-empty and this change touches a
shared surface**. This is the artifact every later stage reads instead of re-deriving the contract
from scratch. Re-deriving is not free and it is not reliable: the same cross-repo check has been
run three times in one ticket, twice from zero, each run re-discovering the same broken config path.

`~/.claude/scripts/wf-lib.sh related-check` must print no warning before you write a single claim
here. If a path does not resolve, **say so in this file and mark every claim about that repo
`NOT VERIFIABLE`** — never fill it in from notes, memory or a sister ticket.

A "shared surface" is any of: a key written to storage another repo reads (`sessionStorage`,
`localStorage`, shared search params), an endpoint or DTO field, a URL/deeplink built for another
app, an env var another repo consumes.

```markdown
# Cross-repo contracts — [task name]

## [shared symbol / storage key / endpoint]
**Our side:** `file:line` — [what we write/read, and when]
**Their side:** `repo/file:line` — [what they do with it]
**Status:** VERIFIED against real source | NOT VERIFIABLE — [why]
**Breaks if:** [the concrete change that would break the other side]
```

If nothing is shared, write the file with a single line: `No shared surfaces — nothing to verify.`
Later stages read that and skip their own external check instead of redoing the search.

**`design-decisions.md`** — context for the MR reviewer:
```markdown
# Design decisions — [task name]

## [Decision 1]
**Alternatives considered:** [A, B, C]
**Chosen:** [A]
**Why:** [reason]

## [Decision 2]
...
```

When you're done, say: "Plan written to {workflowDir}/plan.md, design-decisions.md and contracts.md"

---

## Step 3 — Checkpoint before closing

Read the generated `plan.md` and summarize it for the user.

Before considering the analysis finished, ask:
**"Does the analysis make sense? Is there anything to correct before moving to the plan review?"**

Wait for an explicit answer before suggesting the next step.

## Step 3.5 — Record the complexity estimate

Score the plan with the rubric in `docs/brainstorm-metrics-and-complexity.md` §5.2. **This is not new analysis work:** the seven dimensions were already resolved in the Agent's steps 1-6, this only formalizes them.

| Dimension | Values → points |
|---|---|
| Sister feature | found `0` / partial `3` / none `6` |
| Files to touch | 1-3 `0` / 4-8 `2` / 9-15 `4` / >15 `6` |
| Layers crossed | 0-1 `0` / 2-3 `2` / 4-5 `4` / 6 `5` |
| External projects | 0 `0` / 1 `3` / 2+ `5` |
| Shared state / races | no `0` / yes `4` |
| Gaps in the DoD | none `0` / minor `2` / major `5` |
| Infra (migration, env var, flag) | no `0` / yes `3` |

*Shared state / races* is `yes` when the change writes state that several writers can write concurrently with no defined order — several processes or sessions (a file, a lock, a database row), or async effects of one app racing on the same storage — even if step 5 found no race yet. Effects that only read a store, or write it in a defined order, do not count. In the plan, it is `yes` when *Risks and dependencies* has an entry tagged `concurrent-write` (step 5), and `review-plan` checks that each `ordered-write` names what orders it. This definition changed on 2026-12-16 (`docs/brainstorm-metrics-and-complexity.md` §5.2).

Mapping to points: 0-4→`1`, 5-8→`2`, 9-13→`3`, 14-19→`5`, 20-26→`8`, 27+→`13`.

```bash
~/.claude/scripts/wf-event.sh complexity_estimate \
  --raw_score [sum] --points [fibonacci] \
  --split_recommended [true if points >= 8] \
  --dimensions '{"sister_feature":{"value":"none","pts":6},"files":{"value":11,"pts":4},"layers":{"value":4,"pts":4},"external_projects":{"value":1,"pts":3},"shared_state":{"value":true,"pts":4},"dod_gaps":{"value":"none","pts":0},"infra":{"value":false,"pts":0}}'
```

Save the same thing to `{workflowDir}/complexity.json` so `/wf-retro` can close the (estimated, actual) pair without re-reading the JSONL.

Show the score to the user. **If it's ≥ 8, say so**: that's the threshold where the ticket becomes a candidate for splitting. Don't split automatically — just flag it.

> The thresholds are provisional and were chosen without data (§5.4). Today their only purpose is to generate the "estimated" side of the pair, to calibrate them at 15-20 tickets. Don't treat them as truth.

## Step 4 — Next step

If the user confirms, suggest: "Next: `/wf-review-plan` to verify the plan against the real codebase."
