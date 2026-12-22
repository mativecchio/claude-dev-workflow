---
description: "Claude Code sessions by project, and reopening the ones closed together (before a reboot, for example), each in its own Terminal window. Usage: /wf-sessions [project], /wf-sessions restore [project]"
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
2. Show when that close was and which sessions would open, and ask. Say so when the close is old: after
   everything was restored, the latest group left may be one from days ago.
3. After the user's yes, run what they approved, with the `--at "<from>..<to>"` the dry run printed and the
   same project. Without it the last close is worked out again, and may be another one by now:
   ```bash
   ~/.claude/scripts/wf-sessions.sh restore --at "<from>..<to>" [project]
   ```
   It opens a few windows, pauses, and goes on, so
   ten sessions take a while: run it in the background.
4. Report what did not open and why. A session whose launch folder is gone cannot be resumed.

When a close is restored project by project, use that same `--at` for the rest: a single
session left is no longer a group, and without `--at` an older close would be taken.

macOS with Apple Terminal only. Sessions lost to a hard power-off never closed, so they carry no mark:
they are in the list, to resume by hand.
