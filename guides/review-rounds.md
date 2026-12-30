# Review rounds: reviewing your own fixes

Fixing what a review found brings new defects, so the fixes are reviewed too, without the user
asking. `~/.claude/scripts/wf-review.sh` keeps the record and says what comes next; this guide says
what to do with it. The user is asked at a stop and at the end, not at each round.

## When it starts

After fixing findings of `/wf-mr-review`, `/code-review` (typed or run, with or without `--fix`) or
`/wf-validate`, on the full and on the quick track, in a checkout of the user's own ticket. In
`/wf-validate` the user still decides on each finding first.

Not for someone else's MR, and not for a review this cycle itself ran. With no ticket there is no
record: say so and do not start. When `start` refuses (exit 4), show its message and do not start.
On a branch that names no ticket, `start` needs `WF_TICKET=<ticket>`, and so does every later call
of the cycle.

## Before the first fix

```bash
~/.claude/scripts/wf-review.sh start <mr-review|code-review|validate> \
  --important "file:line summary" --minor "file:line summary" --race "install lock"
```

One `--important` or `--minor` per finding to fix, and `--race` with a short name for each lock or
race among them. Compare with the `known_races` it prints: the same mechanism keeps the same name.

- **The fixes are already committed** → add `--commit <the commit that was reviewed>`.
- **The reviewed work is not committed yet** (normal on the quick track) → ask once to commit it, in
  `/wf-commit`'s format, and start on that commit; otherwise the feature and the fix would share one.
  If the user says no, do not start, and say at the end that the fixes were not reviewed.
- **The fixes were already applied over uncommitted work** (`/code-review --fix`) → `start` first, on
  the current `HEAD`, then ask once to commit: the first round reviews both.

## A round

`wf-review.sh next` prints `state`, and after a cut session it says where the cycle was.

1. **`fix`** — go through its `finding=` lines.
   - Check each finding against the current code first; drop one that no longer applies.
   - Before the first edit of a file in the round, run `git status --porcelain -- <file>`. Any output
     is a change that is not the cycle's: stop and ask whose it is.
   - A file outside the plan's file table (`quick.md`'s *Files* on the quick track), Markdown
     included, is a *scope* stop.
   - Minor findings never add a round. Fix the trivial ones in the same commit; the others go to
     `--left` at the end, as does a valid finding the user declines, with the reason.
   - Nothing to fix after all → `close done --left "minor: <summary> (not a bug: <why>)"`, one per finding.
   - `fix` prints no range: there is nothing to review until a fix is committed.
2. **Verify** — run the tests of what changed, and the full `wf-checks.sh` before the review of round
   2 and later, since it may be the last. Red → no commit and no review until they pass. If they
   cannot be made to pass, show the error and ask.
3. **Commit** — one commit per round, in `/wf-commit`'s format, without asking and without pushing:
   ```bash
   git add -- <the files that exist>
   git commit -m "<message>" -- <every file of the fix, removed and old names included>
   ```
   Finish an unfinished merge first. A commit hook that fails counts as a failing check.
4. **`review`** — run `/code-review high <from>..<to>` with the values `next` printed, and wait for
   its result. Drop findings outside that range, and, when it holds a merge of the base, those on
   lines the branch does not change. With `basis=branch`, tell the user the last reviewed commit was
   not found and the whole branch is being reviewed.
   - **It fails or is not available** → retry once, then review the range yourself for the same
     scope (bugs, security, performance, simplification) and record it with `--inline`.
5. **Record at once**, before fixing anything: a review that is not on record is run again.
   ```bash
   ~/.claude/scripts/wf-review.sh round <to> --important "..." --minor "..." --race "..."
   ```
   Only findings that hold against the current code; `nit` and `pre_existing` count as minor. None
   → no option. Use `to` as `next` printed it (only `review` prints one), not `HEAD`: the user may have committed meanwhile, and
   those commits belong to the next round. It prints the next `state`.

Two rounds are the default. A third or fourth runs only when the previous one found something
important, and a round with nothing to fix ends the cycle.

## Stops

Show what is left and ask. The cycle stays open while the user decides.

| Stop | When | Then |
|---|---|---|
| `same-race` | `next` says so: a lock or race already fixed needs another fix | No more patches. Propose the redesign of `R7` (`responsibilities.md`); on the quick track, escalate as `/wf-quick` Step 4 says |
| `round-limit` | `next` says so: the fourth round still found something important | Go on, redesign, or record it as debt. Say that going on starts a new count |
| scope | A fix changes the scope, the agreed behaviour, or files outside the plan; on the quick track, also `wf-diff.sh --quick` exiting 3 | Go on only with the user's yes |
| checks | The checks cannot be made to pass | The user decides |

To go on after `same-race` or `round-limit`: `close <reason>`, then `start user` with what is still to
fix. A redesigned mechanism gets a new `--race` name; a patch the user insists on is started without
`--race`. When the user stops there instead, `close <reason> --left "important: ..."`. Any close
leaves every important finding still open that `--left` does not name, so the merge check sees it.
A finding that turned out not to apply is named with its own summary and the reason:
`--left "minor: <its summary> (not a bug: <why>)"`.

## The end

On `end`, run the full `wf-checks.sh` if something was committed since its last run, then
`close done`, with one `--left` per finding not fixed: `next` lists every minor finding of the cycle
as `minor=` lines, so a resumed session knows them too. Show, in this order: the rounds and what each
fixed, what is left, any round reviewed inline, and any commit not reviewed (`unreviewed`: trivial
fixes of the last round, or commits the user made during it; they add no round).

When there is a PR to merge, compare the spec with what was delivered: `spec-comparison.md`. Then ask
**once** for the push and the merge, with the differences to decide in the same message. Once merged, offer to clean up the
ticket's worktree and branches: *After a merge* in `~/.claude/commands/wf-clean.md`. When the cycle came from
`/wf-validate`, its next iteration runs first and the question comes after it.

The merge itself is checked too: `hooks/wf-merge-check.sh` reads the PR's branch record before
`gh pr merge` or `glab mr merge` runs, and asks the user through the permission dialog when the cycle
is still open, a commit is not reviewed (once closed, one made after the close that touches more than
documentation), an important finding is open or was left, no review is recorded, the spec was not compared
or has a difference not decided, or the PR cannot be resolved. In `dontAsk` mode, where no dialog
appears, it stops the merge with what is missing: tell the user, and only after their yes in the chat
run the `wf-review.sh accept-merge` command its message gives, then merge again.
