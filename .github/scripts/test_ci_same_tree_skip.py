import importlib.util
from pathlib import Path
import unittest

SPEC = importlib.util.spec_from_file_location(
    "skip", Path(__file__).resolve().parents[2] / "Scripts/ci_same_tree_skip.py")
skip = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(skip)


class SameTreeTests(unittest.TestCase):
    def decide(self, tree="tree", checks=None, event="push", ref="refs/heads/main"):
        def api(path):
            if path.endswith("/pulls"):
                return [{"number": 7, "merged_at": "today", "merge_commit_sha": "sha",
                         "base": {"ref": "main"}, "head": {"sha": "head"}}]
            if "/commits/head/check-runs" in path:
                return {"check_runs": checks if checks is not None else [
                    {"name": "swift-test-macos", "conclusion": "success", "status": "completed",
                     "head_sha": "head"}]}
            return {"tree": {"sha": tree}}
        return skip.decide(event, ref, "owner/repo", "sha", "tree", api)

    def test_matching_success(self):
        self.assertTrue(self.decide()[0])

    def test_mismatch(self):
        self.assertFalse(self.decide(tree="other")[0])

    def test_missing_or_failed(self):
        for checks in ([], [{"name": "swift-test-macos", "conclusion": "failure"}]):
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
