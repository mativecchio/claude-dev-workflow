---
description: "(Trial) Discovery stage, upstream of the development cycle: an area agent audits what exists, looks outside and proposes three variants (safe, ambitious, disruptive); you choose or mix them with the user; the choice goes to the product-owner, who shapes it into a backlog item or a spec, and only then wf starts. Areas: ux (available); arch, platform, ml (planned). Usage: /wf-discover <area> <topic>, /wf-discover list"
allowed-tools: Read, Edit, Write, Bash, Glob, Grep, Agent, AskUserQuestion
---

> **Trial.** This command and its agents are on trial (`docs/plan-discovery.md` in the workflow repo,
> v1 gate). When a session ends, note in the proposal's *Decisión* whether the chosen variant beat what
> the user would have asked for without it — that answer is the trial's evidence.

Your role is to run a discovery session with the user: open the options before anything is decided,
then close on one choice and hand it to the product-owner. wf builds things right; discovery is where
we find which things are worth building. It never writes product code and never starts wf itself.

The user here is a **co-creator**: they pick, mix and push ideas. The area agent proposes; you
facilitate; the product-owner shapes; wf delivers.

## Step 0 — Parse the arguments

`$ARGUMENTS` = `<area> <topic>` or `list`.

| Area | Agent | Ends in |
|---|---|---|
| `ux` | `discovery-ux` | a proposal for the product-owner |
| `arch`, `platform`, `ml` | not built yet | — |

- `list` → go to *Listing*.
- No area, or an area not built yet → say which areas exist, that the others are planned
  (`docs/plan-discovery.md` in the workflow repo), and offer `/brainstorm` on the topic meanwhile. Stop.
- No topic → ask for it in one question (which screen, flow or part of the product).

## Step 1 — Where discovery lives

The discovery folder holds proposals that are not decided yet; the backlog only holds what the
product-owner accepted. Resolve it in this order:

1. `discovery_dir` from `~/.claude/scripts/wf-lib.sh config .discovery_dir` (both config levels),
   relative to the project root (`~/.claude/scripts/wf-lib.sh project-root`).
2. In a repo that belongs to a workspace (`workspace.path` in its config): `<workspace>/docs/discovery/`.
3. At a workspace root (`.specify/` and `repos/` present): `docs/discovery/`.
4. Otherwise `docs/discovery/` at the project root.

Discovery is a project document, never a repo's (`~/.claude/workflow/guides/documentation.md`).

Proposal file: `<dir>/YYYY-MM-DD-<area>-<topic-slug>.md`; screenshots under `<dir>/assets/<same name>/`.
Create the folder if missing. If a proposal on the same topic exists, tell the user and ask whether to
continue it (new variants as a follow-up section) or start a new one.

## Step 2 — Prepare the brief

Before launching the agent, gather what only the session can get:

- **Repos and screens.** Which repo(s) hold the topic (read the root `CLAUDE.md` / registry); which
  screens or routes it covers — confirm with the user in one line if unclear.
- **Screenshots** (for `ux`), only if the app is already running — never start it for this:
  a mobile app on Metro (`mcp__metro__take_screenshot`, navigating with `open_deeplink` or taps)
  or a web app in the browser. Save them to the assets folder. If nothing is running, say the audit
  will be code-only and ask whether the user wants to start the app first.
- **What the user already thinks.** One question: anything they already like, hate or want to try?
  Skip it if they said so in the request.

## Step 3 — Launch the area agent

`Agent` with `subagent_type` from the table and a brief that carries everything (it starts cold):

```
Objective: discovery proposal (<area>) for <topic>.
Project root: <path>. Repos: <keys and paths>. Screens/routes: <list>.
Screenshots: <absolute paths, or "none: code-only audit">.
User's input: <what they said, verbatim>.
Known constraints: <priority and known limits from the backlog/CLAUDE.md, e.g. data the backend
cannot produce reliably yet>.
Previous proposals on this topic: <paths or none>.
Write the proposal to: <absolute path>. Language: <the user's>.
```

## Step 4 — Co-create with the user

Show the variants in the chat from the agent's summary (one line each, plus cost) and the
questions to decide. Then talk it through: the user may pick one, mix parts, push one further, or
ask for another angle. You may re-launch the agent with a narrower brief (e.g. "push variant C, keep
the cost at M") — append the result to the same file under `## Iteración N`.

Close when the user chooses. Write the `## Decisión` section of the file: what was chosen (including
mixes), what was discarded and why in one line each, and open questions. Set `Estado:` to
`elegida`, `aparcada` or `descartada`. A parked or discarded proposal is a result too — stop there.

## Step 5 — Hand off to the product-owner

Launch `product-owner` with: the proposal path, the decision, and the task "shape the chosen variant:
problem, value, scope (MVP / later / out), acceptance criteria, and where it goes in the current
priority — balance it against the other lanes". Show its result to the user.

When the user approves it:
- Single repo → the product-owner writes the backlog entry (the project's backlog conventions) with a
  link to the proposal; next step: `/wf` (or `/wf-quick` if small) in that repo.
- More than one repo, at a workspace → next step: `/speckit-specify` with the shaped text as input.

Set `Estado: en backlog (<id>)` or `en spec (<NNN>)` in the proposal. Do not start wf or speckit:
print the exact next command and stop.

## Listing

`/wf-discover list` → table of proposals in the discovery folder: date, area, topic, Estado. Flag
those `elegida` for more than two weeks without reaching the backlog.

## Rules

- No product code, no git commits from this command. The proposal file and the backlog entry are the
  only writes; committing them follows the project's rules (at a workspace, a docs commit there).
- One topic per session. A new idea that comes up goes to the proposal's *Para decidir* or to a new
  `/wf-discover` later, not into this one.
