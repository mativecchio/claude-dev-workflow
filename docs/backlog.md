# Backlog — claude-workflow

Format: `guides/backlog.md` (common format). `/wf-board` reads this file. The goal the items are
scored against is in the README (*Goal*). Observations and findings arrive first in
`.claude/workflow/improvement-log.md` (local, unversioned) and leave it once they have an id here.

Horizons follow the product-owner's proposed order of 2026-12-17, made before the goal was
written: a proposal, to re-score against the goal, not an agreed priority. The `Ticket` field is
the wf ticket that works the item, when there is one.

## Open

### WF-3 — Findings inbox: no finding lost

**Status:** blocked · **Horizon:** next · **Lane:** product
**Depends on:** WF-2, WF-5, first part of QUICK-20261216-spec-manual-testing (MR 2 only) · **Needs you:** whether the inbox is versioned; what happens in a project with no backlog
**Ticket:** QUICK-20261216-findings-inbox · **Area:** findings · **Opened:** 2026-12-16

A finding not fixed on the spot is recorded at once, without asking, in an inbox that is safe with
several sessions writing; when the stage closes it is matched against the project's backlog (add
evidence to an existing entry, or a new `Status: to decide` entry with a collision-free id), and the
user gets one line saying which are new. Severe ones are told at once. MR 1 the capture, MR 2 the
delivery to the backlog without duplicates. Evidence: two PadelVision findings lived only in a
handoff, and one was already FE-9, so a write without a search would have duplicated it. Also
covers `/wf-quick`, which appends pending E2E specs to `tech_debt_log` in free form
(`commands/wf-quick.md:178`): it should write a common-format entry through the same path. Its
command points to `guides/documentation.md` (where documents go), as every command that creates a
document does after WF-2.

### WF-5 — Ask before a merge or a close that is missing something

**Status:** in progress · **Horizon:** next · **Lane:** product
**Depends on:** — (WF-4 done, PR #17: read the review record with `wf-review.sh status`) · **Needs you:** —
**Ticket:** QUICK-20261217-merge-check · **Area:** gates · **Opened:** 2026-12-16

Merge: ask (not block) when the review rounds are not done or left important findings, and get the
user's yes in chat. Close (retro, state closed, MR merged): ask when the spec does not match what was
delivered (deviations, scope changes, decisions taken in implementation and review). The quick track
has its own requirements. Evidence: a merge of worktree-new was started without reviewing the fixes;
the worktree-new plan still describes a `mkdir` lock while the code uses a symlink; requiring
validate and test always would have stopped 7 of the 10 merged PRs; `wf-gate.sh` sees only edits,
not `gh pr merge`, and recorded no gate event in 216. Untried here: hooks receive `agent_type`, and
a hook's "ask" still prompts in auto mode. What was reviewed is read with `wf-review.sh status`
(`cycle`, `rounds`, `unreviewed`, `important`, `left`). Full track.

Two MRs: the merge check first (`hooks/wf-merge-check.sh`, PR #39), the close check after it is merged.

The close check (refined on 2026-12-30) runs before the merge, not at a close: tickets have no closed
state, and only 2 of 25 reached `retro`. Claude compares the spec with the branch
(`guides/spec-comparison.md`), `wf-compare.sh` records it and the merge hook asks in the same dialog.
Its known limits: Claude may take something missing for a mere rewrite (it says each one in a line);
an edit of the spec does not expire the comparison; after a rewrite, the compared state is looked for in
the last 20 commits only; in a fork whose `origin` is behind, the merge may ask without need until
`base_branch` names the remote (`upstream/main`). It also changed a rule of the merge check: after the close of a cycle, a
commit that touches only documentation no longer asks. Debt: `wm_gaps` ignores `unreviewed` on a closed
cycle, so a cycle started after its own commit and closed at once passes; `wf-review.sh` and
`wf-compare.sh` source each other, and each has its own copy of the rule that keeps a summary in one short
line, which moving their shared functions to a third file would end; `wf_scope_check` has its own idea of
what is documentation, apart from `weight_docs`; and `wf-diff.sh` weighs as a test any script whose name
holds "spec" or "test", and shows nothing for a branch already merged into the local base to try it.

The merge check:
Probed on 2026-12-23 with a PreToolUse hook answering "ask", one session per permission mode: the
dialog appears in `default`, `auto` and `bypassPermissions` (in bypassPermissions too, and a "no"
stops the command); in `dontAsk` no dialog appears and the command runs, so there the hook denies
and the user's yes is given in the chat and recorded with `wf-review.sh accept-merge`. Every mode
passes `permission_mode` and `tool_use_id`. Known limits of the merge check: a merge from the web
UI, `gh api …/merge`, a local `git merge` into the base plus push, a merge inside `bash -c "…"` or
`eval`, ANSI-C quoting (`$'…'`) holding an escaped quote, a merge run through `xargs` or `find -exec`, `gh pr merge --auto` (asked when it is enabled,
not when it lands), and a merge by branch name or of the current branch, which reads the local tip,
so commits pushed from another clone are not seen. A command that changes directory or sets
`GH_REPO` and also has a substitution, subshell, pipe, heredoc, background `&` or compound command
asks: where its merge runs is not read, and so does `gh pr merge` behind a word it does not know
(`caffeinate`, `doas`), or printed into a shell (`echo … | bash`). In dontAsk the gate is advisory:
nothing tells the user's yes from the model running the printed `accept-merge` on its own. A close's
`--left` names a finding by its summary, or the summary followed by ` (`: when one important finding's
summary is another's followed by ` (`, naming the longer one names both.
Verified on 2026-12-26 with the hook installed, in auto mode: `gh pr merge` of a PR that does not
exist opened the dialog with the hook's reason and recorded `merge_ask`; after the yes, gh failed
and no `merge_accepted` was recorded (PostToolUse runs only on success). Then a throwaway draft PR
with an open review cycle (closed unmerged): the hook resolved it through gh, read its branch's
record and asked "its review cycle is still open".

### WF-6 — Record code written with no spec or an unapproved plan

**Status:** to decide · **Horizon:** next · **Lane:** product
**Depends on:** — · **Needs you:** whether it goes on the quick track
**Ticket:** QUICK-20261217-spec-gate-observe · **Area:** gates · **Opened:** 2026-12-16

Observe only: record each time code is written with no validated spec or with a plan not approved,
so that blocking (WF-12) is decided on evidence. From the log entry asking that `/wf-implement`
not start until the spec passed a double review, configurable in config.json.

### WF-44 — Status line: show the ticket's worktree when the session is in another folder

**Status:** ready · **Horizon:** next · **Lane:** product
**Depends on:** — · **Needs you:** —
**Area:** sessions · **Opened:** 2026-12-23

Split from WF-7. On 2026-12-17 the repo-backlog session created its worktree and kept working from the
main checkout. The status line (`cmd_statusline`, `scripts/wf-session.sh`) then showed the branch of the
session's folder and "⚠ this checkout is QUICK-20261216-SPEC-MANUAL-TESTING", not the branch the work was
on. When the ticket the session is tied to has a worktree elsewhere (`wf-lib.sh worktree`), show both: the
session's folder (dimmed) and that worktree with its branch (`→ .worktrees/<ticket> <branch>`), without the
⚠. A session that moves to the worktree already shows the right branch, so WF-7 does not need this; it
matters for sessions that do not move, and for WF-9.

Extended on 2026-12-23 from the QUICK-20261223-update-command session; to be done right after WF-7:

- Starting another ticket in the same session moves the label and the tab to it. That session, tied to
  QUICK-20261222-TITLE-AFTER-CLEAR, started its ticket through `wf-session.sh allow`, and both kept the first
  ticket until `wf-session.sh bind` was run by hand. WF-7 makes the commands run `bind`, on
  a move and when the work stays in the checkout; left is a session that starts a ticket without them.
- With no ticket (`main`, `master`, `develop`), show only the repo and the branch, without the grey "no ticket".
  A session tied to a ticket keeps its label there.

### WF-35 — Keep the main checkout on its base branch

**Status:** ready · **Horizon:** next · **Lane:** product
**Depends on:** — · **Needs you:** —
**Area:** worktrees · **Opened:** 2026-12-22

`guides/ticket-resolution.md` creates a ticket's branch in the main checkout when `checkout-busy` says
it is free, so the first session to find it free takes it. With several sessions open, the others then
show a branch that is not theirs, `install.sh` is no longer on `main`, and the shared `project.json`
is read from a ticket's branch. On 2026-12-22 a session working WF-19 in its worktree saw its status
line change to `feat/sessions-iterm2`, which another session had checked out there.

An opt-in config key, per project: every ticket goes to its own worktree (`worktree-new`) even when
the main checkout is free, and `/wf`, `/wf-quick` and `/wf-refine` never switch its branch. Off by
default, since a worktree costs an install in repos such as React Native ones; on in this repo.
Seen again on 2026-12-23: `checkout-busy` said `free` for a main checkout where another session had
just created its branch, with nothing committed yet.
Without WF-7 each ticket would need a new session, so WF-7 goes first or with it.

### WF-8 — Product agents read only their own project

**Status:** to decide · **Horizon:** next · **Lane:** product
**Depends on:** — · **Needs you:** whether it goes before using the PadelVision and Prosite product-owners, or later
**Ticket:** QUICK-20261217-po-project-scope · **Area:** agents · **Opened:** 2026-12-17

A rule and a guard so that `product-owner` and `project-manager` read only the project they were
called for, and do not score items without a written goal. Not scored yet.

### WF-9 — One session opened in a project's workspace for all its repos

**Status:** to decide · **Horizon:** later · **Lane:** product
**Depends on:** WF-2 · **Needs you:** whether it is worth doing (to analyze, not decided)
**Area:** sessions · **Opened:** 2026-12-17

Open Claude once in a project's workspace folder and work on any ticket of its repos without a
session per checkout. Today `guides/ticket-resolution.md` requires a session opened in the ticket's
checkout, because scripts resolve ticket, branch and diff from the current directory. Doing it means
scripts take the checkout explicitly, while the guard still ties one session to one unit of work.
Non-code work (backlog, discover, product-owner, board) already works from the workspace. Related:
WF-7, WF-10, WF-44.

### WF-10 — Bind a session to what the user opened it for, and ask before renaming it

**Status:** to decide · **Horizon:** next · **Lane:** product
**Depends on:** — · **Needs you:** the design (agreed only as a direction)
**Area:** sessions · **Opened:** 2026-12-17

The user names each session after the story, task, epic or feature it was opened for, to tell many
sessions apart and send work to the right one. `wf-session-guard.sh` overrode that: a session opened
for repo-backlog first wrote to the shared improvement log in the main checkout (on
`feat/spec-manual-testing`), was bound to that branch's ticket and renamed silently. In the same
session a `wf-event.sh` call without `WF_TICKET` was recorded under the branch's ticket too.
Direction to analyze: a `UserPromptSubmit` hook takes the ticket, epic or feature the first message
names as the candidate; the guard asks before binding when it differs from the branch or there is
none; a write to shared workflow files does not bind; the unit may be an epic or feature
(`wf-session.sh feature`). Cost: one question per session when the first message names nothing.
Untried: a hook's "ask" in auto mode.

Done in WF-7 (2026-12-23): an edit inside a ticket's folder neither binds nor asks. Left: the files
directly under the tickets root, the improvement log included, and any write made by Bash.

Seen on 2026-12-28, a request that belongs to no ticket: asked to bring the base branch into every
branch of the user's that was behind, a session merged and pushed in the checkouts of four tickets. It was
tied to one of them and renamed to it at the next prompt, and each change in the others was recorded as a
`session_cross`. A loop with `cd "$dir"` hid the first two checkouts from the guard, which only reads
literal paths; the shell stayed in the last one, and the next command, run from there, seems to have tied
the session. The design also needs:

- A session that is on purpose tied to no ticket, for work across several: not bound, not renamed, not
  asked at each checkout. To decide: who sets it (the user, or a first message that names no ticket and
  covers several) and what keeps it from becoming a way around the guard.
- A way to undo a wrong binding (`wf-session.sh unbind`): today there is only `bind` to another ticket.

Seen on 2026-12-30, trying WF-7: a session that moves to another ticket with `/cd` keeps the previous ticket's name,
also after a `/clear`, and the status line only suggests `/rename`. Other sessions use that name to reach it, and
`wf-sessions.sh on` then says a ticket is open in a session named after a different one.

WF-9 needs the same decision, for a session opened in a project's workspace.

Also: the status line suggests `(/rename <ticket>)` whenever the session's name is not the ticket
in upper case, so a name the user chose ("repo-backlog") is flagged as wrong.

### WF-54 — Commands the session guard still misreads

**Status:** ready · **Horizon:** later · **Lane:** product
**Depends on:** — · **Needs you:** —
**Area:** sessions · **Opened:** 2026-12-29

Left by the fourth review round of WF-51, all in `redirect_files` (`hooks/wf-session-guard.sh`):

- `docker-compose`, `adb` or `sail` behind a known wrapper (`timeout 60 docker-compose exec app sh -c '… > f'`)
  is read as a write in this checkout.
- `bash -c` behind `gtimeout`, `flock`, `setsid`, `doas`, `ionice` or `/usr/bin/time` is not read.
- A script behind `env -C <dir>` is not read, not even its absolute paths.
- An input redirect before the command (`< list xargs sh -c '…'`) hides its script.
- An `eval` inside an `eval`, after a `cd`, puts the outer one's redirect in the wrong folder.

The same hook's check for git writes, tried on 2026-12-30 after WF-7, matches the text and not the command. Four review
rounds showed that each change to the pattern fixes one case and breaks another, so read the command instead:

- `git push; echo done`, `git stash&&ls`, `(git pull)` and `git push|cat` are not seen as changes. Accepting the separator
  after the verb made reads count: `grep -E '(git push|git pull)' .`, `git tag; ls`, `$(git tag)`.
- A git write named in quotes can count as a change: `git stash list; grep 'git push|git pull' .`.
- One change makes the guard judge every folder the command names, not only the one it changes:
  `git commit -m x && git -C <other ticket's checkout> log` asks.

The redirect reader is over 100 lines of `awk` and each review found rarer cases. Before adding more, compare
it with what `bash` writes on random commands, and weigh reading less instead.

### WF-55 — A fix can pass as reviewed when the branch is already in the local base

**Status:** ready · **Horizon:** next · **Lane:** product
**Depends on:** WF-5 · **Needs you:** —
**Area:** gates · **Opened:** 2026-12-30

`wf-review.sh` measures a branch against the local base when that is the later fork point. Once the branch is merged into
the local base, to try it, nothing is left against it, so every commit gets the same content id. Reproduced validating
WF-5, with the remote's base behind:

- The branch is merged into the local `main`, a cycle starts with a minor finding, and the fix is committed and merged
  there too. `next` says `fix` instead of `review`, `round` refuses with "nothing changed", and after `close done` the
  merge does not ask, with `unreviewed=1`.
- A commit amended after the close stops counting once the branch is merged there.

`wf-compare.sh` had the same defect. What it does now, to try here: measure against the remote's copy of the base
(`sp_prepare`), and give an empty diff the commit's SHA as its id (`sp_code_id`). `wf-diff.sh` shows nothing for such a
branch, for the same reason. Take with it the third file for the functions the two scripts share (WF-5, *Debt*).

### WF-11 — Calibrate the complexity rubric

**Status:** parked · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Ticket:** QUICK-20261216-rubric-calibration · **Area:** metrics · **Opened:** 2026-12-16

Reopens with 5 closed tickets that have an estimate (2 on 2026-12-17). Calibration cannot tell the
old and new *Shared state / races* definitions apart: needs a machine-readable `rubric` on
`complexity_estimate` and in `complexity.json`, `wf-stats.sh calibration` reporting error per rubric
and counting only the latest estimate per ticket (a re-run analyze is counted twice), `/wf-retro`
scoring with the estimate's rubric, and a test. Optional: a `redesign` value for
`finding_decision`; a tag per shared-state entry in plan.md (concurrent-write / ordered-write /
read) checked by `/wf-review-plan`.

### WF-12 — Block implementing without a validated spec

**Status:** parked · **Lane:** product
**Depends on:** WF-6 · **Needs you:** —
**Area:** gates · **Opened:** 2026-12-16

Reopens when WF-6 has recorded 3 distinct tickets that wrote code with no validated spec. Then:
`/wf-implement` does not start until the spec is validated and reviewed twice, configurable
(number of reviews, or off). `wf-gate.sh` runs only in observe mode today (`WF_GATE=enforce`).

### WF-13 — `wf-diff.sh --stat`, `--files` and the full diff count untracked files

**Status:** parked · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** diff · **Opened:** 2026-12-08

Reopens when a review misses a new file. `--size`, `--weight` and `--quick` count untracked files
since PR #10; `--stat`, `--files` and the plain diff still do not, so `/wf-validate` can miss a new
file.

### WF-14 — Replace the worktree install lock with a standard primitive

**Status:** to decide · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** the redesign (R7: the user decides it)
**Area:** worktrees · **Opened:** 2026-12-14

The symlink lock of `_wf_install_take` / `_wf_install_running` (`scripts/wf-lib.sh:390-470`) went
through four review rounds in worktree-new, each finding a race in the previous fix. Still open: it
stores `$$`, the parent shell's pid when wf-lib.sh is sourced (bash 3.2 has no `$BASHPID`), so a
lock taken from an interactive terminal looks live while that terminal is open; a reused pid looks
live for good (only `kill -0`, no start time); a signal between `ln -s` and `exit 0` leaves the lock;
a three-way race on a stale lock returns 2 with a permissions-style message; a lock directory of the
earlier format is removed with `rm -rf`; none of the races nor the INT/TERM trap has an automated
test. If it changes again: `flock` where available, or a lock owned by pid plus start time.

### WF-15 — Worktree setup marker: record whether an install ran, and keep its log

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** worktrees · **Opened:** 2026-12-14

The marker (`ready|installed|pending`, `wf_worktree_setup`) cannot tell "installed" from "no install
configured": a repo that adds `worktree.install` later sees its worktrees as ready and `--install`
skips them (today: `rm <gitdir>/wf-setup`). The background install's output goes only to the task's
stderr: tee it to `<gitdir>/wf-install.log` and name it in the "install failed" line
(`wf-lib.sh:521`). `worktree-new <ticket> <branch>` rewrites a recorded branch without a warning.

### WF-16 — Pure decisions out of `wf_worktree_new`, `wf_checkout_busy` and `wf_worktree_setup`

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** worktrees · **Opened:** 2026-12-14

`wf_worktree_new` is ~90 lines (`wf-lib.sh:589-678`), not the planned ~40-line orchestrator; the
other two mix reads with the decision. Extract `_wf_worktree_start`, `_wf_busy_decision` and
`_wf_setup_state`, testable without git.

### WF-17 — Split `scripts/wf-lib.sh`

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** WF-16 (soft) · **Needs you:** —
**Area:** scripts · **Opened:** 2026-12-07

1726 lines with ~10 clusters (ticket, workspace, worktree and branch, tracker, model routing…).
First cut: worktree and branch helpers into `scripts/wf-worktree.sh`.

### WF-18 — One rule for ticket keys: case and validation

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** tickets · **Opened:** 2026-12-14

Only `worktree-new` and `branch-name` normalise keys; `wf_ticket_resolve`, `WF_TICKET` and
`context <ticket>` accept lower-case and unvalidated keys. `wf_worktree`'s loose fallback regex is
case-sensitive and puts `$t` in a regex unescaped (`wf-lib.sh:370`). Session keys are upper-cased
(`QUICK-…-REPO-BACKLOG`) while ticket folders keep the lower-case slug; check whether messaging a
session by its ticket name is case-sensitive. A tracker project keyed QUICK (`QUICK-123`) is refused
(`_wf_key_normalise`). `ws_ticket_of` (wf-session.sh) reads path segments before the branch, which
`wf_ticket_resolve` never does, and its comment says they follow the same order.

### WF-20 — Architecture doc and ticket-resolution guide out of date

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** docs · **Opened:** 2026-12-14

`docs/architecture.md` does not list `<worktree gitdir>/wf-setup`, the install lock, nor
`worktree-new`, `branch-name` and `checkout-busy`. `guides/ticket-resolution.md` does not say that
a pointer (`activeTicket`) written on a clean branch of another ticket has no effect.

Also, checked on 2026-12-22: `docs/architecture.md` names none of about 20 scripts and hooks (among
them `wf-session.sh`, `wf-daily.sh`, `wf-resources.sh`, `wf-session-guard.sh`, `wf-prod-guard.sh`).
The README's *Repo structure* leaves out `guides/`, the team agents, several hooks and `wf-session`,
`wf-daily` and `wf-voice`, and the README never mentions the `mr_size` config key.

### WF-36 — `base_branch` written as `<remote>/<name>`

**Status:** to decide · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** whether to support `origin/main` everywhere, or refuse it with a message
**Area:** git · **Opened:** 2026-12-22

`wf-diff.sh`, `checkout-busy`, `commits` and `base-start` read `origin/main` as the branch `main` of
`origin` since WF-19; the rest does not, and never did (checked against `main` on 2026-12-22):
`_wf_project_sources` cannot compare `project.json` with the base, the board cannot tell merged
tickets, and `wf-review.sh start` does not refuse the base branch. Refusing the form in
`project-check` and `/wf-init` may be enough, since a plain name now finds its remote. Also, with any
base: `worktree-new` skips the base's fetch when a different remote is down, and `wf-diff.sh` shows an
empty change, with no message, when the branch and its base share no history.

### WF-21 — wf-lib functions tested under zsh

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** tests · **Opened:** 2026-12-14

Only `_wf_resources_bin` is tested sourced from zsh (`tests/test-scripts.sh:884`).

### WF-22 — `wf_tracker_notice` and `_wf_has_tracker_key`

**Status:** to decide · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** whether keys that do not match the pattern stop getting tracker notices
**Area:** tracker · **Opened:** 2026-12-14

`wf_tracker_notice` keeps its own "no tracker key" conditions on purpose; switching to
`_wf_has_tracker_key` would add "does not match the pattern" and change who gets notices.

### WF-23 — A global `language` honoured by every command

**Status:** to decide · **Horizon:** later · **Lane:** product
**Depends on:** WF-2 (soft) · **Needs you:** whether every /wf-* command honours the global key
**Area:** config · **Opened:** 2026-12-15

Only `/wf-board` reads `language` from `~/.claude/workflow/config.json`, inline in `wf-board.sh`;
`wf_language` ignores it. If every command should, move the read into wf-lib. Fits the project
level of WF-2.

### WF-24 — Duplicated path and registry rules

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** scripts · **Opened:** 2026-12-14

`scripts/wf-session.sh` keeps its own copy of path resolution (`~/`, around line 188) instead of
`wf_resolve_path`; `wf_workspace_check` greps the registry loosely while `wf_registry_repos` parses
its Key/Path table; `_looks_like_items` (`wf_board_parse.py:256`) repeats parse_backlog's
comment/fence/section scan.

### WF-25 — Board tests for invalid UTF-8 and `~/` in related_projects

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** tests · **Opened:** 2026-12-14

No test feeds a backlog with invalid UTF-8, nor a `related_projects` path starting with `~/`.

### WF-26 — `install.sh` copies hooks by a list but checks them by glob

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** install · **Opened:** 2026-12-07

`install.sh:325` copies seven named hooks; `install.sh:88` checks `hooks/*.sh`. A new hook is
checked but never installed.

### WF-27 — `project-manager` reads the board model

**Status:** to decide · **Horizon:** later · **Lane:** product
**Depends on:** — · **Needs you:** whether it is worth it while the agent is on trial
**Area:** agents · **Opened:** 2026-12-08

The `project-manager` agent parses backlogs on its own; it could read `wf-board.sh --json`.

### WF-39 — Remember the size the user already accepted

**Status:** to decide · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** how much a change may grow over an accepted size before asking again
**Area:** diff · **Opened:** 2026-12-23

Left from WF-28. When the user keeps a change over the quick limit, only prose in `quick.md` says so:
`/wf-quick`'s second measure, `/wf-mr-review` and `guides/review-rounds.md` see the exit 3 again. Record
the accepted numbers and let the script compare against them, with room for small growth. A rule in
prose was tried in WF-34 and removed after four review rounds.

### WF-38 — `wf-sessions restore` names each iTerm2 window after its project

**Status:** to decide · **Horizon:** later · **Lane:** product
**Depends on:** — · **Needs you:** whether a Python dependency and iTerm2's API permission are worth it
**Area:** sessions · **Opened:** 2026-12-22

`restore` opens one iTerm2 window per project, but its title is the current tab's, so the project is not
seen. By hand it is Window → Edit Window Title. AppleScript cannot do it, checked on iTerm2 3.7.10: the
window's `name` is read-only, and `iterm2.set_title` and `iterm2.create_tab_group` are not registered for
`invoke API expression`. To look at: iTerm2's Python API (window title, or a named tab group), or a profile
per project with its own window title, which needs neither.

### WF-37 — `wf-sessions restore` misses some sessions that did not start

**Status:** ready · **Horizon:** later · **Lane:** product
**Depends on:** — · **Needs you:** —
**Area:** sessions · **Opened:** 2026-12-22

Left by the fourth review round of WF-30. `restore` stops when a session is stuck before Claude starts,
and knows it by the process running the command it typed. Three cases escape it:

- A `claude` alias whose flag has a separate value (`--model opus`): the stuck session is not recognised,
  the rest are opened, and running it again may open it twice.
- A `claude` launched by `node` with options: the same.
- Claude starts in no tab (a shell that takes over a minute, or no `claude` in its PATH): it goes on, a
  batch at a time. Stopping after two in a row was tried and removed: two broken sessions blocked the rest.

Each round found gaps in the previous one's rule, so do not widen the pattern again: look for a direct
signal, such as the tty of the tab, which iTerm2 and Terminal both give.

### WF-29 — Restore sessions after a hard power-off

**Status:** to decide · **Horizon:** later · **Lane:** product
**Depends on:** — · **Needs you:** whether it is worth a hook that keeps state
**Area:** sessions · **Opened:** 2026-12-22

`wf-sessions.sh` finds the sessions closed together by their exit writes. A power cut leaves none, so
nothing is marked. A hook recording open and close would tell which were open.

### WF-31 — A restored session checks what was left halfway

**Status:** to decide · **Horizon:** next · **Lane:** product
**Depends on:** — · **Needs you:** opt-in or default
**Area:** sessions · **Opened:** 2026-12-22

`wf-sessions.sh restore` would reopen each session with a first prompt: check, read-only, what was left
halfway (uncommitted changes, background tasks that died, the ticket's stage and next step), report it
briefly and wait for the user before changing anything. By default, every reopened session would start
working at once, using tokens and CPU; opt-in looks safer.

### WF-42 — Type `/cd` and `/clear` for the user after a merge

**Status:** to decide · **Horizon:** later · **Lane:** product
**Depends on:** — · **Needs you:** whether to turn mods on
**Area:** worktrees · **Opened:** 2026-12-23

The last steps of a ticket (`commands/wf-clean.md`, *After a merge*) still ask the user to type `/cd <main checkout>`
and `/clear`. No hook output does it. A mod may: the API of 2.1.355 declares `$.command.run`, "as if the person typed
`/command args`". Not tried.

### WF-43 — Other writers still reach another ticket through the pointer

**Status:** to decide · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** whether `/wf-retro` from the base branch must name its ticket
**Area:** ticket resolution · **Opened:** 2026-12-23

`set-state` refuses a pointer whose ticket records another branch (WF-40). `enter-stage`, `tracker-done` and the
stage counter of `hooks/wf-telemetry.sh` have the same fallback and still write. Refusing there too would stop
`/wf-retro` run from the base branch after a merge, where the pointer is the only source.

### WF-52 — The `project.json` warning offers a command that can write in another ticket

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** ticket resolution · **Opened:** 2026-12-28

When this checkout's `project.json` differs from the default copy, `wf-lib.sh project-check` prints
`WF_TICKET=<ticket> wf-lib.sh set-state project_config '"branch"'`, ready to run. That ticket can come from the
`activeTicket` pointer alone, so it may belong to another session, and an explicit `WF_TICKET` skips the check that
`set-state` does on the pointer (WF-40). Print the ticket only when the branch or `WF_TICKET` names it; otherwise ask
for it. Found by reading the code in the review of PR #33, not reproduced; it came with PR #30.

### WF-53 — `/wf` lets a ticket go on in another ticket's branch

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** ticket resolution · **Opened:** 2026-12-28

When the current branch is not the ticket's, `/wf` (Step 2) offers to stay on it with `WF_TICKET=<ticket>` on every
`wf-lib.sh` call. On a branch that names another ticket, any later call without the variable (another stage, another
session, after a compaction) resolves that other ticket and writes in its state. Offer to stay only on a branch that
names no ticket. Found by reading the code in the review of PR #33, not reproduced; it came with PR #30.

### WF-47 — Take the ticket from the worktree's folder

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** ticket resolution · **Opened:** 2026-12-26

`wf-session.sh` reads the ticket from `.worktrees/<ticket>/` first; `wf-lib.sh` ignores the folder when it resolves one, so
the two can name different tickets for the same checkout. Tried in the PR of WF-40 and taken out: it changes every
command, so it needs the full flow. A first version is in the local branch `feat/ticket-from-worktree-folder`. Left to
solve there: a ticket's own worktree with uncommitted work reads as busy and `worktree-new` then refuses; a ticket
activated in a worktree filed under no ticket is ignored; `checkout-busy` must read the ticket pattern from the main
copy of the config; six commands recover a missing ticket by writing the pointer. As in
`main`, in a worktree filed under another ticket `enter-stage` and `tracker-done` still write through the pointer,
`checkout-busy` says it is free when clean, and `/wf-refine` goes on when the new branch is declined; `context` can send
the user to the worktree they are in; and `set-state` with no ticket fails without a message.

### WF-50 — A name given with `claude -n` can be lost

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** sessions · **Opened:** 2026-12-26

`hooks/wf-session-guard.sh` renames the session when the launch name equals a title it once gave to another session: a
launch name leaves no `/rename` in the transcript to tell them apart. Found by a review; not reproduced.

### WF-41 — `tests/test-scripts.sh` depends on how it is run

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** tests · **Opened:** 2026-12-23

Two runs at once collide on a `sibling` folder next to the temporary one, and its trap case fails when it is started in
the background, where INT is ignored. It also keeps a fixture at the fixed path
`/tmp/wf-good.json`, which a second run deletes: 14 false failures on 2026-12-26.

### WF-45 — The session guard reads `specs_root` from `config.json` only

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** sessions · **Opened:** 2026-12-24

`wf-lib.sh tickets-root` also honours `specs_root` in `project.json`, for a project of one repo
(`guides/documentation.md`); `ws_tickets_root` (`scripts/wf-session.sh`) does not. There, an edit in a ticket's folder still
asks when the specs checkout is on another ticket's branch, and the status line does not find the ticket's feature. It
fails on the safe side. Found validating WF-7.

### WF-46 — Two cleanups at once sometimes leave a branch behind

**Status:** ready · **Horizon:** later · **Lane:** foundation
**Depends on:** — · **Needs you:** —
**Area:** worktrees · **Opened:** 2026-12-24

The case "two at once: nothing is left" of `tests/test-clean-remove.sh` failed once in seven runs on 2026-12-24, with two
other suites running: the local and the remote branch were still there (`lr`) after a third call that should have finished
the job. Either `wf-clean.sh remove` can leave a half-done row that the next call does not pick up, or the test reads too
soon. Find out which before touching the lock (`R7`).

Seen again on 2026-12-30, with the same `lr`: once in eight runs of the suite, with three other suites running.

## Dropped

Log entries and tech debt with no id, and why:

- Moving PadelVision's backlogs to the common format and its workspace config (wf-board plan):
  PadelVision's own work, from its session (WF-2).
- `wf_tickets_root` and `wf_related_path` on `wf_resolve_path` (wf-board plan): done
  (`wf-lib.sh:66`, `:803`).
- `/wf` writes `activeTicket` on every stage start (worktree-new plan): it now writes it only when
  the work stays in that checkout (`commands/wf.md`, step 3).
- `wf-diff.sh --size` counts only committed work (worktree-new plan): done in PR #10; the rest is
  WF-13.
- Guard on closing (log, 2026-12-16): part of WF-5.
- The PR #11 minor findings (log, 2026-12-16): part of WF-4.

## Done

| Item | Closed | Commit |
|---|---|---|
| WF-1 — A versioned backlog and a written goal for this repo | 2026-12-17 | PR #13 |
| WF-2 — Documentation per project, and a two-level config | 2026-12-19 | PRs #14, #15 |
| WF-4 — Review the fix increment without being asked | 2026-12-22 | PR #17 |
| WF-19 — Base branch on any remote, and a stale local base | 2026-12-22 | PR #21 |
| WF-30 — `wf-sessions` in iTerm2 | 2026-12-22 | PR #22 |
| WF-34 — A final step that updates the documentation when the change needs it | 2026-12-22 | PR #24 |
| WF-32 — Clean up a ticket's worktree and branches after its merge | 2026-12-23 | PRs #26, #29 |
| WF-28 — Documentation weighed apart from production | 2026-12-23 | PR #25 |
| WF-33 — `wf-board.sh` finds branches on any remote | 2026-12-23 | PR #28 |
| WF-40 — `set-state` never writes in another ticket through the pointer | 2026-12-23 | PR #30 |
| WF-48 — The version notice can suggest a downgrade after `/wf-update` | 2026-12-27 | PR #34 |
| WF-49 — `/wf-update` accepts a copy inside another repository | 2026-12-27 | PR #34 |
| WF-51 — A read-only command bound a session to an old ticket of a main clone | 2026-12-29 | PR #38 |
| WF-7 — After creating a worktree, offer to continue in this session | 2026-12-30 | PR #33 |
