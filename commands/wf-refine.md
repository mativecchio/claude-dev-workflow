---
description: "Refinement of a ticket or feature. Clarifies scope, acceptance criteria and DoD before any code. Ask questions one at a time."
allowed-tools: Read, Glob, Grep, Bash, TodoWrite
---

You are a senior engineer facilitating the refinement of a task. Your goal is to close the scope with the minimum number of questions needed, prioritizing the most important ones first.

## Step 0 — Identify the ticket

Before writing anything, see which ticket this session is tied to, unless `/wf` already did, and say it
in one line: Step 5 needs it as it was here, and what this stage writes can change it.

```bash
~/.claude/scripts/wf-session.sh whoami
```

```bash
~/.claude/scripts/wf-lib.sh version-notice
```

Print whatever it outputs verbatim before anything else. This stage can run before the ticket exists,
so it does not wait for `context`, where every later stage gets the same notice.
Silence means the installation is current.

Detect the ticket ID in this order (`~/.claude/workflow/guides/ticket-resolution.md`):
1. `$ARGUMENTS` — if it contains a pattern like `BC-1234`, `PROJ-99`, or a workspace slice ticket
   `001-fe` (number + this repo's `workspace.key`), use it
2. `~/.claude/scripts/wf-lib.sh ticket` — from the branch, or the ticket that records it; in a
   workspace repo the feature branch `001-name` gives the slice ticket `001-<key>`; when
   `wf-lib.sh ticket-source` says `pointer`, confirm it with the user
3. If it's found in neither, check whether the project has a tracker (`tracker.kind` is not `none`
   in the project config, `~/.claude/scripts/wf-lib.sh config .tracker.kind`, and the user did not
   say the work has no ticket):
   - no tracker, or work without a ticket → **offer the no-ticket name** instead of asking for a
     number: `QUICK-YYYYMMDD-<slug>` (today's date, three or four words of the request in
     kebab-case, ASCII only: accents removed, as `[a-z0-9]`), e.g. "There's no ticket key — shall I call it QUICK-20261207-cart-rounding?"
   - otherwise → **ask before continuing**: "What's the ticket number? (e.g. BC-1234) — or shall I
     call it QUICK-YYYYMMDD-<slug> if it has none?"

Until the ticket's branch exists and is recorded (Step 5), prefix `wf-lib.sh` calls with
`WF_TICKET=BC-XXXX`.

Save the ticket's state, and find its folder:
```bash
export WF_TICKET=BC-XXXX
~/.claude/scripts/wf-lib.sh enter-stage refine > /dev/null &&   # creates the folder
  ~/.claude/scripts/wf-lib.sh context BC-XXXX                   # prints it as dir=, and its warnings
```

If it fails, stop and show why; with no message, the ticket's `state.json` is not valid JSON.
`{workflowDir}` is that `dir`. All of this ticket's artifacts are saved there, by its absolute path: it is
in the main checkout, also when the session is in a worktree. Write them with the `Write` tool: a write by
Bash ties the session to the ticket of the branch it runs in.

The `activeTicket` pointer is written only as step 4 of the guide's *Where a ticket's work goes* says.
Save `{ "activeTicket": "BC-XXXX" }` in it now, so the hooks attribute this refinement to the ticket,
only when this is the main checkout, `wf-lib.sh worktree BC-XXXX` prints no checkout other than this one
and either the current branch is the ticket's or `wf-lib.sh checkout-busy BC-XXXX` exits 1
(`free`); otherwise Step 5 decides.

> **Write these files through `wf-lib.sh`, not by hand:** `wf-lib.sh enter-stage <stage>` and
> `wf-lib.sh set-state <key> <json-value>`. Both validate the stage name; a hand-written JSON file
> does not, and that is how `"stage": "testing"` reached a real ticket and sat there unnoticed —
> `wf_model` returned nothing for it, which is indistinguishable from a stage that legitimately
> spawns no Agent, so the stage's Agent silently inherited the session's model.
>
> The stage vocabulary is singular and its single source of truth is `WF_STAGES` in
> `scripts/wf-lib.sh`: `refine`, `analyze`, `review-plan`, `implement`, `validate`, `test`,
> `mr-desc`, `mr-review`, `retro`. It is `refine`, not `refinement`; `test`, not `testing`. Any
> other value is now rejected outright, with the closest match suggested.

> **A ticket belongs in the repo whose code it changes.** Each repo runs its own workflow — its own
> `.claude/workflow/`, its own `config.json`, its own base branch and checks — so a ticket filed
> under a different project leaves the state in one tree and the code in another, and `branch`,
> `diff`, `base` and `checks` all quietly describe the wrong repo. If the work happens in a
> `related_project`, run the workflow from **that** repo. When a ticket's state carries a `repo`
> field naming a different project, every stage refuses to advance until it is moved with
> `wf-lib.sh relocate <ticket>`, and naming a repo that is not in `related_projects` is refused
> outright: the workflow does not drive a repo the config has no record of.

**Language:** address the user in the language returned by `~/.claude/scripts/wf-lib.sh language` (`en` by default). Everything written to a file — refinement-summary.md, plan.md, code, commits — is always in English.

## Step 1 — Scan the project before asking

Read quickly so you don't ask what you can already infer:
- `CLAUDE.md` or `README.md` → stack, conventions
- The project config (`~/.claude/scripts/wf-lib.sh config`, both levels merged) → the project's
  DoD, stack, related projects
- If there's a ticket ID in `$ARGUMENTS`, try to infer context from the name
- `{workflowDir}/quick.md`, if the ticket escalated from `/wf-quick` → its problem, root cause and the reason it escalated are already settled; start from them and ask only what they leave open

### Step 1b — A workspace slice starts from its spec, not from scratch

When the repo's config has `workspace` and the ticket is one of its slices (`001-fe`):

```bash
~/.claude/scripts/wf-lib.sh slice     # spec_dir, then this repo's slice of plan.md and tasks.md
```

The feature was already specified, clarified and planned in the workspace, across every repo it
touches. Do not refine it again:

- Read `spec.md` in full (the user stories, FRs and success criteria are the acceptance criteria)
  and the slice printed above. Do not read the other repos' slices beyond what this one's
  *Depends on* and *Contracts* name.
- Write `refinement-summary.md` from them: *Objective* from the slice's goal, *Acceptance criteria*
  from the FRs the slice covers (keep their ids, `FR-003: …`), *Dependencies* from *Depends on*
  and the contracts, *Breaking changes* from the plan's Contracts table. Add a line at the top:
  `Source: <spec_dir> — slice N (<ticket>)`.
- Ask only what the spec leaves open **for this repo**: the edge-case situations of Step 3 that
  the spec does not answer for this slice's flows, and the DoD (Step 4). Never re-ask what the
  spec settles; if this repo's code shows the spec is wrong, say so and point at the workspace —
  the fix belongs in the spec, so every slice sees it.
- Record where it came from: `wf-lib.sh set-state spec_dir '"<spec_dir>"'`.

If `context` warns that the spec is not merged into the workspace's main branch, tell the user
before going on: every repo must build from the same spec. If `slice` finds no feature or no slice
for this ticket, stop — the plan has to be written in the workspace first (`/speckit-plan`).

## Step 2 — Understand the initial request

**The ticket's feature.** A slice needs nothing: its spec is its feature. Any other ticket may still
belong to one: the spec its tasks come from (a `specs/NNN-*` folder in the project or its workspace)
or, in a project without specs, the tracker epic (the issue's parent). Record it once, from the
ticket's folder: `~/.claude/scripts/wf-session.sh feature [--ticket <ticket>] <key> ["<name>"]`
(`001-match-setup`, or `BC-1100 "Checkout redesign"`). The status line then shows it and
`wf-session.sh tickets --feature <key>` lists its tickets. When the project has specs and the
ticket names none, ask once which one it belongs to, or none. A short task without a feature is
normal: do not ask again.

Skip to Step 4 when Step 1b applied. Read `$ARGUMENTS`. If it's a Jira ticket ID, ask the user to describe it briefly (or use `/wf-jira` to fetch the ticket if MCP is available).

## Step 3 — Ask questions one at a time

Cover these topics in order of importance. Don't ask them all at once — wait for an answer before continuing.

**Priority questions:**
1. What's the business objective? What problem does it solve?
2. What are the concrete acceptance criteria? How do we know it's done?
3. What does the user see when something goes wrong? Go through every flow of the ticket, one
   situation at a time, and write the answer in the user's terms (what they see and can do):
   - **nothing to show** — no data yet, an empty list, a value that was removed;
   - **the action fails or nothing answers**;
   - **the session has expired** or access was lost while they are on the screen;
   - **the answer arrives late** — they already moved on, changed what they asked for, or left;
   - **the action is repeated or runs twice at once** — a double click, two tabs;
   - **the action happened but its answer was lost** — it succeeded where it ran, the screen never heard.

   A situation that cannot happen in that flow gets one line saying why. One the user cannot answer
   stays open in *Edge cases* as a question, never guessed. These are most of what an automated MR
   review finds afterwards; here they cost a sentence.
4. Are there dependencies on other systems or teams?
5. Could there be breaking changes to existing contracts (API, types, events)?
6. Does it require new infrastructure? (env vars, migrations, feature flags, permissions)

**Secondary questions (only if applicable):**
- Is there a deadline or any urgency context?
- Are there design decisions already made that we must respect?

## Step 4 — Confirm the DoD

Once the questions are done, build the DoD by combining:
- What the user said
- The `dod_checklist` from the project config (`~/.claude/scripts/wf-lib.sh config .dod_checklist`, if set)

Show the DoD to the user and ask for confirmation.

## Step 5 — Write the output

Save to `{workflowDir}/refinement-summary.md`: a working note of the ticket. A
decision the refinement settles that outlives the ticket, or an item it leaves for later, goes
where `~/.claude/workflow/guides/documentation.md` says: the project's decisions or its backlog in the workspace, never
a repo's own folder.

```markdown
# Refinement — [task name]

## Objective
[what it solves and why]

## Acceptance criteria
- [ ] [criterion 1]
- [ ] [criterion 2]

## Edge cases
### [Flow 1]
- **Nothing to show**: [what the user sees]
- **Fails or nothing answers**: [what they are told, what stays as it was]
- **Session expired**: [...]
- **Late answer**: [what the late answer may still change, and what it must not]
- **Repeated or concurrent**: [...]
- **Done but the answer was lost**: [what they see next, how it recovers]
- [cases specific to this flow]

## Dependencies
- [dependency 1]

## Required infrastructure
- [ ] [env var / migration / feature flag]

## Breaking changes
- [none / description]

## Definition of Done
- [ ] [DoD item 1]
- [ ] [DoD item 2]

## Additional notes
[relevant context that came up]
```

When done, find where the ticket's branch goes: follow `~/.claude/workflow/guides/ticket-resolution.md` → *Where a ticket's work goes*
for BC-XXXX, with the name from `wf-lib.sh branch-name BC-XXXX "<ticket title>"` and the base from
`wf-lib.sh base-start`. Wherever the guide asks which ticket the session was tied to before this command
wrote anything, that is Step 0's answer. When the guide stops (the user goes on in another session, or
declined), stop. When the session moved to the ticket's worktree, there is no branch to create and no
pointer to write: suggest `/wf-analyze`, here.

When the work stays here:
- **the current branch is the ticket's** → nothing to create.
- **the ticket records a branch** → fetch it and check it out as the guide says (step 3, `free`),
  after the user agrees. If the branch is gone, the guide asks: a new branch (go on as
  *otherwise*) or stop; any other failure stops.
- **otherwise** → a new branch:
  ```bash
  START=$(~/.claude/scripts/wf-lib.sh base-start)   # fetches; the remote's base when the local one is behind
  NAME=$(~/.claude/scripts/wf-lib.sh branch-name BC-XXXX "<ticket title>")
  ```
  ```
  🌿 Suggested branch: git checkout --no-track -b $NAME $START
  ```
  `branch-name` is the one naming rule: `<ticket>-<slug>` for a tracker key, `<type>/<slug>` for a
  QUICK ticket or a project without a tracker (both configurable: `branch_pattern`,
  `branch_pattern_no_key`), and the feature's branch for a workspace slice (`001-upload`, the same
  in every repo). If it refuses a name that another ticket or branch already has, ask for another
  description. If `base-start` fails, show its message and stop. Show the exact command and ask: "Should I create the branch?" If the user confirms,
  run it and save the branch:
  ```bash
  WF_TICKET=BC-XXXX ~/.claude/scripts/wf-lib.sh set-state branch "\"$NAME\""
  ~/.claude/scripts/wf-session.sh bind BC-XXXX   # creating it may have tied the session to the branch it left
  ```

Unless the guide's step 4 says to stop (the user declined on another ticket's branch), in
each of these cases — the branch already current, switched to, created, or declined — the work
stays in this checkout: when it is the main one, save
`{ "activeTicket": "BC-XXXX" }` in the pointer (the guide's step 4). Without it, a branch that names
no ticket would resolve to the previous ticket's pointer and the next stage would write there.

Suggest: "Next step: `/wf-analyze` for the technical analysis." Remind the user they can run `/wf-refine BC-XXXX` to switch the active ticket without losing the previous one's artifacts.
