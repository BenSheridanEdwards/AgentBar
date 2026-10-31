# Bot launcher steps

`ab.sh` is a sourceable sh/bash/zsh helper for Ben's macOS bot launchers. It uses
Agent Bar's account JSON and macOS's built-in `plutil`; no packages are needed.
Use an installed `agentbar` on PATH. **Installed = #33 + #34**: this helper
requires PR #34's switch behavior (always exports the target `CODEX_HOME`) and
`guard --account`. Do not start a server from the launcher. Before registering or
making any other Agent Bar request, it probes `agentbar guard --help`. If
`--account` is absent, it returns 78 with:

```text
ab_step: installed agentbar lacks 'guard --account'; needs agentbar with PR #34 (switch always exports CODEX_HOME, guard --account); install pending.
```

Before (a guard on the default login does not select the recommended account):

```sh
agentbar guard --provider codex --fail-open
codex exec 'Implement the next step'
```

After:

```sh
#!/bin/sh
LAUNCHERS='/absolute/path/to/AgentBar/Integrations/Launchers'
. "$LAUNCHERS/ab.sh"
# Set this only in the bot process, before the real codex/claude/opencode directories.
export PATH="$LAUNCHERS/shims:$PATH"

ab_step --agent my-bot --provider codex --role executor --task 'Implement the next step' -- \
    codex exec 'Implement the next step'
code=$?
[ "$code" -eq 0 ] || exit "$code"

ab_step --agent my-bot --role reviewer --task 'Review the changes' -- \
    codex exec 'Review the changes'
```

Make each resumable step one `ab_step` call. Roles are `planner`, `executor`, `reviewer`, `verify`, `experiment`;
`plan`/`build`/`review` alias `planner`/`executor`/`reviewer`. A nonempty `--task` is required. `--provider codex|claude|opencodego` (alias `opencode`) is optional:
the helper infers the provider from the command's basename, skipping `env`
(assignments and options), `nice`, `nohup`, `timeout`/`gtimeout`, `caffeinate`, and
`stdbuf` with their common options. For example, `env FOO=1 nice -n 5 codex exec`
is inferred as Codex. Custom wrapper scripts require an explicit provider.
An unknown command without one returns 78 with `could not infer the provider from
'<word>'; pass --provider codex|claude|opencodego`, before any Agent Bar calls. An explicit
provider wins for custom wrappers, but a conflict with a recognized command is
refused. The requested provider must match the recommendation before any command runs. Arguments,
standard input, and the child's exit status are preserved.
The helper reuses an existing registration when the initial heartbeat exits 0.
Only heartbeat exit 1 (unknown agent) triggers a single registration with
`--origin launcher` and the step's `--pid`. Other heartbeat errors return 78 with
`agent registry unavailable (heartbeat exit N); not registering a duplicate`.
An existing registration is adopted only when `agents list --include-stale --json`
identifies that agent's origin as `launcher`; other or unverifiable registrations
remain their owner's responsibility. The helper unregisters its own or adopted
registration exactly once on every exit, including child errors, 76/77/78, and
HUP/INT/TERM. Cleanup stops the heartbeat, stops the immediate child, then
unregisters to release claims. It never unregisters another owner's registration.

Heartbeats run every 30 seconds until the step exits. `AB_HEARTBEAT_SECONDS` can
change that interval to a positive integer. Step environment and signal traps
are confined to a subshell, so sourcing does not change the caller's environment
or traps. After SIGKILL, the heartbeat detects the missing step process after its
next sleep and exits (normally within one interval). SIGKILL cannot run traps or
unregister: the registration's `--pid` lets Agent Bar treat it as stale.
Supervisors should terminate the command's process group too.

For each launch, including a floor handoff, the helper:

1. Calls `accounts recommend --agent ID --role ROLE --json`. A wait or missing
   account prints the account key and reset time (or that they are unknown) and
   returns 77 without launching the command.
2. For Codex, calls `accounts switch --agent ID --target KEY --role ROLE
   --provider codex --scope agent --apply --format sh`. `KEY` is pinned to the
   recommendation just read, rather than asking `--target recommended` to make a
   second selection. This keeps the switch, guard, and shim marker on one account.
   The helper clears inherited `CODEX_HOME`, applies the trusted local CLI's shell
   output, and requires a newly emitted, absolute, existing directory. Empty
   output from older builds is refused, even if the caller had a valid home.
   Empty output or a missing `CODEX_HOME` returns 78 with `switch emitted no
   CODEX_HOME; needs agentbar with PR #34 (switch always exports CODEX_HOME,
   guard --account); install pending; refusing default login`.
3. For Claude, verifies that the recommended key is active in `accounts list
   --provider claude --json`. It never invokes the machine-wide Claude switcher.
   A different or unverifiable live account, or an inherited `CLAUDE_CONFIG_DIR`,
   is refused. Inherited `CODEX_HOME` is cleared for Claude steps too. This version
   does not support per-process Claude config switching.
4. For OpenCode Go, verifies and exports a per-account `XDG_DATA_HOME` (see below),
   without calling `accounts switch` or inspecting the global active login.
5. Calls `guard --account KEY --min-remaining 15 --provider PROVIDER` immediately before launch.
   OpenCode Go uses `--min-remaining 0`: PR #34 accepts 0–100 and independently
   blocks exhausted accounts (`remaining <= 0`). It has no 15% floor; even 5% is usable.
   Blocked and unavailable results both return 77 with the account and
   recommendation reset time (or unknown). Argument errors (2 or 64) return 78.
   The helper never uses `--fail-open`. `--min-remaining N` raises the Codex/Claude launch floor
   (integer 15–100); OpenCode Go always uses 0. Builds without account-specific guarding refuse at the initial
   capability probe, before creating a registration.
6. Exports `AGENTBAR_STEP_ACCOUNT`, `AGENTBAR_STEP_AGENT`, and
   `AGENTBAR_STEP_PROVIDER`, then runs the command.

## Choose the provider before choosing the command

`ab_provider --agent ID --role ROLE` prints `codex`, `claude`, or `opencodego`
and returns 0. It issues only `accounts recommend`: the helper never registers,
switches, calls a guard, or starts a background heartbeat. The installed CLI may
renew an existing registration as part of that request. Wait/no eligible account
returns 77 with the account/reset message
on stderr; invalid or unsupported recommendations return 78.

Configure the executor chain in Agent Bar as `codex-1 → codex-2 → claude-2 →
claude-1 → opencodego → opencodego-2`, excluding Grok. The helper follows that
configured policy; it does not rewrite the installed policy's defaults.

```sh
# After sourcing ab.sh and setting the bot PATH as above:
task='Implement the next step'
provider=$(ab_provider --agent my-bot --role executor)
code=$?
[ "$code" -eq 0 ] || exit "$code"
case "$provider" in
    codex)      set -- codex exec "$task" ;;
    claude)     set -- claude -p "$task" ;;
    opencodego) set -- opencode run "$task" ;;
esac
ab_step --agent my-bot --provider "$provider" --role executor --task "$task" -- "$@"
exit "$?"
```

`ab_step` always reads a fresh recommendation. If it changed providers after the
query (or during a 76 replay), the helper returns 78 and names the recommended
provider. Select the matching command again with `ab_provider`; never force a
fallback outside policy on 77. A child can itself return 78 after partial work,
so steps must tolerate replay. Claude still requires the current live account.

## OpenCode Go per-account homes

`opencode run` infers provider `opencodego`; `--provider opencode` is an alias.
Each step uses `XDG_DATA_HOME=$AB_OPENCODE_HOMES/KEY`, defaulting to
`$HOME/.local/share/agentbar-launchers/opencode/KEY`. Set `AB_OPENCODE_HOMES` to
an absolute path to keep homes elsewhere. Account keys follow Agent Bar's rule:
lowercase letters (`a–z`), digits (`0–9`), and `-`, starting with a letter or digit,
up to 32 characters. Invalid keys return 78.
An empty recommendation returns 77 (no eligible account). The existing directory
must contain:

- `opencode/auth.json`, a regular file with link count 1, no group/world read or
  write permissions, and an `opencode-go` entry (checked only by `plutil` exit status).
- `agentbar-account`, a regular file containing exactly the account key, with an
  optional final newline and no group/world write permissions.

The `opencode` directory and both files must not be symlinks. The directory must
also resolve physically inside the account's `XDG_DATA_HOME`; unsafe homes return 78.
Neither `XDG_DATA_HOME` nor its `opencode` directory may be group/world writable.

Ben provisions each home manually, outside the bot shim PATH, using that account's key:

```sh
key=opencodego # Repeat with opencodego-2 and its own key.
home="${AB_OPENCODE_HOMES:-$HOME/.local/share/agentbar-launchers/opencode}/$key"
XDG_DATA_HOME="$home" opencode auth login
# Choose OpenCode Go and paste that account's key.
printf '%s\n' "$key" > "$home/agentbar-account"
chmod 600 "$home/opencode/auth.json" "$home/agentbar-account"
chmod 700 "$home" "$home/opencode"
```

The helper never logs in, copies or prints credentials, or calls
`accounts switch --provider opencodego`. OpenCode's auth and database stay under
that step's `XDG_DATA_HOME/opencode`; concurrent steps and unrelated global login
switches cannot select a different account home. Inherited `XDG_DATA_HOME` is
replaced and `OPENCODE_API_KEY`, `ZEN_API_KEY`, `OPENCODE_DB`, `CODEX_HOME`, and
`CLAUDE_CONFIG_DIR` are unset for the child. A missing or unverifiable home returns
78 without launching; the missing-home message includes the provisioning commands.
A guard failure returns 77 with the chosen account and reset time.

## Opt-in PATH shims

Keep the shim directory and `dispatch.sh` together. Put the directory first on
**bot processes' PATH only**; do not change global shell profiles. `codex`,
`claude`, and `opencode` refuse launches without nonempty step account and agent markers. Codex
also requires an absolute, existing `CODEX_HOME`. OpenCode additionally requires
`AGENTBAR_STEP_PROVIDER=opencodego`, an absolute, existing `XDG_DATA_HOME` with
`opencode/auth.json`, and an unset `OPENCODE_API_KEY` (even an empty override is
refused). Its `opencode` directory and `auth.json` must not be symlinks, and the
directory must resolve physically inside `XDG_DATA_HOME`. Both directories must
have no group/world write permissions, and `auth.json` must have link count 1.
Provider markers map `codex` to `codex`, `claude` to `claude`, and `opencode` to
`opencodego`; conflicting binaries return 78. Allowed calls `exec` the next
executable of the same name after the shim directory on PATH, preserving
arguments and exit status. Repeated or symlinked entries for the shim are skipped.
Missing real binaries return 78. Interactive shells without this PATH setup are
unaffected.

The markers prevent accidental bypasses; shell code can forge or remove them.
Wrappers passed to `ab_step` must use the declared provider; install the shims on
their PATH to catch accidental calls to a different provider. A declaration cannot
inspect a wrapper's internals or intercept an absolute binary path. Do not replace
the selected account with CLI flags or environment overrides.

## Exit codes

| Code | Meaning |
| --- | --- |
| Child's code | The command ran; its result is returned. |
| 76 | Reserved for floor handoff. Recommends and reruns the **entire step** up to three times after the initial launch (four launches maximum). If exhausted, returns 76; resume later through `ab_step`. Steps must tolerate replay. |
| 77 | Wait/no eligible account, or account guard blocked/unavailable. Command did not run on that attempt. |
| 78 | Unsafe or unverifiable environment, provider mismatch, missing task or uninferable provider, guard argument error, unavailable registry, registration/switch failure, missing PR #34 capability (`install pending`), or shim refusal. |
| 129/130/143 | Helper received HUP/INT/TERM. |

A child can itself return 77 or 78; those results are preserved too.

## Check launchers and run tests

```sh
Integrations/Launchers/check-launchers.sh /path/to/bot/launchers
nice -n 19 bash Integrations/Launchers/tests/run.sh
# Optional focused run:
nice -n 19 bash Integrations/Launchers/tests/run.sh empty_switch_refuses_inherited_home
```

The checker prints `file:line:source` for bare `codex exec`, Codex prompts,
`claude -p`/`--print`, and `opencode run`, returning 1 if any are found (2 for
invalid inputs). It accepts directories or individual scripts, including `.sh`,
`.bash`, `.zsh`, and extensionless scripts with shell shebangs. It recognizes
`ab_step` wrappers, common command prefixes (`timeout`, `nice`, `caffeinate`,
`xargs`, `stdbuf`, and `npx @openai/codex`), continuations, command separators,
command substitutions, quotes, and comments. Known Codex account/admin subcommands
such as `login`, `logout`, `mcp`, and `completion` are ignored. It is
safe to redirect install/version checks such as `command -v codex >/dev/null 2>&1`
and `codex --version > "$log"`; redirections do not hide session launches.
The checker is a static review aid: dynamically generated commands, aliases, heredocs, and nested
shell strings need manual review; option arguments can look like Codex prompts.

Tests use only temporary fake executables and synthetic account directories.
They exercise bash, zsh, and `/bin/sh`, never launch the app/server, contact
providers, or read account stores. Run them separately: the existing portable repository lint path
also runs on Linux, where macOS `plutil` is unavailable. The pure
`ExecutorOpenCodeRecommendationTests` Swift suite characterises the configured
executor chain at 0% and 5% OpenCode Go quota, including the exclusion of Grok:

```sh
nice -n 19 swift test -j 4 --filter ExecutorOpenCodeRecommendationTests
```

No Swift production changes are required for this integration.
