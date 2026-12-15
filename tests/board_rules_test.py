"""Unit tests of the board's pure rules (wf_board_parse, _scope, _tickets, _model),
with no file, git or shell. Run by tests/test-board.sh; alone:
  python3 -I -B tests/board_rules_test.py
Python 3.9, standard library only.
"""
import importlib.util
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts"))

from wf_board_model import build_model, counts_of, resolve_deps, unblocks  # noqa: E402
from wf_board_parse import parse_backlog, split_deps                       # noqa: E402
from wf_board_scope import board_language, owner_files                     # noqa: E402
from wf_board_tickets import attach_tickets, merge_branch_facts, ticket_finished  # noqa: E402


def rec(repo, exists, ancestor=None, first_parent=None):
    return {"repo": repo, "exists": exists, "ancestor": ancestor, "first_parent": first_parent}


def item(i, col="ready", deps=(), blocks=()):
    return {"id": i, "col": col, "deps": [dict(d) for d in deps], "blocks": list(blocks),
            "needs_user": False, "src": i}


def dep(i, soft=False, settled=False):
    return {"id": i, "soft": soft, "settled": settled}


class BranchFacts(unittest.TestCase):
    def test_merged_through_a_merge(self):
        self.assertEqual(merge_branch_facts([rec("a", True, True, False)])["merged"], True)

    def test_an_ancestor_on_the_base_line_has_nothing_of_its_own(self):
        self.assertEqual(merge_branch_facts([rec("a", True, True, True)])["merged"], False)

    def test_open_in_one_repo_wins_over_merged_in_another(self):
        g = merge_branch_facts([rec("a", True, True, False), rec("b", True, False, False)])
        self.assertEqual((g["merged"], g["repo"]), (False, "b"))

    def test_an_empty_branch_in_one_repo_does_not_hold_back_a_merge_in_another(self):
        g = merge_branch_facts([rec("a", True, True, True), rec("b", True, True, False)])
        self.assertEqual((g["merged"], g["repo"]), (True, "b"))

    def test_unknown_anywhere_is_unknown_unless_open_somewhere(self):
        self.assertIsNone(merge_branch_facts([rec("a", True, True, False), rec("b", True)])["merged"])
        self.assertFalse(merge_branch_facts([rec("a", True), rec("b", True, False, False)])["merged"])

    def test_gone_only_when_every_voter_lacks_it_and_a_non_git_repo_does_not_vote(self):
        g = merge_branch_facts([rec("x", None), rec("a", False)])
        self.assertEqual((g["exists"], g["repo"]), (False, "a"))
        self.assertIsNone(merge_branch_facts([rec("x", None)])["exists"])


class Finished(unittest.TestCase):
    def test_rules(self):
        merged, open_, unknown = ({"exists": True, "merged": m} for m in (True, False, None))
        cases = [
            ({"stage": "test", "branch": "b", "tracker": {"merged": "2026-12-01"}}, open_, (True, False)),
            ({"stage": "retro", "branch": "b"}, open_, (True, False)),
            ({"stage": "implement"}, merged, (False, False)),
            ({"stage": "test", "branch": "b"}, {"exists": False}, (True, False)),
            ({"stage": "test", "branch": "b"}, unknown, (False, True)),
            ({"stage": "quick", "branch": "b"}, open_, (False, False)),
            ({"stage": "mr-review", "branch": "b"}, merged, (True, False)),
            ({"stage": "test", "branch": "b", "tracker": "odd"}, open_, (False, False)),
        ]
        for state, git, want in cases:
            self.assertEqual(ticket_finished(state, git), want, state)


class Tickets(unittest.TestCase):
    def t(self, i, repo, stage):
        return {"id": i, "repo": repo, "state": {"stage": stage}, "src": "%s/%s" % (repo, i), "git": {}}

    def test_a_second_ticket_with_the_same_id_is_a_duplicate_card(self):
        first, warnings = {}, []
        cards = attach_tickets([self.t("T-1", "a", "retro"), self.t("T-1", "b", "implement")], first, warnings)
        self.assertEqual([(c["repos"], c["col"], c["dup"]) for c in cards],
                         [(["a"], "done", True), (["b"], "doing", True)])
        self.assertEqual([w["sources"] for w in warnings if w["kind"] == "duplicate"], [["a/T-1", "b/T-1"]])

    def test_a_ticket_attaches_to_its_item_once(self):
        host = item("T-2")
        first, warnings = {"T-2": host}, []
        cards = attach_tickets([self.t("T-2", "a", "test"), self.t("T-2", "b", "test")], first, warnings)
        self.assertEqual((host["ticket"]["stage"], len(cards), host["dup"]), ("test", 1, True))


class Graph(unittest.TestCase):
    def test_hard_wins_over_soft_and_reverse_edges_are_added(self):
        a = item("A-1", deps=[dep("B-1", soft=True)])
        b = item("B-1", blocks=[{"id": "A-1", "soft": False}])
        first, warnings = {"A-1": a, "B-1": b}, []
        resolve_deps([a, b], first, warnings)
        self.assertEqual(a["deps"], [{"id": "B-1", "soft": False, "settled": False}])

    def test_a_done_item_unblocks_nothing(self):
        a, b = item("A-1", deps=[dep("B-1")]), item("B-1", col="done")
        unblocks([a, b], {"A-1": a, "B-1": b}, {"A-1"})
        self.assertEqual(b["unblocks"], [])

    def test_counts_leave_done_out_of_needs_user(self):
        a, b = item("A-1"), item("B-1", col="done")
        a["needs_user"] = b["needs_user"] = True
        self.assertEqual(counts_of([a, b])["needs_user"], 1)


class Scope(unittest.TestCase):
    def test_key_file_belongs_to_its_key_whoever_lists_it_and_config_wins(self):
        root = "/w"
        repos = [{"real": "/w", "key": "workspace"}, {"real": "/w/repos/api", "key": "api"}]
        files = [{"real": "/w/docs/backlog/api.md", "source": "convention", "found_in": "/w", "lane": ""},
                 {"real": "/w/docs/backlog/api.md", "source": "config", "found_in": "/w", "lane": "platform"}]
        out = owner_files(files, repos, root)
        self.assertEqual([(f["owner"], f["lane"]) for f in out], [("api", "platform")])

    def test_a_regional_tag_counts_as_its_language(self):
        self.assertEqual(board_language("es-AR", []), "es")
        self.assertEqual(board_language("", ["ES_ar", "es", "en"]), "es")
        self.assertEqual(board_language(None, [None, ""]), "en")


class Parse(unittest.TestCase):
    def test_done_rows_after_an_entry_under_done_are_rows(self):
        p = parse_backlog("## Done\n\n### A-1 — Moved here\n\n**Status:** done\n\n"
                          "| Item | Closed | Commit |\n|---|---|---|\n| B-1 — Row | 2026-11-01 | `a` |\n")
        self.assertEqual(([e["id"] for e in p["entries"]], [r["id"] for r in p["done_rows"]]), (["A-1"], ["B-1"]))

    def test_a_table_inside_an_open_entry_stays_its_text(self):
        p = parse_backlog("## Open\n\n### A-1 — x\n\n**Status:** ready\n\n| B-1 — no | 2026-01-01 |\n|---|---|\n")
        self.assertEqual(p["done_rows"], [])

    def test_done_section_names(self):
        for name in ("Done", "Cerrados", "Hecho", "Terminadas"):
            p = parse_backlog("## %s\n\n- [ ] **A-1** x.\n" % name)
            self.assertEqual(p["entries"][0]["check"], "done", name)

    def test_nothing_words(self):
        self.assertEqual(split_deps("nada"), ([], []))
        m = build_model({}, [{"path": "b.md", "owner": "r", "lane": "", "parsed": parse_backlog(
            "## Open\n\n### A-1 — x\n\n**Status:** ready · **Horizon:** now · **Needs you:** ninguno\n")}], [])
        self.assertFalse(m["items"][0]["needs_user"])

    def test_closed_is_a_field_not_an_extra(self):
        m = build_model({}, [{"path": "b.md", "owner": "r", "lane": "", "parsed": parse_backlog(
            "## Open\n\n### A-1 — x\n\n**Status:** done · **Closed:** 2026-12-01 · **Owner:** me\n")}], [])
        self.assertEqual((m["items"][0]["closed"], m["items"][0]["extra"]), ("2026-12-01", {"owner": "me"}))


def edge():
    """wf-board.py, whose name is not importable."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts", "wf-board.py")
    spec = importlib.util.spec_from_file_location("wf_board_edge", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class Render(unittest.TestCase):
    def test_data_cannot_leave_its_element_and_reads_back(self):
        model = {"t": "</script><!-- & \u2028\u2029 é"}
        out = edge().to_script_json(model)
        for bad in ("<", ">", "&", "\u2028", "\u2029"):
            self.assertNotIn(bad, out)
        self.assertEqual(json.loads(out), model)

    def test_exactly_one_slot(self):
        e = edge()
        self.assertEqual(e.render("a__WF_BOARD_DATA__b", {}), "a{}b")
        self.assertIsNone(e.render("a", {}))
        self.assertIsNone(e.render("__WF_BOARD_DATA____WF_BOARD_DATA__", {}))
        self.assertIsNone(e.render(None, {}))


if __name__ == "__main__":
    unittest.main(verbosity=1)
