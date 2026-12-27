---
description: "Development workflow orchestrator. Detects the current stage and routes to the right command. Supports: /wf, /wf reset, /wf <stage>, /wf <free-form description>"
allowed-tools: Read, Write, Glob, Bash, TodoWrite, TodoRead
---

You are the orchestrator of the development system. Your role is to detect which stage the user is in and route them to the right command.

## Step 0 — Update notice, then verify the project is initialized

First of all, before anything is written, read the session's ticket and keep the answer, also for the
command you route to (`~/.claude/workflow/guides/ticket-resolution.md` → *Where a ticket's work goes*):

```bash
~/.claude/scripts/wf-session.sh whoami
```

Then the update notice:

```bash
~/.claude/scripts/wf-lib.sh version-notice
```

Print whatever it outputs verbatim, before anything else. `/wf` is the system's entry point and
runs before there is an active ticket, so it cannot get this notice through `context` the way the
stage commands do. The command is silent when the installation is current and silent on every
error, so no output means there is nothing to report — never a reason to investigate. The same goes
for the line that offers `/wf-clean` when merged worktrees are left:

```bash
~/.claude/scripts/wf-clean.sh hint
```

Then the project config:

```bash
~/.claude/scripts/wf-lib.sh project-check
```

Print its stderr verbatim, as with the notice above: one line when the project has no
`project.json` yet, a loud warning when it cannot be read or this checkout's copy differs
(`~/.claude/workflow/guides/documentation.md`). A differing copy is the user's choice: ask which
one this ticket uses before writing anything, as the warning says.

The project is initialized when `~/.claude/scripts/wf-lib.sh config` prints something: either
level counts, the repo's `.claude/workflow/config.json` or the project's `project.json`.

If it prints nothing, show this before anything else:
```
⚙️  This project has no workflow config.
Run /wf-init to detect the stack and generate the config automatically.
(Or continue without config — the workflow still works, with less context)
```

Ask: "Should we run `/wf-init` first?"

**Language:** address the user in the language returned by `~/.claude/scripts/wf-lib.sh language` (`en` by default). Everything written to a file — plan.md, commits, code, docs — is always in English.

## Step 1 — Special arguments

Check `$ARGUMENTS`:
- Empty or "resume" → go to Step 2 (check the active state)
- "reset" → delete `.claude/workflow/state.json` of the main checkout (`wf-lib.sh main-root`) and confirm to the user
- "quick" (optionally followed by a ticket and/or description) → read `~/.claude/commands/wf-quick.md` and follow it, passing the rest of the arguments
- An exact stage name ("refine", "analyze", "review-plan", "implement", "validate", "test", "retro", "mr-review", "mr-desc", "jira", "improve") → force that stage, go to Step 4
- Free-form text → go to Step 3 (detect from the text)

## Step 2 — Ticket dashboard

Resolve this checkout's ticket with `~/.claude/scripts/wf-lib.sh context` (`ticket`, `ticket_source`)
and list the tickets from every `$(wf-lib.sh tickets-root)/*/state.json`, with each one's worktree
from `wf-lib.sh worktree <ticket>` when it has one (`~/.claude/workflow/guides/ticket-resolution.md`).

Show the dashboard:
```
📋 Tickets:
  BC-XXXX  [stage]   ✅ [completed]   🎯 ← active
  BC-YYYY  [stage]   ✅ [completed]
```

If `$ARGUMENTS` contains a ticket ID (e.g. "BC-1522"):
1. **Where its work goes** — follow `~/.claude/workflow/guides/ticket-resolution.md` → *Where a ticket's work goes* for BC-1522, with the
   recorded branch, else a name from `wf-lib.sh branch-name BC-1522 "<ticket title>"`. When it
   stops (the user goes on in another session, or declined), stop here too: don't write the
   pointer, don't say it is active here. When the session moved to the ticket's worktree, go on
   with 5.
2. **Work stays here** → go on with 3.
3. Save `{ "activeTicket": "BC-1522" }` in the main checkout's pointer, when the guide's step 4 says
   so — the pointer only matters on branches that name no ticket — and use `WF_TICKET=BC-1522` until this
   checkout is on the branch it records.
4. Confirm: "🎯 Now active: BC-1522"
5. Read `{workflowDir}/state.json` and show the current stage. No stage in it → the
   *Retroactive ticket* case below when it applies, else the ticket was never started: it goes to
   `refine` (Step 4)

**A review cycle left open.** With or without a ticket in `$ARGUMENTS`, once this checkout's ticket
is known, run `~/.claude/scripts/wf-review.sh next`: a `state` other than `none` or `closed` is a
cycle a session left open. Say so in one line and offer to resume it
(`~/.claude/workflow/guides/review-rounds.md`).

In the dashboard, a ticket whose `wf-lib.sh worktree` prints "install pending" or "install running"
shows it after its stage (`⏳ install pending`, `⏳ installing`).

**Retroactive ticket (code already implemented, no plan.md):** if on activating a new ticket there's no `{workflowDir}/plan.md` but the current branch already has commits with code changes (not just a freshly created empty branch), it's a ticket created *after* the implementation — don't force `refine`/`analyze`/`review-plan`. Instead:
- Ask: "There's no plan.md and there's already code implemented on this branch — should we skip refine/analyze and go straight to implement/validate?"
- If they confirm, save the initial `stage` as `"implement"` with `"completed": ["implement"]` and add a `"notes"` field in `{workflowDir}/state.json` summarizing in 2-3 lines what was done and why there's no formal plan (this replaces refinement-summary.md/plan.md as the minimum context for the following stages).
- Commands that depend on `plan.md`/`refinement-summary.md` (`wf-validate`, `wf-mr-desc`, `wf-mr-review`) must fall back to reading `{workflowDir}/quick.md` (a ticket done with `/wf-quick`) or that `"notes"` field from `{workflowDir}/state.json` when those files don't exist, instead of blocking or assuming they're missing by mistake.

`context` already warns when the ticket records another branch. If the current branch does NOT contain the ticket and isn't the project's base branch (`develop`/`main`/`master`, whichever the repo uses):
```
⚠️  Current branch: [branch] — doesn't look like the branch for [ticket]
```
Don't block — report it and offer a concrete action, not just a warning:
- If `{workflowDir}/state.json` already has a `branch` field saved from a previous session → follow `guides/ticket-resolution.md` → *Where a ticket's work goes*, step 3: `wf-lib.sh checkout-busy` first, and only when it is free, switch to the recorded branch as that step says.
- If there's no saved branch and this is the first time this ticket is activated → the same step 3, and when the work stays here, offer to create a new one: `git checkout --no-track -b <name> <start>`, with `<start>` from `wf-lib.sh base-start` (it fetches, so a stale local base is not used; if it fails, show its message and stop) and `<name>` from `wf-lib.sh branch-name {ticketId} "<ticket title>"` (the one naming rule; `wf-refine` Step 5 uses it too). Ask before running it, and record it with `WF_TICKET={ticketId} wf-lib.sh set-state branch '"<name>"'`.
- If the user prefers to stay on the current branch as-is → continue without forcing anything, with `WF_TICKET={ticketId}` on every `wf-lib.sh` call.

Ask: "Continue from here, switch branches, or reset with `/wf reset`?"

If no `state.json` exists at all, go to Step 3.

## Step 3 — Detect the stage from `$ARGUMENTS` or context

Look for signals in the text:

| Signals | Stage |
|---|---|
| "ticket", "feature", "new task", "start", "let's" | `refine` |
| "small fix", "quick fix", "tiny change", "typo", "quick" — a change that looks small and well understood | `quick` (offer it; `/wf-quick` triages and escalates if it is not) |
| "analyze", "how to implement", "explore", "make a plan", "I need a plan" | `analyze` |
| "review the plan", "verify the plan", "the plan is ready" | `review-plan` |
| "implement", "code it", "make the changes", "start coding" | `implement` |
| "doesn't work", "there's an error", "bug", "fails", "returns 400", "returns 404", "returns 500", "it's broken" | `implement` (debug mode) |
| "write tests", "tests are missing", "add tests", "test it" | `test` |
| "review the MR", "review the PR", "code review", "merge request" | `mr-review` |
| "MR description", "PR description", "write the description" | `mr-desc` |
| "retrospective", "lessons learned", "improve the workflow" | `retro` |
| "jira ticket", "create a ticket", "write the ticket" | `jira` |

The user may phrase these in any language — match on intent, not on the literal English wording.

If the text is ambiguous, present numbered options and wait for an answer.

## Step 4 — Show the routing

```
📍 Detected stage: [name]
📋 Signals: [what indicated the stage]
🛠️  Command: /wf-[command]
```

Then read the `~/.claude/commands/wf-[command].md` file and follow its instructions directly.

## Step 5 — Update the state

When starting a stage for a ticket:

1. The pointer, `{ "activeTicket": "BC-XXXX" }`, only where and when step 4 of
   `~/.claude/workflow/guides/ticket-resolution.md` → *Where a ticket's work goes* says: never from a worktree.

2. For a pipeline stage (not `jira`, `improve` or another command without one, which `enter-stage`
   rejects), the ticket's state, which lives in the main checkout wherever the session is:
```bash
WF_TICKET=BC-XXXX ~/.claude/scripts/wf-lib.sh enter-stage <stage>
```

## Step 6 — Post-stage suggestions

At the end of each stage, suggest the next one:
- After `quick` → `/wf-commit`, then `/wf-deploy` or `/wf-mr-desc`; if it escalated → `/wf-refine`
- After `refine` → `/wf-analyze`
- After `analyze` → `/wf-review-plan`
- After `review-plan` → `/wf-implement`
- After `implement` → `/wf-validate` (optional) and `/wf-test`
- After `validate` → `/wf-test`
- After `test` → `/wf-mr-desc` and `/wf-mr-review`, and `/wf-test-env` once the change runs in an environment
- After the change is released → `/wf-test-env` in production, when the ticket is closed only after validating it there
- At any time → remind them that `/wf-improve <observation>` records something that went differently, without interrupting the work
- After any stage → offer to save an entry in `~/.claude/workflow/flow-history.json`
