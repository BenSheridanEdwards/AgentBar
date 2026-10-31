# Linux CI proof

Requires Dagger v0.21.11 and an existing engine selected through
`_EXPERIMENTAL_DAGGER_RUNNER_HOST`. No workflow is changed.

From the repository root:

```sh
dagger call changes --source=/path/to/full-clone --base=BASE --head=HEAD --draft=false
dagger call release-policy --source=/path/to/checkout
dagger call verify-jobs --source=/path/to/checkout \
  --args=success,success,true,success,false,true,success,success,true,true
```

- `changes`: ci.yml's “Detect Swift build and test impact”, then “Detect Linux
  musl build impact”. Uses the identical diff/fallback commands and scripts;
  returns the combined GITHUB_OUTPUT file. Base/head must exist in the supplied
  full clone; an unavailable base deliberately uses the workflow fallback.
- `release-policy`: release-policy.yml's unittest discovery command, with Python
  3.12 (the permitted equivalent of Ubuntu 24.04's Python). Redirects stderr to
  stdout so unittest's report is returned, preserving the exit status.
- `verify-jobs`: ci.yml's “Verify required CI jobs”, with positional arguments
  passed verbatim. Order: lint result, changes result, macOS required, macOS
  result, macOS deferred, musl required, musl result, glibc result, glibc required,
  hosted Linux CI setting. Pass empty settings explicitly when appropriate.

All run in `python:3.12.12-bookworm`, which includes bash and git. These jobs
have no package installation or browser downloads, so no mutable stores or
install layers are needed. The SDK's generated manifest and lockfile are local
to this module; the repository's package.json is unchanged.

The caller supplies the checkout, so checkout actions and workspace cleanup are
not repeated (cleanup would erase the deliberate uncommitted test mutation).
Git metadata is retained; use a standalone clone, since a worktree's .git file
points outside the uploaded directory. Runner scheduling/permissions/timeouts,
GitHub step summaries, and workflow orchestration are outside this proof.
Upstream monitoring is omitted because it writes issues with the job token.

`bash .dagger/tests/run.sh` runs all three functions against the clean benchmark
clone, exercises both base fallbacks and draft mode, then verifies rejection of
a broken Python assertion and a failed lint result. Calls are sequential, and
load is checked before every call. Copies are removed on exit.
