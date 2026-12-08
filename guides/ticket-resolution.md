# Which ticket a piece of work belongs to

Several tickets run in parallel — in different branches, worktrees and sessions — and the user
may ask for two of them in the same session. A command must know which ticket it is working on
from facts about the checkout, not from a memory written earlier.

## How the ticket is resolved

`wf-lib.sh context [ticket]` resolves it, in this order, and prints the result as `ticket=` and
`ticket_source=`:

| Source | What it is | Trust |
|---|---|---|
| `arg` | The ticket given to the command (`context MA-123`, or `WF_TICKET=MA-123`) | The user said so |
| `state` | A ticket whose `state.json` records the current branch | A fact recorded for this branch |
| `slice` | In a repo of a workspace (`workspace` in `config.json`), the feature branch `NNN-name` gives the slice ticket `NNN-<key>` (`001-upload` → `001-fe`) | Read from git and config |
| `branch` | The ticket key in the branch name (`fix/MA-801` → `MA-801`; pattern `ticket_pattern` in `config.json`) | Read from git, always current |
| `pointer` | `activeTicket` in the root `state.json` | A memory: confirm it with the user before writing anything |

No source → `context` fails and asks for the ticket. Never guess one.

Until a new ticket has its branch, pass it explicitly: `wf-lib.sh context <ticket>`, and prefix
the later `wf-lib.sh` calls with `WF_TICKET=<ticket>`. Once the branch exists, record it with
`wf-lib.sh set-state branch '"<branch>"'`; from then on any checkout of that branch resolves the
ticket on its own.

## Where the work happens

- The workflow lives in the **main checkout** (`.claude/workflow/`), shared by every worktree.
  `specs_root` in `config.json` moves the ticket directories elsewhere (for example a checkout of
  a central specs repository). They are keyed by ticket, never by project.
- The user remembers the ticket, not the folder. `wf-lib.sh worktree <ticket>` gives the checkout
  its code is in, found by its folder (`.worktrees/<ticket>/`) first, then by the branch the ticket
  records, then by the key in a branch. Work on a ticket **from a session opened in that
  checkout**: every script resolves the ticket, the branch and the diff from the directory it runs
  in, and a session sitting in another checkout would describe the wrong one. A session of another
  ticket does not `cd` there: it tells the user "open a session in <path>".
- `context` warns when the ticket records a branch other than the one checked out, and names the
  ticket's worktree.
- `wf-lib.sh checkout-busy <ticket>` says whether this checkout holds other work, so that switching
  its branch would carry it along: `busy <owner|none> <reason>` (exit 0) for uncommitted changes
  (untracked files count, `.claude/` does not) or, off the base branch, commits ahead of base —
  whether the branch is another ticket's, nobody's or a detached HEAD; `free` (exit 1); exit 2 when
  it cannot tell. `/wf`, `/wf-quick` and `/wf-refine` run it before creating a branch, and offer a
  worktree instead when it is busy.
- `wf-lib.sh branch-name <ticket> "<description>" [type]` is the one naming rule:
  `<ticket>-<slug>` for a tracker key (`branch_pattern`), `<type>/<slug>` for a QUICK ticket, a
  project with `"tracker": {"kind": "none"}` or a key outside `ticket_pattern`
  (`branch_pattern_no_key`); the feature's branch for a workspace slice. `type` defaults to `feat`;
  the slug is up to five words, accents transliterated. A name another ticket records, or one that
  already exists in git with no ticket behind it, is refused.
- `wf-lib.sh worktree-new <ticket> [branch] [--install]` finds or creates the ticket's worktree at
  `<parent of the main checkout>/.worktrees/<ticket>/<repo>` and brings it to ready; it prints only
  the path. The branch is the one given, else the one the ticket records; with neither it refuses
  and shows a `branch-name` example. Before creating, it fetches the branch from its remote (the
  branch's upstream, `checkout.defaultRemote`, `origin`, or the only remote): a branch that exists
  locally is used as it is, one only on the remote is checked out tracking it, and a new one starts
  from the base — the remote's base after the fetch, unless the local base has commits the remote
  lacks. An unreachable remote warns and carries on. It refuses a branch checked out elsewhere, a
  branch another ticket records, and a target folder that is not the ticket's worktree; a worktree
  whose folder was deleted by hand is pruned and created again. Setup runs on every call, doing
  only what is missing: it copies the untracked files under each `worktree.copy` path of the main
  checkout that are absent in the worktree (never a tracked file, never over an existing one), and
  with `--install` runs `worktree.install` there with `WF_MAX_WORKERS` set, under a lock so two
  installs never run at once. Exit 0 ready, 3 created but not ready (each reason on stderr with the
  command that completes it), 1 refused. The setup state lives in the worktree's git dir
  (`wf-setup`), so `wf-lib.sh worktree` can say "install pending" or "install running". Config,
  base and state are always the main checkout's.

## Before writing code

1. **Say where the work goes**, in one line, before the first edit:
   `→ MA-803 (branch MA-803-release-tag-guard)`. If it is not what the user meant, they can stop
   it before any code exists.
2. **Check the request against the ticket's spec.** If what is asked does not fit the spec — it
   belongs to another ticket's scope, or no spec covers it — ask which ticket it is for before
   choosing. When in doubt, ask; do not drop the change into whichever ticket is open.
3. **Files outside the spec.** `wf-lib.sh scope-check <file>...` lists the files that are not in
   the spec's file table (`## Files` of `quick.md`, `## Files to modify/create` of `plan.md`);
   tests, docs and workflow artifacts never count. `hooks/wf-gate.sh` runs it before every edit
   and asks the user when the file is outside (`WF_SCOPE=ask`, the default; `observe` only
   records `scope_outside`; `off` disables it). The hook resolves the ticket from the checkout
   of the file being edited, not from the session's.
