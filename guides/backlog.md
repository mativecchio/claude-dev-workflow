# Backlog format

A project's pending work lives in markdown backlogs in git, written by people and by Claude.
`/wf-board` reads them and draws a read-only board: what is in progress, blocked, ready, to decide
or parked, what each item waits on and unblocks, and a now / next / later roadmap per lane. The
board never changes a backlog: to reprioritise, edit the entries (or ask Claude to), then run the
board again.

Two formats are read: the **common format** below, which `/wf-init` creates, and the **checkbox
format** of lab-notebook backlogs, read as it is.

## Common format

A backlog is a markdown file with an open section and a *Done* section. Section names are free,
except *Done*, which is `## Done`, `## Closed`, `## Cerrado(s)`, `## Hecho(s)` or `## Terminado(s)`. Each item is one entry:

```markdown
### <ID> — <title>

**Status:** <status> · **Horizon:** <now|next|later> · **Lane:** <lane>
**Depends on:** <ID>, <ID>, <free text> · **Needs you:** <what, or —>
**Repos:** <key>, <key> · **Area:** <free> · **Opened:** YYYY-MM-DD

Why it matters and what closes it. The first paragraph is the card's note.
```

- **Heading:** `### `, the id, ` — ` (an en dash or ` - ` also works), the title. An id is letters
  and digits, a hyphen and a number, with an optional suffix: `FE-15`, `WS-3`, `PLAYER-3b`. A `###`
  heading that is not an id is not an entry; `####` headings belong to the entry above.
- **Fields:** the lines right after the heading (one blank line allowed): `**Key:** value` pairs
  separated by ` · `, on one or several lines, optionally as `- ` list items. Keys are
  case-insensitive. Unknown keys are kept and shown in the card's detail.

| Field | Values | Required | Meaning |
|---|---|---|---|
| `Status` | `to decide`, `ready`, `blocked`, `in progress`, `parked`, `done` | yes | The board column. Written by whoever keeps the backlog; the board never derives it. |
| `Horizon` | `now`, `next`, `later` | while open | The roadmap column. |
| `Lane` | a key of `backlog.lanes`, or any word | no | The roadmap row and the lane filter. |
| `Depends on` | ids and free text, comma-separated; `—`, `none` or `nada` for nothing | no | What it waits on. `X (soft)` does not block. Text that is not an id is an outside wait ("merge of the analyzer's branch"). |
| `Needs you` | what is needed from the user, or `—` / `no` | no | Anything else marks the item "needs you". |
| `Repos` | repo keys of the project | no | The repos it touches; by default, the repo that owns the file. |
| `Area`, `Opened`, `Closed` | free / dates | no | Shown in the detail; `Closed` dates an item closed with `Status: done`. |

- An entry with no `Status`, an unknown `Status`, or open with no `Horizon`, goes to **To
  classify**, and the card names the missing field. Nothing is guessed.
- A `ready` item that depends on an open item stays in *Ready* with a "waits on" tag: the status
  is what the backlog says.
- **Done table:** under the *Done* section, rows `| Item | Closed | Commit |`, the first cell
  `ID — title` (or `ID`), the second a `YYYY-MM-DD` date. Under *Done* a table row is a Done row
  even below an entry; elsewhere tables are entry text.
- An entry under the *Done* section is done whatever its `Status` says.

### Example

```markdown
# Backlog — padelvision-fe

## Open

### FE-15 — Stats screen: match numbers and pair heatmap

**Status:** blocked · **Horizon:** next · **Lane:** product
**Depends on:** API-2, FE-10 · **Needs you:** —
**Repos:** fe · **Area:** stats · **Opened:** 2026-12-04

Removes the per-player numbers instead of polishing them.

### WS-13 — Filming consent of the other players

**Status:** to decide · **Horizon:** next · **Lane:** product
**Needs you:** the consent text and where it is shown · **Repos:** fe, api

### FE-8 — Google sign-in in the apps

**Status:** parked · **Lane:** product

Deferred: not this cycle.

## Done

| Item | Closed | Commit |
|---|---|---|
| FE-16 — Upload screen retries | 2026-12-01 | `padelvision-fe` `a1b2c3d` |
```

## Checkbox format

Read as it is, never migrated (a lab notebook keeps its own conventions):

```markdown
- [~] 🧑 **BALL-12** `gt` Ball ground truth of video5.
  ⛓ depende de: — · bloquea: BALL-13
- [ ] **BALL-13** `exp` TrackNet v4 against v3b.
  ⛓ depende de: BALL-12 · bloquea: (blanda) SHOT-21, BALL-16
```

- An item is a `- [ ] `, `- [~] ` or `- [x] ` line holding a bold id. Lines indented two or more
  spaces continue it. Lines inside fenced code blocks are not items.

| Checkbox format | Board |
|---|---|
| `[~]` | In progress |
| `[x]`, or any item under the *Done* section | Done |
| `[ ]` that waits on an open item, or on outside text | Blocked |
| `[ ]` otherwise | Ready |
| 🧑 anywhere in the item | Needs you |
| `⛓ depende de:` / `⛓ depends on:` | What it waits on, up to `· bloquea:` / `· blocks:` (a `·` inside the list does not end it). `X ✓` and `X ✗` are settled (closed GO / NO-GO). |
| `· bloquea:` / `· blocks:` | The reverse edge: the listed ids wait on this item. Text that is not an id is a note. |
| `(blanda)` / `(soft)` | Before a list, every id in that list is soft; after an id, that id. A soft dependency does not block. When one side says hard and the other soft, hard wins. |

Checkbox items have no horizon (roadmap column *Unplanned*); their lane is the file's default lane
from the config.

## Config

In the project config, `.claude/workflow/project.json` at the project root, all optional; in a
project without one, in each repo's `.claude/workflow/config.json` (`guides/documentation.md`):

```json
"backlog": {
  "files": ["docs/backlog.md", { "path": "docs/BACKLOG.md", "lane": "research" }],
  "lanes": { "product": 30, "research": 40, "foundation": 15, "platform": 15 }
}
```

- `files`: a path, or a list of paths or `{ "path", "lane" }` (a default lane for the file's items). A path is absolute,
  `~/…`, or relative to the project root (to the repo's main checkout when there is no
  `project.json`), so a worktree reads the same files. `wf-lib.sh backlog-files` prints what a
  repo resolves.
- With a `project.json`, `files` and `tech_debt_log` are read from it alone: a repo's copies are
  ignored, and `wf-lib.sh project-check` says so and where to move them.
- `tech_debt_log` is read as one more backlog file when it exists, beside the usual places.
  `/wf-init` proposes it for any repo with `docs/`.
- Unless `files` is set, the board also looks in `docs/backlog/*.md`, `docs/backlog.md`, `docs/BACKLOG.md`
  and `BACKLOG.md`, under the project root.
- `lanes`: lane → % of time, read from the project root's config. A sum other than 100 is a
  warning.

`/wf-board` needs `jq` 1.6 or later, `git` and `python3` 3.9 or later (standard library only).

## Scope

One board is one project: the directory it runs from, its workspace when `workspace.path` is set,
the repos of the workspace's registry (`.specify/memory/registry.md`, its `Key` / `Path` table) and
the `related_projects` of both. A standalone repo is a board of itself. In a workspace,
`docs/backlog/<key>.md` belongs to the repo with that key. Each repo's wf tickets join the board
too: in progress at their stage, done when the tracker says merged or deployed, at `retro`, when
the branch is gone, or once git shows it merged into the base. Merged means through a merge
commit: a branch on the base's own line has no commits of its own yet, and a squash or rebase
merge counts once the branch is deleted. The base is the remote's when the local one is behind. A
branch found only on a remote that is neither its own nor the base's may be open or a leftover copy:
unless it is merged, its ticket stays in progress with a warning. A ticket in several repos is merged
when no repo still has its branch open.

## The page

`/wf-board` writes `~/.claude/workflow/boards/<project>-<hash>.html`, outside every repo, and opens
it; the hash of the project's path keeps apart two projects in folders of the same name.
It is a snapshot: run the command again to see a change. Views: the board (one column per status,
*To classify* only when something is in it, *Done* folded underneath), the blockers (what frees the
most when it is done, counted through chains) and the roadmap (lanes by horizon, each lane's share
as a bar). Filters by repo, lane and "needs you" are remembered per project in the browser.

The page's language is one per board: `language` in `~/.claude/workflow/config.json`, else the
language most repos of the board set in their config (a tie is `en`), else `en`. A regional tag
counts as its language (`es-AR` is `es`). English and Spanish are available; any other falls back
to English. `/wf-board` talks to you in the same language. The page is the one file the workflow
writes in your language instead of English: it is read only by you, on this machine.

## Warnings

Printed on the terminal with `⚠` and listed at the top of the page. Nothing is guessed: the
entry or file stays where the rule puts it.

| Kind | Means | What to do |
|---|---|---|
| `bad_status` | A `Status` the board does not know | Use one of the six; the entry is in *To classify* |
| `not_found` | A dependency or `bloquea` id that is on no backlog | Fix the id, or write the dependency as text (an outside wait) |
| `duplicate` | One id in two places (two entries, or two tickets) | Rename one; both cards are tagged |
| `cycle` | Open items that wait on each other | Break the cycle; every card in it is tagged |
| `unknown_format` | A backlog file with items in neither format | Rewrite it in the common format, or drop it from `backlog.files` |
| `missing` | A file `backlog.files` lists does not exist | Fix the path |
| `unreadable` | A backlog file that cannot be read | Fix its permissions |
| `bad_config` | A repo's `config.json` is not valid JSON, or the project's `project.json` cannot be read | Fix it; the repo is read with defaults, or with its own config alone |
| `bad_state` | A ticket's `state.json` is not valid JSON | Fix it; the ticket is skipped |
| `repo_missing` | A registry or `related_projects` path that does not exist | Fix the path |
| `workspace_missing` | `workspace.path` does not exist | Fix it; the repo is its own board meanwhile |
| `registry_no_path` | The workspace registry has no `Path` column | Add it; repos come from `related_projects` meanwhile |
| `git_unknown` | Git could not tell whether a ticket's branch is merged (no base) | Set `base_branch`; the ticket stays in progress |
| `lanes_sum` | The lanes' shares do not add up to 100 | Fix the shares |
