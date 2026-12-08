# Plan — a discovery stage upstream of wf

Status: **trial** — v1 built and installed, not yet used on a real topic. Written 2026-12-03.

> **This is a trial.** `/wf-discover` and the team agents stay only if v1 passes its gate (below).
> If it fails, they are fixed or removed — nothing else in wf depends on them. They are merged into
> `main` as a trial, so they install like the rest of wf; removing them is one revert of that merge,
> or one commit deleting the files listed in its pull request (#1).

## The thesis

> wf builds things right. Nothing in the system helps decide which things are worth building.

Every wf stage starts from a ticket that already says what to do. In practice the user arrives
with "the screens need a lot of work", "the backend needs better patterns", "everything needs
CI/CD" — a direction, not a ticket. Today that becomes a ticket by the user's intuition alone,
with no audit of what exists, no look at how others solve it, and no alternatives on the table.

Discovery fills that gap and **only** that gap: it ends where wf (or Spec Kit) begins.

```
 discovery (/wf-discover)      product (product-owner)       delivery (wf / speckit)
 area agent proposes   ──►     shapes, prioritizes   ──►     refine → … → mr-review
 user co-creates               user approves                 the session implements
        ▲                                                            │
        └──────────── what we learned (acceptance, outcome) ─────────┘   (v5)
```

### Why agents here, when the evidence on multi-agent coding is weak

Research (Anthropic's multi-agent research system; Cognition's "Don't build multi-agents" and its
2026 follow-up; MetaGPT/ChatDev evaluations; BMAD users) agrees on one thing: role agents add value
as **readers that report**, with a single writer, and lose it when they hand work to each other or
must share one context. Discovery is exactly the good case — read-heavy audits plus outside
research, compressed into one proposal — and writes stay in the session. Roles that would duplicate
wf's gates (a "tech lead" reviewing plans) were dropped for that reason.

### Roles

| Who | Discovery | Product | Delivery |
|---|---|---|---|
| User | co-creator: picks, mixes, pushes | sponsor: approves scope and priority | accepts the delivery |
| Area agent | audits, researches, proposes 3 variants | — | — |
| product-owner | — | shapes, balances lanes | accepts against criteria (optional) |
| Session | facilitates | — | the developer, through wf |

## Versions

Each version is an experiment: it starts only when the previous one **passed its gate**, judged on
real use, and the evidence goes to `~/.claude/workflow/improvements.md` like any other workflow
change. A version that fails its gate is fixed or dropped, not stacked on.

### v1 — `ux` + hand-off to the product-owner (built, on trial)

`/wf-discover ux <topic>`, agent `discovery-ux`, discovery folder (`docs/discovery/`, or the
workspace's), `product-owner` shaping the chosen variant into a backlog entry or a spec input.
`project-manager` ships alongside for status, independent of discovery.

**Gate** — after three proposals on real topics:
- at least two reach the backlog or a spec, and one is built;
- the user judges, for each, that the chosen variant is better than what they would have asked for
  without it (a yes/no in the proposal's *Decisión*);
- a session (audit → choice → shaped item) takes under an hour of the user's time.

### v2 — `arch` and `platform`

Two agents with v1's contract (evidence, three variants, one file, ends at the product-owner):
- `discovery-arch`: modules, patterns, validation, error handling, contracts between repos; ranks
  debt by pain × blast radius ÷ cost. Proposes; wf's analysis and review stages still gate.
- `discovery-platform`: CI/CD, environments and previews, mobile release builds, secrets,
  observability (errors, logs, uptime) and baseline security.

**Gate** — one proposal each reaches the backlog; no overlap complaints with `/wf-review-plan` or
`/arch-review`.

### v3 — `ml`: hypotheses instead of designs

`discovery-ml` ends in a **pre-registered hypothesis** (metric, GO threshold, cost, cheapest probe)
written to the research repo's lab notebook, not in a proposal for the product-owner. Data chooses,
not taste: the user picks what to test and in what order. It coordinates the existing
`ml-evaluator`, `cv-engineer` and `ml-architect` instead of replacing them. The product-owner enters
only when a result changes what the product can show.

**Gate** — one hypothesis probed end to end (registered → probe via wf → measured → GO/NO-GO recorded).

### v4 — visual prototypes for `ux`

Text sketches become clickable HTML prototypes of each variant (published as private artifacts),
so the choice is made on something that looks like the screen. Only if v1 showed that text
sketches were the bottleneck of the choice.

### v5 — close the loop

Each proposal states its expected outcome (the signal that it worked). After delivery,
`/wf-discover review <proposal>` records what happened — accepted against criteria, used,
errors — in a `## Resultado` section, and area agents read past results before proposing again.
Needs some outcome signal in the product (analytics, error tracking: a v2 `platform` topic).

### v6 — user evidence as input

A folder of user signals (`docs/discovery/insights/`: interviews, store reviews, support messages,
club feedback, analytics exports) that every area agent reads first. Without it, proposals rest
on stated assumptions; with it, on evidence. Possibly a connector to an analytics tool.

### Later, only on demand

- `lanes` in `config.json` (the split between product, foundation, platform, research) so the
  product-owner and `/wf-discover list` can show when a lane is starved.
- A portfolio view across projects for the PM System (`/pm`), reading each project's discovery folder.

## Not doing

- Agents handing work to each other. The session orchestrates; agents report.
- A "tech lead" agent: wf's analyze / review-plan / mr-review and `/arch-review` already decide how.
- Starting wf or speckit from discovery. It prints the next command and stops; the user starts it.
