#!/usr/bin/env python3
"""Agent Bar's git hooks, in the AgenticRepoTemplate shape, with a time budget per check.

  pre-commit: SwiftFormat and SwiftLint on the staged Swift files, gitleaks on the staged diff.
  pre-push:   the macOS lint lane (Scripts/lint.sh lint-macos), then only the test suites the
              pushed commits touch. The full suite stays in CI.

A check over its budget prints a warning and never fails. Install: Scripts/install_git_hooks.sh.
"""

import pathlib
import re
import shutil
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
LINT_TOOLS = ROOT / ".build" / "lint-tools" / "bin"
MAX_SUITES = 40
CHECKS = {
    "pre-commit": {"swiftformat": 10, "swiftlint": 20, "gitleaks": 10},
    "pre-push": {"lint-macos": 120, "affected-tests": 600},
}


def swift_files(paths):
    return [path for path in paths if path.endswith(".swift") and path.startswith(("Sources/", "Tests/"))]


def affected_suites(changed, test_files):
    """Suite names for changed Swift files: a test file is its own suite, Foo.swift selects FooTests."""
    known = {pathlib.PurePath(path).stem for path in test_files}
    wanted = set()
    for path in swift_files(changed):
        stem = pathlib.PurePath(path).stem
        suite = stem if path.startswith("Tests/") else f"{stem}Tests"
        if suite in known:
            wanted.add(suite)
    return sorted(wanted)


def suite_filter(suites):
    return r"(^|\.)(" + "|".join(re.escape(suite) for suite in suites) + r")(\.|/|$)"


def suite_filter_or_none(suites):
    if not suites or len(suites) > MAX_SUITES:
        return None
    return suite_filter(suites)


def budget_warning(name, elapsed, budget):
    if elapsed <= budget:
        return ""
    return f"warning: {name} took {elapsed:.1f}s, over its {budget}s budget in Scripts/git_hooks.py"


def git_lines(*argv):
    result = subprocess.run(["git", *argv], cwd=ROOT, capture_output=True, text=True, check=True)
    return [line for line in result.stdout.splitlines() if line]


def tool(name):
    pinned = LINT_TOOLS / name
    return str(pinned) if pinned.exists() else shutil.which(name)


def run_check(hook, name, argv):
    print(f"› {name}", flush=True)
    started = time.monotonic()
    code = subprocess.run(argv, cwd=ROOT).returncode
    warning = budget_warning(name, time.monotonic() - started, CHECKS[hook][name])
    if warning:
        print(warning, file=sys.stderr)
    return code


def pre_commit():
    staged = swift_files(git_lines("diff", "--cached", "--name-only", "--diff-filter=ACMR"))
    status = 0
    if staged:
        for name, argv in (("swiftformat", ["--lint", *staged]), ("swiftlint", ["lint", "--strict", "--quiet", *staged])):
            binary = tool(name)
            if binary is None:
                print(f"  ⚠ {name} not installed; skipped (pre-push and CI run the pinned one).")
                continue
            status |= run_check("pre-commit", name, [binary, *argv])
    if shutil.which("gitleaks"):
        status |= run_check("pre-commit", "gitleaks", ["gitleaks", "protect", "--staged", "--redact", "--no-banner"])
    else:
        print("  ⚠ gitleaks not installed; skipped the staged-diff secret scan.")
    return 1 if status else 0


def pre_push():
    if run_check("pre-push", "lint-macos", ["bash", "Scripts/lint.sh", "lint-macos"]) != 0:
        return 1
    base = git_lines("merge-base", "origin/main", "HEAD")[0]
    changed = git_lines("diff", "--name-only", "--diff-filter=ACMR", f"{base}..HEAD")
    suites = affected_suites(changed, git_lines("ls-files", "Tests/*Tests.swift"))
    pattern = suite_filter_or_none(suites)
    if pattern is None:
        reason = "no suite matches the changed files" if not suites else f"{len(suites)} suites, over {MAX_SUITES}"
        print(f"› affected-tests: skipped ({reason}); CI runs the full suite.")
        return 0
    print(f"  suites: {', '.join(suites)}")
    return run_check("pre-push", "affected-tests", ["bash", "Scripts/test_fast.sh", "--filter", pattern])


def main(argv):
    hooks = {"pre-commit": pre_commit, "pre-push": pre_push}
    if len(argv) != 2 or argv[1] not in hooks:
        print(f"usage: {argv[0]} pre-commit|pre-push", file=sys.stderr)
        return 2
    return hooks[argv[1]]()


if __name__ == "__main__":
    sys.exit(main(sys.argv))
