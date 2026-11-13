import importlib.util
from pathlib import Path
import unittest
import os
import tempfile
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location(
    "skip", Path(__file__).resolve().parents[2] / "Scripts/ci_same_tree_skip.py")
skip = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(skip)


class SameTreeTests(unittest.TestCase):
    def decide(self, tree="tree", checks=None, event="push", ref="refs/heads/main", pr_updates=None, total_count=1):
        def api(path):
            if path.endswith("/pulls"):
                pr = {"number": 7, "merged_at": "today", "merge_commit_sha": "sha",
                         "base": {"ref": "main"}, "head": {"sha": "head"}}
                pr.update(pr_updates or {})
                return [pr]
            if "/commits/head/check-runs" in path:
                return {"total_count": total_count, "check_runs": checks if checks is not None else [
                    {"name": "swift-test-macos", "conclusion": "success", "status": "completed",
                     "head_sha": "head", "app": {"slug": "github-actions"}}]}
            return {"tree": {"sha": tree}}
        return skip.decide(event, ref, "owner/repo", "sha", "tree", api)

    def check(self, **updates):
        check = {"name": "swift-test-macos", "conclusion": "success",
                 "status": "completed", "head_sha": "head",
                 "app": {"slug": "github-actions"}}
        check.update(updates)
        return check

    def test_non_success_conclusions(self):
        for conclusion in ("skipped", "neutral", "cancelled"):
            with self.subTest(conclusion=conclusion):
                self.assertFalse(self.decide(checks=[self.check(conclusion=conclusion)])[0])

    def test_incomplete_status(self):
        self.assertFalse(self.decide(checks=[self.check(status="in_progress")])[0])

    def test_wrong_check_head(self):
        self.assertFalse(self.decide(checks=[self.check(head_sha="other")])[0])

    def test_duplicate_failure(self):
        self.assertFalse(self.decide(checks=[self.check(), self.check(conclusion="failure")])[0])

    def test_invalid_pr(self):
        for updates in ({"merged_at": None}, {"merge_commit_sha": "other"},
                        {"base": {"ref": "develop"}}):
            with self.subTest(updates=updates):
                self.assertFalse(self.decide(pr_updates=updates)[0])

    def test_truncated_checks(self):
        self.assertFalse(self.decide(total_count=101)[0])

    def test_wrong_or_missing_app(self):
        for app in (None, {}, {"slug": "other"}):
            with self.subTest(app=app):
                self.assertFalse(self.decide(checks=[self.check(app=app)])[0])

    def test_unexpected_api_error(self):
        def fail(path):
            raise AttributeError("unexpected")
        self.assertFalse(skip.decide("push", "refs/heads/main", "o/r", "s", "t", fail)[0])

    def test_main_unexpected_error_writes_false(self):
        with tempfile.TemporaryDirectory() as directory:
            output, summary = Path(directory) / "output", Path(directory) / "summary"
            with patch.dict(os.environ, {"GITHUB_OUTPUT": str(output),
                                        "GITHUB_STEP_SUMMARY": str(summary)}):
                with patch.object(skip.subprocess, "check_output", side_effect=AttributeError("unexpected")):
                    skip.main()
            self.assertEqual(output.read_text(), "skip-tests=false\n")

    def test_main_emits_validated_evidence(self):
        head, tree = "a" * 40, "b" * 40
        reason = f"Skipped Swift tests: PR #7, head {head}, tree {tree} passed."
        with tempfile.TemporaryDirectory() as directory:
            output, summary = Path(directory) / "output", Path(directory) / "summary"
            with patch.dict(os.environ, {"GITHUB_OUTPUT": str(output),
                                        "GITHUB_STEP_SUMMARY": str(summary),
                                        "GITHUB_REPOSITORY": "o/r", "GITHUB_SHA": "sha"}):
                with patch.object(skip.subprocess, "check_output", return_value=tree):
                    with patch.object(skip, "decide", return_value=(True, reason)):
                        skip.main()
            self.assertEqual(output.read_text(), f"skip-tests=true\nevidence={reason}\n")
            self.assertEqual(summary.read_text(), reason + "\n")

    def test_matching_success(self):
        self.assertTrue(self.decide()[0])

    def test_mismatch(self):
        self.assertFalse(self.decide(tree="other")[0])

    def test_missing_or_failed(self):
        for checks in ([], [self.check(conclusion="failure")]):
            self.assertFalse(self.decide(checks=checks)[0])

    def test_other_events(self):
        self.assertFalse(self.decide(event="pull_request")[0])
        self.assertFalse(self.decide(ref="refs/heads/other")[0])

    def test_malformed_data(self):
        self.assertFalse(skip.decide("push", "refs/heads/main", "o/r", "s", "t",
                                     lambda path: [{}])[0])

    def test_api_error(self):
        def fail(path):
            raise RuntimeError("offline")
        self.assertFalse(skip.decide("push", "refs/heads/main", "o/r", "s", "t", fail)[0])


if __name__ == "__main__":
    unittest.main()
