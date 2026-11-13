# CI runner configuration

CI runs in throwaway Cua Spaces on Ben's Mac Studio, one job per Space:

- `swift-test-macos` runs in a macOS VM with labels
  `[self-hosted, macOS, ARM64, cua-macos, agentbar-macos]`.
- `lint` (which also runs the path gates), `prune-swiftpm-caches` and the light jobs (`lint-build-test`,
  release policy checks and the upstream monitor) run in an Ubuntu container with labels `[self-hosted, Linux, ARM64, cua-linux, agentbar]`.

Existing workflow permissions remain unchanged. For each queued job the Studio's Space
controller creates a Space (macOS VMs are cloned from its golden image), registers a
just-in-time runner in it, and deletes the Space when the job ends. Nothing runs
on the Studio host: the windows, menus and synthetic events the Swift tests create stay
inside the VM. Each pool runs one job at a time. The macOS image has Homebrew at `/opt/homebrew`,
Node.js (for the locale checks) and the lint tools on `PATH`, but only
Xcode's Python 3.9, so `swift-test-macos` first installs Homebrew's `python@3.14`;
its runner user has no Accessibility, Input Monitoring or Screen Recording grants, and no
repository credentials beyond the job's own token. CI does not launch the app. The Swift test job exports the existing test-process,
Keychain suppression, and session/file isolation controls; `Scripts/test.sh` and
the plugin engine tests also source `Scripts/test_environment.sh`.
Do not set `CODEXBAR_DISABLE_KEYCHAIN_ACCESS` in the runner environment: it switches
the app into its explicit Keychain opt-out mode, which some characterization tests
assert against. The test harness already sets `CODEXBAR_SUPPRESS_TEST_KEYCHAIN_ACCESS`.

`Scripts/ci_select_xcode.py` selects the newest installed `/Applications/Xcode_27*.app`
when present, otherwise the newest installed `/Applications/Xcode*.app`, comparing
actual Xcode version numbers. It sets `DEVELOPER_DIR` for subsequent steps without
sudo or changing the machine's default `xcode-select`. Xcode 26 or newer is required;
the Space image currently has `/Applications/Xcode_27.0.app`.

Linux lint runs `lint-portable`: portable checks and JavaScript/TypeScript checks.
Only after it passes, `swift-test-macos` starts `lint-macos`: localization,
installer, SwiftFormat and SwiftLint checks, after Xcode selection. It runs in its own
git worktree under `$RUNNER_TEMP` while the compiled cache downloads, so its lint tools
stay out of the restored `.build`; the job waits for its result before Swift tests.
On draft PRs, macOS-only lint is deferred with the macOS tests and runs when the PR
is marked ready for review. Run `make check` locally for early feedback.
The installer downloads pinned tools into `.build/lint-tools`.
It does not install system-wide packages.

Self-hosted checkouts preserve `.build` and clean other untracked workspace files
with `git -C "$GITHUB_WORKSPACE" clean`, confined to that checkout. Compiled cache
restore/save and metadata validation remain enabled. Cache keys include the actual
Xcode, Swift, SDK and build inputs, so the retained `xcode27-arm64` lane name does
not allow products from different toolchains to be reused. Validated persistent
products take precedence over downloading a cache archive, avoiding overlays on
existing build products. Each Space starts from a clean image, so the compiled cache
supplies earlier builds. Invalid local metadata still forces a clean build. The path detector and test
job remove their stale `$RUNNER_TEMP` path list and test-start marker before use.
See [the direct-test and cache contracts](DEVELOPMENT.md#macos-direct-test-groups).

## Hosted Linux opt-in

GitHub-hosted Actions are currently blocked by an account billing lock. Leave the
repository Actions variable `AGENTBAR_HOSTED_LINUX_CI` unset or set to `false` while
that lock is active. The glibc CLI matrix, musl CLI build, and Omarchy desktop matrix
then skip without allocating hosted runners. They cannot run on the Studio, which
has no Docker, Ubuntu package manager, or sudo access.

Set the repository variable to exactly `true` after hosted runners are available.
The existing Linux runner matrices, path gates, builds, tests, and smoke checks
then run as before. Release workflows retain their existing runner configuration.

`Scripts/ci_verify_test_jobs.sh` receives the variable as its tenth argument. When
disabled, it requires both Linux CI results to be `skipped` and writes this warning
to the step summary: **Linux CLI builds not run: hosted runners disabled (billing)**.
Lint, path detection, and required macOS tests must still succeed. Draft macOS test
deferral still leaves the aggregate incomplete. When enabled, the original Linux
result validation applies.

## Security boundary

The repository is private and running workflows from fork pull requests is disabled.
Every self-hosted job additionally has this job-level guard, combined with its
existing condition:

```yaml
if: github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository
```

Only same-repository pull requests may execute in a Studio Space. Push, schedule, and
manual events retain their existing triggers. This guard does not sandbox trusted
repository code; keep runner access limited to trusted maintainers. No additional
secrets or token permissions are required.

On main pushes, CI reuses Swift test results only when the associated merged PR head has the identical Git tree and a successful completed `swift-test-macos` check. Missing evidence or API errors run full tests. Reused results still build tests, run lint, and save the compiled cache; the step summary records the PR, head SHA, and tree hash.

PR checks may execute on a synthetic merge ref; reuse compares the main tree to the PR head tree, so merge-ref changes that differ from the head prevent reuse. The macOS image must provide `gh`; without it, the decision fails safe and runs full tests.
The self-hosted macOS Swift Test step accepts the repository variable
`AGENTBAR_TEST_SUITE_TIMEOUT` as a per-group timeout in seconds. It defaults to
120; only integers from 120 through 600 are accepted, and unset or invalid values
fall back to 120. The step and job deadlines remain unchanged.

Values above about 450 seconds mean one stuck group can reach the 75-minute
step limit before the harness reports which test hung, so 300 seconds is the
advised ceiling.
Pull requests restore their own compiled SwiftPM cache before falling back to main. Successful runs with a clean checkout save under a PR-specific prefix bound to dependencies, toolchain, lane, and commit. Main never restores PR prefixes. Main-push pruning keeps only the newest cache per open PR and deletes closed-PR caches and snapshots older than three days.

After a PR cache save, older snapshots for that PR are removed. Main-push pruning also caps retained PR snapshots at three across all open PRs, newest first. PR cleanup never selects main caches. A dirty PR checkout skips cache publication without failing the job; main retains its tracked-diff check.
