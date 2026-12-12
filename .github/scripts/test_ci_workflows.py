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
MACOS_SPACE = '[self-hosted, macOS, ARM64, cua-macos, agentbar-macos]'
LINUX_SPACE = '[self-hosted, Linux, ARM64, cua-linux, agentbar]'
GUARD = "github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository"


class StudioWorkflowTests(unittest.TestCase):
    def test_scoped_cache_publication(self):
        job = self.job('ci.yml', 'swift-test-macos')
        self.assertIn('outputs.save-prefix', job)
        self.assertIn('git status --porcelain --untracked-files=normal', job)
        self.assertNotIn('always()', job[job.index('name: Save successful scoped build'):job.index('name: Collect crash')])
        self.assertIn('steps.cache-clean.outputs.clean', job)
        permissions = self.permissions(job)
        self.assertEqual(permissions, {'contents': 'read', 'checks': 'read', 'pull-requests': 'read'})
        cleanup = self.job('ci.yml', 'cleanup-pr-swiftpm-cache')
        self.assertEqual(self.permissions(cleanup), {'contents': 'read', 'actions': 'write'})
        self.assertIn('needs: [swift-test-macos]', cleanup)
        self.assertIn('persist-credentials: false', cleanup)
        self.assertIn(GUARD, cleanup)
        self.assertIn('runs-on: ' + LINUX_SPACE, cleanup)
        self.assertRegex(cleanup, r'ci_prune_swiftpm_cache.py.*--pr')
        self.assertIn('git diff --exit-code HEAD', job)

    def permissions(self, job):
        # Reject duplicate job mapping keys without adding a YAML dependency.
        keys = re.findall(r'^    ([\w-]+):', job, re.M)
        self.assertEqual(len(keys), len(set(keys)), 'duplicate job YAML key')
        block = re.search(r'^    permissions:\n((?:      [\w-]+: \w+\n)+)', job, re.M)
        self.assertIsNotNone(block)
        return dict(re.findall(r'      ([\w-]+): (\w+)', block[1]))

    def test_duplicate_permissions_are_rejected(self):
        with self.assertRaises(AssertionError):
            self.permissions('    permissions:\n      contents: read\n    permissions:\n      actions: write\n')

    def job(self, workflow, name):
        source = (ROOT / '.github/workflows' / workflow).read_text()
        match = re.search(rf'(?ms)^  {name}:\n(.*?)(?=^  [\w-]+:|\Z)', source)
        self.assertIsNotNone(match, name)
        return match[1]

    def test_upstream_tracker_has_one_serialized_bootstrap(self):
        job = self.job('upstream-monitor.yml', 'check-upstreams')
        source = (ROOT / '.github/workflows/upstream-monitor.yml').read_text()
        script = (ROOT / '.github/scripts/upstream_tracker.cjs').read_text()
        self.assertIn(f'runs-on: {LINUX_SPACE}', job)
        self.assertNotIn('gh issue create', source)
        self.assertNotIn('issues.create(', source)
        self.assertEqual(script.count('issues.create('), 1)
        self.assertIn('if (created) {', script)
        self.assertIn("state: 'open'", script)
        self.assertIn('github.paginate', script)
        self.assertIn('cancel-in-progress: false', source)
        self.assertIn('pinIssue', script)
        self.assertIn('issues.createComment', script)

    def test_every_studio_job_has_a_job_level_same_repository_guard(self):
        for workflow, jobs in {
            'ci.yml': {'lint': LINUX_SPACE, 'swift-test-macos': MACOS_SPACE,
                       'prune-swiftpm-caches': LINUX_SPACE, 'lint-build-test': LINUX_SPACE},
            'release-policy.yml': {'policy': LINUX_SPACE},
            'upstream-monitor.yml': {'check-upstreams': LINUX_SPACE},
        }.items():
            for name, runs_on in jobs.items():
                with self.subTest(workflow=workflow, job=name):
                    job = self.job(workflow, name)
                    self.assertIn(f'    runs-on: {runs_on}\n', job)
                    condition = re.search(r'(?m)^    if: (.*)$', job)
                    self.assertIsNotNone(condition)
                    self.assertIn(GUARD, condition[1])

    def test_no_workflow_targets_the_retired_studio_host_runner(self):
        # Self-hosted jobs run in a throwaway Cua Space (a macOS VM per job), never on the Studio host.
        for path in sorted((ROOT / '.github/workflows').glob('*.yml')):
            for runs_on in re.findall(r'(?m)^\s*runs-on:\s*\[(.*)\]', path.read_text()):
                labels = {label.strip() for label in runs_on.split(',')}
                with self.subTest(workflow=path.name, runs_on=runs_on):
                    self.assertFalse(labels & {'local-ci', 'chief-mac-studio'})
                    if 'self-hosted' in labels:
                        self.assertIn(f'[{runs_on}]', [MACOS_SPACE, LINUX_SPACE])

    def test_every_job_sets_a_timeout_of_at_least_five_minutes(self):
        # A job without a limit held a Space for hours after it hung; reusable-workflow calls set theirs inside.
        for path in sorted((ROOT / '.github/workflows').glob('*.yml')):
            jobs = path.read_text().split('\njobs:\n', 1)[1]
            for name, body in re.findall(r'(?ms)^  ([\w-]+):\n(.*?)(?=^  [\w-]+:|\Z)', jobs):
                with self.subTest(workflow=path.name, job=name):
                    if re.search(r'(?m)^    uses: ', body):
                        continue
                    timeout = re.search(r'(?m)^    timeout-minutes: (\d+)$', body)
                    self.assertIsNotNone(timeout)
                    self.assertGreaterEqual(int(timeout[1]), 5)

    def test_actionlint_knows_the_space_labels_only(self):
        config = (ROOT / '.github/actionlint.yaml').read_text()
        labels = re.findall(r'(?m)^    - (\S+)$', config)
        self.assertEqual(sorted(labels), ['agentbar', 'agentbar-macos', 'cua-linux', 'cua-macos', 'xcode-27'])

    def test_macos_space_jobs_put_a_modern_python_first(self):
        # The VM image only has Xcode's Python 3.9, which lacks os.waitid for test containment.
        job = self.job('ci.yml', 'swift-test-macos')
        self.assertIn('/opt/homebrew/bin/brew install -q python@3.14', job)
        python_path = '"$(/opt/homebrew/bin/brew --prefix python@3.14)/libexec/bin" >> "$GITHUB_PATH"'
        self.assertIn(python_path, job)
        self.assertLess(job.index(python_path), job.index('run: python3 Scripts/ci_select_xcode.py'))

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
                    self.assertIn(f"needs.lint.outputs.{path_gate} == 'true'", condition)
                self.assertIn('ubuntu-24.04', job)

    def test_portable_lint_runs_on_linux_without_homebrew(self):
        job = self.job('ci.yml', 'lint')
        self.assertIn(f'    runs-on: {LINUX_SPACE}\n', job)
        self.assertIn('    timeout-minutes: 10\n', job)
        self.assertIn('./Scripts/install_lint_tools.sh oxlint oxfmt typescript', job)
        self.assertIn('run: ./Scripts/lint.sh lint-portable\n', job)
        self.assertNotIn('brew', job)

    def test_macos_lint_runs_before_swift_tests_after_linux_lint(self):
        job = self.job('ci.yml', 'swift-test-macos')
        self.assertIn('    needs: [lint]\n', job)
        steps = ['run: python3 Scripts/ci_select_xcode.py',
                 './Scripts/lint.sh lint-macos || status=$?\n',
                 'name: Restore compiled SwiftPM cache', 'name: macOS-only lint result',
                 'exit "$(cat "$RUNNER_TEMP/lint-macos.status")"\n', 'name: Swift Test']
        for before, after in zip(steps, steps[1:]):
            self.assertLess(job.index(before), job.index(after))
        self.assertIn('git worktree add --detach "$lint_dir" HEAD\n', job)
        self.assertNotIn('continue-on-error:', job)

    def test_split_lint_modes_cover_full_lint_checks(self):
        source = (ROOT / 'Scripts/lint.sh').read_text()

        def checks(mode):
            arm = re.search(rf'(?ms)^  {mode}\)\n(.*?)^    ;;', source)
            self.assertIsNotNone(arm, mode)
            return re.findall(r'^    ((?:check_|run_)\w+)$', arm[1], re.M)

        portable = checks('lint-portable')
        macos = checks('lint-macos')
        self.assertEqual(portable, ['run_portable_checks', 'run_javascript_checks'])
        self.assertEqual(macos, ['check_app_locales', 'check_cli_installer',
                                 'run_swiftformat_lint', 'run_swiftlint'])
        self.assertCountEqual(portable + macos, checks('lint'))

    def assert_main_safe_concurrency(self, source):
        block = re.search(r'(?m)^concurrency:\n((?:  .*\n)+)', source)
        self.assertIsNotNone(block)
        self.assertRegex(block[1], r"(?m)^  group: .*" + re.escape(
            "${{ github.ref == 'refs/heads/main' && github.sha || github.ref }}") + r"$")
        self.assertIn("  cancel-in-progress: ${{ github.ref != 'refs/heads/main' }}\n", block[1])

    def test_ci_preserves_main_commits_and_cancels_superseded_pr_runs(self):
        source = (ROOT / '.github/workflows/ci.yml').read_text()
        self.assert_main_safe_concurrency(source)

    def test_main_concurrency_rejects_the_old_block(self):
        with self.assertRaises(AssertionError):
            self.assert_main_safe_concurrency(
                'concurrency:\n  group: ci-${{ github.workflow }}-${{ github.ref }}\n'
                '  cancel-in-progress: true\n')

    def test_push_to_main_workflows_preserve_every_commit(self):
        # Match the repository's block-style push triggers without a YAML dependency.
        for path in sorted((ROOT / '.github/workflows').glob('*.y*ml')):
            source = path.read_text()
            push = re.search(r'(?m)^  push:\n((?:    .*\n)+)', source)
            if not push or not re.search(r'\bmain\b', push[1]):
                continue
            if re.search(r'(?m)^concurrency:', source):
                with self.subTest(workflow=path.name):
                    self.assert_main_safe_concurrency(source)

    def test_only_swift_tests_use_the_macos_space(self):
        source = (ROOT / '.github/workflows/ci.yml').read_text()
        jobs = re.findall(r'(?m)^  ([\w-]+):$', source.split('jobs:', 1)[1])
        macos_jobs = [name for name in jobs if f'runs-on: {MACOS_SPACE}' in self.job('ci.yml', name)]
        self.assertEqual(macos_jobs, ['swift-test-macos'])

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


class SameTreeWiringTests(unittest.TestCase):
    def test_reuse_keeps_build_and_cache_in_successful_job(self):
        source = (ROOT / '.github/workflows/ci.yml').read_text()
        job = source.split('  swift-test-macos:\n')[1].split('\n  prune-swiftpm-caches:')[0]
        self.assertIn('run: python3 Scripts/ci_same_tree_skip.py', job)
        self.assertIn('run: swift build --build-tests', job)
        self.assertEqual(job.count("steps.same-tree.outputs.skip-tests != 'true'"), 2)
        self.assertIn('checks: read', job)
        self.assertIn('pull-requests: read', job)
        self.assertIn('Save successful scoped build for subsequent checkouts', job)

    def test_reused_summary_reports_evidence(self):
        source = (ROOT / '.github/workflows/ci.yml').read_text()
        summary = source.split('      - name: Summarize macOS tests\n')[1].split('  prune-swiftpm-caches:')[0]
        self.assertIn('REUSED_TESTS: ${{ steps.same-tree.outputs.skip-tests }}', summary)
        self.assertIn('REUSED_EVIDENCE: ${{ steps.same-tree.outputs.evidence }}', summary)
        self.assertIn("if [[ \"$REUSED_TESTS\" == 'true' ]]; then", summary)
        self.assertIn('Reused PR evidence: %s', summary)
