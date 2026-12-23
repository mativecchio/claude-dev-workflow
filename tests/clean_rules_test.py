"""Unit tests of the pure rules of /wf-clean, with no git, file or shell. Run by
tests/test-clean.sh; alone:  python3 -I -B tests/clean_rules_test.py
"""
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts"))

from wf_clean_rules import (classify, decide_merge, fate, long_lived, match_pr, merged_by_git, own_commits,  # noqa: E402
                            python_pattern, ticket_of, token)

MERGED = ("merged", "merged", "merged")


def history(*pairs):
    """anc() from the pairs (older, newer); a commit is in its own history."""
    return lambda a, b: a == b or (a, b) in pairs


def pr(n, state="merged", head="h", target="main", merge="m", fork=False):
    return {"number": n, "state": state, "head": head, "target": target, "merge": merge, "fork": fork}


def ask(prs, tip, anc=history(), reached=(), parent={"m": "p"}):
    got, hit, note = match_pr(prs, tip, "main", lambda s: s in reached, anc, parent.get, lambda a, b: 2)
    return (got and got[1], hit and hit["number"], note and note[0])


def row(**facts):
    return dict({"branch": "feat/x", "is_ticket": True, "merge": MERGED, "remote": "origin"}, **facts)


def codes(**facts):
    cls, reasons = classify(row(**facts))
    return cls, [c for c, _ in reasons]


class OwnCommits(unittest.TestCase):
    NEW = ("a", "branch: Created from main")

    def test_just_created(self):
        self.assertIs(own_commits([self.NEW], "a", True, (), history()), False)

    def test_just_created_and_the_base_moved_past_it(self):
        self.assertIs(own_commits([self.NEW], "a", False, (), history()), False)

    def test_checked_out_from_its_remote_copy(self):
        log = [("a", "branch: Created from origin/feat/x")]
        self.assertIs(own_commits(log, "a", False, ("origin/feat/x",), history()), True)

    def test_merge_commit(self):
        self.assertIs(own_commits([self.NEW, ("b", "commit: x")], "b", False, (), history(("a", "b"))), True)

    def test_fast_forward(self):
        self.assertIs(own_commits([self.NEW, ("b", "commit: x")], "b", True, (), history(("a", "b"))), True)

    def test_moved_along_the_base_only(self):
        log = [self.NEW, ("b", "reset: moving to b"), ("c", "merge origin/main: Fast-forward")]
        self.assertIs(own_commits(log, "c", True, (), history(("a", "c"), ("b", "c"))), False)

    def test_a_commit_undone_by_a_reset_does_not_count(self):
        self.assertIs(own_commits([self.NEW, ("z", "commit: x"), ("b", "reset: moving to b")], "b", True, (), history()), False)

    def test_an_empty_branch_rebased_onto_the_base(self):
        log = [self.NEW, ("b" * 40, "rebase (finish): refs/heads/feat/x onto " + "b" * 40)]
        self.assertIs(own_commits(log, "b" * 40, True, (), history(("a", "b" * 40))), False)

    def test_a_rebased_branch_with_commits(self):
        log = [self.NEW, ("c" * 40, "rebase (finish): refs/heads/feat/x onto " + "b" * 40)]
        self.assertIs(own_commits(log, "c" * 40, True, (), history(("a", "c" * 40))), True)

    def test_checked_out_by_name_which_git_writes_in_full(self):
        names = ("origin/feat/x", "refs/remotes/origin/feat/x")
        self.assertIs(own_commits([("a", "branch: Created from refs/remotes/origin/feat/x")], "a", False, names, history()), True)

    def test_pull_rebase_then_fast_forward(self):
        log = [self.NEW, ("z", "commit: mine"), ("c" * 40, "pull --rebase origin main (finish): refs/heads/x onto " + "b" * 40)]
        self.assertIs(own_commits(log, "c" * 40, True, (), history(("a", "c" * 40))), True)

    def test_no_reflog(self):
        self.assertIsNone(own_commits([], "a", True, (), history()))
        self.assertIsNone(own_commits([("b", "commit: cut log")], "b", True, (), history()))


class ByGit(unittest.TestCase):
    def test_states(self):
        for args, want in (((True, True, True), "merged"), ((True, True, False), "not-started"),
                           ((True, True, None), "cannot-tell"), ((False, True, True), "local-only"),
                           ((False, False, None), "not-merged"), ((None, False, None), "no-base")):
            self.assertEqual(merged_by_git(*args)[1], want, args)


class ByPR(unittest.TestCase):
    def test_no_pr_asks_git(self):
        self.assertEqual(ask([], "h"), (None, None, None))

    def test_merged_at_its_head(self):
        self.assertEqual(ask([pr(1)], "h"), ("merged", 1, None))

    def test_open_wins_whatever_its_target(self):
        self.assertEqual(ask([pr(1), pr(2, "open", target="release/1")], "h")[0], "pr-open")

    def test_this_checkout_is_behind_the_pr(self):
        self.assertEqual(ask([pr(1)], "t", history(("t", "h")))[0], "merged")

    def test_a_new_branch_with_a_reused_name(self):
        self.assertEqual(ask([pr(1)], "t", history(("t", "h"), ("t", "p"))), (None, None, "later-commits"))

    def test_behind_with_no_merge_commit(self):
        self.assertIsNone(ask([pr(1, merge="")], "t", history(("t", "h")))[0])

    def test_behind_when_history_cannot_be_read(self):
        self.assertIsNone(ask([pr(1)], "t", lambda a, b: None)[0])

    def test_commits_after_the_pr(self):
        self.assertEqual(ask([pr(1)], "t", history(("h", "t"))), (None, None, "later-commits"))

    def test_a_forks_open_or_closed_pr_with_the_same_name_says_nothing(self):
        for state in ("open", "closed"):
            self.assertEqual(ask([pr(1, state, fork=True)], "t"), (None, None, None), state)

    def test_a_fork_counts_only_at_the_same_commit(self):
        self.assertIsNone(ask([pr(1, fork=True)], "t", history(("t", "h")))[0])
        self.assertEqual(ask([pr(1, fork=True)], "h")[0], "merged")

    def test_merged_into_a_parent_branch(self):
        self.assertEqual(ask([pr(1, target="parent")], "h"), (None, None, "pr-elsewhere"))

    def test_merged_into_a_parent_that_reached_the_base(self):
        self.assertEqual(ask([pr(1, target="parent")], "h", reached=("m",))[0], "merged")

    def test_closed(self):
        self.assertEqual(ask([pr(1, "closed")], "h"), (None, None, "pr-closed"))

    def test_reopened_as_another_pr(self):
        self.assertEqual(ask([pr(2), pr(1, "closed")], "h")[0], "merged")

    def test_the_note_is_used_only_when_git_does_not_confirm(self):
        note, no = ("pr-elsewhere", "PR #1 ..."), ("no", "not-merged", "not merged")
        self.assertEqual(decide_merge(None, note, no)[1], "pr-elsewhere")
        self.assertEqual(decide_merge(None, note, MERGED), MERGED)
        self.assertEqual(decide_merge(None, None, no), no)
        self.assertEqual(decide_merge(MERGED, None, no), MERGED)


class Branches(unittest.TestCase):
    def test_long_lived_without_any_config(self):
        for b in ("develop", "master", "qa"):
            self.assertTrue(long_lived(b, "main", {}, "main"), b)
        self.assertFalse(long_lived("feat/x", "main", {}, "main"))

    def test_long_lived_from_the_config_and_the_remote(self):
        deploy = {"branch_model": {"integration": "next"}, "protected": ["live"], "release_branch_pattern": "release/{version}"}
        for b in ("next", "live", "release/1.2", "trunk", "dev"):
            self.assertTrue(long_lived(b, "dev", deploy, "trunk"), b)
        self.assertFalse(long_lived("release-notes", "dev", deploy, "trunk"))

    def test_odd_config_values_do_not_break_it(self):
        self.assertTrue(long_lived("live", "main", {"branch_model": {"a": ["x"]}, "protected": "live"}, ""))
        self.assertFalse(long_lived("l", "main", {"branch_model": [1], "protected": "live"}, ""))

    def test_a_pattern_written_for_grep(self):
        self.assertEqual(ticket_of("fix/MA-9-x", "", {}, python_pattern("[[:upper:]]+-[[:digit:]]+")), ("MA-9", True))

    def test_a_branch_shared_by_two_slices_is_of_the_folders_ticket(self):
        states = {"003-api": "003-login", "003-web": "003-login"}
        self.assertEqual(ticket_of("003-login", "003-web", states, "x"), ("003-web", True))

    def test_the_recorded_branch_wins_over_a_folder_of_another_ticket(self):
        self.assertEqual(ticket_of("feat/b", "MA-1", {"MA-1": "feat/a", "MA-2": "feat/b"}, "x"), ("MA-2", True))

    def test_case(self):
        self.assertTrue(long_lived("Develop", "main", {}, "", True))
        self.assertFalse(long_lived("Develop", "main", {}, "", False))

    def test_three_ways_to_be_a_tickets_branch(self):
        states = {"QUICK-20261222-A": "feat/a", "MA-2": ""}
        key = "[A-Z][A-Z0-9]+-[0-9]+"
        self.assertEqual(ticket_of("feat/a", "", states, key), ("QUICK-20261222-A", True))
        self.assertEqual(ticket_of("fix/MA-9-x", "", states, key), ("MA-9", True))
        self.assertEqual(ticket_of("other", "quick-20261222-a", states, key), ("QUICK-20261222-A", True))
        self.assertEqual(ticket_of("other", "unknown", states, key), ("unknown", False))
        self.assertEqual(ticket_of("other", "", states, key), ("", False))
        self.assertEqual(ticket_of("", "ma-2", states, key), ("MA-2", False))


class Classes(unittest.TestCase):
    def test_safe(self):
        self.assertEqual(codes(), ("safe", ["merged"]))

    def test_in_use(self):
        for code, fact in (("session", {"here": True}), ("session", {"sessions": ["A"]}),
                           ("session-unknown", {"session_doubt": "x"}), ("status-unknown", {"status_error": "x"}),
                           ("worktree-inside", {"worktrees_inside": ["w"]}), ("changes", {"changes": 1}),
                           ("orphans", {"orphans": 1}), ("midway", {"midway": "a rebase"}), ("installing", {"installing": True}),
                           ("locked", {"locked": True}), ("submodules", {"submodules": True}), ("broken", {"broken": True})):
            self.assertEqual(codes(**fact), ("in-use", [code]), code)

    def test_doubtful(self):
        for code, fact in (("error", {"error": "x"}), ("long-lived", {"long_lived": True, "is_ticket": False}),
                           ("no-ticket", {"is_ticket": False}), ("hidden", {"hidden": [["f", 1, 1]]}),
                           ("not-started", {"merge": ("not-started", "not-started", "x")}),
                           ("remote-extra", {"remote_extra": 2}), ("remote-extra", {"remote_extra": -1}), ("remote-unknown", {"remote_unknown": True}),
                           ("targeted", {"targeted_by": [4]}), ("nested", {"nested": ["ign/r"]}),
                           ("at-risk", {"at_risk": [[".env", 1, 1]]})):
            self.assertEqual(codes(**fact), ("doubtful", [code]), code)

    def test_every_reason_is_given(self):
        self.assertEqual(codes(at_risk=[[".env", 1, 1]], nested=["r"], remote_extra=1),
                         ("doubtful", ["remote-extra", "nested", "at-risk"]))

    def test_in_use_wins_over_doubtful(self):
        self.assertEqual(codes(at_risk=[[".env", 1, 1]], changes=2), ("in-use", ["changes"]))


class Fate(unittest.TestCase):
    """(remote branch, local branch) that go with the worktree."""

    def of(self, everything=False, **facts):
        return fate(row(**dict({"tip": "t", "remote_tip": "t"}, **facts)), everything)

    def test_a_merged_tickets_branch_goes(self):
        self.assertEqual(self.of(), (True, True))
        self.assertEqual(self.of(remote_tip=""), (False, True))
        self.assertEqual(self.of(remote_tip=None), (False, True))
        self.assertEqual(self.of(tip=""), (True, False))

    def test_the_rest_stay_unless_the_user_says_so(self):
        for facts in ({"is_ticket": False}, {"merge": ("no", "not-merged", "x")}, {"merge": ("unknown", "x", "x")},
                      {"merge": ("not-started", "not-started", "x")}):
            self.assertEqual(self.of(**facts), (False, False), facts)
            self.assertEqual(self.of(True, **facts), (True, True), facts)

    def test_what_others_have_on_the_remote_stays(self):
        for facts in ({"remote_extra": 1}, {"remote_extra": -1}, {"targeted_by": [4]}, {"targets_unknown": True}):
            self.assertEqual(self.of(**facts), (False, True), facts)
            self.assertEqual(self.of(True, **facts), (True, True), facts)

    def test_never(self):
        for facts in ({"long_lived": True}, {"elsewhere": True}, {"branch": ""}):
            self.assertEqual(self.of(True, **facts), (False, False), facts)


class Token(unittest.TestCase):
    def of(self, **facts):
        f = row(head="h", tip="t", remote_tip="r", **facts)
        return token(f, *classify(f))

    def test_equal_when_the_evidence_moves_from_git_to_the_pr(self):
        self.assertEqual(self.of(), self.of(merge=("merged", "merged", "merged, PR #3")))

    def test_what_changes_on_its_own_does_not_count(self):
        self.assertEqual(self.of(), self.of(ignored=["node_modules"], closed_sessions=["A"]))

    def test_what_matters_changes_it(self):
        base = self.of(nested=["r"], at_risk=[[".env", 1, 1]], hidden=[["f", 1, 1]])
        for other in (dict(nested=["r", "s"], at_risk=[[".env", 1, 1]], hidden=[["f", 1, 1]]),
                      dict(nested=["r"], at_risk=[[".env", 1, 2]], hidden=[["f", 1, 1]]),
                      dict(nested=["r"], at_risk=[[".env", 1, 1]], hidden=[["f", 2, 1]])):
            self.assertNotEqual(base, self.of(**other))
        self.assertNotEqual(self.of(), self.of(targets_unknown=True))  # the remote branch would stay
        moved = row(head="h", tip="t2", remote_tip="r")
        self.assertNotEqual(self.of(), token(moved, *classify(moved)))


if __name__ == "__main__":
    unittest.main()
