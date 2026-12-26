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
| `slice` | In a repo of a workspace (`workspace` in the repo's own `config.json`, never in `project.json`), the feature branch `NNN-name` gives the slice ticket `NNN-<key>` (`001-upload` → `001-fe`) | Read from git and config |
| `branch` | The ticket key in the branch name (`fix/MA-801` → `MA-801`; pattern `ticket_pattern` in the project config, read from the main checkout's copy even when a ticket chose its branch's) | Read from git, always current |
| `folder` | The ticket the worktree is filed under (`.worktrees/<ticket>/<repo>`), when the name is a ticket with a folder in the workflow, or a key as written | Where the user filed the work |
| `pointer` | `activeTicket` in the root `state.json` | A memory: confirm it with the user before writing anything. Never used in a worktree under `.worktrees/`: its folder names the ticket, or there is none |

No source → `context` fails and asks for the ticket. Never guess one.

Until a new ticket has its branch, pass it explicitly: `wf-lib.sh context <ticket>`, and prefix
the later `wf-lib.sh` calls with `WF_TICKET=<ticket>`. Once the branch exists, record it with
`WF_TICKET=<ticket> wf-lib.sh set-state branch '"<branch>"'`; from then on any checkout of that branch
resolves the ticket on its own. `set-state` refuses to write through the `pointer` when that ticket
records another branch, and never records a branch through it.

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
  whether the branch is another ticket's, nobody's or a detached HEAD, and for a worktree filed under
  another ticket, even clean; `free` (exit 1); exit 2 when
  it cannot tell. `/wf`, `/wf-quick` and `/wf-refine` run it before creating a branch, and offer a
  worktree instead when it is busy.
- `wf-lib.sh branch-name <ticket> "<description>" [type]` is the one naming rule:
  `<ticket>-<slug>` for a tracker key (`branch_pattern`), `<type>/<slug>` for a QUICK ticket or a
  project with `"tracker": {"kind": "none"}` (`branch_pattern_no_key`); the feature's branch for a workspace slice. `type` defaults to `feat`;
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
- `/wf-clean [ticket]` (`wf-clean.sh`) lists the worktrees tickets left behind and says which are merged with
  nothing pending, which need a look and why, and which are in use. With the user's yes, and never forcing git, it
  removes the worktree and the branches of the merged ones; a doubtful one is asked alone and keeps its branch. It is
  offered after a ticket's PR is merged, and `/wf` says when merged ones are left.

### Where a ticket's work goes

`/wf`, `/wf-quick` and `/wf-refine` decide it the same way, in this order:

1. **Its code is elsewhere.** `wf-lib.sh worktree <ticket>` prints a checkout other than this one →
   relay every ⚠ line it prints, say "<ticket> is in <path> — open a session there", and stop.
2. **It is here.** The current branch is the ticket's → work here.
3. **Otherwise**, `wf-lib.sh checkout-busy <ticket>`:
   - **exit 1** (`free`) → work here, after the user agrees:
     - the ticket records a branch → `git fetch <remote> <branch>` (a failure is fine: it may
       exist only here), then `git checkout <branch>`; if it has an upstream and is behind it
       (`git rev-list --count <branch>..<branch>@{upstream}`), say so. No `set-state`: it is
       recorded already. If the checkout fails, show its error. Only when the branch is found
       neither locally nor on a remote (`git show-ref` lists no `refs/heads/<branch>` and no
       `refs/remotes/*/<branch>`), ask: create a new branch (as below, replacing the recorded
       one), or stop? Say whether the fetch failed: a deleted branch and an unreachable remote
       look alike. Any other failure → stop. Never replace a recorded branch on your own.
     - otherwise → create one with the name from `wf-lib.sh branch-name` (each command says from
       which base and with which type) and record it with
       `WF_TICKET=<ticket> wf-lib.sh set-state branch`.
   - **exit 2** (it cannot tell) → say so, and ask: work here, or a worktree? Never take it as
     free: switching branch carries uncommitted work along without a word. "Here" goes on as
     `free`; "a worktree" as `busy` below.
   - **exit 0** (`busy <owner|none> <reason>`) → don't switch branch under that work. Say whose it is
     and why (`busy MA-12 uncommitted changes` → "this checkout has MA-12's uncommitted changes";
     `none` → "work that belongs to no ticket"), and offer
     `wf-lib.sh worktree-new <ticket> <branch>` — the recorded branch, else one from `branch-name`.
     - It exits `0` ready, or `3` created with something pending → relay every ⚠ line verbatim. If
       one is "install pending", start `wf-lib.sh worktree-new <ticket> --install` in the background
       from here, within `WF_MAX_BACKGROUND` (`wf-resources.sh background`), and report when it
       ends. Then say "<ticket> is in <path> — open a session there", and stop.
     - It exits `1` → show its message and stop.
     - **The user declines** → don't switch branch and don't create one here. Say the ticket can
       start once this checkout is free (its work committed, stashed or moved), and stop.
4. **The pointer** (`activeTicket`) is written only when the work stays here: 2, or 3 on `free`
   (or on exit 2 when the user chose here), whether or not a branch was created. One exception:
   the user declined the switch or the new branch while the current branch, or the worktree's
   folder, belongs to another ticket → stop and say so; that wins over the pointer, and the next stage would write
   into the other ticket.
   Stopping at 1 or 3 means no `cd` there, no pointer, and no "now active": a session works one
   ticket, so the work goes on in a session opened in that checkout.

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
