# CI runner configuration

The `changes`, `lint`, `swift-test-macos`, `prune-swiftpm-caches`, and `lint-build-test`
jobs run on Ben's Mac Studio with labels `[self-hosted, macOS, ARM64, agentbar]`.
Release policy checks and the portable upstream monitor use the same runner.
Existing workflow permissions remain unchanged.

The runner uses an isolated `HOME`, Homebrew at `/opt/homebrew`, and Python 3.14
and Node.js (for the JavaScript/TypeScript lint tools) on `PATH`. Its launchd session is Background, with no WindowServer or Dock.
CI does not launch the app. The Swift test job exports the existing test-process,
Keychain suppression, and session/file isolation controls; `Scripts/test.sh` and
the plugin engine tests also source `Scripts/test_environment.sh`.
Do not set `CODEXBAR_DISABLE_KEYCHAIN_ACCESS` in the runner environment: it switches
the app into its explicit Keychain opt-out mode, which some characterization tests
assert against. The test harness already sets `CODEXBAR_SUPPRESS_TEST_KEYCHAIN_ACCESS`.

`Scripts/ci_select_xcode.py` selects the newest installed `/Applications/Xcode_27*.app`
when present, otherwise the newest installed `/Applications/Xcode*.app`, comparing
actual Xcode version numbers. It sets `DEVELOPER_DIR` for subsequent steps without
sudo or changing the machine's default `xcode-select`. Xcode 26 or newer is required;
the Studio currently has `/Applications/Xcode-26.3.0.app`.

Lint uses the full macOS `lint` mode, including all former portable Linux lint
checks, SwiftLint, SwiftFormat, localization, and JavaScript/TypeScript checks.
The existing installer downloads pinned macOS ARM64 tools into `.build/lint-tools`.
It does not install system-wide packages.

Self-hosted checkouts preserve `.build` and clean other untracked workspace files
with `git -C "$GITHUB_WORKSPACE" clean`, confined to that checkout. Compiled cache
restore/save and metadata validation remain enabled. Cache keys include the actual
Xcode, Swift, SDK and build inputs, so the retained `xcode27-arm64` lane name does
not allow products from different toolchains to be reused. Validated persistent
products take precedence over downloading a cache archive, avoiding overlays on
existing build products. Invalid local metadata still forces a clean build. The path detector and test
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

Only same-repository pull requests may execute on the Studio. Push, schedule, and
manual events retain their existing triggers. This guard does not sandbox trusted
repository code; keep runner access limited to trusted maintainers. No additional
secrets or token permissions are required.
