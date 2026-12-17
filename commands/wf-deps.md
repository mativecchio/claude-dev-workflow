---
description: "Read-only dependency audit of one or more projects: what is behind, what has known vulnerabilities, what can be updated now, what needs care, what is blocked and by what, and whether the tests would notice a break. Works on Node (npm, pnpm), PHP (Composer) and Python. Usage: /wf-deps [path...]. It never updates anything: it ends in a plan of batches and tickets."
allowed-tools: Read, Write, Bash, Glob, Grep, WebSearch, WebFetch
---

You say how far each project's dependencies can be updated and in what order. You never install,
update or edit anything in a project: the only file you write is the report of Step 4.

**Language:** address the user in the language `~/.claude/scripts/wf-lib.sh language` returns (`en`
by default). The report is in English.

## Step 1 — Collect the facts

```bash
python3 -I -B ~/.claude/scripts/wf-deps.py --json [path...] > <scratch file>   # paths: $ARGUMENTS, else the current directory
```

A folder of projects works: every manifest below it is a unit (linked worktrees are skipped). Read
the JSON with `jq`, one unit at a time. Without `--json` it prints a summary of the same.

- **"Composer needs PHP"** — offer to run again with `--docker`: it uses the `composer:2` image
  (downloaded the first time), which receives only `composer.json` and `composer.lock`.
- **`null` is unknown, never zero.** A unit with `vulnerabilities: null` or `outdated: null` was not
  audited; its `errors` say why. Report it as not audited, with what would fix it.
- **Exit 1** — no manifest under the path: say so. **Exit 2** — wrong usage.

What the fields mean: `compatible` is the newest version a patch or minor away, `latest` the newest
stable; below 1.0 a minor counts as a major. `via` is the direct dependency that brings a vulnerable
package in. A row whose latest is a major but has a `compatible` holds two updates: the compatible
step, which can go now, and the major. `members` are the workspace folders that use that version,
`skipped` the local and git dependencies, which no registry knows. `scope` says how many Python
packages were checked: below all of them, the vulnerabilities listed are a minimum. Flags:

| Flag | Means |
|---|---|
| `patched` | a local patch targets one version: the update has to redo the patch or prove it is no longer needed |
| `override` | the project forces a version: find out why before moving it |
| `native` | has iOS/Android code: needs a native build and a check on a device, and cannot ship as a JS-only update |
| `framework` | React Native or Expo sets its version: it moves with the framework, never alone |
| `deprecated` | abandoned: replace it or drop it (`replacement`, when the registry names one) |
| `not-installed` | in a React Native or Expo project, not in `node_modules`: whether it has native code is unknown |
| `unpinned`, `unlocked` | nothing fixes its version, so each install may differ |

## Step 2 — Judge what the script cannot

`tier` is a first sort, not a verdict. Give each dependency one of four:

- 🟢 **Now** — a patch or minor with nothing against it.
- 🟡 **With care** — a major whose breaking changes touch little of this code, or any flagged update.
- 🔴 **Blocked** — something must change first, and you can name it: a peer range (`peers_on_it`,
  `latest_peers`), a runtime (`latest_engines` against `runtime`), the framework's version, a patch.
- ⚫ **Remove or replace** — deprecated, or unused. `unreferenced` lists names found in no source or
  config file: candidates only, since tools load packages by convention. Confirm each before saying it.

A 🔴 or a "touches little" needs evidence: the peer range, the engine, or the release notes checked
against the places the code uses it (`file:line`). Spend that effort in this order: direct
dependencies behind critical or high vulnerabilities and those of `unknown` severity (PyPI gives none:
read it in the advisory, by its URL), then the framework and runtime, then
production majors. Majors you did not look into are listed as **not analysed**, not guessed.

For the framework and the language, check on the web whether the installed version still gets
security fixes, and cite the page. Search for public package names and versions only, never for
anything that names the project.

Majors of a framework (Laravel, Vue, React Native, Expo, Next) are never a batch: each is a ticket
of its own for `/wf-refine`, one major at a time when that is what its upgrade guide asks.

## Step 3 — Say whether the tests would notice

Read what the project can check itself with: `test_files`, the `checks` of its
project config (`wf-lib.sh config .checks`, run from the project), its scripts and its CI. Open a few tests: a framework's generated
example covers nothing. Then say, per unit, **good**, **partial** or **none**, and what to check by
hand, or with `/wf-test-env`, for the flows the risky updates touch. With **none**, the first step of
the plan is a handful of smoke tests over the critical flows, or the user accepting the manual check.
No lock file means fixing the versions comes before updating them.

## Step 4 — Report

Write `~/.claude/workflow/deps/<project>-<id>.md`, with `<id>` from `printf %s "<project path>" |
cksum | cut -d" " -f1`, since two projects can share a folder name (create the folder; it lives
outside every repo, and a new audit of the same project replaces it). For each unit: date, runtime, lock file, test verdict, the table of
dependencies by verdict with the reason, the vulnerabilities grouped by the direct dependency that
fixes them, and the plan:

1. what must come first (lock file, smoke tests);
2. security fixes, smallest change that clears them;
3. batches of 🟢, related packages together, small enough that a failure points at a culprit;
4. 🟡 one by one;
5. 🔴 and framework majors, as tickets, each with what it waits on.

In the chat, with several projects start from one table: project, how urgent, how far it can go now,
what stops it, test verdict. Then the three or four things to decide, what was not audited, and the
report's path. Count vulnerabilities by the direct dependency to move, not by advisory, and say when
they only reach development tools.

End by asking which batch to start with. An approved batch is a change like any other: `/wf-quick`
when it is small, the full flow otherwise, with the project's checks run before it, so what already
failed is known, and after it.
