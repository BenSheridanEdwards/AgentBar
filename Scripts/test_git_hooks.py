#!/usr/bin/env python3
"""Regressions for Scripts/git_hooks.py: affected suites, staged-file scoping and budgets."""

import importlib.util
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("git_hooks", ROOT / "Scripts" / "git_hooks.py")
git_hooks = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(git_hooks)

TESTS = [
    "Tests/CodexBarTests/UsageStoreTests.swift",
    "Tests/CodexBarTests/MenuTests.swift",
    "Tests/AgentBarKitTests/AccountPoolTests.swift",
]


class AffectedSuitesTests(unittest.TestCase):
    def test_a_changed_source_selects_its_namesake_suite(self):
        changed = ["Sources/CodexBar/UsageStore.swift"]
        self.assertEqual(git_hooks.affected_suites(changed, TESTS), ["UsageStoreTests"])

    def test_a_changed_test_file_selects_itself(self):
        changed = ["Tests/CodexBarTests/MenuTests.swift"]
        self.assertEqual(git_hooks.affected_suites(changed, TESTS), ["MenuTests"])

    def test_sources_without_a_suite_and_non_swift_files_select_nothing(self):
        changed = ["Sources/CodexBar/NoSuite.swift", "README.md", "Scripts/lint.sh"]
        self.assertEqual(git_hooks.affected_suites(changed, TESTS), [])

    def test_suites_are_unique_and_sorted(self):
        changed = ["Sources/AgentBarKit/AccountPool.swift", "Tests/AgentBarKitTests/AccountPoolTests.swift",
                   "Sources/CodexBar/Menu.swift"]
        self.assertEqual(git_hooks.affected_suites(changed, TESTS), ["AccountPoolTests", "MenuTests"])

    def test_the_filter_matches_whole_suite_names_only(self):
        self.assertEqual(git_hooks.suite_filter(["MenuTests", "UsageStoreTests"]),
                         r"(^|\.)(MenuTests|UsageStoreTests)(\.|/|$)")


class ScopeTests(unittest.TestCase):
    def test_swift_files_are_limited_to_the_formatted_folders(self):
        changed = ["Sources/A.swift", "Tests/BTests.swift", "Scripts/x.swift", "Package.swift", "docs/a.md"]
        self.assertEqual(git_hooks.swift_files(changed), ["Sources/A.swift", "Tests/BTests.swift"])

    def test_too_many_affected_suites_defers_to_ci(self):
        many = [f"S{index}Tests" for index in range(git_hooks.MAX_SUITES + 1)]
        self.assertIsNone(git_hooks.suite_filter_or_none(many))
        self.assertIsNotNone(git_hooks.suite_filter_or_none(many[:1]))
        self.assertIsNone(git_hooks.suite_filter_or_none([]))


class BudgetTests(unittest.TestCase):
    def test_every_check_has_a_positive_budget(self):
        for hook, checks in git_hooks.CHECKS.items():
            for name, budget in checks.items():
                self.assertGreater(budget, 0, f"{hook}:{name}")

    def test_an_overrun_warns_without_failing(self):
        self.assertIn("over its 10s budget", git_hooks.budget_warning("swiftformat", 12.5, 10))
        self.assertEqual(git_hooks.budget_warning("swiftformat", 3.0, 10), "")


if __name__ == "__main__":
    unittest.main()
