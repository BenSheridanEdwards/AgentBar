#!/usr/bin/env python3
import contextlib
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from dock_visibility_watch import check, is_descendant, offenders, parse_applications, parse_parents, watch

# Captured lsappinfo entry layout, with synthetic process IDs and paths.
SAMPLE = ''' 1) "test host" ASN:0x0-0x2002:
    executable path="/build/test host"
    pid = 101 type="Foreground" flavor=3
 2) "helper" ASN:0x0-0x7007:
    executable path="/build/helper"
    pid = 102 !signalled type="UIElement" flavor=3
 3) "daemon" ASN:0x0-0x9009:
    executable path="/build/daemon"
    pid = 103 type="BackgroundOnly" flavor=3
 4) "child" ASN:0x0-0xa00a:
    executable path="/build/child"
    pid = 104 type="Foreground" flavor=3
'''


class DockVisibilityTests(unittest.TestCase):
    def test_parse_captured_layout(self):
        entries = parse_applications(SAMPLE)
        self.assertEqual([entry['type'] for entry in entries],
                         ['Foreground', 'UIElement', 'BackgroundOnly', 'Foreground'])
        self.assertEqual(entries[0], dict(pid=101, type='Foreground', executable='/build/test host'))
        self.assertEqual(parse_applications(''), [])
        unknown = parse_applications(' 1) "unknown"\n    pid = 105 type="Foreground"')
        self.assertEqual(unknown, [dict(pid=105, type='Foreground', executable='?')])
        self.assertEqual(offenders(unknown, 100, {105: 100}, set()), unknown)

    def test_descendants_include_child_helpers_and_exclude_existing_foreground(self):
        parents = parse_parents(' 100 1\n 101 100\n102 100\n103 100\n104 101\n200 1\n')
        self.assertTrue(is_descendant(104, 100, parents))
        self.assertFalse(is_descendant(100, 100, parents))
        self.assertFalse(is_descendant(200, 100, parents))
        self.assertFalse(is_descendant(3, 100, {3: 4, 4: 3}))
        entries = parse_applications(SAMPLE) + [dict(pid=200, type='Foreground', executable='/other/app')]
        self.assertEqual([entry['pid'] for entry in offenders(entries, 100, parents, set())], [101, 104])
        self.assertEqual([entry['pid'] for entry in offenders(entries, 100, parents, {101})], [104])

    def test_repo_paths_include_reparented_apps_and_build_helpers(self):
        entries = [dict(pid=pid, type='Foreground', executable=path) for pid, path in enumerate(
            ['/repo/app', '/repo/.build/helper', '/repo-other/app', '?'], start=101)]
        self.assertEqual(offenders(entries, 100, {}, set(), Path('/repo')), entries[:2])
        self.assertEqual(offenders(entries, 100, {}, {101, 102}, Path('/repo')), [])

    def test_transient_poll_failures_do_not_stop_monitoring(self):
        snapshots = ['', subprocess.CalledProcessError(1, 'lsappinfo'), SAMPLE,
                     subprocess.TimeoutExpired('ps', 10), SAMPLE, '101 100\n104 101', '', '']
        with tempfile.TemporaryDirectory() as directory, patch('dock_visibility_watch.signal.signal'), \
                patch('dock_visibility_watch.time.sleep'), \
                patch('dock_visibility_watch.os.kill', side_effect=[None, None, None, ProcessLookupError]), \
                patch('dock_visibility_watch.subprocess.check_output', side_effect=snapshots) as snapshot:
            path = Path(directory) / 'watch.jsonl'
            self.assertEqual(watch(100, path, 'lsappinfo'), 0)
            self.assertEqual([json.loads(line)['pid'] for line in path.read_text().splitlines()], [101, 104])
            self.assertEqual([call.args[0][0] for call in snapshot.call_args_list],
                             ['lsappinfo', 'lsappinfo', 'lsappinfo', 'ps', 'lsappinfo', 'ps', 'lsappinfo', 'ps'])

    def test_three_consecutive_failures_and_reset_after_success(self):
        error = subprocess.CalledProcessError(1, 'lsappinfo')
        for snapshots, expected in [(['', error, error, error], 1),
                                    (['', error, error, '', '', error, error, '', ''], 0)]:
            with self.subTest(expected=expected), tempfile.TemporaryDirectory() as directory, \
                    patch('dock_visibility_watch.signal.signal'), patch('dock_visibility_watch.time.sleep'), \
                    patch('dock_visibility_watch.os.kill', side_effect=[None] * 5 + [ProcessLookupError]), \
                    patch('dock_visibility_watch.subprocess.check_output', side_effect=snapshots), \
                    contextlib.redirect_stderr(io.StringIO()) as errors:
                self.assertEqual(watch(100, Path(directory) / 'watch.jsonl', 'lsappinfo'), expected)
                self.assertEqual('monitoring lost' in errors.getvalue(), bool(expected))

    def test_stop_polls_once_more_for_late_foreground_processes(self):
        with tempfile.TemporaryDirectory() as directory, patch('dock_visibility_watch.signal.signal') as install, \
                patch('dock_visibility_watch.os.kill'), \
                patch('dock_visibility_watch.time.sleep', side_effect=lambda _: install.call_args_list[0].args[1](15, None)), \
                patch('dock_visibility_watch.subprocess.check_output',
                      side_effect=['', '', '', SAMPLE, '101 100\n104 101']) as snapshot:
            path = Path(directory) / 'watch.jsonl'
            self.assertEqual(watch(100, path, 'lsappinfo'), 0)
            self.assertEqual([json.loads(line)['pid'] for line in path.read_text().splitlines()], [101, 104])
            self.assertEqual(snapshot.call_count, 5)

    def test_check_fails_only_for_recorded_offenders(self):
        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(io.StringIO()) as output:
            path = Path(directory) / 'watch.jsonl'
            with contextlib.redirect_stderr(io.StringIO()) as errors:
                self.assertEqual(check(path), 1)
            self.assertIn('Dock visibility results missing:', errors.getvalue())
            path.write_text('')
            self.assertEqual(check(path), 0)
            path.write_text(json.dumps(dict(pid=104, executable='/build/child', first_seen='2026-10-27T12:00Z')) + '\n')
            self.assertEqual(check(path), 1)
            self.assertIn('pid=104 /build/child first seen 2026-10-27T12:00Z', output.getvalue())


if __name__ == '__main__':
    unittest.main()
