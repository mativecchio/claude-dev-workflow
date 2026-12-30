# Comparing the spec with what was delivered

Before a merge, compare what the ticket's spec promises with what the branch does. The judgement is
yours; `~/.claude/scripts/wf-compare.sh` keeps the result, and `hooks/wf-merge-check.sh` asks the user
when it is missing, when code or tests changed since, or when a difference is not decided. It is not a
step for the user: they see only what they have to decide.

## When

Once the review cycle is closed (`review-rounds.md`, *The end*), right before asking for the merge.
With no cycle, before any merge the user asks for. From the ticket's checkout, with everything committed.

`wf-compare.sh status` says what to do:

| It prints | Do |
|---|---|
| `spec=docs`, or `spec_state=current` with no `spec_open=` | Nothing |
| `spec=none` | Say in the merge question that there is no spec to compare with, and that the dialog will ask |
| `spec_state=missing` | Compare the whole branch: `wf-diff.sh` |
| `spec_state=expired` | Compare only `git diff <spec_from>..<tip>`, leaving out what the branch does not change (a merge of the base). With `spec_from=` empty, the whole branch |
| `spec_open=` | It is still to be decided: *A and B*, below |

## Against what

- **Full track**: each acceptance criterion and Definition of Done item of `refinement-summary.md`, then
  `plan.md` (files, failure handling, deviations). A workspace slice: its spec and `wf-lib.sh slice`.
- **Quick track**: *Expected behaviour*, *Files* and *Tests* of `quick.md`. A row of *Files* marked
  `added:` that the user did not approve is a B.

Each item needs evidence in the branch's diff or in a check that ran. No evidence is a difference. An item
the plan gives to another MR of the same ticket is not: say it in one line. The ticket's last MR is
compared with the whole spec, counting what the earlier ones already left in the base.

## The three kinds

- **A, `missing`**: something promised is not there.
- **B, `added`**: behaviour, an option, a file or a dependency the spec does not ask for, with no
  approval of the user written down. A deviation you recorded on your own is not an approval.
- **C, `rewritten`**: every promise holds and only the solution described is another one.

If a criterion would have to change for the text to be true, it is A or B. In doubt, it is not C.

## Record it, then decide

Take `tip=` from `status` **before** comparing, and record at once, before asking, so that a session cut
here goes on from there:

```bash
~/.claude/scripts/wf-compare.sh record <tip> --missing "..." --added "..." --rewritten "..."
```

Name a difference that is already open with the same words. With no option, nothing differs.

**C** — correct the spec, with the reason, and say it in one line:
`Spec updated: <what it said> → <what was built>, because <why>`.

**A and B** — show them in the same message as the merge question, each with three ways out:

| The user chooses | Then |
|---|---|
| Move it to the backlog | Write the item first, and commit and push it when this repo holds the backlog, so that it goes in the PR (a commit of only documentation reopens neither the review nor the comparison). Then `decide "<type>: <summary>" backlog "<its id>"` |
| Accept it as it is | Write it in the spec, then `decide … accepted "<reason>"` |
| Complete it (a B: remove it) | Record nothing yet, and follow the order below |

Completing it changes code, so that code is reviewed and compared too, in this order:
1. `wf-review.sh start user --important "<the difference>"`, **before** the first edit.
2. Fix and commit, rounds until `end`, close: `review-rounds.md`.
3. `wf-compare.sh record <tip>`, then `decide … done "<what completed it>"`. It is refused while the
   last comparison still names the difference.

A difference you recorded wrongly, or under the wrong kind: `decide … withdrawn "<why>"`, said to the user
in one line. Never use it for one that is real.

The last decision counts. The user changed their mind, or you decided the wrong line → `decide` it again. To
have it open again: `withdrawn`, and then `record <tip>` naming it.

When nothing differs, say it inside the merge question: `Spec compared: nothing missing, nothing added`.
When a criterion changes after the comparison, compare again: an edit of the spec does not expire it.
