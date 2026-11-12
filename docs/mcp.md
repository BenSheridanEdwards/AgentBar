---
summary: "Agent Bar MCP stdio server: client setup, tools, grants, limits and ACP editors."
read_when:
  - Connecting a local agent to Agent Bar
  - Implementing an MCP client or checking tool behavior
---

# Agent Bar MCP server

`agentbar mcp` exposes account usage, recommendations, policy guards, agent registration and account
switching to local agents such as Claude Code and Codex. The client starts one helper process and
exchanges newline-delimited JSON-RPC 2.0 over stdin/stdout. The server opens no listening socket and
requires no HTTP bearer token. Network MCP is deferred.

MCP calls use the same `AgentBarOperation`, AgentBarKit service functions, DTOs, JSON encoder and identity
redaction as the [HTTP API](openapi/agentbar-v1.yaml). They do not implement a second policy or switch engine.
Successful tool text is the exact redacted JSON body returned by the equivalent `/api/v1` operation.
The `guard` tool uses the shared `guardCheck` operation and the OpenAPI `GuardResult` schema; it has no HTTP
route. HTTP callers use `/api/v1/recommend`.

## Client setup

These are copy-and-paste examples for configuration you manage. Agent Bar never edits Claude Code or
Codex configuration files and never registers itself with either client. The examples use the app-bundle
helper at `/Applications/Agent Bar.app/Contents/Helpers/agentbar`. Before app-bundle cutover, or when using
a separately installed helper, substitute `agentbar` on `PATH` (or its absolute path).

Keep any entry that passes `--allow-switch`, or points `AGENTBAR_CONFIG` at a config with
`mcp.allowSwitch: true`, in **user scope**. Never commit such an entry in a project-scoped `.mcp.json`:
project configs can come from untrusted repositories. Prefer `mcp.allowSwitch` in your own Agent Bar
config over the flag.

### Claude Code

To add a user-scoped stdio server yourself:

```sh
claude mcp add --scope user agentbar -- "/Applications/Agent Bar.app/Contents/Helpers/agentbar" mcp
```

Alternatively, add this project-scoped `.mcp.json` entry yourself:

```json
{
  "mcpServers": {
    "agentbar": {
      "type": "stdio",
      "command": "/Applications/Agent Bar.app/Contents/Helpers/agentbar",
      "args": ["mcp"]
    }
  }
}
```

To permit applied switches for a user-scoped server, append `--allow-switch` after `mcp` in the command
above. The default already allows registration and dry runs.

### Codex

Example entry for your `~/.codex/config.toml`:

```toml
[mcp_servers.agentbar]
command = "/Applications/Agent Bar.app/Contents/Helpers/agentbar"
args = ["mcp"]
```

The explicit switch opt-in variant replaces that entry with:

```toml
[mcp_servers.agentbar]
command = "/Applications/Agent Bar.app/Contents/Helpers/agentbar"
args = ["mcp", "--allow-switch"]
```

Use `args = ["mcp", "--read-only"]` for a session that can only read and plan. Restart the client's MCP
server after changing its arguments or the switch opt-in.

## Grants and switching

```text
agentbar mcp [--allow-switch | --no-allow-switch] [--read-only] [--refresh-interval <seconds>]
```

| Startup setting | Session grants |
| --- | --- |
| No opt-in | `read`, `agents:write` |
| Config `mcp.allowSwitch: true` | `read`, `agents:write`, `accounts:switch` |
| `--allow-switch` | `read`, `agents:write`, `accounts:switch`, overriding config |
| `--no-allow-switch` | `read`, `agents:write`, even if config enables switching |
| `--read-only` | Only `read`, even if config enables switching |

The Agent Bar config opt-in is:

```json
{
  "mcp": { "allowSwitch": true }
}
```

See the [example config](agentbar-config.example.json) and [configuration reference](cli.md#configuration).
Precedence is the explicit switch flag, then `mcp.allowSwitch`, then `false`. Only a boolean is accepted;
an invalid value records a policy issue and does not enable switching. The two switch flags conflict,
and `--read-only --allow-switch` is also a usage error. `peer` is never granted.

Grants are fixed at process startup. Other configuration is reloaded for each operation, but changing
`mcp.allowSwitch` takes effect only on the next server launch. If config cannot be loaded, startup warns
on stderr and resolves the grant using the flags and defaults; tool calls retry loading config and
report `config-unavailable` while it is unreadable.

All eight tools remain in `tools/list` for every grant. Their descriptions state the session's access.
After decoding arguments, the server checks the required scope before loading the operation's backend
or performing any usage fetch, lock, lease, audit, heartbeat or switch side effect.

MCP `switch_account` dry runs require only `read`, including under `--read-only`. `apply: true` requires
`accounts:switch`. Omitting `apply` always means `false`, regardless of
`accountPolicy.switching.dryRunByDefault`. This is intentionally different from HTTP, which requires
`accounts:switch` for both dry runs and apply.

A dry run changes no account, lease or environment. With `agents:write`, it may refresh the registered
agent's heartbeat and, when `logDryRuns` is enabled, append an audit record. Guards and recommendations
also refresh registered agents' heartbeats only with `agents:write`. Switch and unregister audits use
surface `mcp`.

For example, applying with the default grant returns this JSON-RPC result (the text block contains an
`ErrorDTO`; it has no `structuredContent`):

```json
{
  "jsonrpc": "2.0",
  "id": 7,
  "result": {
    "content": [{
      "type": "text",
      "text": "{\"detail\":\"switch_account apply requires the accounts:switch grant (agentbar mcp --allow-switch or mcp.allowSwitch)\",\"error\":\"insufficient-scope\",\"requiredScope\":\"accounts:switch\",\"schemaVersion\":1}"
    }],
    "isError": true
  }
}
```

Registration, heartbeat and unregister calls under `--read-only` similarly return `insufficient-scope`
with `requiredScope: "agents:write"` and leave the registry unchanged.

## Tool reference

Every input schema is an object with `additionalProperties: false`. Unknown keys, including unknown
nested keys in write requests, are rejected. Missing `arguments` means `{}`. Read arguments are optional
unless marked required; present read fields cannot be `null`.

Common values:

- `role`: `planner`, `reviewer`, `executor`, `subagent`, `verify`, `experiment`; `plan`/`build`/`review` alias `planner`/`executor`/`reviewer`.
- `provider`: `claude`, `codex`, `grok`, `opencodego`.
- `agentId` (registration uses `id`): 1–48 characters, `^[a-z0-9][a-z0-9._-]{0,47}$`.
- `accountKey` (including read `current`): 1–32 characters, `^[a-z0-9][a-z0-9-]{0,31}$`.
- `include`: an array of at most four unique values from `agents`, `chains`, `peers`, `leases`.
  Peer and lease includes are reserved by the shared usage operation and currently add no data.

HTTP paths below are relative to `/api/v1`; MCP `agentId` maps to the HTTP query key `agent`.
The advertised schemas and the [OpenAPI DTO definitions](openapi/agentbar-v1.yaml) specify full field
constraints. Byte caps apply to re-encoded `arguments`.

| Tool | Arguments | Result DTO / core function | HTTP equivalent | Grant | Cap |
| --- | --- | --- | --- | --- | --- |
| `get_usage` | `role`, `agentId`, `provider`, `include` | `UsageDocument` / `usage(role:agentID:provider:include:)` | `GET /usage?role=&agent=&provider=&include=a,b` | `read` | 16 KiB |
| `list_accounts` | `provider` | `AccountsDocument` / `accounts(provider:)` | `GET /accounts?provider=` | `read` | 16 KiB |
| `recommend_account` | `role`, `agentId`, `current` | `RecommendationDocument` / `recommend(role:agentID:current:impliedHeartbeat:)` | `GET /recommend?role=&agent=&current=` | `read` | 16 KiB |
| `guard` | Required `agentId`; `role`, `current` | `GuardResult` / `guardCheck(agentID:role:current:impliedHeartbeat:)` | No route; use `/recommend` | `read` | 16 KiB |
| `switch_account` | Required `agentId`; `target` (`recommended` or account key), `provider`, `role`, `scope` (`agent` or `machine`), `apply` (default `false`), `overrideFloor`, `reason` (≤200 scalars), `allowInUse` | `SwitchResult` / `switchAccount` | `POST /accounts/switch` | Dry run: `read`; apply: `accounts:switch` | 16 KiB |
| `register_agent` | Required `name`, `origin`, `role`, `executor`; optional `id`, `avatar`, `currentTask`, `planner`, `current`, `pid`, `handoffFrom` (`RegisterAgentRequest`) | `Agent` (`AgentDTO`) / `register` | `POST /agents/register` | `agents:write` | 64 KiB |
| `heartbeat` | Required `agentId`; `currentTask`, `current`, `planner`, `executor` (`HeartbeatRequest`) | `HeartbeatResult` / `heartbeat` | `POST /agents/heartbeat` | `agents:write` | 64 KiB |
| `unregister_agent` | Required `agentId` (`UnregisterAgentRequest`) | `UnregisterAgentResult` / `unregister(_:surface:)` | `POST /agents/unregister` | `agents:write` | 16 KiB |

Model slots (`planner`, `executor`) contain `model`, `provider` and optional `accountKey`. The write
`current` object contains `provider` and optional `accountKey` / `accountId`; it differs from a read
tool's `current` account-key string. Use the account keys returned by Agent Bar.

These input examples are the `arguments` object. Output examples are **selected fields from the DTO**, not
complete responses or a single shared transcript; actual results depend on the configured accounts and
policy. `example-model` is a fictitious model name.

| Operation | Example input | Selected output fields |
| --- | --- | --- |
| Account usage | `{"role":"executor","include":["agents"]}` | `{"schemaVersion":1,"accounts":[{"accountKey":"codex-1","tier":"codex","floorPercent":15}],"agents":[]}` |
| Account listing | `{"provider":"codex"}` | `{"schemaVersion":1,"accounts":[{"accountKey":"codex-1","provider":"codex","canSwitchTo":true}]}` |
| Recommendation | `{"agentId":"example-agent","current":"codex-1"}` | `{"schemaVersion":1,"recommendedNext":{"action":"switch-account","accountKey":"codex-2","provider":"codex"}}` |
| Pre-run guard | `{"agentId":"example-agent","current":"codex-1"}` | `{"schemaVersion":1,"ok":false,"action":"switch-account","target":{"accountKey":"codex-2","provider":"codex","handoffRequired":false}}` |
| Switch dry run | `{"agentId":"example-agent","target":"recommended"}` | `{"schemaVersion":1,"applied":false,"scope":"agent","to":"codex-2","env":null,"lease":null,"refusal":null}` |
| Registration | `{"id":"example-agent","name":"Example task","origin":"MCP client","role":"executor","executor":{"model":"example-model","provider":"codex"},"current":{"provider":"codex","accountKey":"codex-1"}}` | `{"id":"example-agent","tier":"codex","expiresAt":"2026-10-24T12:10:00Z"}` |
| Agent heartbeat | `{"agentId":"example-agent","currentTask":"Check the next change"}` | `{"schemaVersion":1,"ok":true,"expiresAt":"2026-10-24T12:12:00Z","shouldSwitch":false}` |
| Unregister | `{"agentId":"example-agent"}` | `{"schemaVersion":1,"ok":true,"agentId":"example-agent","registered":true,"releasedLeases":[]}` |

## Account annotations

`list_accounts` and `get_usage` include `status` (`active`, `exhausted`, `disabled`, or null),
`expiresAt` (UTC date-time or null) and `note`. Note text is identity-redacted with the same scrubber
as every other API and MCP string: emails, home paths, token-like values and raw provider identities
are removed, and the remaining text is returned. The field is null when the account has no note.

`recommend_account`, `guard` and `switch_account` apply the same restrictions. Refusal codes
`account-disabled`, `account-expired` and `account-exhausted` are HTTP 422 and MCP `isError: true`,
with no retry hint. `overrideFloor` does not bypass them. Adding, removing and annotating accounts
stays on the CLI. Menu badges are deferred to ws/menubar.

## Agent lifecycle and guard decisions

1. Call `register_agent` at startup. Retain the returned `id` for subsequent calls.
2. Call `guard` before each unit of work. It defaults `role` and `current` from that registration.
   An unknown agent without an explicit `current` gets `unknown-agent`.
3. If `ok` is true, proceed. For `switch-account` or `switch-provider`, finish the atomic step and request
   `switch_account` with `target: "recommended"` and `apply: true` if the session has the switch grant,
   or arrange a handoff. Honor `handoffRequired`; a provider change needs a new agent/provider session.
   For `wait`, pause until `waitUntil`. If `leaseConflict` is true, resolve the claim before proceeding.
4. Send `heartbeat` every 120 seconds while running. Guard and recommendation calls can renew the TTL
   with the default grant, but keep the heartbeat loop for long units of work.
5. Call `unregister_agent` at exit to remove registration and release local leases.

`guard.ok` is exactly `action == "stay" && !leaseConflict`. Its action, urgency, reason, detail and
wait time come from the same recommendation outcome used by `recommend_account`. `current` gives the
current account's quota/floor evaluation; `target` reduces the recommendation to account key, provider
and handoff requirement when the action is not `stay` and a target is available (otherwise it is `null`).
The recommendation tool also returns the full fallback chain for planners. Follow the policy action
rather than hardcoding quota percentages.
`recommend_account` includes `modelHint` (`opus` for Claude, `best` otherwise; omitted on wait),
always includes `exhausted`, and includes `exhaustedReason` only when true (`all-at-floor`,
`all-unavailable` or `no-chain-accounts`), matching CLI and HTTP recommendation JSON.

The existing CLI `guard --provider --min-remaining` is a separate quota gate. A policy CLI adapter
(`guard --policy --json`) and an HTTP guard route are deferred.

Switch grants permit a request; all existing policy, credential, in-use, lock and lease checks still
apply. An allowed, applied switch may return a usable environment such as `env.CODEX_HOME` for the next
agent invocation. Agent Bar does not change an already-running client's environment or restart it.
Only a successful applied switch with `accounts:switch` preserves those environment paths. All other
tool results use the shared API identity redaction for emails, tokens, home paths and raw provider IDs.

## Protocol and result format

Supported versions are `2025-11-25`, `2025-06-18`, `2025-03-26` and `2024-11-05`. Initialization echoes a
supported version; any unknown older or newer version receives `2025-11-25`, which the client may accept
or disconnect from. `protocolVersion` must be a string. The server identifies itself as `agentbar` with
the app version (or `0.0.0-dev`) and advertises only `{"tools":{"listChanged":false}}` capabilities.

Initialize once before listing or calling tools. `ping` works even before initialization. The
`notifications/initialized` notification is accepted but is not required before the next tool request.
Only well-formed notifications receive no response; cancellation notifications are ignored. A message
without an `id` but with an invalid envelope (wrong `jsonrpc`, a non-string method or a method over
128 UTF-8 bytes) receives a JSON-RPC error with `id: null`, as JSON-RPC 2.0 requires.

Requests run sequentially in arrival order. Reads have a 30-second deadline and return a `timeout`
result when it expires. Work already started, such as a guard or recommendation's implied heartbeat,
may still finish afterwards, as on the HTTP API. Writes are never cancelled. EOF drains queued input
and exits successfully, including a final non-empty line without a newline.

| Version | Tool metadata and results |
| --- | --- |
| 2025-11-25 / 2025-06-18 | Tool and server titles, annotations, lean `outputSchema`, JSON text plus `structuredContent` |
| 2025-03-26 | Annotations and JSON text; no titles, `outputSchema` or `structuredContent` |
| 2024-11-05 | JSON text; no annotations, titles, `outputSchema` or `structuredContent` |

A successful `tools/call` result has one `content` block with `type: "text"`, the redacted DTO JSON in
`text`, and `isError: false`. On newer versions, `structuredContent` is the same JSON object.
`outputSchema` checks required top-level keys and their types, allowing additional properties;
the OpenAPI schema remains the full DTO contract. `ErrorDTO` results are always text-only. A switch
policy refusal retains the `SwitchResult` shape, including `refusal.code`, and uses `isError: true`;
it also has `structuredContent` where supported.

Batch requests are rejected for **all** versions, including 2025-03-26. The list is not paginated;
`tools/list` with a non-null cursor is invalid. Static instructions describe the agent lifecycle.
Resources (including `agentbar://policy`), generated policy instructions, prompts and network MCP are
not implemented.

## Errors and bounds

Protocol errors use JSON-RPC `error`. Tool validation, grants and service failures use a JSON-RPC
`result` with `isError: true`, allowing the agent to inspect the failure and correct its next call.

| Condition | Client observes |
| --- | --- |
| Invalid JSON, invalid UTF-8, BOM, raw NUL, envelope deeper than 16 | `-32700`, `id: null` |
| Oversized line, batch, invalid envelope, tools before initialization, repeated initialization | `-32600` |
| Unknown method, including resource/prompt methods | `-32601` |
| Invalid initialize params, missing tool name, non-object arguments, unknown tool, non-null list cursor | `-32602` |
| Internal encoding failure | `-32603` |
| Invalid tool key/type/value/depth or size | `isError` with `ErrorDTO` `invalid-request` or `payload-too-large` |
| Missing grant | `isError` with `insufficient-scope` and `requiredScope`, before side effects |
| Unknown agent or unavailable/busy/full registry, unavailable usage/config | `isError` with the same `ErrorDTO` as HTTP |
| Read deadline exceeded | `isError` with `ErrorDTO` `timeout`; session stays open |
| Policy, switch lock or adapter refusal | `isError` with `SwitchResult.refusal`, including the refusal code |

Limits match the HTTP argument decoders and add a bounded protocol envelope:

| Input | Limit |
| --- | --- |
| Raw line | 1 MiB (1,048,576 bytes) |
| Envelope nesting | 16 levels |
| String request ID / method | 128 UTF-8 bytes each |
| Tool name | 64 UTF-8 bytes |
| Re-encoded arguments | 16 KiB, or 64 KiB for registration and heartbeat |
| Argument nesting / individual strings | 6 levels / 48 KiB UTF-8; individual fields can be stricter |
| Typed read query values | Non-empty, at most 1,024 UTF-8 bytes, plus identifier/enum constraints |

IDs must be strings or integers; null, boolean, floating-point and composite IDs are invalid. Valid
request IDs are echoed exactly. Invalid IDs and unparseable requests receive `id: null`. Oversized
lines receive `-32600` with `data.maxBytes: 1048576`; the server discards through the next newline and
continues serving. LF and CRLF are accepted, and empty/whitespace-only lines are skipped. Stdout
responses are each one newline-terminated JSON object. There is no MCP rate limiter.

## ACP editors

ACP connects an editor to a coding agent: sessions, prompts, streamed updates, permissions and
filesystem/terminal callbacks. Agent Bar supplies quota and account-policy tools; it has no prompt
session or editor work to perform. Implementing an ACP server would require pretending to be a coding
agent, while implementing an ACP client would make Agent Bar drive other agents.

Use MCP forwarding instead. In an ACP editor such as Zed, configure Agent Bar as an MCP/context server
using the helper command and arguments above. ACP `session/new` carries the editor's `mcpServers` to
the coding agent; an agent that supports forwarded MCP servers can then use these tools. This depends
on the editor and agent's forwarding support. The existing upstream `GrokRPCClient` consumes Grok ACP
for usage probing and is unrelated. No ACP implementation is added here. Revisit this only if a standard
ACP quota or guard extension appears.

## Troubleshooting

- Inspect the client's captured **stderr** for the startup grant notice, configuration warnings and
  CLI errors. Stdout is exclusively protocol JSON; wrappers must keep banners and logs off stdout.
  MCP startup skips plugin refresh to avoid plugin output corrupting the stream.
- If apply is refused for scope, check the startup grant and restart with `--allow-switch` or the
  config opt-in. `--no-allow-switch` and `--read-only` override config. Policy refusals require resolving
  the reported policy/lock/lease condition; a grant alone does not bypass it.
- If configuration is unreadable, fix it and retry the tool. `ping` continues working; the backend
  reloads config per call. Restart as well if the session's grant needs to change.
- Usage observations share the HTTP backend's cache: `--refresh-interval <seconds>` sets its TTL,
  default 60. Use `0` to disable caching; values must be finite and non-negative. Applied switches always
  fetch live usage. Sequential processing means a slow read can delay a later ping until its deadline.
- EOF exits `0`; invalid/conflicting arguments exit `64`; unavailable startup state exits `69`; a closed
  or failed stdout write exits `74`. Tool errors do not terminate the process. See [CLI exit codes](cli.md#exit-codes).
- Agent Bar's Claude usage probes use `--strict-mcp-config` and do not load this MCP server, avoiding
  recursive probing through the user's MCP setup.

See the [work provider exclusion policy](configuration.md#work-provider-exclusions) for the default
Grok exclusion, effective role order and explicit re-enablement.

HTTP callers use `/api/v1/recommend`; there is no HTTP guard route. Both transports share the same policy.
