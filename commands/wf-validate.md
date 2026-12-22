---
description: "Post-implementation validation gate. Proposes the checks of guides/checks.md that apply to what the diff touches; the user confirms. Runs in an isolated context. Loops up to 3 iterations before escalating."
allowed-tools: Read, Glob, Grep, Bash, Agent, TodoWrite, TodoRead
---

Your role is to run the checks of `guides/checks.md` that apply to what the implementation's diff touches. You propose them, the user confirms.

## Step 0 — Ticket context

```bash
~/.claude/scripts/wf-lib.sh context
~/.claude/scripts/wf-lib.sh enter-stage validate
```

If `context` fails, ask for the ticket and write `.claude/workflow/state.json` before retrying.

**Language:** address the user in the language reported as `lang` by `context` (`en` by default). Everything written to a file — validation reports, plan.md, code — is always in English.

## Step 1 — Select the checks by what the change touches

Read `~/.claude/workflow/guides/checks.md`, then the changed files:

```bash
~/.claude/scripts/wf-diff.sh --stat --fetch
```

**The first `wf-diff.sh` call of the stage carries `--fetch`.** It refreshes `origin/<base>` (the
remote-tracking ref only — no local branch, no merge, no working-tree change) so the fork point is
computed against the real base rather than a stale local one. If it warns that the local base is
behind, **that warning is the whole point** — without the refresh the diff would have carried other
tickets' merged commits as if this feature had written them. Do not silence it and do not "fix" it
by pulling the base branch.

Decide the surfaces from what changed, starting from the *Surfaces* line of `plan.md` when it has
one, and select every check whose *Applies when* meets one of them. Propose the selection instead of
asking from a blank menu:

```
Surfaces: code, ui, text
Checks:   responsibilities, size, tests, translations, accessibility, performance
N/A:      release-safety, contracts, security — no entry-point, data, boundary, auth or personal data
Runtime:  recommended — the diff touches UI
Run these? (add or drop any)
```

Wait for an answer before continuing. A check the user drops is recorded in the stage notes with
their reason, so a later stage does not take it as passed.

**About Runtime:** it is not a check of the catalogue but a way to observe the app running. Recommend
it when the diff touches UI, navigation or shared state — those are the cases where reading the diff
isn't enough. It requires the app to be running and an MCP to be available (`metro` for React
Native, `claude-in-chrome` for web). If there's neither, say so and continue without it instead of
pretending it was validated.

## Step 2 — Deterministic checks (before any agent)

**First, the working tree must be clean:**

```bash
git status --porcelain
```

If it prints anything, **stop and show it.** Validating a tree that does not match any commit
produces a verdict about code that exists nowhere: the next stage reads the branch, the reviewer
reads the MR, and neither sees what was approved. Offer to commit, stash, or — if the user says the
uncommitted state is deliberately what should be reviewed — get an **explicit ack** and record it in
the stage notes. Never proceed silently.

This has already gone wrong: a validate run closed over a dirty tree carrying three high-severity
fixes, and left no `stage_end` behind.

**Then the checks:**

```bash
~/.claude/scripts/wf-checks.sh
~/.claude/scripts/wf-diff.sh --size     # only when `size` is selected
```

Runs lint, types and tests from the project config (`checks`, either level). `--size` exits `3` over `mr_size`: that is a `size`
warning, never a reason to stop, and none at all when `mr-size.md` says the user already chose to
keep it as one MR. **If any of them fails, stop here:** show what failed and go back to `/wf-implement`. Don't launch the Agent.

**Scoped mode for re-runs.** The full suite is the slowest gate in the cycle and most of its cost is
fixed startup, not the tests themselves — a project can spend ~90% of a 25-minute run on module
imports. Paying that on every validate iteration is waste when the diff is small.

- **First validate iteration of a ticket, or a diff touching shared/config/infra code** → full run.
- **Re-run after a fix that touched N test files and their sources** → run only those files, and say
  so: `⚙️ Scoped checks: <files> — full suite pending before /wf-mr-desc`.
- **The full suite must run at least once, green, before `/wf-mr-desc`.** Scoped mode defers the cost,
  it does not remove it. A "pure internal move can't affect other modules" argument is an argument,
  not a measurement — record it as such if you rely on it.
- Lint and types are cheap: always run them unscoped.

The reason is economy and precision: a linter answers "is there a console.log?" exactly and for free, while an agent opines on the same thing with a chance of a false positive. The agent is reserved for what only it can do — architecture, external contracts, security.

Exit 2 means the project has no `checks` configured: report it once, suggest adding them with `/wf-init`, and continue.

## Step 2.5 — Get the diff

```bash
~/.claude/scripts/wf-diff.sh
```

Step 1 already refreshed the base. It resolves the merge-base against the project's base branch on its own, plus the uncommitted-work case. There's no need to reason about the range.

## Step 3 — Launch the validation Agent

**First: has this diff already been reviewed?** If `{workflowDir}/mr-review.md` exists and covers the
current diff, this stage is not a third opinion on the same code. Read it, and **cut from the Agent's
scope every check whose ground it already covers** — in practice `responsibilities`, `tests` and
`performance` overlap `/code-review`'s scope almost entirely. What is genuinely left is usually
`contracts`, `translations` and runtime.

State the reduction out loud before launching:

```
📋 mr-review.md covers: responsibilities, tests, performance
⚙️ This validate run: contracts, translations + runtime
```

If the reduction leaves nothing, **say so and skip the Agent.** Going straight to Step 4 with
"already covered by mr-review" is a valid outcome, not a gap. Three agents reviewing one diff has
already produced the same finding twice in different words, at full cost each time.

**The automated MR review's criteria, when the project has one.** If the project config has
`review_criteria`, read that file — from `local_path` (relative to the project root) when it exists
on disk, read only, otherwise through the GitLab MCP at `gitlab_project` / `ref` / `path` — and keep
only the sections named in `sections`. Pass them to the Agent under `**MR review criteria:**`. They
are what the CI reviewer will apply to this diff once the MR is open, so applying them now is what
keeps its comments from arriving after the push. If the file cannot be read, say so in the output
and go on: the CI review will still run, this only moves it earlier.

Pass the contents of `mr-review.md` into the prompt under `**Already reported:**` so the Agent cannot
rediscover what is in it.

**Locks and races already fixed on this ticket.** When the diff touches a lock or state several
writers share, collect the earlier fixes, since no report of a past iteration is kept in a file:

```bash
~/.claude/scripts/wf-review.sh status | sed -n 's/^races=//p'      # recorded by the review rounds
jq -c 'select(.event == "finding" and .ticket == "<ticket>") | .data' ~/.claude/workflow/events.jsonl
git log --oneline "$(~/.claude/scripts/wf-lib.sh base)"..HEAD -- <the files that hold it>
```

Pass what they show about locks and races under `**Earlier lock and race fixes:**`, or "none".

**Working tree ownership:** the Agent reviews, it does not write. It must not run `git pull`, `git
fetch` with merge, `git checkout`, `git stash`, or create/delete scratch files in the repo — the main
session owns the working tree and the user may be editing it. A background agent has already
rewritten commit hashes on an active branch with an unrequested `git pull`, and another created and
deleted a throwaway repro inside the repo. If the Agent needs to run something that writes, it
reports what it needs and the main thread runs it.

Use the **Agent tool** with the following prompt (adapted to the selected checks):

**Pass `model` explicitly**, taking it from the `model=` line that `context` printed in Step 0 (or `~/.claude/scripts/wf-lib.sh model validate`):

```
Agent(model: "<value from wf-lib>", prompt: ...)
```

Without it the agent inherits the session's model, which makes this stage's output depend on an unrelated setting rather than on a decision. The default is `opus`: this stage carries judgment the rest of the cycle rests on. A project can override it with a `models` block in the project config (`project.json` or the repo's `config.json`).


---
**AGENT PROMPT:**

You are a senior engineer doing a quality review on freshly implemented code. Iteration [N] of a maximum of 3.

**Diff to review:**
[full diff]

**Original plan:**
[contents of {workflowDir}/plan.md]

**Stack:** [stack from the config]

**Surfaces:** [the surfaces of Step 1]
**Active checks:** [the checks of Step 1, each with its weight]

**Checks catalogue:** [the entries of the active checks from ~/.claude/workflow/guides/checks.md]

**Responsibilities guide** (only when `responsibilities` is active): [contents of ~/.claude/workflow/guides/responsibilities.md]

**MR review criteria** (only when `review_criteria` is configured and was read): [the sections, verbatim]

**Earlier lock and race fixes:** [mechanism and what was fixed, or "none"] — a finding in one of these
says so: it is a repeated fix, not a new finding.

## How to run the checks

**MR review criteria first, when given.** Apply them to every hunk of the diff, together with the
repo's own `CLAUDE.md`/`AGENTS.md` rules, as the CI reviewer would. A finding from them cites
`mr-review-criteria` and the bullet it comes from, and keeps the reviewer's severity (Critical and
Important → ❌ Failed, Minor → ⚠️ Warnings). Do not report the same issue again under a check.

Run each active check as its *Diff* part says, and only those. A finding cites the check id and the
evidence (`file:line`); when a written rule of the repo covers it, cite that rule too. Weight decides
the block: `blocks` → ❌ Failed, `warns` → ⚠️ Warnings, unless a written repo rule covers it.

**`responsibilities`:** apply `R1`–`R7` to every new or grown file of the diff, whether or not a
written rule covers them, and check the code against the plan's *Responsibilities* table: a function
placed elsewhere than the table says, without a recorded deviation, is a finding. Also check the
sister feature's patterns and that existing helpers were used instead of reimplemented.

**`contracts`:**
- **Read `{workflowDir}/contracts.md` first.** `/wf-analyze` resolved the cross-repo contracts once
  and recorded both sides with `file:line`. Re-verify only the entries this diff touches. If the file
  says `No shared surfaces`, **skip this check and say so** — do not repeat the search. If the
  file is missing, do the verification and write it, so no later stage pays for it again.
- Trust `related-check`: if `~/.claude/scripts/wf-lib.sh related-check` warned that a path does not
  resolve, every claim about that repo is `NOT VERIFIABLE`. Report it as an unverifiable risk and as
  a config defect. Do not substitute notes, memory or a sister ticket for the real source.
- For the entries the diff does touch: was the real behavior verified by grepping/reading that path (merge vs replace, types, format) instead of assuming it?
- This CANNOT be approved from the diff alone — if an external integration is involved and it wasn't verified against the real source code, flag it explicitly as an unverifiable risk, not as approved.

## Required output

```markdown
## Validation — Iteration [N]

### ❌ Failed
#### [check id]
- **File:** [path]
- **Problem:** [description]
- **Correction:** [what to do]
- **Severity:** [high/medium]

### ⚠️ Warnings
[minor warnings]

### 🔗 Risk not verifiable from the diff
[if the diff touches an integration with a related_project and it couldn't be verified against its real source code: what remains unconfirmed and why. If not applicable: "None" / "N/A — no external integration in this diff"]

### ✅ OK (don't touch)
[what's fine]

### Verdict
[APPROVED / APPROVED WITH UNVERIFIABLE RISK / CHANGES REQUIRED]
```

A verdict of "APPROVED" never implies that behavior against an external system is confirmed — if there's a non-empty "🔗 Risk not verifiable from the diff" section, use "APPROVED WITH UNVERIFIABLE RISK", not a bare "APPROVED".

---

## Step 3.5 — Runtime validation (only if Runtime was chosen)

**Runs in the main context, not inside the Agent.** Subagents aren't guaranteed access to MCP tools, and this validation depends on them. Run it here, after the Agent returns, and add the findings to the output.

The checks reason about the diff. Runtime observes the app running, which is the only way to catch a certain class of defect: an execution order between effects, state left inconsistent when returning to a screen, a request that fires twice. `wf-analyze` tries to cover that by asking the user the expected order — here it's observed directly.

**React Native (MCP `metro`):**
```
1. mcp__metro__list_devices        → confirm there's a connected target
2. mcp__metro__get_bundle_errors   → if there are bundle errors, stop and report
3. mcp__metro__list_routes / get_current_route → locate the screen affected by the diff
4. mcp__metro__open_deeplink or tap_element → navigate to it
5. mcp__metro__take_screenshot     → visual evidence of the final state
6. Depending on the kind of change:
   - state:      mcp__metro__get_redux_state, get_redux_actions
   - network:    mcp__metro__get_network_requests, get_response_body
   - errors:     mcp__metro__get_errors, get_console_logs
   - re-renders: mcp__metro__get_react_renders
   - a11y:       mcp__metro__audit_accessibility
```

**Web (MCP `claude-in-chrome`):** navigate to the affected route, `read_console_messages` and `read_network_requests`, screenshot of the final state.

**What to look for**, in order:
1. Does the changed flow complete without an error?
2. Is the state consistent after leaving and returning to the screen?
3. Are there duplicate requests, or requests firing when they shouldn't?
4. Are there new console errors or warnings compared to before the change?

**Rules:**
- If the app isn't running, ask the user to bring it up. Do **not** try to build from here.
- If something couldn't be verified, say so explicitly. "The app couldn't be brought up" is an honest result; declaring validated what wasn't observed is not.
- Don't touch elements that trigger native dialogs or confirmation modals: they block the automation session.

**Output**, to be added to Step 3's output:
```markdown
### 📱 Runtime
- **Flow verified:** [what was navigated, with what data]
- **Observed:** [state, requests, errors — with concrete evidence]
- **Screenshot:** [path]
- **Not verifiable:** [what couldn't be observed and why]
```

> **Explicit hypothesis** (`docs/plan-harness-migration.md` Phase 3): this validator isn't grounded in data. The bet is that races and state defects are better caught by observing the runtime than by reasoning over the diff. If that difference doesn't show up at 15-20 tickets, it gets removed.

## Step 4 — Post-validation decision

**If APPROVED:**
Show the result and suggest: "Next: `/wf-test`"

**If CHANGES REQUIRED:**
A failed finding in a lock or a race that an earlier iteration or review round already fixed (the
*Earlier lock and race fixes* of Step 3) is not
offered as another patch: report it as the root finding, and make the fix offered under a) a
redesign on a standard primitive (`flock`, a pid plus its start time, an atomic rename), as `R7` of
`~/.claude/workflow/guides/responsibilities.md` says. The user decides; `/wf-implement` records the
redesign as a plan deviation.

Show the full structured feedback, and for each "❌ Failed" finding (and optionally each "⚠️ Warning" if the user wants to review those too) offer an individual picker:
```
[N]. [file:line] — [problem summary] (severity: [high/medium])
    What do we do?
    a) Implement the fix
    b) Ignore (with a reason)
    c) Mark as tech debt (record in plan.md, don't implement now)
```
Wait for the decision on each item (they can be answered all at once, e.g. "1a, 2c, 3b") before moving to `/wf-implement`. Don't assume "implement everything" by default.

**Record each finding and its decision.** The picker already produced the data; this only writes it down:

```bash
# one per "❌ Failed"
~/.claude/scripts/wf-event.sh finding \
  --category [slug] --severity [high|medium] \
  --stage_origin [analyze|implement] --stage_detected validate \
  --detected_by [gate|user] --summary "[one line]"

# and the decision the user made for that finding
~/.claude/scripts/wf-event.sh finding_decision \
  --finding_ref "[same slug or index]" --decision [implement|ignore|tech-debt]
```

`stage_origin` is where the defect was **introduced**: a guard missing because of an incomplete plan originated in `analyze`, not in `implement`, even though the symptom shows up in the code. That's the difference between "the implementer got it wrong" and "the plan didn't ask for it", which are different problems with different gates.

`finding_decision` is what later lets you tell a real finding from a noisy one: a category that's systematically ignored is a check shouting too much, and that's only visible if the decisions are recorded.

Move to `/wf-implement` **only with the list already decided** (the items marked "a"), so that command skips its starting checkpoint (see `wf-implement` Step 2) — the decision about what to implement was already made here, no need to ask "Shall we start?" again. A redesign is the exception: the user chose to redesign, not yet how, so that checkpoint stays.

The fixes are then reviewed without being asked: follow `~/.claude/workflow/guides/review-rounds.md` (source `validate`), and run this command again on the checks that failed once its rounds end. Rounds and iterations are separate counts: a round is one `/code-review` of the fixes and never uses up an iteration.

Keep track of iterations. If 3 are reached without approval, escalate:
**"⚠️ 3 iterations reached without approval. Manual review required before continuing."**
