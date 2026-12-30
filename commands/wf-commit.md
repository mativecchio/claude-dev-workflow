---
description: "Generates a commit message with the active workflow's context. Reads plan.md, refinement-summary.md and the diff to produce a Conventional Commits message scoped to the ticket."
allowed-tools: Read, Bash, Glob
---

Your role is to generate a precise commit message using the workflow's context and the real diff.

## Step 1 — Read the workflow context

Try to read (silently, no error if missing):
- `~/.claude/scripts/wf-lib.sh ticket` → the ticket of this checkout
- `{workflowDir}/refinement-summary.md` → objective of the change
- `{workflowDir}/plan.md` → what was implemented
- `{workflowDir}/quick.md` → problem, root cause and fix of a `/wf-quick` change (instead of the two above)

Where `{workflowDir}` = `~/.claude/scripts/wf-lib.sh dir`. If there's no active ticket or the files don't exist, continue anyway — the diff is enough.

`/wf-commit` is not a stage of the cycle: it records no `stage` and emits no telemetry.

**Language:** address the user in the language returned by `~/.claude/scripts/wf-lib.sh language` (`en` by default). The commit message itself is always in English.

## Step 2 — Get the diff

If it was called with specific files in `$ARGUMENTS`, use those. Otherwise use the staged + modified files:

```bash
# Staged files
git diff --cached --stat

# Modified files (unstaged)
git diff --stat

# Full diff (exclude lock files and binaries)
git diff HEAD -- ':!pnpm-lock.yaml' ':!*.lock' ':!*.png' ':!*.jpg' ':!*.svg'
```

## Step 3 — Determine type and scope

**Type** (Conventional Commits):

| Type | When |
|------|--------|
| `feat` | new user-visible functionality |
| `fix` | bug fix |
| `refactor` | restructuring with no behavior change |
| `style` | style/formatting changes with no logic |
| `test` | new or fixed tests |
| `chore` | tooling, config, deps, build |
| `docs` | documentation only |
| `perf` | performance improvement |

**Scope**: derive it from the ticket ID in `state.json` (e.g. `MA-770`) or from the most affected module (e.g. `PlayerControls`, `chat`, `auth`). If there's a ticket ID, use it as the scope.

## Step 4 — Generate the message (delegated)

**Use the Agent tool**, with `model` from `~/.claude/scripts/wf-lib.sh model commit` (default `sonnet`).

Turning a diff into a Conventional Commits message is a transformation with a fixed output shape and a checkable result. Delegating it also keeps the full diff out of the session's context.

Give the Agent the diff, the ticket context from Step 1, the type/scope decided in Step 3, and the rules below. Ask for the message and nothing else.

Format:
```
<type>(<scope>): <imperative description, max 72 chars>

[optional body: the why, not the what — only if the change isn't obvious from the title]
```

Rules:
- Description in the imperative, lowercase, no trailing period
- Don't repeat the scope in the description
- **Default to no body.** Add one only if it says something the subject doesn't already say — a non-obvious reason, a workaround, a constraint. A body that restates the subject in other words (e.g. subject "lock X on Y, not on Z" + body "the guard belongs on Y, not on Z") is redundant — cut it, the subject already carries that.
- If the body has more than one distinct reason/change to convey, list them as one short bullet per point — not a prose paragraph that runs them together.
- Maximum 2 lines of body (2 bullets, or 2 prose lines if there's genuinely only one point)
- Don't list modified files

## Step 5 — Show and confirm

Show the proposed message:

```
📝 Proposed commit message:

  <type>(<scope>): <description>

  [body if applicable]

Use this message, adjust it, or write a different one?
```

Wait for the answer. If the user approves or adjusts → return the final message ready to use.

**Do not make the commit** — only generate the message. The caller (wf-deploy or another) runs the commit.

**Exception: the commits of the review rounds** (`~/.claude/workflow/guides/review-rounds.md`). The user
agreed to them once for all: write the message with these rules, without the Agent and without
asking, and commit only the fix's files.

## Step 6 — Never store the resulting hash

Once the commit exists, **do not write its hash into `state.json`, `plan.md`, `mr-review.md` or any
other workflow artifact.** A rebase, an amend, or a background agent's `git pull` rewrites it, and
the stored value becomes a pointer to nothing while the content ships unchanged under a new hash.
One ticket left four such dead pointers across three different files.
The exceptions are `reviews.jsonl` and `spec-checks.jsonl`, written by `wf-review.sh` and
`wf-compare.sh`: next to the hash they keep an id of the content, which finds the commit again after a rebase.

Refer to commits by their subject, and resolve hashes at read time:

```bash
~/.claude/scripts/wf-lib.sh commits          # active ticket
~/.claude/scripts/wf-lib.sh commits BC-1234  # a specific one
```

The same applies to symbol names recorded in notes: if a later commit renames a hook or a state
flag, the note still says the old name and the next reader greps for something that no longer
exists. When you rename, fix the notes in the same turn or don't name the symbol at all.
