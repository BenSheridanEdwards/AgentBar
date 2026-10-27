#!/usr/bin/env python3
"""Fail CI when a test descendant or repo executable becomes a Foreground application."""

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import time


def parse_applications(output):
    entries = []
    for block in re.split(r'^\s*\d+\) ', output, flags=re.MULTILINE)[1:]:
        pid = re.search(r'\bpid\s*=\s*(\d+)', block)
        kind = re.search(r'\btype="([^"]+)"', block)
        executable = re.search(r'executable path="([^"]*)"', block)
        if pid and kind:
            entries.append(dict(pid=int(pid[1]), type=kind[1], executable=executable[1] if executable else '?'))
    return entries


def parse_parents(output):
    return {int(pid): int(ppid) for pid, ppid in (line.split() for line in output.splitlines() if line.strip())}


def is_descendant(pid, root, parents):
    visited = {root}
    while pid in parents and pid not in visited:
        visited.add(pid)
        pid = parents[pid]
        if pid == root:
            return True
    return False


# The default repo is fixed at import time to the repository containing this script.
def offenders(entries, root, parents, baseline, repo=Path(__file__).resolve().parent.parent):
    # Polling can miss brief Foreground states and outside-repo/unknown-path orphans or
    # open/NSWorkspace launches; TransformProcessType/LaunchServices SPI bypass the swizzle.
    return [entry for entry in entries if entry['type'] == 'Foreground'
            and entry['pid'] not in baseline and (is_descendant(entry['pid'], root, parents)
                                                 or (Path(entry['executable']).is_absolute()
                                                     and Path(entry['executable']).resolve().is_relative_to(repo)))]


def check(path):
    if not Path(path).is_file():
        print(f'Dock visibility results missing: {path}', file=sys.stderr)
        return 1
    records = [json.loads(line) for line in Path(path).read_text().splitlines() if line.strip()]
    for entry in records:
        print(f"Dock-visible test process: pid={entry['pid']} {entry['executable']} first seen {entry['first_seen']}")
    return int(bool(records))


def watch(root, output, lsappinfo):
    stopped = False

    def stop(_signal, _frame):
        nonlocal stopped
        stopped = True

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    def applications():
        return parse_applications(subprocess.check_output([lsappinfo, 'list'], text=True, timeout=10))

    try:
        baseline = {entry['pid'] for entry in applications() if entry['type'] == 'Foreground'}
    except (subprocess.SubprocessError, OSError) as error:
        if os.environ.get('CI') == 'true':
            print('::warning::Dock visibility monitoring disabled: LaunchServices baseline unavailable.', flush=True)
        print(f'Dock visibility watcher skipped: LaunchServices baseline unavailable: {error}', file=sys.stderr)
        Path(output).write_text('')
        return 0
    seen = set()
    failures = 0
    # Creating the output signals that the baseline is captured; the harness waits for it.
    with open(output, 'w', encoding='utf-8') as stream:
        def poll():
            nonlocal failures
            try:
                entries = applications()
                parents = parse_parents(subprocess.check_output(['ps', '-axo', 'pid=,ppid='], text=True, timeout=10))
                failures = 0
            except (subprocess.SubprocessError, OSError) as error:
                failures += 1
                if failures >= 3:
                    print(f'Dock visibility monitoring lost after {failures} failed polls: {error}', file=sys.stderr)
                    return False
                return True
            for entry in offenders(entries, root, parents, baseline):
                if entry['pid'] not in seen:
                    seen.add(entry['pid'])
                    entry['first_seen'] = datetime.now(timezone.utc).isoformat()
                    stream.write(json.dumps(entry) + '\n')
                    stream.flush()
            return True

        while not stopped:
            try:
                os.kill(root, 0)
            except ProcessLookupError:
                break
            if not poll():
                return 1
            time.sleep(0.5)
        if not poll():
            return 1
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root-pid', type=int)
    parser.add_argument('--out')
    parser.add_argument('--check')
    args = parser.parse_args()
    if args.check:
        return check(args.check)
    if args.root_pid is None or not args.out:
        parser.error('--root-pid and --out are required when watching')
    lsappinfo = shutil.which('lsappinfo')
    if not lsappinfo:
        print('Dock visibility watcher skipped: lsappinfo is unavailable.')
        Path(args.out).write_text('')
        return 0
    return watch(args.root_pid, args.out, lsappinfo)


if __name__ == '__main__':
    raise SystemExit(main())
