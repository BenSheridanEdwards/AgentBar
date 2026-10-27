#!/usr/bin/env python3
"""Select an installed Xcode for this job without changing xcode-select."""

import os
from pathlib import Path
import re
import subprocess


def select_xcode(applications=Path("/Applications")):
    preferred = list(applications.glob("Xcode_27*.app"))
    candidates = preferred or list(applications.glob("Xcode*.app"))
    available = []
    for app in candidates:
        developer = app / "Contents/Developer"
        if not developer.is_dir():
            continue
        environment = dict(os.environ, DEVELOPER_DIR=str(developer))
        version = subprocess.check_output(
            ["/usr/bin/xcodebuild", "-version"], env=environment, text=True,
        ).strip()
        match = re.search(r"^Xcode (\d+(?:\.\d+)*)", version)
        if not match:
            raise ValueError(f"Unrecognized Xcode version for {app}")
        numbers = tuple(map(int, match[1].split(".")))
        available.append((numbers, str(developer), version))
    if not available:
        raise ValueError("No installed Xcode found")
    numbers, developer, version = max(available)
    if numbers[0] < 26:
        raise ValueError("Self-hosted CI requires Xcode 26 or newer")
    return developer, version


def main():
    developer, version = select_xcode()
    with open(os.environ["GITHUB_ENV"], "a", encoding="utf-8") as output:
        output.write(f"DEVELOPER_DIR={developer}\n")
    print(version)


if __name__ == "__main__":
    main()
