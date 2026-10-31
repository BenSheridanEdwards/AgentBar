import { dag, Directory, argument, func, object } from "@dagger.io/dagger"

@object()
export class Ci {
  @func()
  async changes(
    @argument({ ignore: ["**/node_modules", ".build", "dist", ".dagger"] })
    source: Directory,
    base: string,
    head: string,
    draft: string = "false",
  ): Promise<string> {
    return dag.container()
      .from("python:3.12.12-bookworm")
      .withDirectory("/repo", source)
      .withWorkdir("/repo")
      .withEnvVariable("BASE_SHA", base)
      .withEnvVariable("GITHUB_SHA", head)
      .withEnvVariable("CI_PULL_REQUEST_DRAFT", draft)
      .withEnvVariable("RUNNER_TEMP", "/tmp")
      .withEnvVariable("GITHUB_OUTPUT", "/tmp/github-output")
      .withExec(["bash", "-euo", "pipefail", "-c", `
base_sha="$BASE_SHA"
changed_paths="\${RUNNER_TEMP}/changed-paths.txt"
rm -f -- "$changed_paths"
if [[ -z "$base_sha" || "$base_sha" =~ ^0+$ ]]; then
  git ls-files | awk '{ print "A\\t" $0 }' > "$changed_paths"
elif ! git cat-file -e "\${base_sha}^{commit}" 2>/dev/null; then
  echo "Base commit \${base_sha} is unavailable; running Swift builds and tests conservatively."
  git ls-files | awk '{ print "A\\t" $0 }' > "$changed_paths"
else
  git diff --name-status "$base_sha" "$GITHUB_SHA" > "$changed_paths"
fi
printf 'Changed paths:\\n'
sed 's/^/- /' "$changed_paths"
./Scripts/ci_macos_test_gate.sh "$changed_paths"
`])
      .withExec(["bash", "-e", "-o", "pipefail", "-c",
        './Scripts/ci_linux_musl_build_gate.sh "$RUNNER_TEMP/changed-paths.txt"'])
      .withExec(["cat", "/tmp/github-output"])
      .stdout()
  }

  @func()
  async releasePolicy(
    @argument({ ignore: ["**/node_modules", ".build", "dist", ".dagger"] })
    source: Directory,
  ): Promise<string> {
    return dag.container()
      .from("python:3.12.12-bookworm")
      .withDirectory("/repo", source)
      .withWorkdir("/repo")
      .withExec(["bash", "-e", "-o", "pipefail", "-c",
        "python3 -m unittest discover -s .github/scripts -p 'test_*.py' -v 2>&1"])
      .stdout()
  }

  @func()
  async verifyJobs(
    @argument({ ignore: ["**/node_modules", ".build", "dist", ".dagger"] })
    source: Directory,
    args: string[],
  ): Promise<string> {
    return dag.container()
      .from("python:3.12.12-bookworm")
      .withDirectory("/repo", source)
      .withWorkdir("/repo")
      .withExec(["./Scripts/ci_verify_test_jobs.sh", ...args])
      .stdout()
  }
}
