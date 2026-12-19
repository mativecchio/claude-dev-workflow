---
description: "Initializes the workflow in the current project. Scans the codebase, auto-detects the stack and DoD, and generates .claude/workflow/config.json. Run once per project from its root."
allowed-tools: Read, Write, Bash, Glob, Grep
---

You initialize the workflow system for this project. Your goal is to generate a useful `.claude/workflow/config.json` by scanning the project — without asking what you can infer.

**Language:** address the user in the language returned by `~/.claude/scripts/wf-lib.sh language` (`en` by default — this command usually runs before any project config exists). Everything written to a file — config.json, AGENTS.md, docs — is always in English.

## Step 1 — Detect the stack

Look for the following files at the project root:

**JavaScript / TypeScript:**
- `package.json` → read `dependencies` and `devDependencies` to detect:
  - React Native: `react-native` present
  - React (web): `react` present without `react-native`
  - Next.js: `next` present
  - Vue: `vue` present
  - Testing: `jest`, `vitest`, `cypress`, `playwright`
  - State: `redux`, `zustand`, `jotai`, `mobx`

**Python:**
- `pyproject.toml` or `setup.py` → detect FastAPI, Django, Flask, pytest
- `requirements.txt` → same

**PHP:**
- `composer.json` → detect Laravel, Symfony

**Multiple stacks:** if there's both a `package.json` AND a `composer.json`, it's a full-stack project — record both.

## Step 2 — Detect quality conventions

Look for:
- `.eslintrc*` or `eslint.config.*` → linter active → add "Linter passes with no errors" to the DoD
- `.prettierrc*` → formatter → add "Prettier passes" to the DoD
- `jest.config.*` or `vitest.config.*` → testing configured
- `cypress/` or `e2e/` → E2E available
- `.github/workflows/` → read the CI to understand what runs on each PR
- `.gitlab-ci.yml` including an automated MR reviewer (for example
  `file: '/configs/ci/claude-review.yml'` from `entorno/docker-roiback`) → propose `review_criteria`
  (Step 5) pointing at that reviewer's prompt, so `/wf-validate` applies its criteria before the push
- `phpunit.xml` or `pest.config.php` → PHP testing
- `pytest.ini` or `pyproject.toml [tool.pytest]` → Python testing

## Step 3 — Detect related projects

**An entry is a local checkout, addressed by a path relative to this project.** Not a URL. The
whole point of the field is that a later stage can run Grep/Read over that project's real source
instead of assuming its behaviour, and a URL cannot be read from disk. If repository URLs are ever
needed they get their own field; they do not belong here.

```json
{ "name": "monorepo", "path": "../monorepo", "description": "shared frontend monorepo" }
```

- `name` — short label, how the other stages will refer to it.
- `path` — **required**, relative to this project's root (`../sibling`, `../../other/tree`). An entry
  without a resolvable `path` is worse than no entry: it reads as coverage while verifying nothing.
- `description` — optional.

Those three are the whole schema. Nothing else goes in an entry — in particular not where the other
project is deployed: a service URL or the env var holding it says nothing about the source on disk,
which is the only thing any stage reads this field for.

Find them on disk, in this order:
1. Sibling directories of this project's root — that is where checkouts of the same org usually live.
2. `.env` / `.env.example` → service URLs whose host or name matches one of those directories.
3. `README.md` and `package.json` workspaces → names of other repos; then **look for each name on
   disk** and record the path you found, not the URL you read.

If a project is referenced but is not checked out locally, **leave it out** and say so to the user.
The field exists to make cross-repo claims verifiable; an entry nobody can read makes them look
verified when they are not.

### Step 3b — Is this repo part of a workspace?

Walk up from the project root looking for a Spec Kit workspace: a directory with
`.specify/memory/registry.md` (or `repos.md`) whose repo table lists this project's path. That is a
workspace repository, where features spanning several repos are specified and split into one slice
per repo (`specs/NNN-feature/plan.md`). If found, propose:

```json
"workspace": { "path": "[relative path to the workspace root, e.g. ../..]", "key": "[this repo's key in the registry]" }
```

The `key` is the one in the registry's table (backticked), not the directory name. With it, the
feature branch `NNN-name` resolves to the slice ticket `NNN-<key>`, and `/wf-refine` starts from the
slice instead of from scratch. The sibling repos of the registry also go into `related_projects`.
After writing, `wf-lib.sh workspace-check` must print `workspace=… key=…`.

A workspace that is not Spec Kit (no `specs/`, no `.specify/`) is still a project root: propose
`"workspace": {"path": …}` with no `key`, and `workspace-check` prints `(project only: no Spec Kit,
no slices)`.

### Step 3c — The project config

Documents and the shared config live per project, never per repo
(`~/.claude/workflow/guides/documentation.md`). Find where this repo's project config goes:

```bash
~/.claude/scripts/wf-lib.sh project-root
~/.claude/scripts/wf-lib.sh project-check
```

When `project-check` reports `project_status=none`, offer to create
`<project root>/.claude/workflow/project.json` with the **shared keys** that Step 5 would otherwise
put in this repo's `config.json`: `tracker`, `ticket_pattern`, `branch_pattern`,
`branch_pattern_no_key`, `language`, `models`, `ready`, `review_criteria`, `quick`, `mr_size`,
`backlog`, `tech_debt_log`, `discovery_dir`, `prod_hosts` (the guide's table). Only keys with a
value. In a single-repo project (the project root is this repo) the repo keys may go there too, and
`config.json` is then only for local overrides; ask which the user prefers.

- `backlog.files` and `tech_debt_log` are written relative to the project root, and are never
  written to `config.json` once a `project.json` exists: the repo's copies would be ignored.
- Before writing, `git -C <project root> check-ignore .claude/workflow/project.json`: when it is
  ignored, offer the negation for that repo's `.gitignore` (`!/.claude/workflow/project.json`,
  after a `/.claude/workflow/*` line; a bare `.claude/` must become `/.claude/*` plus
  `!/.claude/workflow/` first, since git cannot re-include a file inside an ignored folder).
- Write it to a temporary file in the same folder and move it into place, so a reader never sees
  half a file.
- In a workspace that is another repo, write the file there and tell the user to commit it from a
  session in the workspace: committing another repo's file from this session crosses the
  one-session-per-ticket guard.
- When `project-check` reports `ok` or `differs`, show the shared keys this repo's config still sets
  that the project already has, and offer to remove them from `config.json`.

## Step 4 — Detect structure and patterns

Scan the top-level structure to see whether there's:
- A backlog. `/wf-board` finds `docs/backlog/*.md`, `docs/backlog.md`, `docs/BACKLOG.md` and
  `BACKLOG.md` on its own, and in a workspace (Step 3b) the workspace's `docs/backlog/<key>.md` too,
  so those need no config. Only a backlog elsewhere goes in `backlog.files`, and then every backlog
  of the repo does, since setting `files` turns the usual places off. Read each file found: one in
  neither format of `~/.claude/workflow/guides/backlog.md` will show as a warning on `/wf-board`
  until it is rewritten; say so. None found → offer an empty one (Step 6, item 2).
- `docs/` → `tech_debt_log`: `docs/tech-debt.md`, or the debt log the repo already keeps. `/wf-quick`
  writes the E2E specs it defers there, and the board reads it as one more backlog file.
- `src/i18n/` or `locales/` → i18n active → add "i18n keys added" to the DoD
- `migrations/` → migrations active → add "Migrations included" to the DoD

## Step 5 — Build the proposed config

Generate the config from what you detected and show it to the user before writing:

```
📦 Detected stack: [stack]
🧪 Test runner: [jest/pytest/pest/none]
🔍 Linter: [eslint/none]
🌿 Base branch: [develop/main/master]

📋 Proposed config:

{
  "stack": "[detected stack]",
  "base_branch": "[detected base branch]",
  "language": "en",
  "models": {
    "analyze": "opus",
    "review-plan": "opus",
    "validate": "opus",
    "mr-review": "opus",
    "mr-desc": "sonnet",
    "commit": "sonnet",
    "test": "sonnet"
  },
  "related_projects": [
    { "name": "[name]", "path": "[relative path found on disk]" }
  ],
  "workspace": { "path": "[only if Step 3b found one]", "key": "[registry key]" },
  "checks": {
    "lint": "[the project's real command]",
    "types": "[the real command, if applicable]",
    "test": "[the real command]"
  },
  "dod_checklist": [
    "Tests written and passing",
    "[items detected from the project]"
  ],
  "tech_debt_log": "[docs/tech-debt.md, when the repo has docs/]",
  "backlog": { "files": ["[only when Step 4 found a backlog outside the usual places]"] },
  "review_criteria": {
    "gitlab_project": "[the reviewer's project, e.g. entorno/docker-roiback]",
    "ref": "[its default branch]",
    "path": "[its prompt, e.g. build/claude-review/src/review_prompt.md]",
    "local_path": "[relative path to that file in a clone on disk, if there is one]",
    "sections": ["[the headings that hold its criteria, e.g. Review checklist, Review criteria]"]
  }
}

Adjust it, or write it as-is?
```

**`base_branch`** — detect it with `git branch -a`: whichever of `develop`, `main`, `master` exists. If several do, ask which one is the integration branch. Without this field, every command that needs a diff has to guess it.

**`models`** — which model runs each delegated piece of work. Write it with these defaults and don't ask: analysis and verification carry the judgment the rest of the cycle rests on, so they get the strongest model. The point of writing it out is that it stops being inherited from whatever the session happens to be set to. `mr-desc`, `commit` and `test` cover bounded transformation with a checkable result, where sonnet is the adequate model rather than merely the cheaper one. The stages that run entirely in the user's session have no model to set.

**`language`** — the language the commands address the user in (`en` by default). Files written to disk are always in English regardless of this value; it only governs what's spoken on screen. Ask only if the user brings it up — don't add a question for it to the flow.

**`checks`** — the highest-impact change in this config. These are the project's **real** commands, taken from the `package.json` scripts, the `Makefile`, or the CI: don't invent `npm run lint` if the script doesn't exist. Verify each one runs before writing it.

What goes in here stops depending on an agent's judgment: `/wf-validate` runs them before spending an Agent, and `/wf-test` uses them as the final run. A `dod_checklist` item that can be expressed as a command should live in `checks`, not in the prose list.

**`backlog`** — the files `/wf-board` reads, from the repo's main checkout (a worktree reads the same
ones). A file can carry a default lane: `{ "path": "docs/BACKLOG.md", "lane": "research" }`. With no
`files`, the board looks in the usual places on its own, so leave the key out when the backlog is
already in one of them. `lanes` (lane → % of time) goes only in the config of the project's root (the
workspace, or the repo when it is alone), and only if the user brings it up. The format is in
`~/.claude/workflow/guides/backlog.md`.

**`tech_debt_log`** — where `/wf-quick` and the other stages record debt they do not fix now; propose
it for any repo with `docs/`. `/wf-board` reads it as one more backlog file, beside the usual places.

**`review_criteria`** — only when Step 2 found an automated MR reviewer in the CI; leave it out
otherwise. Open the prompt and list in `sections` only the headings that hold what it checks, never
the ones about its CI inputs, its output format or how it answers comments. `/wf-validate` applies
those sections to the diff before the push.

Ask only one thing if something remained unclear:
- If the stack wasn't detected → "What stack is this project?"
- If there are related projects it couldn't infer → "Are there related repos this project uses?"

Carry the projects found in Step 3 into `related_projects` — an empty array only if nothing was
found on disk. Then verify what you wrote before moving on:

```bash
~/.claude/scripts/wf-lib.sh related-check
```

Every entry must print a `related_project=` line. A warning means the config is wrong, not that the
check is noisy: fix the path or drop the entry.

## Step 6 — Write the files

If the user confirms (or adjusts):

1. Create `.claude/workflow/` if it doesn't exist
2. **An empty backlog, when Step 4 found none.** Ask whether to create `docs/backlog.md` (in a
   workspace: the workspace's `docs/backlog/<key>.md`, if it does not exist) from
   `~/.claude/workflow/templates/backlog.md`, so `/wf-board` has somewhere to read from. On yes, copy
   it and replace its title with the project's name. Both are usual places, so the config needs no
   `backlog` key for it. Never overwrite an existing file.
3. Write `.claude/workflow/config.json` (without the keys that went to `project.json` in Step 3c),
   and `project.json` if the user accepted it there. Then run
   `~/.claude/scripts/wf-lib.sh project-check`: it must not warn.
4. Create an empty `.claude/workflow/improvement-log.md`:
```markdown
# Improvement Log

_Record observations during the session with `/wf-improve <observation>`_
```

5. **`AGENTS.md` at the project root.** `config.json` is specific to this system; `AGENTS.md` is the format other tools read (Cursor, Codex, Copilot). Ask before creating it, and if it already exists, offer to update it instead of overwriting.

```markdown
# [Project name]

[One line: what it is.]

## Stack
[detected stack]

## Commands
- Install: `[command]`
- Tests: `[command from checks.test]`
- Lint: `[command from checks.lint]`
- Types: `[command from checks.types]`
- Build: `[command]`

## Conventions
[What was detected from the project: folder structure, test pattern,
state management, i18n. Only what was verified in the codebase, not assumed.]

## Base branch
`[base_branch]`
```

Keep `AGENTS.md` short and verified: the commands must be the real ones, the same as in `checks`. An `AGENTS.md` with invented commands is worse than not having one.

Confirm:
```
✅ Project initialized

Files created:
- .claude/workflow/config.json
- .claude/workflow/improvement-log.md
- AGENTS.md [if confirmed]

Ready to use. Start with /wf when you have a task.
```

## Note if a config already exists

If `.claude/workflow/config.json` or the project's `project.json` already exists, show the current
contents of each (`wf-lib.sh config` shows both merged) and ask:
**"A config already exists. Update it with what I detected, or leave it as-is?"**
