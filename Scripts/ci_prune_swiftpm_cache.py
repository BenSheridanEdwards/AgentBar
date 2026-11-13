#!/usr/bin/env python3
"""Keep one completed compiled-input cache per active macOS lane on main; drop retired lanes."""

import argparse
from datetime import datetime, timedelta, timezone
import json
import re
import subprocess

# Must match ci_swiftpm_cache.LANES; retired lanes are never restored again, so none of their snapshots are kept.
ACTIVE_LANES = ("xcode27-arm64",)
RETIRED_LANES = ("macos26-arm64", "macos15-arm64")
KEY = re.compile(
    r"swiftpm-compiled-v1-(" + "|".join(map(re.escape, ACTIVE_LANES + RETIRED_LANES)) + r")-[a-f0-9]{64}-[a-f0-9]{40}"
)


PR_KEY = re.compile(r"swiftpm-pr-([1-9][0-9]*)-" + KEY.pattern)


def obsolete_caches(entries, open_prs=(), now=None, pr=None, keep_key=None):
    now = now or datetime.now(timezone.utc)
    kept_created = None
    if pr is not None:
        for entry in entries:
            if (isinstance(entry, dict) and entry.get("key") == keep_key
                    and entry.get("ref") == f"refs/pull/{pr}/merge"
                    and PR_KEY.fullmatch(str(keep_key))):
                try:
                    kept_created = datetime.fromisoformat(entry["created_at"].replace("Z", "+00:00"))
                    if kept_created.tzinfo is None:
                        kept_created = None
                except (KeyError, ValueError, TypeError, AttributeError):
                    pass
        if kept_created is None:
            return []
    pr_values = {}
    pr_obsolete = []
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        match = PR_KEY.fullmatch(str(entry.get("key", "")))
        if not match or type(entry.get("id")) is not int or entry["id"] <= 0:
            continue
        number = int(match[1])
        if entry.get("ref") != f"refs/pull/{number}/merge":
            continue
        try:
            created = datetime.fromisoformat(entry["created_at"].replace("Z", "+00:00"))
            if created.tzinfo is None:
                continue
        except (KeyError, ValueError, TypeError, AttributeError):
            continue
        if pr is not None:
            if number == pr and entry["key"] != keep_key and created < kept_created:
                pr_obsolete.append(entry["id"])
            continue
        if number not in open_prs or created < now - timedelta(days=3):
            pr_obsolete.append(entry["id"])
        else:
            pr_values.setdefault(number, []).append((created, entry["id"]))
    newest = []
    for values in pr_values.values():
        newest.append(max(values))
        pr_obsolete.extend(identifier for _, identifier in sorted(values, reverse=True)[1:])
    pr_obsolete.extend(identifier for _, identifier in sorted(newest, reverse=True)[3:])
    if pr is not None:
        return sorted(pr_obsolete)
    lanes = {}
    for entry in entries:
        if not isinstance(entry, dict) or entry.get("ref") != "refs/heads/main":
            continue
        match = KEY.fullmatch(str(entry.get("key", "")))
        if match is None or type(entry.get("id")) is not int or entry["id"] <= 0:
            continue
        try:
            created = datetime.fromisoformat(entry["created_at"].replace("Z", "+00:00"))
            if created.tzinfo is None:
                continue
        except (KeyError, ValueError, TypeError, AttributeError):
            continue
        lanes.setdefault(match[1], []).append((created, entry["id"]))
    # Only the new, fully specified namespace is eligible; legacy and PR caches
    # cannot be selected even if their names partially resemble a compiled key.
    obsolete = []
    for lane, values in lanes.items():
        keep = 0 if lane in RETIRED_LANES else 1
        obsolete.extend(identifier for _, identifier in sorted(values, reverse=True)[keep:])
    return sorted(obsolete + pr_obsolete)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--pr", type=int)
    parser.add_argument("--keep-key")
    args = parser.parse_args()
    if args.pr is not None and (args.pr <= 0 or not args.keep_key):
        parser.error("--pr requires a positive number and --keep-key")
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", args.repository):
        parser.error("invalid GitHub repository")
    endpoint = f"repos/{args.repository}/actions/caches"
    pages = json.loads(subprocess.check_output(
        ["gh", "api", "--paginate", "--slurp", f"{endpoint}?per_page=100"], text=True
    ))
    entries = [entry for page in pages for entry in page["actions_caches"]]
    pull_pages = [] if args.pr is not None else json.loads(subprocess.check_output(
        ["gh", "api", "--paginate", "--slurp", f"repos/{args.repository}/pulls?state=open&per_page=100"],
        text=True,
    ))
    identifiers = obsolete_caches(entries, {pr["number"] for page in pull_pages for pr in page},
                                  pr=args.pr, keep_key=args.keep_key)
    for identifier in identifiers:
        subprocess.run(["gh", "api", "--method", "DELETE", f"{endpoint}/{identifier}"], check=True)
    print(json.dumps({"deleted": len(identifiers)}))


if __name__ == "__main__":
    main()
