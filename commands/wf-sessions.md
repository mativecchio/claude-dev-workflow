---
description: "Claude Code sessions by project, and reopening the ones closed together (before a reboot, for example), in iTerm2 (a window per project, a tab per session) or Terminal. Usage: /wf-sessions [project], /wf-sessions restore [project]"
allowed-tools: Bash
---

You list the user's Claude Code sessions and, when asked, reopen the ones of the last mass close.
Address the user in the language `~/.claude/scripts/wf-lib.sh language` returns (`en` by default).

`$ARGUMENTS` starting with `restore` goes to *Restore*; anything else is an optional project to list.

## List

```bash
~/.claude/scripts/wf-sessions.sh list [project]
```

Show it as it is, by project: last activity, title or ticket, uncommitted changes, `open now`, and
`*` on those of the last mass close (two or more sessions closed within 60 s of each other). When
there are marked ones, offer to restore them.

## Restore

1. Run it dry first; it opens nothing:
   ```bash
   ~/.claude/scripts/wf-sessions.sh restore --dry-run [project]
   ```
2. Show when that close was, which sessions would open and in which app, and ask. Say so when the close is old: after
   everything was restored, the latest group left may be one from days ago.
3. After the user's yes, run what they approved, with the `--at "<from>..<to>"` the dry run printed and the
   same project. Without it the last close is worked out again, and may be another one by now:
   ```bash
   ~/.claude/scripts/wf-sessions.sh restore --at "<from>..<to>" [project]
   ```
   It opens a few sessions, pauses, and goes on, so
   ten sessions take a while: run it in the background.
4. Report what did not open and why. A session whose launch folder is gone cannot be resumed.

When a close is restored project by project, use that same `--at` for the rest: a single
session left is no longer a group, and without `--at` an older close would be taken.

It uses iTerm2 when it is installed, one window per project and one tab per session, else Apple Terminal,
one window per session. When the user wants the other one, add `--app terminal` or `--app iterm` to both
runs. Restoring more of a project later opens another window for it. When iTerm2 was not running, it also
opens an empty window of its own.

The first time, macOS asks whether iTerm2 may read the Documents folder (or Desktop, Downloads), and the
sessions launched from there stay blank until the user allows it. `restore` waits for Claude to start in
each batch and marks `?` the ones that did not, exiting 1. When one is stuck there, it opens no more: tell
the user to look for that dialog and, once the session loads, run the same `restore --at` again for the
rest. One that ended at once, with an error in its tab, does not hold the others; two in a row do. Before running it again,
have the user close any tab where Claude never began: a shell still loading is not seen, and it would be
opened twice.

macOS only. Sessions lost to a hard power-off never closed, so they carry no mark:
they are in the list, to resume by hand.
