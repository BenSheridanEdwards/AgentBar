"""Offline checks for the Studio runner contract and Xcode selection."""

import importlib.util
import os
from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('ci_select_xcode', ROOT / 'Scripts/ci_select_xcode.py')
xcode = importlib.util.module_from_spec(spec)
spec.loader.exec_module(xcode)
GUARD = "github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository"


class StudioWorkflowTests(unittest.TestCase):
    def job(self, workflow, name):
        source = (ROOT / '.github/workflows' / workflow).read_text()
        match = re.search(rf'(?ms)^  {name}:\n(.*?)(?=^  [\w-]+:|\Z)', source)
        self.assertIsNotNone(match, name)
        return match[1]

    def test_every_studio_job_has_a_job_level_same_repository_guard(self):
        for workflow, jobs in {
            'ci.yml': ['changes', 'lint', 'swift-test-macos', 'prune-swiftpm-caches', 'lint-build-test'],
            'release-policy.yml': ['policy'],
            'upstream-monitor.yml': ['check-upstreams'],
        }.items():
            for name in jobs:
                with self.subTest(workflow=workflow, job=name):
                    job = self.job(workflow, name)
                    self.assertIn('    runs-on: [self-hosted, macOS, ARM64, agentbar]\n', job)
                    condition = re.search(r'(?m)^    if: (.*)$', job)
                    self.assertIsNotNone(condition)
                    self.assertIn(GUARD, condition[1])

    def test_linux_jobs_require_explicit_hosted_opt_in(self):
        for workflow, name, path_gate in [
            ('ci.yml', 'build-linux-cli', 'linux-cli-build'),
            ('ci.yml', 'build-linux-musl-cli', 'linux-musl-build'),
            ('omarchy.yml', 'test', None),
        ]:
            with self.subTest(job=name):
                job = self.job(workflow, name)
                condition = re.search(r'(?m)^    if: (.*)$', job)[1]
                self.assertIn("vars.AGENTBAR_HOSTED_LINUX_CI == 'true'", condition)
                if path_gate:
                    self.assertIn(f"needs.changes.outputs.{path_gate} == 'true'", condition)
                self.assertIn('ubuntu-24.04', job)

    def test_lint_preserves_portable_checks_on_macos(self):
        job = self.job('ci.yml', 'lint')
        self.assertIn('./Scripts/install_lint_tools.sh all', job)
        self.assertIn('run: ./Scripts/lint.sh lint\n', job)

    def test_xcode_and_tests_do_not_require_sudo_or_launch_the_app(self):
        job = self.job('ci.yml', 'swift-test-macos')
        self.assertIn('run: python3 Scripts/ci_select_xcode.py', job)
        self.assertNotIn('sudo xcode-select', job)
        self.assertNotIn('compile_and_run.sh', job)
        self.assertNotIn('package_app.sh', job)
        for variable in ['SWIFT_TESTING', 'CODEXBAR_SUPPRESS_TEST_KEYCHAIN_ACCESS',
                         'CODEXBAR_TEST_CODEX_FILE_ISOLATION', 'CODEXBAR_TEST_SESSION_FILE_ISOLATION']:
            self.assertIn(f"      {variable}: '1'", job)
        self.assertLess(job.index('rm -f -- "$RUNNER_TEMP/codexbar-tests-started"'),
                        job.index('name: Swift Test'))

    def test_persistent_builds_are_preserved_and_verified_without_cache_overlay(self):
        job = self.job('ci.yml', 'swift-test-macos')
        self.assertIn('          clean: false', job)
        self.assertIn('git -C "$GITHUB_WORKSPACE" clean -ffdx -e .build/ -- .', job)
        self.assertIn("if: ${{ hashFiles('.build/ci-inputs.json') == '' }}", job)
        self.assertIn("!steps.compiled-cache.outputs.cache-matched-key && hashFiles('.build/ci-inputs.json') == ''", job)
        self.assertNotIn('rm -f .build/ci-inputs.json', job)
        self.assertIn('ci_swiftpm_cache.py restore --context "$BUILD_CONTEXT" --clean-fallback', job)
        self.assertIn('ci_swiftpm_cache.py snapshot --context "$BUILD_CONTEXT"', job)


class XcodeSelectionTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.applications = Path(self.temporary.name)
        self.versions = {}

        def version(args, *, env, text):
            self.assertEqual(args, ['/usr/bin/xcodebuild', '-version'])
            return self.versions[env['DEVELOPER_DIR']]

        self.command = patch.object(xcode.subprocess, 'check_output', side_effect=version)
        self.command.start()
        self.addCleanup(self.command.stop)

    def install(self, name, version):
        developer = self.applications / name / 'Contents/Developer'
        developer.mkdir(parents=True)
        self.versions[str(developer)] = f'Xcode {version}\nBuild version fixture'
        return str(developer)

    def test_accepts_26_and_sorts_versions_numerically(self):
        self.install('Xcode-26.2.0.app', '26.2')
        expected = self.install('Xcode-26.3.0.app', '26.3')
        self.assertEqual(xcode.select_xcode(self.applications)[0], expected)
        expected = self.install('Xcode.app', '26.10')
        self.assertEqual(xcode.select_xcode(self.applications)[0], expected)

    def test_prefers_xcode_27_when_present(self):
        self.install('Xcode_27.0.app', '27.0')
        expected = self.install('Xcode_27.1.app', '27.1')
        self.install('Xcode_28.0.app', '28.0')
        self.assertEqual(xcode.select_xcode(self.applications)[0], expected)

    def test_missing_or_old_xcode_fails(self):
        with self.assertRaisesRegex(ValueError, 'No installed Xcode'):
            xcode.select_xcode(self.applications)
        self.install('Xcode.app', '25.0')
        with self.assertRaisesRegex(ValueError, '26 or newer'):
            xcode.select_xcode(self.applications)

    def test_exports_selected_developer_dir_without_mutating_process_environment(self):
        expected = ('/Applications/Xcode-26.3.0.app/Contents/Developer', 'Xcode 26.3')
        output = self.applications / 'github-env'
        with patch.object(xcode, 'select_xcode', return_value=expected), \
                patch.dict(os.environ, GITHUB_ENV=str(output), DEVELOPER_DIR='unchanged'):
            xcode.main()
            self.assertEqual(os.environ['DEVELOPER_DIR'], 'unchanged')
        self.assertEqual(output.read_text(), f'DEVELOPER_DIR={expected[0]}\n')
