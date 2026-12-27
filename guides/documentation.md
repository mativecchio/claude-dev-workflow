# Where documents and the shared config live

## The rule

Decided with the user on 2026-12-17: **documents are organized per project, never per repo.**
Every project has a workspace, even when it has one repo: then the repo itself is the workspace
(claude-workflow's is this repo). Before this, each repo kept its own backlog, decisions and a
full config of its own, and they drifted: PadelVision's three repos disagreed on whether they
had a workspace at all, so the backlog a command wrote to depended on the branch checked out.

## What goes where

**The workspace** holds what belongs to the project as a whole:

- the backlog (one file, or one file per repo inside the workspace);
- feature specs, decisions, discovery proposals, the product vision;
- the shared config, `.claude/workflow/project.json` (below);
- the single inbox for findings and observations.

**A repo** holds only what changes in the same commit as its code:

- contracts it owns, its own architecture, setup, build and deploy docs, README, CLAUDE.md;
- its technical config, `.claude/workflow/config.json` (stack, checks, base branch, install);
- the running ticket, `.claude/workflow/<ticket>/`, local and unversioned.

**No git** holds session handoffs: they go in the ticket folder, and what survives the ticket
moves on into a decision or a backlog entry.

## Where does this document go?

Ask, in order:

1. Is it a note from one session to the next? → the ticket folder. When the ticket closes, what
   still matters becomes a decision or a backlog entry.
2. Does it change in the same commit as the code? → the repo.
3. Otherwise → the workspace.

| Document | Where | Why |
|---|---|---|
| A new backlog item or tech debt found in a plan | workspace backlog | The project's priority, read across repos |
| An API contract this repo serves | repo | Changes with the endpoint |
| A decision between two designs for a feature | workspace `docs/decisions/` | Outlives the code that implements it |
| The repo's build and deploy steps | repo | Changes with the scripts |
| A `/wf-discover` proposal | workspace (`discovery_dir`) | Product, not code |
| `refinement-summary.md`, `plan.md`, a handoff | ticket folder | Working notes of one ticket |
| A finding from a review not fixed on the spot | the inbox, then the backlog | Must not be lost; not this repo's to keep |

## The project config

`<project root>/.claude/workflow/project.json`, **versioned** in the workspace. The project root
is `workspace.path` in the repo's `config.json` (its main checkout; a workspace that is a
sub-folder of another repo stays that sub-folder), or, without it, the repo's own main checkout.
`workspace` itself is never read from `project.json`: it is what locates the project.

`wf-lib.sh config <filter>` reads both levels merged: the project's as the base, the repo's on
top. The merge is deep (a repo can change `tracker.transitions.start` and keep the rest of
`tracker`), arrays are replaced whole, and a repo `"key": null` unsets a project key.

| `project.json` (shared) | `config.json` (the repo's own) |
|---|---|
| `tracker`, `ticket_pattern`, `branch_pattern`, `branch_pattern_no_key`, `language`, `models`, `ready`, `review_criteria`, `quick`, `mr_size`, `backlog`, `tech_debt_log`, `discovery_dir`, `prod_hosts` | `stack`, `checks`, `dod_checklist`, `base_branch`, `worktree`, `related_projects`, `workspace`, `specs_root`, `e2e`, `test_profile`, `weight_exclude`, `weight_docs`, `max_file_lines`, `notes`, `deploy` |

In a single-repo project both columns may live in `project.json`: there is nothing to share
them with, and `config.json` is then only for local, unversioned overrides.

**The backlog keys are the project's alone.** Once a project has a `project.json`,
`tech_debt_log` and `backlog.files` in a repo's `config.json` are ignored, with a warning that
says where to move them. Their paths, and the usual places (`docs/backlog/*.md`,
`docs/backlog.md`, `BACKLOG.md`), resolve against the project root. Without a `project.json`
nothing changes: the repo's config is read alone, backlog included, and `context` prints one
line pointing here.

**Which copy is read.** The main checkout's, by default. A linked worktree whose
`project.json` differs from the main checkout's, or the main checkout on a branch other than
its base whose file differs from the base's committed copy, is told in every stage, with the
command to choose it: `WF_TICKET=<ticket> wf-lib.sh set-state project_config '"branch"'` writes the choice into
that ticket's `state.json`, so another ticket in the same repo still reads the main copy. The
user decides; the session asks. The ticket itself is always found with the main copy, so a
branch copy that changes `ticket_pattern` applies after the choice, not to finding the ticket.
The status line and the session guard read the same way (`wf-lib.sh config-main`).

**`prod_hosts`** in `project.json` is read from every copy on disk (the main checkout's and this
checkout's), together with the repo's and the global ones: the guard can only get stricter. A
broken `project.json` drops its own hosts, as an invalid `config.json` does today.

**When it cannot be read** (invalid JSON, not an object, or `workspace.path` not resolving),
every stage says so loudly and the repo's config is used alone; no backlog path is guessed.

Commands:

- `wf-lib.sh project-check` — what is in use and everything wrong with it (stdout
  `project=`, `project_root=`, `project_status=none|ok|other|differs|broken`; warnings on stderr).
  `context` runs it.
- `wf-lib.sh project-root` — the project root.
- `wf-lib.sh config <filter>` — a key from both levels.

A command, guide or agent that needs a config key reads it with `wf-lib.sh config`, never by
opening `config.json`: a key that lives in `project.json` is invisible to the file. A related
project that is a non-git folder inside another repo is read through that repo's config.

## Commands that create documents

| Command | Writes | Where |
|---|---|---|
| `/wf-discover` | proposals | `discovery_dir`, relative to the project root |
| `/wf-refine` | the refinement; decisions and backlog items it surfaces | ticket folder; workspace |
| `/wf-test-env` | `test-profile.md`, reports | the repo for the profile (it changes with the app); ticket folder for reports |
| `/wf-quick` | `quick.md`; pending E2E specs | ticket folder; the project's backlog |
| `/wf-improve` | observations | the improvement log, the inbox until WF-3 delivers one |
| `/wf-daily` | notes; a decision that binds the project | the daily log; workspace decisions |
| the findings inbox (WF-3) | findings | the workspace's inbox, then its backlog |

## Before the MR: the docs line

`/wf-test` and `/wf-quick` close with one line about the documentation, so a document does not fall
behind the code without anyone deciding it.

**It is needed** when the change adds, removes or renames a command, script, hook, agent or config
key, or changes behaviour a document describes. Then:

1. Take from the whole change the names it touches (the old name too, on a rename) and the behaviour
   it changes: `~/.claude/scripts/wf-diff.sh` for what is committed, plus `git diff HEAD` and
   `git status --porcelain -uall` for what is not. `wf-diff.sh` alone leaves out untracked files, and
   uncommitted edits once the branch has commits.
2. Search the repo's tracked documents for them: README, `CLAUDE.md`, `docs/`, guides, a changelog.
   For something new, look for the place that lists its siblings (a table of commands, a list of
   config keys). When the workspace is another repo (`wf-lib.sh project-root`), search its tracked
   documents too, only reading.
3. Update what is now false or missing, in the same MR. A document that lives in the workspace, when
   that is another repo, is not edited from here: it goes in the line as pending, and as an
   entry in the project's backlog (`guides/backlog.md`), so it outlives the session. With no backlog,
   the user is told to note it.

**It never asks for documentation the project does not have**: no new README, section or changelog
only to satisfy this line. Working notes of a ticket and dated records (a decision, an old plan) are
not updated either.

The line is one of these; `updated` and `pending` can go together, separated by `;`:

- `Docs: updated — <files>`
- `Docs: pending — <files in another repo>`: outdated by this change, to be updated there.
- `Docs: not needed — <reason>`: what was searched and not found, or why no document describes this.
  "Not needed" without a reason is not an answer.

## Moving existing documents

Not done by this rule's introduction. Each project's own session moves its documents into its
workspace, once it adopts a `project.json`.
