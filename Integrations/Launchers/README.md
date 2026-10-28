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
# Set this only in the bot process, before the real codex/claude directories.
export PATH="$LAUNCHERS/shims:$PATH"

ab_step --agent my-bot --provider codex --role executor --task 'Implement the next step' -- \
    codex exec 'Implement the next step'
code=$?
[ "$code" -eq 0 ] || exit "$code"

ab_step --agent my-bot --role reviewer --task 'Review the changes' -- \
    codex exec 'Review the changes'
```

Make each resumable step one `ab_step` call. Roles are `executor`, `planner`, and
`reviewer`. A nonempty `--task` is required. `--provider codex|claude` is optional:
the helper infers the provider from the command's basename, skipping `env`
(assignments and options), `nice`, `nohup`, `timeout`/`gtimeout`, `caffeinate`, and
`stdbuf` with their common options. For example, `env FOO=1 nice -n 5 codex exec`
is inferred as Codex. Custom wrapper scripts require an explicit provider.
An unknown command without one returns 78 with `could not infer the provider from
'<word>'; pass --provider codex|claude`, before any Agent Bar calls. An explicit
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
4. Calls `guard --account KEY --min-remaining 15` immediately before launch.
   Blocked and unavailable results both return 77 with the account and
   recommendation reset time (or unknown). Argument errors (2 or 64) return 78.
   The helper never uses `--fail-open`. `--min-remaining N` raises the launch floor
   (integer 15–100). Builds without account-specific guarding refuse at the initial
   capability probe, before creating a registration.
5. Exports `AGENTBAR_STEP_ACCOUNT`, `AGENTBAR_STEP_AGENT`, and
   `AGENTBAR_STEP_PROVIDER`, then runs the command.

Only Codex and the verified live Claude account are supported. OpenCode Go steps
always return 78 in this version, including `opencode run`, with `ab_step has no
safe environment for OpenCode yet`. A provider fallback
requires a matching command. The shims refuse a command that conflicts with the
helper's provider marker.

A build launcher can try Claude after Codex when the recommendation selects Claude:

```sh
# After sourcing ab.sh and setting the bot PATH as above:
task='Implement the next step'
ab_step --agent my-bot --provider codex --role executor --task "$task" -- \
    codex exec "$task"
code=$?
if [ "$code" -eq 78 ]; then
    ab_step --agent my-bot --provider claude --role executor --task "$task" -- \
        claude -p "$task"
    code=$?
fi
exit "$code"
```

This fallback also runs if the command itself returns 78 after partial work, so
steps must tolerate being replayed. For planner/reviewer steps, use the same
pattern with `--role planner` or `--role reviewer`, trying `--provider claude`
with `claude -p` first, then `--provider codex` with `codex exec` on 78.

Each call reads a fresh recommendation. The Claude attempt runs only if Claude is
recommended and its account is the machine's current live account; otherwise it
refuses too. A 77 means wait: do not force a fallback outside Agent Bar's policy.
A 76 replay that changes provider returns 78 so the launcher can select the matching
command. Use explicit status handling as above; `set -e` would exit before fallback.

## Opt-in PATH shims

Keep the shim directory and `dispatch.sh` together. Put the directory first on
**bot processes' PATH only**; do not change global shell profiles. `codex` and
`claude` refuse launches without nonempty step account and agent markers. Codex
also requires an absolute, existing `CODEX_HOME`. Allowed calls `exec` the next
executable of the same name after the shim directory on PATH, preserving arguments
and exit status. Repeated or symlinked entries for the shim are skipped. Missing
real binaries return 78. Interactive shells without this PATH setup are unaffected.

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
also runs on Linux, where macOS `plutil` is unavailable. No Swift changes or tests
are required for this integration.
