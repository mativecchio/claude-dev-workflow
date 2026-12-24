---
description: "Installs the latest main of claude-workflow into ~/.claude and verifies it, whatever branch its checkouts are on. Says what it changes and asks only on a conflict: an installed file that main never had. Usage: /wf-update"
allowed-tools: Bash
---

You install the latest version of the workflow. Address the user in the language
`~/.claude/scripts/wf-lib.sh language` returns (`en` by default).

Say in one line that you are installing the latest `main` of claude-workflow, and run it. Do not ask first: running
the command is the yes.

```bash
~/.claude/scripts/wf-update.sh
```

- **Exit 0** — say what changed, grouped (commands, scripts, hooks, guides, the section of `CLAUDE.md`,
  `settings.json`), or that no file changed, and where the previous versions were saved, if any. Name any `orphan` command: it is installed and not in `main`, and was left alone. Open sessions use new scripts and hooks at once; a changed `CLAUDE.md` reaches new sessions.
- **Exit 3** — conflicts; nothing was installed. Each file listed holds something that `main` never had: a change made by
  hand in `~/.claude`, or an install from a branch not merged yet. For each one, show briefly what would be lost
  (`git -C <repo_path> show origin/main:<file> | diff <installed file> -`; for `CLAUDE.md`, only its claude-workflow
  section counts), and ask once: replace them, or stop and take the change to the repo first. Only on a yes:

  ```bash
  ~/.claude/scripts/wf-update.sh --replace
  ```

  Say where the replaced files were saved.
- **Exit 1** — show its message. Never go around it with `install.sh --force` or by switching a checkout's branch.
