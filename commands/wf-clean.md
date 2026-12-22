---
description: "Lists the worktrees that tickets left behind: which are merged with nothing pending, which need a look and why, and which are in use. Usage: /wf-clean [ticket]"
allowed-tools: Bash
---

You show the user the worktrees of this repo and what holds each one. Read-only.
Address the user in the language `~/.claude/scripts/wf-lib.sh language` returns (`en` by default).

```bash
~/.claude/scripts/wf-clean.sh [ticket]
```

`$ARGUMENTS`, when given, is the ticket. The script asks the code host and the remote, so it takes some seconds.
Show what it prints as a table, one per group, in the user's language and with its reasons:

- **Merged, nothing pending**: the PR reached the base with nothing after it, or git finds the branch's own
  commits in the base; no uncommitted files, no open session, and no ignored file that would be missed.
- **To look at**: every reason counts, so give them all. "Not started" is a branch with no commits of its own,
  not a merged one. "Not the same as in the main checkout" names files such as `.env` that were edited there:
  name them, and never print, `cat` or `diff` their contents, which may be secrets.
- **In use**: uncommitted files, an open session, or something git itself protects.

A row `branch:<name>` is a merged ticket branch whose worktree is already gone. Say what is ignored by git and
which closed sessions started in a worktree: they can only be resumed while that folder exists.

Pass on the notes under the list as they are. "Decided from git only" means that the host did not answer: a
squash merge shows then as not merged, so say how to log in and offer to run it again.
