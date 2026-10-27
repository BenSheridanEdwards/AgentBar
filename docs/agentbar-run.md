---
summary: Launch a step on its recommended account and stop early near the quota floor.
read_when:
  - Launching executor, planner, reviewer or subagent steps through Agent Bar
---

# Supervised steps

```sh
agentbar run --agent worktree-28 --role executor --task "Implement issue 28" \
  --provider codex --poll-seconds 60 --margin-percent 3 -- codex exec "Implement issue 28"
agentbar runs list --agent worktree-28 --limit 10 --json
```

Use one session per worktree and PR, with a distinct agent ID for each step. `run` uses the existing
`accounts recommend` engine and configured role policy; it does not add a rotation policy. Optional
`--provider` restricts eligible candidates to Codex or Claude. Nothing eligible means no child is launched;
account reset times, or `unknown`, are printed.

Codex receives the same explicit absolute `CODEX_HOME` that `accounts switch --format sh` exports,
including the default account's home. Inherited `CODEX_HOME` is overwritten and `OPENAI_API_KEY` removed.
Claude must be the verified live machine account; this command never switches Claude credentials.
Inherited `CLAUDE_CONFIG_DIR`, `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, and `CLAUDE_CODE_OAUTH_TOKEN`
are removed. There is currently no managed per-process Claude home adapter. Unresolved or missing
account directories are refused. The child also receives `AGENTBAR_STEP_ACCOUNT`, `AGENTBAR_STEP_AGENT`,
and `AGENTBAR_STEP_PROVIDER`. Everything after `--`, including help/version flags, belongs to the child.

The child runs in its own process group with inherited terminal streams. Agent registration, account
claim and heartbeats last until completion. INT, TERM and HUP are forwarded to the group; cancellation
also stops it. Catchable termination and launch failures release ownership. SIGKILL or a host crash
cannot run cleanup; the stored lease expires in that case.

Every poll, `run` reads current usage for the selected account. For Codex, new `token_count` events under
that account's `CODEX_HOME/sessions/**` supply primary/secondary `rate_limits`, reset times, credits and
session identity. Only rollouts from this working directory are used. Stale rollouts fall back to Agent
Bar's account-specific usage source. Available credits alone are not spending; a decreasing credit balance,
explicit credit consumption, or an exhausted quota triggers a handoff.

The watcher uses a floor of **15%**, or the configured provider floor if higher. It hands off when
`remaining - burnRate * pollSeconds <= floor + marginPercent`, when credits are being spent, at 100%
usage, or after three consecutive unknown polls. Burn rate is percentage points per second between known
readings. Balance alone never stops a run. Polling and delayed provider updates cannot guarantee zero
overshoot: choose the poll interval and margin to cover expected burn, including the shutdown grace.

Handoff sends SIGINT to the entire group, SIGTERM after 30 seconds, then SIGKILL after 10 more seconds.
It prints the path to `runs/<run-id>/handoff.json` in Agent Bar's state directory. That private file includes
the task, agent, role, account, reason, remaining quota, burn rate, rollout session ID when available,
working directory, and start/end times. An audit record has action `floor-handoff`. A floor actually reached
stays latched until its reset, even if an older snapshot reports headroom. Missing reset information keeps
the account on cooldown until a reset can be established.

`--override-floor --reason "<text>"` disables only the mid-session stop. It does not bypass launch
eligibility, safe environment resolution, or account claims. An audit record marks `floor-override`, and
run history stores the reason. Use this explicit exception only when deliberately allowing the run to
continue beyond its floor.

Each valid invocation appends one private JSON line to `runs.jsonl` in Agent Bar's state directory, including
refusals. Fields include agent, role, task, provider/account if resolved, start/end, duration in seconds,
exit code, handoff/reason, start/end quota and usage delta (`remainingStart - remainingEnd`, percentage
points; resets can make this negative). `runs list` reads this ledger without provider calls or state
changes, most recent first, with optional agent filter and positive limit (default 20). `--json` returns
an array. Task text and working directories can be sensitive; the ledger and handoff files are private
local state. Auth material and child command arguments are never copied into these records.

| Exit | Meaning |
| --- | --- |
| Child code | Normal child completion; signal termination uses 128 + signal |
| 64 | Invalid arguments |
| 75 | Busy agent ID, claim, or lock |
| 76 | Watcher handoff |
| 77 | No eligible account; child not launched |
| 78 | Refused: unsafe environment, missing directory, or unavailable state |

Reserved codes can also be returned by the child. Inspect the run ledger's `handoff` field to distinguish
a watcher stop from a child that independently exits 76.
