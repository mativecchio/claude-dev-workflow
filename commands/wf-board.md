---
description: "Read-only task board of the project: what is in progress, blocked, ready, to decide or parked, read from its markdown backlogs and its wf tickets, as a page opened in the browser. Usage: /wf-board [path]. To reprioritise, ask to edit the backlog; the board never writes."
allowed-tools: Bash, Read, Edit
---

You show the project's board. You never change a backlog or a ticket from here: the board is read-only.

**Language:** address the user in the page's language, so the chat and the board agree: `language`
in `~/.claude/workflow/config.json` when it is set, else the one `~/.claude/scripts/wf-lib.sh
language` returns (`en` by default). The page's rule is in `guides/backlog.md` → *The page*.

## Step 1 — Build and open the page

```bash
~/.claude/scripts/wf-board.sh [path]          # path: $ARGUMENTS, else the current directory
```

It finds the project from wherever it runs (a repo, a worktree, the workspace), reads every backlog
and wf ticket of it, writes `~/.claude/workflow/boards/<project>-<hash>.html` (never inside a repo; the
hash keeps apart two projects in folders of the same name) and opens it. Its output is the counts
line first, then, only when no browser opened, a `Could not open a browser` line, and last the
page's path. Lines starting with `⚠` on stderr are warnings.

- **Exit 2** — the path is not a directory, or an unknown option: show the usage.
- **Exit 1** — `jq` or `python3` is missing, or the page template is missing (reinstall with
  `install.sh`): say which, in one line. The previous page, if any, is kept.
- **"Could not open a browser"** — give the user the `file://` path to open by hand.

## Step 2 — Report

Say, in two or three lines, what the user needs, not what they will see on the page anyway:
- the counts line, as it is;
- each warning, in plain words, with the file or repo it names and what to do about it. The kinds
  are listed in `~/.claude/workflow/guides/backlog.md`; the usual ones: an entry missing `Status` or
  `Horizon` sits in *To classify*; a dependency on an id that exists nowhere; a duplicate id in two
  files; a dependency cycle; a backlog file in no known format; a repo or file that is missing;
- the page's path.

If the board is empty, say that no backlog or ticket was found, point at
`~/.claude/workflow/guides/backlog.md` for the format, and offer `/wf-init` to create one.

## Reprioritising

The page shows; the markdown decides. When the user asks to move, reorder, block, park or close
something ("pasá WS-13 a ahora", "BALL-16 ya no depende de BALL-13"), edit the backlog file the card
names as its source, following `~/.claude/workflow/guides/backlog.md`: change the entry's fields
(`Status`, `Horizon`, `Lane`, `Depends on`, `Needs you`) or move it under the *Done* section, and keep
the rest of the file as it is. Then run Step 1 again so the page shows it.

A wf ticket's card follows the ticket, not a backlog: it moves when the ticket's stage, branch or
tracker state changes. Say so instead of editing anything for it.
