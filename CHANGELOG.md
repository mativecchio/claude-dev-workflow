# Changelog

Notable changes to `claude-workflow`. Format follows [Keep a Changelog](https://keepachangelog.com/); versioning is [semver](https://semver.org/) applied to the *workflow contract* — the commands, the config schema, and the scripts commands call.

- **major** — a change that breaks an existing project's `config.json` or removes a command
- **minor** — new commands, scripts, config keys, or events
- **patch** — fixes and docs

Versions 0.1.0–0.4.0 are reconstructed from git history: they were never tagged at the time, and the dates are the commit dates.

This file records *releases*. It is not the same as `~/.claude/workflow/improvements.md`, which records individual workflow changes with the evidence that justified them (brainstorm §0) and lives per-machine.

---

## Unreleased

### Added
- The ticket's tracker status follows the work. `wf-lib.sh enter-stage quick|implement` prints `📌 Move <ticket> to "<status>"`, and `/wf-deploy` does the same once the MR is open, before the deploy (merged) and after it; the line repeats until `wf-lib.sh tracker-done <event>` records it in the ticket's `state.json` (`tracker`, `tracker_status`). Statuses per event (`start`, `review`, `merged`, `deployed`) come from `tracker.transitions` in `config.json`; an unconfigured event says how to name it, `QUICK-` tickets and `tracker.kind: none` are silent, and `/wf-ready` records the review move it already makes. A hook was ruled out: hooks have no MCP, and a tracker token in a script is worse than the gap. Found on PrositeMobile: MA-801 and MA-803 stayed in To-DO through merge and deploy although the commands said to move them.
- The ticket comes from the checkout, not from a pointer. `wf-lib.sh` resolves it from the ticket given to the command (`context <ticket>`, `WF_TICKET`), a ticket whose `state.json` records the current branch, the key in the branch name (`ticket_pattern` in `config.json`) and only then `activeTicket`; `context` prints `ticket_source`, warns when the ticket comes from the pointer, warns when the ticket records another branch and names its worktree, and fails asking for the ticket when nothing names one. The workflow lives in the main checkout, shared by every worktree, and `specs_root` moves the ticket directories — keyed by ticket, never by project — for example to a central specs repository. New subcommands `ticket-source`, `tickets-root`, `worktree [ticket]` and `scope-check <files>`. `hooks/wf-gate.sh` asks before an edit outside the files of the ticket's spec (`WF_SCOPE=ask`, `observe`, `off`; event `scope_outside`), resolving the ticket from the checkout of the file being edited; `wf-telemetry.sh` and `wf-shape.sh` credit the same ticket. `guides/ticket-resolution.md` holds the rules, including the one-line announcement of the destination before the first edit; `/wf`, `/wf-quick`, `/wf-refine`, `/wf-analyze`, `/wf-implement`, `/wf-commit`, `/wf-jira` and `/wf-improve` follow it. Found on PrositeMobile MA-801 and MA-803, worked in worktrees while MA-800 stayed open in the main checkout: the single `activeTicket` had to be switched and restored by hand, and a worktree had no workflow at all.
- `wf-daily.sh show --before <file>`: a capture of the old screen a change replaces, shown on the left of the new one in the daily's week page, both labelled. It is optional and never taken only for this, since the note's line already says what changed: `/wf-test-env` offers it when a case already went through the old screen, `/wf-demo` when the demo showed it, and `/wf-daily` accepts it when the user has one. Found on BC-1938, a migrated checkout step whose daily capture showed only the new screen.
- `/wf-daily` shares technical decisions and shows visible changes, so the team can follow work that moves faster than a minute at the stand-up can tell. Two kinds join the notes: `decision` (what was chosen, over what, and `needs the team` when the team should weigh in), which `wf-daily-hook.sh` also extracts from sessions, and `show`, recorded with `wf-daily.sh show <file> <line>`, which copies a screenshot or GIF to `daily/media/`. The summary adds *Technical decisions* and *To show* only when there are any, outside the six-line budget, and then updates the week's page: one page per week, only decisions and captures, at most three items a day, days with nothing left out, the open decisions that need the team on top and the earlier days collapsed. Each capture carries its ticket, where in the product it is, what is on screen and what changed. The page goes to Confluence when `daily.publish` in `~/.claude/workflow/config.json` says so (`site`, `space_id`, `parent_id`), with the captures as attachments, and otherwise to an Artifact kept in `daily/page-url`, which may not reach a team outside the user's organization. Nothing is captured at daily time: `/wf-test-env` and `/wf-demo` offer to keep their GIFs for it, and the summary only suggests a capture for a visible change that went to review without one.
- `/wf-quick`: a quick track for small changes that still leaves them documented. It triages the change against three criteria — no risk surface (new screen or flow, navigation, API or event contracts, shared-state shape, new dependency, auth, payments, personal data, real-time events), small (`quick.max_prod_lines` / `quick.max_prod_files` in `config.json`, 100 lines and 3 files by default, tests and translations not counted) and unambiguous expected behaviour — and shows the verdict; a failed criterion recommends the full flow and an override is written into the record. It writes `quick.md` (problem, expected behaviour, root cause, fix, files, tests, risk, triage, verification) before the code, with a single checkpoint that replaces the plan review, implements to the project's standards, measures with `wf-diff.sh --quick` and escalates to `/wf-refine` with `quick.md` as input when the change crosses the limit or reveals a risk surface or an open question. Every quick change leaves a test: a regression test shown failing before the fix for a bug, and the E2E spec in the project's `e2e` block when the change is user-facing, or the pending spec added to `tech_debt_log`. `quick` joins `WF_STAGES`; `quick_triage` and `quick_escalated` join the events; `/wf`, `/wf-commit`, `/wf-mr-desc`, `/wf-mr-review` and `/wf-refine` read `quick.md` when there is no plan. Mirrors booking-center's `sdd:quick`: small fixes were either run through the whole cycle or left with no record.
- `/wf-test-env`: tests a change where it runs, the way a QA with database access would, ported from the `roi:test-in-env` skill of booking-center-specs to any project. It resolves the scope (MRs, a ticket, a branch), builds the deploy matrix, writes a plan of cases by category (normal, edge, negative, rare but reproducible, regression), with variants and P1–P3, and stops for approval; prepares permissions and data with `snapshot.json` and `teardown.sql` written first and the `QA-<key>` prefix; runs each case in the browser with screenshots, console and network; and stops again with a numbered report by severity published as an Artifact, before fixing through `/wf-implement`, `/wf-test`, `/wf-commit` and `/wf-deploy` and verifying after a redeploy. `--explain` and `--step` narrate it with `/wf-demo`'s banner and buttons. What each environment is comes from the project's `.claude/workflow/test-profile.md`; only the environments it lists are tested. It also validates in production: read-only unless the profile names a scope that may change there, the required check first, and every delete confirmed by id after checking it two independent ways. Found on BC-1905's production validation, where a delete outside a test database went out without that check.
- `hooks/wf-prod-guard.sh`, a `PreToolUse` hook that asks before a request that writes goes out on the model's own judgement: Chrome's `javascript_tool` (and `browser_batch` steps carrying it) with a quoted `DELETE`, `PUT`, `PATCH` or `POST`, a lower-case method option or an axios-style `.delete(`/`.put(`/`.patch(`/`.post(` call, and `curl`, `wget` or httpie against a production host with a writing method or a body. Production hosts are never in wf: they come from `prod_hosts` in the project's `.claude/workflow/config.json`, in `~/.claude/workflow/config.json` (for hosts guarded from any checkout, worktrees included) and `WF_PROD_HOSTS`; without any, only the JavaScript check runs. The page tool only gets a tab id, so every write through page JavaScript asks, production or not; clicks on a screen's own buttons are out of its reach. It answers `ask`, never blocks, fails open, and `WF_PROD_GUARD=off` turns it off. Found on BC-1905: reverting a test on a production chain, the screen's delete failed (BC-2105) and the record was deleted with a `fetch(..., {method: 'DELETE'})` from the page without asking.
- `/wf-demo` and `scripts/wf-voice.sh`: a live demo of a change to someone who must understand it, often a PO on a call: only its main flows, three to five steps each, prepared and tried in silence and started only on the user's go. It is narrated the way `roi:test-in-env` narrates a run with `--explain --step` (booking-center-specs !76, BC-1985): the same banner on the page with the flow, the step and what to expect, the same line per step in the chat, and the same *Seguir / Repetir / Saltar / Parar* buttons on the banner while it waits after each step (`--run` goes straight through). Every finding or doubt is told at once and pauses the demo. The voice is optional: `--voice` says the narration aloud with Piper (`es_AR-daniela-high`, offline) into a PipeWire virtual microphone, *Mic+Voz*, that mixes the user's mic with the voice for the call app and also plays it locally; `--listen` runs faster-whisper on the mic under Monitor and takes phrases that start with a wake word ("Cristina, seguí") as answers, the same as a button or a typed one, ignoring the room while the voice speaks. `wf-voice.sh` installs into `~/.local/share/wf-voice` only after the user agrees to the downloads, reads `~/.claude/workflow/voice.json`, and `stop` undoes everything. Found on BC-1905: a demo to a PO on a Slack call who could not see the screen, run by hand with a voice that cut each phrase to one word until Piper's raw output replaced `-f`, and with a leading second of silence so Bluetooth earbuds wake up. Only questions about the demo, its change and its project are answered; small talk and unrelated questions get no answer, only a line in the chat. Setup done with the audience present is narrated like a step; the listener runs under Monitor's longest timeout and is re-armed silently; "pausá la voz" silences only the voice; and a page changed by someone else stops the demo before the next click.
- `/wf-ready`: takes a ticket's merge or pull requests out of draft and announces them in the team's chat. It finds the user's open MRs for the key (or takes their links), orders each project's stack, runs the configured checks (pipeline, conflicts, open threads) and proposes to keep a failing draft as it is without holding the others, marks the rest ready (title prefix included), sets the reviewers or asks with "None for now" first, moves the tickets to the review status, and writes one message per project channel plus one for the team channel, with a short title per MR. Nothing is tied to a product: the code host, the tracker, the chat, the channels, the statuses, the checks, the language and the message template come from `~/.claude/workflow/ready.json`, overridable per project under `ready` in `.claude/workflow/config.json`, and each service is reached through a tool of the session, then its CLI, then by hand from what the command prints. Found on BC-1905: six drafts across two repositories, announced by hand.
- `labels` in `/wf-ready`'s config: the labels an MR gets as it leaves draft, such as a team's `ready to review`, added on top of the ones it has; MRs already out of draft that lack them get them too. Found on BC-1905: nine MRs announced without the team's label.
- `/wf-daily` and `scripts/wf-daily.sh`: what to say at the stand-up. During the day, notes of four kinds — `done`, `plan`, `doubt`, `blocker` — go to `~/.claude/workflow/daily/YYYY-MM-DD.md`, across every project, recorded by `/wf-daily <text>` or, on their own, by `hooks/wf-daily-hook.sh`: on `SessionEnd`, `PreCompact` and at most hourly on `Stop`, it takes what the user and the assistant said since it last looked (no tool output), asks `haiku` (`WF_DAILY_MODEL`) for at most three milestones a teammate would care about, and appends them. It runs detached, never blocks, skips exchanges of fewer than two prompts, never feeds its own model call back (`WF_DAILY_HOOK`, which `wf-telemetry.sh` also skips), and `WF_DAILY=off` turns it off. `/wf-daily` with no argument reads the notes since the last working day (Friday on a Monday), the user's Jira issues, their MRs and reviews and their commits, compares with the previous summary's plan, drops the minor, superseded and duplicated notes, and writes *yesterday*, *today* and *blockers and doubts* in about six lines, with the pending links apart.
- `review_criteria` in the project's `config.json`: where the project's automated MR reviewer keeps its criteria (a GitLab project, ref and path, an optional local clone, and the headings to use). `/wf-init` proposes it when `.gitlab-ci.yml` includes a reviewer such as `claude-review`, and `/wf-validate` applies those sections to the diff before the push, citing `mr-review-criteria` and keeping the reviewer's severity, so its comments do not arrive after the MR is open. When the file cannot be read, validate says so and goes on. Mirrors `/speckit.verify` in booking-center-specs (BC-1821).
- Edge cases and failure handling decided before the code. `/wf-refine` asks, for every flow, what the user sees in six situations — nothing to show, the action fails or nothing answers, the session has expired, the answer arrives late, the action is repeated or concurrent, and the action happened but its answer was lost — and writes them per flow in *Edge cases*; one the user cannot answer stays open as a question. `/wf-analyze` adds a *Failure handling* table to `plan.md`: every call that leaves the code, with what happens when it is rejected, fails or does not answer, returns an empty or unexpected body, or is cancelled or superseded, each row naming the edge case it implements. `/wf-review-plan` reports a missing situation or a call with no row as Important, the `tests` check asks for a test per edge case and per row, and `/wf-test` reads both in its gap analysis. Mirrors constitution XII in booking-center-specs (BC-1820): edge cases, errors and races were ~30 % of the automated review's findings on Booking Center code since 2026-09-15, the largest group.
- `guides/checks.md`, one catalogue of checks picked by **what the change touches**, never by language or framework: the surfaces `code`, `ui`, `text`, `entry-point`, `data`, `boundary`, `auth` and `personal-data` bring in the checks `responsibilities`, `size`, `tests`, `translations`, `release-safety` and `contracts` (blocking) and `security`, `accessibility` (WCAG 2.2 AA), `performance`, `observability` and `dependencies` (warnings), with `external-call` and `dependency` as surfaces too, each with what the plan answers and what the diff is checked for. A check whose surface is not touched is reported `N/A` with the reason. `/wf-validate` no longer asks from a fixed menu of validators: it reads the surfaces from the diff and the plan, proposes the checks that apply, and the user confirms; accessibility only comes up when the interface changes. `/wf-analyze` writes a *Surfaces and checks* section into `plan.md` answering the plan side of each check that applies, `/wf-review-plan` verifies it, and `/wf-mr-review` runs `translations`, `release-safety`, `accessibility`, `observability` and `dependencies`, which `/code-review` does not cover. `guides/responsibilities.md` says which SOLID principle each of `R1`–`R7` is, and that they apply to refactors too. Installed by `install.sh` with the other guides. Mirrors `/speckit.gate` in booking-center-specs.
- MR size, production code only: `wf-diff.sh --size` prints `weight_prod`, `files_prod`, `weight_tests` and the limits, `mr_size.max_prod_lines` / `max_prod_files` in `config.json` (400 and 10 by default), and exits `3` when over. Fixtures and stories now count with the tests and translations (`*/locales/*`, `*/locale/*`, `*.po`, `*.mo`) are left out, in `--weight` too. `/wf-implement` measures after each group and, when the branch is over, warns and proposes a cut. `/wf-deploy` checks it only on the push that opens the MR, never on later pushes of review fixes: over the limit it proposes the cut and asks, and when the user keeps one MR it pushes and writes `mr-size.md` (with the user's reason, if any), which `/wf-mr-desc` puts under *Worth knowing*. The size never blocks. Found on booking-center-app !505 and !507: 671 and 452 production lines, measured for the first time at review.
- `hooks/wf-shape.sh`, a `PostToolUse` hook on `Edit`/`Write`/`MultiEdit`: when a production file (tests, fixtures, stories, migrations and generated files excluded) crosses `max_file_lines` of the project config (300 by default), it hands the agent a message to stop, list the responsibilities the file now holds and propose a split to the user. It speaks once per crossing: a file already over the limit at `HEAD` only when it grows by another 50 lines, and each warning raises the bar again. It never blocks, stays out of projects without a workflow, fails open, can be turned off with `WF_SHAPE=off`, and records `shape_warning`. `/wf-implement` already said to stop at that point; the instruction was read once at the start of the stage.
- `wf-gate.sh` holds a second checkpoint: during `implement`, an edit to code is stopped (or, in the default `observe` mode, recorded as `gate_would_block` with `reason: no-responsibilities`) when `plan.md` lists files to change but its *Responsibilities* table is missing or empty. The message tells the agent to stop and propose the section to the user. The review-plan event now records its `reason` (`unapproved`) and its real stage too. Instructions to place code were already in `/wf-implement`; this makes a plan without them impossible to implement silently.
- Responsibilities: `guides/responsibilities.md` holds seven design checks, `R1`–`R7` (one responsibility per file, rules apart from effects, every function in its place, narrow interfaces, programmatic paths that skip UI handlers, extend instead of copy, the simplest approach), installed to `~/.claude/workflow/guides/` and checked by `install.sh --check`. They apply whether or not the repo writes them down. `/wf-analyze` adds a *Responsibilities* section to `plan.md` (the approach and the alternative rejected, each file's responsibility, where each new function goes and why). `/wf-review-plan` verifies it, and a plan with new files and no section is an Important finding. `/wf-implement` places functions as the table says and stops to report a file that crosses ~300 lines or a second responsibility, or a hook past ~7 inputs. `/wf-validate`'s Architecture validator applies the checks to the diff. `/wf-mr-review` runs a responsibilities pass on every new or grown file as its own output section, groups `/code-review` findings that share a design cause under one root finding, and the Agent now always runs on a code diff instead of leaving `/code-review` alone when the repo has no written rules. Found on booking-center-app !505 and !507 (BC-1484): a 526-line util mixing storage, domain rules and validation, and page helpers inside a 21-parameter hook, went unreported because no written rule named them.
- `scripts/wf-clip.sh`: copies a Markdown file to the clipboard as rich text (`text/html` through `wl-copy` or `xclip`, RTF through `textutil` + `pbcopy` on macOS), so a plain Ctrl+V in Jira, Confluence, Google Docs or Slack pastes it formatted instead of as literal Markdown. It handles headings, paragraphs, nested and task lists, code spans and blocks, tables, links and quotes. `--drop-title` leaves the first heading out and prints it, for the Summary field, and `--html` prints the HTML instead of copying it. `/wf-jira` Step 4 uses it when there is no Jira MCP, and the global `CLAUDE.md` block documents it for any other paste. Found on the BC market-prefill bug ticket: the Markdown draft pasted into Jira as code.
- `/wf-mr-review` spec mode. The review detects from the changed files whether an MR is code, spec (a Spec Kit repo, only `specs/**` or documents changed) or mixed; `--spec` and `--code` override it, and the summary says which mode ran. In spec mode, `/code-review` does not run. The rules are the Spec Kit ones (constitution, registry, workflow docs, templates, annotation format), and the Agent uses a spec checklist: a Constitution Check that tells the truth, agreement across every artefact including untouched ones, claims about real code verified in the registry's repos, one owner per contract, every requirement mapped to a slice or test, a complete delivery plan, and spec changes that follow the amendment rules. A new Step 2.6 lists the open MRs touching the same spec or contract and the code MRs the diff names, with their target branches. Found on booking-center-specs !28 and !30: every finding came from checks the code checklist did not have.
- `/wf-mr-review` Step 2.1 — architecture and scaffolding rules. The review collects the repo's written rules from the MR's target branch: it follows `CLAUDE.md`/`AGENTS.md` pointers to the file that holds the instructions, and reads the architecture guidelines, the relevant ADRs and structural lint rules. The Agent checks every new or moved file against them (layer, folder, imports, naming, container vs global, ADRs, reuse first against the global folders), and every finding cites the rule it breaks. MRs with no `plan.md`, such as a teammate's, now run the Agent too, scoped to these rules and the design, instead of `/code-review` alone. Found on booking-center-app !500: `CLAUDE.md` only points to `.github/copilot-instructions.md`, the rules live in `docs/project-architecture-guidelines.md` and `docs/adr/`, and no step of the review read them.
- `/wf-mr-review` Step 3 prompt: an *Already reported by /code-review* block with its rules. Step 2.5 said to paste `/code-review`'s findings under that heading, but the prompt template had no place for them, so the deduplication depended on the orchestrator remembering to add it. When a `/code-review` reuse or simplification finding also breaks a written rule, the Agent does not repeat it. It lists the finding and the rule under *Rules behind /code-review findings*, and Step 4 shows them as one finding with the rule appended.
- `/wf-mr-review` Step 3 prompt: a finding that breaks a written Step 2.1 rule is in the Agent's scope even when its topic is performance, security or correctness, the band `/code-review` owns. `/code-review` does not read the guidelines or the ADRs, so without this exception a rule such as "read from the store this way to avoid re-renders" would be dropped by the Agent as out of scope and never checked by anyone.
- `/wf-mr-review` prior-comments ledger (Step 1a). The review reads every thread, resolved or not, and the user's existing drafts. It classifies each thread as `addressed`, `unaddressed` or `deferred` against the code at the MR head, not against the resolved flag. Findings already in the ledger are dropped and drafts are never duplicated. `unaddressed` threads go to a new *Existing threads* section instead of being restated as new findings. When the review disagrees with a comment, with evidence, it drafts a reply inside that thread. It never resolves a thread and never publishes.
- `/wf-mr-review --followup <MR>`: checks how the author answered the user's own comments, without a full review (no `/code-review`, no Agent). Each thread is judged against the code at the head (`fixed`, `answered, holds`, `answered, does not hold`, `partially fixed`, `no answer`, `new problem`), shown as a table, and offered as reply drafts.
- `/wf-mr-review --followup --code-review <MR>`: also runs `/code-review high` and keeps only the findings inside what changed since the user's last review. The since point is the MR version current at the user's last note, or the merge-base after a force push. The findings are deduplicated against the ledger and the threads' `new problem` verdicts, then offered as inline drafts.
- `/wf-mr-review` Step 2.2 — design reference for MRs that change the UI. The review looks for the design (spec `**Design**` + Design Study, MR description, ticket, plan) and asks the user when none is found, with the same four answers as constitution VIII in `booking-center-specs` (Figma URL, `None`, `[NEEDS DESIGN]`, `Agent-proposed`). The Agent compares against the Design Study when one exists, otherwise against the frame read through the Figma MCP, and reports design-fidelity findings. It also runs when there is no `plan.md` if a design reference exists. Found on booking-center-app !492: the Figma links were in the MR description and the review never opened them.
- `/wf-mr-review` Step 6: offer to add the review to the MR as draft comments. There is one per finding, anchored with `diff_refs` to a verified line, plus one general draft. They are written in the MR's language and never published by the agent.
- `/wf-mr-review` Step 7: the last step lists anything the review created locally and offers to remove it. Before removing anything, it checks for unpushed commits or uncommitted changes.

### Changed
- `/wf-mr-desc`: a short, fixed format — links, *Context*, and *What changes* and *Worth knowing* only when they add something — with ten lines as the target and one screen as the limit. The *Testing* section is gone: CI runs the tests, so test counts and lists of new tests only made the description longer. A check CI does not run goes in one bullet under *Worth knowing*. Decisions a reviewer could question are kept with their reason ("X, because Y", up to two lines): the length limit applies to describing the change, never to the why. The first version of the format dropped such a reason from booking-center-app !511. Files, tests and the story of how the change was built stay out. Found on booking-center-app !509 and !511, whose descriptions ran to 3,500–4,300 characters, half of it a file-by-file walkthrough and a test report.
- `/wf-mr-review` Step 6: every reference in a draft has to be something the reader can follow. A reference to repo code is a link pinned to the reviewed commit, with the full path and a `#L` anchor, never a bare `file:line`, a relative link, or a link to the branch. A line number alone ("L39") is never enough, so the draft names what the line says and quotes it when the argument depends on its wording. Every link is opened and checked before the drafts are created. Drafts that cited `file:line` in backticks or a bare "L12-17" left the reader with nothing to open.
- `/wf-mr-review` and `/wf-mr-desc`: a spec id (`FR-015`, `D-001`, `T148`, a user story) is never cited alone. The text says what the requirement, decision or task asks for, and the id links to its line in the spec, pinned to a commit. This applies to the drafts (Step 6), to the review shown in the session (Step 4 and the Agent's output) and to the MR description. On booking-center-app !512 the drafts carried `FR-015`, `FR-016`, `US5` and `T141–T145` in backticks, so nothing was broken, but the reader had to open the spec to understand each comment.
- `/wf-mr-review` Step 6: nothing in a draft may become a link that leads nowhere. Ids that are not tickets (`FR-001`, `SC-002`, `D-001`) go inside backticks, because the host's Jira integration links every `KEY-123` pattern. Found on booking-center-specs !32, where every requirement id in the drafts linked to a Jira issue that does not exist. Updating an inline draft on GitLab now resends its `position` with the `body`: a `body`-only update had left nine drafts off their lines.
- `/wf-mr-review` Step 6 (and the reply drafts that follow its rules): drafts propose and never impose. Each one first describes what was seen and what it causes, with the evidence, without judging the code as right or wrong. It then offers one option or several, as ideas ("podríamos probar con…", "what if we…"), each with its trade-off, and never presents a fix as required, not even for **Important**. A problem that is not certain is asked as a question. Found on booking-center-backend !246: a suggestion read as a bare statement, with the proposal buried in its last sentence. A plain mismatch with an obvious way out, such as a comment that says the opposite of the code, only needs pointing out. A finding that describes a problem and offers no way out is incomplete.
- `/wf-mr-review`: a finding with the same root cause as an open thread is an `extend` entry, answered as a reply draft inside that thread, even when it describes a different consequence. It is no longer a new inline draft. Found on booking-center-app !495: the review posted a draft about the extra Ingress being unrouted during a successful rollout, beside the bot's thread at the same line about the failed one. Both had the same cause and one fix covered both.
- `/wf-mr-review` Step 1a: the GitLab MCP wraps `mr_discussions` as `{items, pagination}`, and a filter written for a bare list returns `null`. That `null` is what had passed for "no threads". The ledger now filters from `items[]`, checks `pagination.x_total`, and does not settle for the flat notes, which carry no discussion ids to reply into.
- `/wf-mr-review` Step 6: each point is said once. The general draft keeps only the verdict, the findings that cannot be anchored and the questions no inline draft already asks; it is skipped when nothing is left. Found on booking-center-app !497, where the general draft repeated the question of the inline one.
- `/wf-mr-review` reads the MR's code from `origin/<source-branch>` (`git show`, `wf-diff.sh --branch`) and never creates a worktree, branch or clone (Step 1c). Reviewing a teammate's MR no longer writes `state.json` over the checkout's active ticket (Step 0). Found on booking-center-app !488: the review created a detached worktree and wrote a ticket state that had to be cleaned up by hand. An older review clone sat next to a worktree with unpushed commits and uncommitted changes, so deleting the "leftovers" blindly would have lost work.

### Fixed
- `wf-daily.sh` looped forever on macOS: BSD `date -v1d` sets the day of the month to 1 instead of adding a day, so `notes` (and the test suite) never reached today. Forward shifts now carry an explicit `+`.
- `hooks/wf-daily-hook.sh` never called the model on macOS, which ships no `timeout`: it now uses `timeout`, then `gtimeout`, then runs unbounded (the job is detached).

## 0.9.1 — 2026-08-28

### Fixed
- The update notice never reached `/wf` or `/wf-refine`. `wf_version_notice` is printed by `context`, and those two run before an active ticket exists — `context` exits 1 there — so the two commands people actually start a session with were the only ones that stayed quiet about a stale install. Both now call `wf-lib.sh version-notice` directly in Step 0. Found by a user asking why `/wf` had not mentioned a new version; it had nothing to mention that time, but it could not have.

### Tests
- `tests/test-scripts.sh` asserts that all ten pipeline commands surface the notice, through `context` or directly. The wiring is a one-line call in a markdown file, which is exactly the kind of thing a refactor drops without a failing test.

### Docs
- `docs/architecture.md` claimed `context` printed the notice "at the top of every stage command". It described the intent, not the wiring, and the two commands it was wrong about were the entry points.

## 0.9.0 — 2026-08-27

Came out of a `/wf-retro` on BC-1624. Every item below carries its evidence in `improvements.md`.

### Added
- `wf-lib.sh related-check` — verifies each `related_projects[].path` resolves, and that the checkout it points at is the repo the entry claims (via its `origin` remote; `remote` overrides `name`). Runs inside `context`, so a broken path surfaces at the start of every stage instead of as a review finding three stages later.
- `wf-lib.sh commits [ticket]` — resolves a ticket's commits with `git log --grep`. Paired with a rule in `wf-commit` never to store a hash in a workflow artifact: a rebase turns every stored hash into a pointer to nothing while the content ships unchanged under a new one.
- `wf-lib.sh repo-check` and `relocate [ticket]` — a ticket may declare `"repo"` in its state; when it names another project, stages refuse to advance and `relocate` moves it into that repo's workflow. Each repo already runs its own workflow, so this is a guard that keeps a ticket in the right one, not multi-repo support.
- `wf-diff.sh --fetch` — refreshes `origin/<base>` through an explicit refspec before resolving the fork point. Remote-tracking ref only: no local branch moves, no merge, no working-tree change.
- `contracts.md`, written by `/wf-analyze` when `related_projects` is non-empty and the change touches a shared surface. Records both sides of each cross-repo contract with `file:line`; `review-plan`, `mr-review` and `validate` read it instead of re-deriving the same check.
- `/wf-implement` step 3.6: a new test must be proven to fail against the pre-change source. One that passes both before and after may stand as a non-regression guard but cannot be cited as an acceptance criterion's coverage.

### Changed
- **`related_projects` has a schema.** Entries are local checkouts addressed by a path relative to the project root: `{name, path, description?}`. URLs and entries with no `path` are now rejected loudly instead of skipped — a skipped entry made a broken config indistinguishable from an empty one. `/wf-init` populates the field from what it finds on disk (Step 3 already detected them; Step 5's template discarded them) and verifies it with `related-check` before writing. The `env_var` key is gone: nothing ever read it, and where a project is deployed says nothing about its source on disk.
- `wf-diff.sh` resolves the fork point against the tightest of `<base>` and `origin/<base>`. merge-base alone was not enough: a local base behind origin yields a fork point *earlier* than the real one. Measured on a real branch with a local base 12 commits behind — 31 files / 1165 lines / 20 commits against the local ref, versus 4 / 685 / 8 against origin's.
- `/wf-mr-review` runs `/code-review` sequentially and feeds its findings to the Step 3 Agent, with a rule for which reviewers run at all. In parallel the "don't repeat a finding" instruction was unenforceable — neither can see the other's output — and both had independently reported the same race in different words.
- `/wf-validate` requires a clean working tree, gains a scoped-checks mode for re-runs, reads `mr-review.md` and cuts the validators it already covers (skipping the Agent entirely is a valid outcome), and forbids its Agent from writing to the repo.
- `wf_model` resolves the model before judging the name, so `commit` — which carries a default without being a pipeline stage — still resolves. Exit codes now distinguish a resolved model (0), a real stage with no Agent (1, silent), and a name that exists nowhere (2, loud).

### Fixed
- `set-state stage` validated nothing, so any string could reach `.stage` through it and bypass `enter-stage`'s guard. Both doors now validate and suggest the closest real stage on a near-miss, ignoring separators and case.
- `wf_relocate_ticket` reported success it had not achieved: with a corrupt destination `state.json` it moved the directory, printed every success line and returned 0, leaving the ticket with no active pointer on either side. It now announces the move when it happens, names exactly what is left half-done, and returns non-zero. New `wf_json_update` performs each rewrite atomically and never leaks its temp file.
- `wf-diff.sh --fetch` degraded silently when the fetch failed. It now distinguishes "keeping the origin ref already on disk, which may be stale" from "no origin ref at all, falling back to the local branch" — and keeps the remote ref either way, because falling back to local is the defect `--fetch` exists to prevent.

### Tests
- `tests/test-scripts.sh` grew from 65 to 98 assertions, covering the stage vocabulary and its exit codes, `related_projects` validation, ticket-repo ownership, and both the failing and clean paths of `relocate` including the temp-file check.

---

## 0.8.0 — 2026-08-11

Phase 5 of `docs/plan-model-routing.md`, which completes it. This phase does not change any model — it makes the premise the rest of the plan rests on checkable.

### Added
- `wf-lib.sh implement-advice` — reads `complexity.json` and the ticket state and recommends a model for the implementation. `wf-implement` runs in the user's session, so nothing can switch anything: the recommendation is mechanical, the decision is the user's, and the command shows it without blocking.

  Conservative by construction. Approved plan, complexity ≤ 3, and a sister feature to follow recommends the smaller model; anything missing recommends staying strong. Advising a downgrade on a plan that was never verified is a worse failure than not advising one.

  It reads only structured data. Parsing prose out of `review-findings.md` was the obvious alternative and was rejected: a recommendation derived from a regex over markdown is wrong in ways nobody can predict, and this one has to be trustworthy or it will be ignored.
- `implement_started` event carrying `model_recommended` and `model_used`.
- `wf-stats.sh models` — re-entries to `implement` grouped by model, **restricted to strong plans**. The unconditional aggregate mixes in hard tickets implemented on a small model against advice, which buries the signal the query exists to find. It also counts how often the advice was followed.

### Notes
`model_used` is **self-reported**: no environment variable exposes the session's model, so it is the one field in the system a script cannot verify. `wf-implement` is instructed to report it accurately even when it contradicts the recommendation, because a disagreement between the two is the most informative row in the table.

The thesis — "a smaller model is fine for implementation when the analysis was strong" — is still a claim. This release is what will eventually confirm or refute it; `events.jsonl` needs accumulated tickets first.

## 0.7.0 — 2026-08-11

Phases 3 and 4 of `docs/plan-model-routing.md`: the bounded half of three commands moves into an Agent so it can be routed at all.

### Changed
- **`wf-mr-desc` Step 2, `wf-commit` Step 4 and `wf-test` Step 3 are delegated to an Agent** (`sonnet` by default; `wf-test` prefers the stack's testing agent, which declares its own model).

  These commands run in the user's session, where a command cannot choose the model. Moving their bounded half into an Agent is what makes routing possible — and it has a second payoff worth as much: the plan, the refinement and the full diff stop being loaded into the session's context window for work that never needed to be there.

  The split is between deciding and producing, not between important and unimportant. Choosing which gaps matter, adjusting the wording, and confirming before committing all stay in the session.
- `models` gains `mr-desc`, `commit` and `test`, all `sonnet`. Bounded transformation with a checkable result: sonnet is the adequate model there, not merely the cheaper one.
- `/wf-init` writes all seven keys.

### Notes
Each delegated step names the failure it has to watch for, because a smaller model fails quietly here: a description that reads well but misstates *why* a change was made, and a test that passes while asserting nothing. Both are usually input problems, and the instruction is to fix the prompt before reaching for a stronger model.

## 0.6.0 — 2026-08-11

Phases 1 and 2 of `docs/plan-model-routing.md`. Both correct values nobody chose, rather than making a behavioural bet — so neither needed data to justify.

### Added
- `wf-lib.sh model <stage>` and a `models` block in `config.json`. `WF_MODEL` overrides per invocation. An unknown model name falls back to `opus` with a warning instead of being passed through, since a typo would otherwise route a stage somewhere unintended.
- `context` now prints `model=` alongside `stage=` and `lang=`.

### Changed
- **The four Agent-spawning commands now pass `model` explicitly, defaulting to `opus`.** They passed nothing before, so the agent inherited the session's model — which made `plan.md`, the artifact every later stage consumes, a product of whatever the session happened to be set to. Running with fast mode on, or on Sonnet, silently produced the analysis everything else was built on. The same ticket could get two different qualities of plan on two different days for a reason invisible in the output.

  `validate` and `mr-review` are on `opus` for a distinct reason from `analyze`/`review-plan`: they catch what implementation got wrong, so they are the last thing to weaken if execution ever moves to a smaller model.
- **Language agents are tiered instead of uniform.** `typescript-architect`, `rn-architect`, `react-architect` and `ml-architect` move to `opus` — open-ended design whose output later code is written against. The other eleven stay on `sonnet`, now as a recorded decision: bounded work against a known stack with a checkable result. All 15 declared `sonnet` before, which read as intent but was a default nobody revisited.
- `/wf-init` writes the `models` block without asking.

### Fixed
- `tests/test-scripts.sh` read the real `~/.claude` config in one assertion, so the update notice could leak into it and the result depended on the machine running the suite.

Spend goes **up**, not down. That is the intended direction: four stages move from possibly-Sonnet to definitely-Opus, and four agents are promoted.

## 0.5.2 — 2026-08-10

### Changed
- The update notice moved out of a `SessionStart` hook and into `wf_version_notice` in `wf-lib.sh`, printed by `context` at the top of every stage command.

  **Why: the hook was verified not to work.** A logging probe confirmed it fires on session start, but its stdout never reaches the terminal — so the notice existed and nobody could see it. The alternative, letting it land in the model's context and trusting the model to mention it, is the prose-as-mechanism pattern this whole migration removes. The tradeoff is deliberate: no coverage outside the workflow, in exchange for a notice that is actually visible.

  It keeps the hook's containment rules: no network call on the path, no output unless there is something to do, silent and exit 0 on every error, `WF_VERSION_CHECK=off` to disable.

### Removed
- `hooks/wf-version.sh`. Reinstalling deletes the file and strips its `SessionStart` registration from `settings.json` — a `SessionStart` hook belonging to anyone else is left untouched.

## 0.5.1 — 2026-08-10

Findings from reviewing 0.5.0 before merging it to `main`.

### Removed
- `scripts/wf-probe.sh`. It was a temporary diagnostic for the H1 experiment, which concluded — but it was still being installed on every machine, and it dumps the raw JSON of every tool call (including tool inputs) to disk. Dead code with a privacy footprint is worse than dead code. It stays in git history if the experiment ever needs repeating.
- `--json` from `wf-stats.sh`. It was advertised in the usage text and accepted as an argument, but never implemented — so it silently produced normal output. An option that lies is worse than a missing one.

### Fixed
- `install.sh --check` aborted with exit 127 and no message on a machine without `jq`: the version lookup failed under `set -e`. It now degrades with an explicit warning and, importantly, stops reporting a false divergence. This is the machine that most needs a clear diagnosis, since without `jq` the hooks also silently record nothing.
- `CHANGELOG` claimed 96 tests when there were 107.

## 0.5.0 — 2026-08-10

The harness migration: rules that used to live as prose in `.md` files, obeyed almost always, become scripts and hooks that cannot be skipped. Plan and diagnosis in `docs/plan-harness-migration.md`.

### Added
- `scripts/wf-lib.sh` — shared context resolution (`ticket`, `dir`, `base`, `state`, `enter-stage`, `language`). Replaces the "Step 0" block that was copied verbatim into 8 commands.
- `scripts/wf-diff.sh` — merge-base diffing, plus `--weight` (production vs test lines counted separately).
- `scripts/wf-checks.sh` — runs the project's `checks`. `/wf-validate` runs it *before* spawning an agent.
- `scripts/wf-event.sh` — semantic events, built with `jq` from named flags rather than assembled as JSON in a prompt.
- `scripts/wf-stats.sh` — one subcommand per §10 question, plus `coverage` to audit the log itself. Always reports sample size; refuses to conclude below §0's three-ticket minimum.
- `hooks/wf-gate.sh` — the review-plan checkpoint as a mechanism. Ships in `observe` mode. **Verified to actually block**: the harness honors `exit 2`.
- `install.sh --check` — reports drift between repo and installed copy, including orphans.
- Runtime validator in `/wf-validate` (option 6), over the `metro` / `claude-in-chrome` MCPs.
- `/wf-mr-review` delegates the generic pass to `/code-review high`.
- `/wf-init` generates `AGENTS.md` and the `checks` / `base_branch` / `language` config keys.
- `commands/wf-commit.md` and `commands/wf-deploy.md` adopted into the repo (they were installed with no source). `wf-deploy` is now toolchain-agnostic and reports missing CI/branching practices instead of assuming them.
- `tests/` — 107 checks across install, scripts and events.

### Changed
- Stage vocabulary unified on `refine` (was `refinement` in one place, which silently broke re-entry counting).
- Every stage command now registers its entry via `wf_enter_stage`; previously only `/wf` and `/wf-refine` did.
- `install.sh` merges `repo_path` into an existing global config instead of skipping the file, and regenerates the `CLAUDE.md` block between its markers instead of leaving it stale forever.
- The whole repo is in English; `language` in a project's `config.json` controls only what's spoken on screen.

### Fixed
- `/wf-refine` had `develop` hardcoded as the base branch, breaking any repo on `main`.
- `/wf-jira` and `/wf-commit` used pre-multi-ticket flat paths.
- `/wf.md` had "Step 1" before "Step 0".
- Findings against an always-empty `flow-history.json` were downgraded from blocking to advisory.

### Known limitations
- `events.jsonl` starts empty, so `wf-stats.sh` has nothing to report until real stages accumulate.
- The `flow-history` gate and wiring `/wf-retro` to the stats are deliberately deferred until there are ~10 recorded tickets.
- Complexity and MR-weight thresholds are provisional and unvalidated (§5.4, §6.4).

---

## 0.4.0 — 2026-08-07

### Added
- `hooks/wf-telemetry.sh` — mechanical capture of the cycle into `events.jsonl` on four hook events.
- `docs/brainstorm-metricas-y-complejidad.md` — the measurement design: metrics, event schema, complexity rubric, MR weight, and the §0 grounding rule.

### Fixed
- Stage re-entries are counted on the ticket's `state.json`, not per session, so a ticket re-analyzed days later still counts as a re-entry.

## 0.3.0 — 2026-08

### Added
- `related_projects` contract verification: commands grep the sibling repo's real source instead of assuming its behavior, and block "APPROVED" when that check wasn't done.
- Per-finding picker in `/wf-validate` (implement / ignore / tech-debt) replacing all-or-nothing.
- Shared-storage race detection in `/wf-analyze`.

### Changed
- Diffs resolve against `merge-base(HEAD, base)` instead of `base..HEAD`, which broke silently when the base advanced after the branch was created.
- Retroactive-ticket mode: tickets with commits but no `plan.md` skip refine/analyze/review-plan.

## 0.2.0 — 2026-06

### Added
- Multi-ticket state: root `state.json` tracks only `activeTicket`; everything else is per-ticket.
- Branch validation on `/wf` start, with concrete checkout/create actions.
- `/wf-init` for automatic project config detection.
- `/wf-improve` and the ML/CV agents.

## 0.1.0 — 2026-05

Initial system: 11 commands and 11 language agents.
