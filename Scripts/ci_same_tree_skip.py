"""Reuse successful PR tests only for an identical merged main tree."""
import json
import os
from pathlib import Path
import re
import subprocess


def decide(event, ref, repository, sha, tree, api):
    if event != "push" or ref != "refs/heads/main":
        return False, "Full tests: not a main push."
    try:
        prs = api(f"repos/{repository}/commits/{sha}/pulls")
        for pr in prs:
            if (not pr.get("merged_at") or pr.get("merge_commit_sha") != sha
                    or pr["base"]["ref"] != "main"):
                continue
            head = pr["head"]["sha"]
            commit = api(f"repos/{repository}/git/commits/{head}")
            if commit["tree"]["sha"] != tree:
                continue
            checks = api(f"repos/{repository}/commits/{head}/check-runs?per_page=100")
            if checks.get("total_count", len(checks["check_runs"])) > 100:
                continue
            matches = [c for c in checks["check_runs"] if c["name"] == "swift-test-macos"]
            if matches and all(c.get("conclusion") == "success"
                               and c.get("status") == "completed"
                               and c.get("head_sha") == head
                               and (c.get("app") or {}).get("slug") == "github-actions"
                               for c in matches):
                return True, f"Skipped Swift tests: PR #{int(pr['number'])}, head {head}, tree {tree} passed."
    except Exception:
        return False, "Full tests: PR evidence unavailable."
    return False, "Full tests: no matching merged PR with successful Swift tests."


def api(path):
    return json.loads(subprocess.check_output(
        ["gh", "api", path], text=True, stderr=subprocess.DEVNULL, timeout=30))


def main():
    result, reason = False, "Full tests: local tree unavailable."
    try:
        tree = subprocess.check_output(["git", "rev-parse", "HEAD^{tree}"], text=True).strip()
        result, reason = decide(os.getenv("GITHUB_EVENT_NAME"), os.getenv("GITHUB_REF"),
                                os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_SHA"], tree, api)
        # Only fixed-format evidence is allowed into workflow output and Markdown.
        if result and not re.fullmatch(
                r"Skipped Swift tests: PR #\d+, head [0-9a-f]{40}, tree [0-9a-f]{40} passed\.", reason):
            result, reason = False, "Full tests: invalid PR evidence."
    except Exception:
        result, reason = False, "Full tests: unexpected evidence error."
    with Path(os.environ["GITHUB_OUTPUT"]).open("a") as output:
        output.write(f"skip-tests={str(result).lower()}\n")
        if result:
            output.write(f"evidence={reason}\n")
    with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a") as summary:
        summary.write(reason + "\n")
    print(reason)


if __name__ == "__main__":
    main()
