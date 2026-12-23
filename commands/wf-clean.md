---
description: "Cleans up the worktrees that tickets left behind: shows which are merged with nothing pending, which need a look and why, and which are in use, and removes the worktree and its branches only with the user's yes. Usage: /wf-clean [ticket]"
allowed-tools: Bash
---

You show the user the worktrees of this repo and what holds each one, and remove those they approve.
Address the user in the language `~/.claude/scripts/wf-lib.sh language` returns (`en` by default).

**Nothing is removed, copied or replaced without the user's yes to that very thing in this conversation.** Use only
the script: never `git worktree remove`, `git branch -D`, `rm` or a push by hand, and never a way around a row it skips.

## 1. The table

```bash
~/.claude/scripts/wf-clean.sh --json [ticket]
```

`$ARGUMENTS`, when given, is the ticket. The script asks the code host and the remote, so it takes some seconds.
Show `rows` as a table, one per `class`, in the user's language, with every reason and what a yes `removes`:

- **safe** (merged, nothing pending): the PR reached the base with nothing after it, or git finds the branch's own
  commits in the base; no uncommitted files, no open session, and no ignored file that would be missed.
- **doubtful** (to look at): "not started" is a branch with no commits of its own, not a merged one. "Not the same as in
  the main checkout" names files such as `.env` that were edited there: name them, and never print, `cat` or `diff`
  their contents, which may be secrets.
- **in-use**: uncommitted files, an open session, or something git itself protects. Only listed; never offered.

A row `branch:<name>` is a merged ticket branch whose worktree is already gone, or one whose removal did not end. Say
what is `ignored` by git and which `closed_sessions` started in a worktree: they can only be resumed while that folder
exists. Pass on the `notes` as they are. "Decided from git only" means that the host did not answer: a squash merge
shows then as not merged, so say how to log in and offer to run it again.

## 2. The safe rows: one question

Ask once for all of them, saying what goes: worktrees, local and remote branches. On a yes, in one call:

```bash
~/.claude/scripts/wf-clean.sh remove '<id>@<token>' '<id>@<token>'
```

Pass only rows of the table the user saw, each with its `token`. The script looks at each one again and skips it if
anything changed.

## 3. The doubtful rows: one by one

Offer to go through them; "no" or silence leaves them. One that "could not be read" is not offered: run the list again. For each one, say why it is there and what would be lost, and ask.

- **Every path in `give_up`** (an edited `.env`, a repository in an ignored folder, a file git was told to ignore) needs
  its own answer: copy it to the main checkout (only those in `at_risk`), discard it, or keep the worktree.
  - Copy: `wf-clean.sh keep-file '<id>' '<path>'`. Exit 3 means that the main checkout has another version: ask again,
    **a separate question that names the file and says it replaces the one in use there**; only then add `--replace`.
    Tell the user where the replaced one was saved.
  - After copying, get the row again (`--json <ticket>`): its token changed.
- **The branch stays**, unless it is merged. Deleting it too is a second question, which says how many commits would be
  lost: `lost` is [commits that are nowhere else, commits already undone in it]. Only on that yes add `--delete-branch`.

```bash
~/.claude/scripts/wf-clean.sh remove --doubtful --discard '<path>' '<id>@<token>'
```

## 4. What happened

Say what was removed, what was not and why, and any command the script left to run by hand: the user runs it, or
says to. A row that was skipped because it changed goes back to the table, with a new question.

## After a merge

For the ticket whose PR was just merged. Do every step you can; ask for the others one at a time, when each is due.

1. Write to the backlog or to memory what the next session has to know.
2. If this session is in the ticket's worktree, ask for one thing only, and wait: `/cd <main checkout>`.
3. Follow the steps above for that ticket.
4. Ask for `/clear`, and name the next `/wf <item>`.
