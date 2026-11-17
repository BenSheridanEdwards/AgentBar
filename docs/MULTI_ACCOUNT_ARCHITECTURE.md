---
summary: "Agent Bar architecture: multi-account usage, a 15% floor with a fallback ranking, agent-safe account switching, an agent registry, one shared core service for the menu bar, MCP, CLI and the /api/v1 HTTP API, two-Mac coordination over Tailscale, security hardening, and side-by-side rollout next to upstream CodexBar."
read_when:
  - Designing or reviewing Agent Bar multi-account support across Claude, Codex, Grok, and OpenCode Go
  - Implementing `agentbar accounts ...`, `agentbar agents ...`, `agentbar guard`, `agentbar mcp`, or `agentbar serve`
  - Changing the Agent Bar API (/api/v1) or docs/openapi/agentbar-v1.yaml
  - Changing Agent Bar identity (bundle ID, Keychain prefix, config dir, port, updater) or rolling it out to a Mac
  - Working on Mac mini / Mac Studio coordination over Tailscale
---

# Agent Bar - Multi-Account Architecture

| Field | Value |
| --- | --- |
| Status | **Draft 2**, proposed; revised 2026-10-23 with Ben's decisions. Policy defaults fixed by Ben are in [Policy](#policy). Decisions (a), (b), and (c) are **DECIDED** (Ben, 2026-10-23 16:01 BST): sub-agents rank OpenCode Go last but always allowed; planners fall back to OpenCode Go; Codex switches default to per agent with its own `CODEX_HOME`. Both options remain supported through config. The [1 Nov work policy](#policy) always excludes Grok; it cannot be opted back in. Decision (d), cutover takes over the `codexbar` name and port, is **DECIDED**. Decision (e) remains **PENDING BEN** in [Open decisions](#open-decisions). |
| Product | **Agent Bar**: private, proprietary macOS menu bar app, CLI (`agentbar`), MCP server (`agentbar`), and HTTP API (Agent Bar API, `/api/v1`) |
| Repository | [BenSheridanEdwards/AgentBar](https://github.com/BenSheridanEdwards/AgentBar) (private). Derived from upstream [steipete/CodexBar](https://github.com/steipete/CodexBar); see [Licensing](#licensing). |
| API spec | [docs/openapi/agentbar-v1.yaml](openapi/agentbar-v1.yaml) (OpenAPI 3.1). The spec and this document must agree; if they differ, fix both in the same PR. |
| Date | 2026-10-24 (ws/api and ws/mcp implementation status) |
| Supersedes | Draft 1 of this file (the CodexBar-MultiAccount ADR). Builds on upstream [claude-multi-account-and-status-items.md](claude-multi-account-and-status-items.md) and the managed Codex accounts in [codex.md](codex.md) / [cli.md](cli.md#managed-codex-accounts-macos). |
| Inputs | Ben's requirements (2026-10-23); Security's static review of upstream v0.80.0 (`~/vet/codexbar/summary.md`); the read-only inventory of the Mac mini and Mac Studio; upstream closed-unmerged PRs [#3742](https://github.com/steipete/CodexBar/pull/3742) and [#4738](https://github.com/steipete/CodexBar/pull/4738) (Grok managed accounts) |

Naming rule: this document says **Agent Bar** for the product. It says **CodexBar** only for upstream code, upstream
state on Ben's Macs, or the upstream app. Swift module names (`CodexBarCore`, `CodexBarCLI`, `CodexBar`) stay until
the deep rename follow-up; see [Identity](#identity-and-side-by-side-install).

Implementation status: [Security hardening](#security-hardening) records the hardening commits and opt-in H5
config migration. [Local switching](#wsswitching-switches-locks-audit-leases-local) is implemented through the CLI
and bridge, including leases and persisted post-checks. [Agent registration](#wsagents-registry) now uses a
persistent file registry through the CLI and service. [HTTP API](#agent-bar-api-apiv1), scoped token management
and `serve.port` are implemented. [MCP](mcp.md) now exposes the eight tools over stdio with scoped grants,
shared API DTOs and static instructions. Menu integration, policy guard CLI, peer sync and rollout remain their
respective workstreams' target design.

## Table of contents

1. [Summary](#summary)
2. [Context and requirements](#context-and-requirements)
3. [Decision](#decision)
4. [Policy](#policy)
5. [What upstream has today](#what-upstream-has-today)
6. [Identity and side-by-side install](#identity-and-side-by-side-install)
7. [Shared core service layer](#shared-core-service-layer)
8. [Unified account model](#unified-account-model)
9. [Policy engine](#policy-engine)
10. [Agent registry](#agent-registry)
11. [Switching and switch safety](#switching-and-switch-safety)
12. [Agent interface (MCP, CLI, guard)](#agent-interface)
13. [Agent Bar API (/api/v1)](#agent-bar-api-apiv1)
14. [Two machines over Tailscale](#two-machines-over-tailscale)
15. [Menu bar](#menu-bar)
16. [Security hardening](#security-hardening)
17. [Configuration](#configuration)
18. [Rollout and coexistence](#rollout-and-coexistence)
19. [Licensing](#licensing)
20. [Workstream plan](#workstream-plan)
21. [Testing and safety rules](#testing-and-safety-rules)
22. [Open decisions](#open-decisions)
23. [Risks to verify](#risks-to-verify)

---

## Summary

Agent Bar runs on both of Ben's Macs (Mac mini and Mac Studio). On each Mac it:

- shows usage for **every** signed-in account: Claude ×2, Codex ×2, Grok ×2 (soon 1), and OpenCode Go;
- keeps every floored account above a **configurable floor (default 15% remaining of the binding window)**, so no
  account is driven to zero;
- recommends the next account along a **per-role preference ranking**. The effective executor order is Codex 1,
  Codex 2, then OpenCode Go last. This is a ranking, not a block. OpenCode Go is a paid subscription that any agent may use at any
  time, with no approval and no floor. For sub-agents it ranks last but is always allowed (**DECIDED** (a));
  ranking it first remains a config option;
- tells planners to **fall back** to OpenCode Go when both Claude accounts are low; waiting remains a per-role
  `onExhausted` config option;
- lets agents and Ben switch accounts (from the menu bar, CLI, MCP, or HTTP), safely and with an audit trail. A switch
  has a `scope`: `agent` (that agent's own `CODEX_HOME`) or `machine` (the Mac's active account). The machine-wide
  active account always exists; Codex agents default to `scope: agent`, using their own `CODEX_HOME` (**DECIDED** (c));
- keeps a registry of every agent (avatar, name, origin, machine, current task, planner slot, executor slot, tier),
  shared between the two Macs over Tailscale;
- serves one data model through one Swift service (`AgentBarService`) to the menu bar, the `agentbar` CLI, the
  `agentbar` MCP server, and the versioned Agent Bar API (`/api/v1`), which FLEET reads with a read-only token.

Agent Bar installs next to upstream CodexBar 0.80.0 with its own identity (`agentbar`, port 8765) and never touches
upstream state. Once Agent Bar has proven itself, and only with Ben's explicit approval, cutover removes upstream from
`/Applications` and Agent Bar **takes over the `codexbar` CLI name and upstream's serve port 8080** (decided by Ben,
2026-10-23). Bundle ID, Keychain prefix, and config dir stay Agent Bar's own. A rollback path restores upstream
CodexBar 0.80.0, its name, and its port.

---

## Context and requirements

### Subscriptions and roles

| Provider | Accounts | Used by | Notes |
| --- | --- | --- | --- |
| Claude | 2 | Planner and reviewer agents (Claude Code on Opus) | Multi-account through claude-swap (`cswap`), already enabled on both Macs (`claudeSwapEnabled`) |
| Codex | 2 | Main executor agents | Upstream managed Codex accounts (per-account `CODEX_HOME`) |
| Grok | 2, soon 1 | Reserved for Grok Bot; excluded from work | Upstream has token accounts only; managed homes would be new |
| OpenCode Go | 1, paid | Last-resort executor tier; any agent or sub-agent at any time (last but always allowed for sub-agents: **DECIDED** (a)) | Upstream token accounts (`tokenAccounts`) on both Macs |

### Machines (read-only inventory, 2026-10-23)

| | Mac mini | Mac Studio |
| --- | --- | --- |
| macOS | 26.7.1 | 15.8 |
| Upstream app | CodexBar 0.80.0, `/Applications/CodexBar.app`, `com.steipete.codexbar`, direct download / Sparkle (not the Homebrew cask) | Same |
| `codexbar` on PATH | No (bundled `Contents/Helpers/CodexBarCLI` present) | No |
| `serve` / LaunchAgent | None listening, none installed | None |
| Upstream state | `~/.config/codexbar/config.json` (0600) plus backups `config.json.bak-before-cswap`, `config.json.bak-before-ocgo-accounts`; `~/.codexbar/claude-oauth-cache.lock`; `~/Library/Application Support/CodexBar`; prefs `com.steipete.codexbar.plist`; group container `Y5PE65HELJ.com.steipete.codexbar`; Keychain service `com.steipete.codexbar.cache` (seen on the mini) | Same layout |
| Enabled providers | codex, claude (`claudeSwapEnabled`), opencodego (`tokenAccounts`) | Same |

### Hard constraints

From `AGENTS.md`:

- Never trigger macOS Keychain prompts in tests or background work. Use `KeychainNoUIQuery` and the background
  `ProviderInteractionContext`. No live provider probes or real-account reads unless Ben asks.
- Keep provider data siloed: no identity or plan field from one provider is shown on another.
- Prefer sequential awaits or a drained `withThrowingTaskGroup` over sibling `async let` when one child is optional.
- `@Observable` models with `@State` / `@Bindable`; test menus through state seams, not live `NSStatusBar`.

From Ben:

- Nothing installs over, or runs against, Ben's real credentials until he approves.
- Tokens are never copied between machines.
- FLEET is read-only. Switching stays with the agents (and Ben).

---

## Decision

1. **Own identity, side by side; takeover of name and port at cutover.** Agent Bar ships as
   `com.bensheridanedwards.agentbar` with its own CLI name (`agentbar`), Keychain prefix, config dir, defaults suite,
   app group, port (8765), and no upstream updater. All baked-in identity strings move behind one `ProductIdentity`
   type. Deep module renames come later. At cutover (Ben's approval), Agent Bar adds a `codexbar` alias for its CLI
   and moves `serve` to upstream's port 8080; bundle ID, Keychain prefix, and config dir do not change (see
   [Cutover](#cutover-per-mac-with-bens-approval)).
2. **One shared core service.** `AgentBarService` (new `AgentBarKit` library target) is the only producer of
   accounts, usage, floor state, chains, recommendations, agents, leases, and peers. The menu bar, CLI JSON, MCP
   server, and HTTP API are thin adapters over it.
3. **Provider-neutral account projection plus a pure policy engine.** `AccountInventoryBuilder` projects existing
   upstream sources into `AccountUsageView`; `AccountPolicyEngine` computes binding window, floor, rank, `allowedNow`,
   and `recommendedNext`. No I/O, injected clock, exhaustive unit tests.
4. **Credentials stay where their owners keep them.** Codex tokens live in per-account CLI homes; Claude in
   claude-swap. Any secret Agent Bar itself holds goes into per-account Keychain items; config holds metadata and
   Keychain references only. This is the target storage policy: [H5](#verified-findings-and-fixes) and the
   [credential audit](#credential-audit-follow-ups) list the remaining file stores and the CLI-owned `auth.json`
   exception. Agent Bar must not copy refresh tokens between machines.
5. **Every switch has a `scope`: `agent` or `machine`.** `scope: agent` starts the agent's next process with its own
   home (`CODEX_HOME`, later `GROK_HOME`). `scope: machine` rewrites the Mac's active account (Codex promote into
   `~/.codex`, `cswap --switch-to`) and needs stricter in-use checks. The machine-wide active account always exists
   (it is what unscoped processes and the menu bar use). Which scope an agent's Codex switch gets when it does not say
   is the config setting `switching.defaultScope.codex` (default `agent`, own `CODEX_HOME`, **DECIDED** (c)). Dry-run by
   default; applied switches take a lock and are audited.
6. **Agent registry with heartbeat and TTL**, per machine, replicated read-only to the peer Mac over Tailscale.
7. **Leases with TTL** stop both Macs piling onto the same account.
8. **Every HTTP route needs a bearer token, including loopback, `/health` and static web UI assets.** Tokens are
   scoped (`read`, `agents:write`, `accounts:switch`, `peer`), come from env or a 0600 file (never argv), and the
   server binds the Tailscale IP only by default. The optional `--web-ui` is off by default; its static HTML and
   icons require `read` scope too.

### Consequences

**Positive**

- Agents get one call (`recommend_account` / `guard`) that encodes Ben's floor and ranking, so no agent can burn an
  account to zero by accident.
- Every surface shows identical numbers because they share one service and one set of DTOs.
- Existing upstream switch code (Codex promotion transaction, claude-swap contract) is reused unchanged.
- Agent Bar can be installed, tested, and rolled back without touching upstream CodexBar until cutover; after
  cutover, rollback restores upstream from the kept app bundle and its untouched state.
- Each decided default ((a) sub-agent ranking, (b) planner wait or fall back, (c) switch scope) is a config value
  read by the policy engine and switcher, so either option remains supported and tested without a code change.

**Costs**

- More usage requests per refresh (one per account). Upstream already caps the Codex menu fan-out at 6; the service
  reuses one cache with a refresh interval.
- Fork divergence. New code lives in the fork-only `AgentBarKit` target and `ProductIdentity`, and upstream route
  shapes stay unchanged, so upstream merges stay manageable.
- `serve` now reads bounded POST bodies, extending the upstream GET-only transport. Mitigations are in
  [Security hardening](#security-hardening).
- In-use detection is best-effort. Upstream deliberately does not read other processes' environments
  ([agent-sessions-design.md](agent-sessions-design.md#privacy-and-safety)), so the registry fills the gap only for
  cooperating agents.

**Neutral**

- Provider switches (Codex → OpenCode Go) are task handoffs, not hot swaps. Agent Bar recommends and records
  them; the agent or its orchestrator starts the new process.

### Alternatives considered

| Alternative | Why not |
| --- | --- |
| An Agent Bar vault holding every provider's OAuth refresh tokens and injecting them | Creates a second copy of each refresh token next to the CLI's own copy (rotation hazards), and adds Keychain prompt risk. Rejected. Keychain storage is limited to secrets Agent Bar already owns (API keys, cookies, token accounts, app helper token). Scoped API tokens use a private digest file. |
| Hot-swapping credentials under running agents | Running CLIs cache identity and may write rotated tokens back (Codex), or change identity mid-run (Claude Code re-reads its Keychain item). Rejected. |
| Hard-blocking providers outside the chain | Ben's chain is a preference ranking. Blocking would stop sub-agents from using OpenCode Go. Rejected. |
| Separate per-surface logic (CLI, HTTP, MCP each computing policy) | They would drift. Rejected for one `AgentBarService`. |
| Shared credentials across the two Macs (sync `auth.json`) | Refresh-token rotation makes two copies invalidate each other and can revoke the whole session. Rejected; each Mac signs in on its own. |
| A central coordinator on one Mac | One Mac offline would stop the other. Rejected for symmetric peers where each Mac owns its own agents and leases. |
| Separate per-provider stores and refresh loops (as in #3742/#4738) | Upstream closed #4738 for adding "a separate Grok account store, credential-home lifecycle, refresh loop and menu cache". This design keeps one projection and one principal-bound owner per account. |
| Policy in each agent's prompt | Not enforceable, drifts, can't see other agents. Rejected. |
| Hooks (`quota_low`) to drive switching | Edge-triggered; can't answer "what should I use now?". Hooks stay for notifications. |

---

## Policy

Every default here is configurable (see [Configuration](#configuration)).

Grok is never used for work; Ben’s Grok subscription is reserved for Grok Bot (1 Nov 2026).
`policy.excludedProviders` defaults to `["grok"]`.
Exclusions still block recommendations and switches; floor overrides never bypass them.
See [Work provider exclusions](configuration.md#work-provider-exclusions) for configuration and precedence.

| # | Decision | Default |
| --- | --- | --- |
| P1 | **Floor.** Remaining % of the **binding window**: the tighter (lowest remaining) of the account's session and weekly windows. At or below the floor, an agent must move off that account at its next safe boundary. No floored account may reach zero. | `switchFloorPercent: 15`, per-provider override |
| P2 | **Effective executor ranking.** Codex 1 → Codex 2 → OpenCode Go. OpenCode Go follows Codex when they are unavailable. | `roles.executor.chain` |
| P3 | **Ranking, not a block.** The chain drives `recommend` and automatic fallback only. An explicit choice of any allowed account works. | n/a |
| P4 | **OpenCode Go is a paid subscription with no restrictions.** Any agent or sub-agent may use it at any time: no approval, no floor, in every role and at any chain position. In the executor chain it ranks last; for sub-agents its position is P6. Its usage is tracked and shown like every other account. **Zero rule:** because it has no floor, P1 cannot stop it reaching zero; instead Agent Bar warns at 10% remaining (menu, `guard` `warnings`) and, at 0, marks it `exhausted` and stops recommending it, while an explicit choice still works. Whether to add a soft OpenCode Go floor is open question Q16. | `providers.opencodego: {unrestricted: true, floorPercent: null, requiresApproval: false, warnPercent: 10}` |
| P5 | **Planners and reviewers** use Claude 1 → Claude 2, then OpenCode Go. **DECIDED** (b): default `fallback`; waiting for reset remains configurable. | `roles.planner.onExhausted`, `fallbackChain`, optional `maxWaitMinutes` |
| P6 | **Sub-agents** have their own chain. OpenCode Go ranks **last but always allowed** (no approval, no floor). **DECIDED** (a), Ben, 2026-10-23 16:01 BST. **Default: last but always allowed.** Ranking it first remains supported through config. | `roles.subagent.chain` (stored default: codex-1 → codex-2 → claude-1 → claude-2 → opencodego → opencodego-2) |
| P7 | **Exhaustion.** If nothing in a role's chain (and, with `onExhausted: "fallback"`, its fallback chain) is usable, `recommend` returns `action: "wait"` with `waitUntil`, the earliest time an account becomes eligible. | n/a |
| P8 | **Agent registry with heartbeat and TTL**, shown in the menu bar on both Macs. | `agents.ttlSeconds: 600` |
| P9 | **Leases.** Concurrent claims are unlimited; claims expire. Legacy `leases.maxClaimsPerAccount` is deprecated and ignored. | `leases.ttlSeconds: 600` |
| P10 | **Switch scope.** Every switch carries `scope: agent` (the agent's own `CODEX_HOME`) or `scope: machine` (rewrite `~/.codex`, the Mac's active account). The machine-wide active account always exists and the menu bar always switches it. When an agent omits `scope`, the provider default applies. **DECIDED** (c), Ben, 2026-10-23 16:01 BST: **Codex defaults to `agent`**, its own `CODEX_HOME`; machine-wide remains a config option. Claude defaults to `machine` (the only scope claude-swap supports today). | `switching.defaultScope: {codex: "agent", claude: "machine", grok: "agent"}` |
| P11 | **Name and port at cutover** (**DECIDED**, Ben, 2026-10-23). Before cutover: `agentbar`, port 8765, side by side with upstream. At cutover: Agent Bar takes over `codexbar` (alias to its own CLI) and upstream's port 8080. Bundle ID, Keychain prefix, and config dir stay Agent Bar's. Gated on Ben's explicit approval; rollback kept. | `serve.port` (8765 → 8080 at cutover) |

---

## What upstream has today

Audit of this repository at `07765bf1e` (upstream CodexBar plus the draft 1 doc).

### Managed Codex accounts

| Concern | Today |
| --- | --- |
| Registry | `~/Library/Application Support/CodexBar/managed-codex-accounts.json`, `FileManagedCodexAccountStore.defaultURL()` (`Sources/CodexBarCore/ManagedCodexAccountStore.swift:173`), schema v3 |
| Per-account homes | `managed-codex-homes/<UUID>/auth.json`, created by `ManagedCodexHomeFactory` (`Sources/CodexBar/ManagedCodexAccountService.swift`) / `CLICodexManagedHomeFactory` (`Sources/CodexBarCLI/CLICodexAccountsCommand.swift`) |
| Atomic writes | `CredentialFileWriter.writePrivate` (`Sources/CodexBarCore/CredentialFileWriter.swift:29`): 0700 staging dir, `O_CREAT\|O_EXCL` 0600 file, fsync, `rename(2)` |
| Lock | `ManagedCodexAccountLock` (`Sources/CodexBarCore/ManagedCodexAccountLock.swift`): `O_NOFOLLOW`, owner/link checks, `flock(LOCK_EX\|LOCK_NB)`, re-entrant via `@TaskLocal` |
| Live identity | `DefaultCodexSystemAccountObserver`, `DefaultCodexAccountReconciler`, `CodexIdentityMatcher` |
| Display selection | `CodexActiveSource` (`Sources/CodexBarCore/Config/CodexActiveSource.swift`). Selecting a menu row changes only this, not `~/.codex/auth.json`. |
| System switch | `codex-accounts promote` → `CodexAccountPromotionTransaction` (preserve displaced live auth, verify, atomic swap; app restarts the Codex app-server daemon) |
| All-account usage | App: `refreshCodexVisibleAccountsForMenu` (capped at 6), persisted to `codex-account-snapshots.json`. CLI: `usage --all-accounts`. |

The table above is the upstream audit at `07765bf1e`. The current Agent Bar layout is
`~/Library/Application Support/Agent Bar/managed-codex-accounts.json` and
`~/Library/Application Support/Agent Bar/managed-codex-homes/<UUID>/`.
`agentbar codex-accounts add` and `agentbar codex-accounts remove --confirm` use that root.
An optional managed-record `label` is a local alias and does not create an `accounts[]` mapping.

### Claude

| Concern | Today |
| --- | --- |
| Ambient OAuth | `ClaudeOAuthCredentialsStore` (`Sources/CodexBarCore/Providers/Claude/ClaudeOAuth/ClaudeOAuthCredentials.swift`): env override → CodexBar cache (`com.steipete.codexbar.cache`) → `~/.claude/.credentials.json` → Claude Code Keychain item (read-only, gated) |
| Multi-account | Opt-in claude-swap / tcr adapter: `ClaudeSwapAccountReader` (`--list --json`, `--switch-to <slot> --json`), `ClaudeSwapListParser` (schema v1), projection to `ProviderAccountUsageSnapshot` with identity `claude-swap:<slot>` |
| Usage per account | From `cswap --list --json` (5h, 7d, scoped weekly). Upstream never reads cswap or Claude Code credential storage for this. |
| Switch | `UsageStore.switchClaudeSwapAccount` (`Sources/CodexBar/Providers/Claude/UsageStore+ClaudeSwapRefresh.swift`): serialized, never cancelled |

### Grok

| Concern | Today |
| --- | --- |
| Credentials | `GrokCredentialsStore` (`Sources/CodexBarCore/Providers/Grok/GrokAuth.swift`): `$GROK_HOME/auth.json` or `~/.grok/auth.json`; about 7-day tokens refreshed only by the `grok` CLI |
| Usage | ACP `_x.ai/billing` over `grok agent stdio` (`Sources/CodexBarCore/Providers/Grok/GrokRPCClient.swift:3-7,82`), then CLI-proxy credits REST, then grok.com. One Credits window. |
| Multi-account | Pasted token accounts only; no managed homes (both upstream attempts closed) |

### OpenCode Go

| Concern | Today |
| --- | --- |
| Credentials | `OPENCODE_API_KEY` / `providers[].apiKey`, opencode.ai cookies, "OpenCode Go accounts" token accounts, stored as **0600 plaintext** in `config.json` |
| Usage | `GET https://opencode.ai/zen/go/v1/usage` (5-hour / weekly / monthly), Console meters, local SQLite estimate (`dataConfidence: "estimated"`, never treated as real headroom) |

### Agent-facing surfaces

| Surface | Today |
| --- | --- |
| `codexbar usage --json` | `[ProviderPayload]` (`Sources/CodexBarCLI/CLIPayloads.swift`), `RateWindow` with computed `remainingPercent` (`Sources/CodexBarCore/UsageFetcher.swift:97`) |
| `codexbar serve` | GET only: `/`, `/icons/<name>.svg`, `/health`, `/usage`, `/cost`, `/accounts`, `/accounts/<id>`, `/dashboard/v1/snapshot`. No request bodies. Default `127.0.0.1:8080`, IPv4 only. Loopback data routes skip the bearer check (see [Security hardening](#security-hardening)). |
| `/accounts` | `{schemaVersion: 1, accounts: [{id, provider, source, label, active, identity?}]}`, no usage |
| `codexbar guard` | `--provider`, `--min-remaining` (10), `--window session\|weekly`; exit 0 / 1 / 69 / 64 (`Sources/CodexBarCLI/CLIGuardCommand.swift`) |
| Hooks | `quota_low`, `quota_reached`, ... (`Sources/CodexBarCore/Hooks/HookEvent.swift`) |
| Process discovery | `LocalAgentSessionScanner` (`Sources/CodexBarCore/LocalAgentSessionScanner.swift`): Codex/Claude/Pi processes plus cwd; never reads environments |

### MCP and ACP audit

The upstream audit searched `Sources/` for `mcp`, `MCP`, `modelcontextprotocol`, `jsonrpc`, `ACP`, and `agent stdio`.
These findings describe the inherited code before ws/mcp; Agent Bar's server is listed separately below.

| Finding | Where | What it is |
| --- | --- | --- |
| **No upstream MCP server.** | n/a | Upstream has no MCP server, tool registration or `mcp` subcommand to reuse. |
| **No ACP server.** | n/a | Neither upstream nor Agent Bar acts as an ACP agent or editor. |
| ACP **client** for Grok usage | `Sources/CodexBarCore/Providers/Grok/GrokRPCClient.swift:3-7,80-82,105-137` | Newline-delimited JSON-RPC 2.0 to `grok agent stdio`, calling the `_x.ai/billing` extension method |
| JSON-RPC client for Codex usage | `Sources/CodexBarCore/UsageFetcher.swift:1042` ("JSON-RPC helpers"); `Sources/CodexBarCore/CodexHomeScope.swift`; `Sources/CodexBarCore/Host/Process/RPCChildProcessTeardown.swift` | Talks to `codex app-server` |
| Child-process RPC plumbing | `Sources/CodexBarCore/Host/Process/RPCChildProcessOutput.swift`, `RPCChildProcessTeardown.swift`, `RPCRequestTimeout.swift` | Client-side pipes, output and teardown for spawned children; not reusable for a Foundation-only server reading its own stdin. |
| Bounded line splitter | `Sources/CodexBarCore/Host/Process/BoundedOutputBuffer.swift` (`BoundedLineBuffer`) | Module-internal framing with terminal overflow. The slicing approach informs `AgentBarKit/MCP/MCPLineFramer`, whose overflow recovery discards through the next newline and keeps serving. |
| Claude probe disables MCP | `Sources/CodexBarCore/Providers/Claude/ClaudeCLISession.swift:410-411`; `Sources/CodexBarCore/Providers/Claude/ClaudeUsageFetcher.swift:1187` | Passes `--strict-mcp-config` so user MCP servers don't load during PTY and non-PTY probes |
| ACP adapter process detection | `Sources/CodexBarCore/AgentSession.swift:408` | Classifies a running `claude-code-acp` process as a Claude session for display; not a protocol implementation |
| MCP OAuth state | `Sources/CodexBarCore/Providers/Claude/ClaudeOAuth/ClaudeOAuthCredentialModels.swift`, `ClaudeOAuthCredentials+SecurityCLIReader.swift:120,327-370`, `ClaudeOAuthDelegatedRefreshCoordinator.swift:256-271,535-553`; `Sources/CodexBarCore/Providers/Claude/ClaudeProviderDescriptor.swift:700,719` | Detects Claude Code Keychain items holding only `mcpOAuth` (an error case) |
| MCP tool names in transcripts | `Sources/CodexBarCore/SessionToolActivity.swift:22,35`, `Sources/CodexBarCore/SessionToolActivityParser.swift:36,64,81` | Classifies `mcp` tool calls in session logs for display |
| z.ai "MCP" quota window | `Sources/CodexBarCore/Providers/Zai/ZaiProviderDescriptor.swift:107,129` | A provider quota label, unrelated to the protocol |

The Grok ACP and Codex JSON-RPC clients remain unchanged. Agent Bar supplies a new Foundation-only MCP server
in `Sources/AgentBarKit/MCP/` and its stdio command in `Sources/CodexBarCLI/AgentBar/MCP/`; no MCP SDK dependency
was added. `SwitchSurface.mcp` is reused for switch and unregister audit records. See
[Agent interface](#agent-interface).

---

## Identity and side-by-side install

Upstream CodexBar 0.80.0 stays installed in `/Applications/CodexBar.app` on both Macs. Agent Bar must never read,
write, or update anything upstream owns, and must never auto-update from upstream's feed. The only exception is the
optional, Ben-run `agentbar migrate from-codexbar` ([Rollout](#per-mac-install-mini-first-then-studio) step 5), which
reads upstream's `config.json` (dry run first) and never writes it or reads upstream's Keychain item. At
[cutover](#cutover-per-mac-with-bens-approval), with Ben's approval, Agent Bar's rollout script quits upstream, moves
its app bundle aside (never deletes it), and takes over the `codexbar` name and port 8080; it still never writes
upstream's config, defaults, group container, or Keychain item, so rollback can restore it.

### Target identity

| Item | Upstream CodexBar | Agent Bar (side by side) | Agent Bar after cutover |
| --- | --- | --- | --- |
| App name / bundle | `CodexBar`, `/Applications/CodexBar.app` | `Agent Bar`, `/Applications/Agent Bar.app` (executable `AgentBar`) | Same |
| Bundle ID (release / debug) | `com.steipete.codexbar` / `.debug` | `com.bensheridanedwards.agentbar` / `.debug` | Same (unchanged) |
| Widget bundle ID | `com.steipete.codexbar.widget` | `com.bensheridanedwards.agentbar.widget` | Same |
| CLI command | `codexbar` (helper `Contents/Helpers/CodexBarCLI`) | `agentbar` (helper `Contents/Helpers/agentbar`) | `agentbar` **and** `codexbar`, both links to the same `Contents/Helpers/agentbar` |
| MCP server name | none | `agentbar` | Same |
| Keychain service prefix | `com.steipete.codexbar.cache` | `com.bensheridanedwards.agentbar` (`.cache`, `.accounts`, planned `.peers`); scoped API token digests use a private file | Same (unchanged) |
| Config dir | `~/.config/codexbar` (legacy `~/.codexbar`) | `~/.config/agentbar` (no legacy fallback) | Same (unchanged); the `codexbar` alias reads `~/.config/agentbar` too |
| Application Support / Caches | `~/Library/Application Support/CodexBar`, `.../com.steipete.codexbar`, `~/Library/Caches/CodexBar` | `~/Library/Application Support/Agent Bar`, `~/Library/Caches/Agent Bar` | Same |
| Defaults suite | `com.steipete.codexbar` | `com.bensheridanedwards.agentbar` | Same |
| App group | `Y5PE65HELJ.com.steipete.codexbar` | `<Ben's Team ID>.com.bensheridanedwards.agentbar` | Same |
| CloudKit container | `iCloud.com.steipete.codexbar` | `iCloud.com.bensheridanedwards.agentbar` (sync off by default) | Same |
| Serve port | 8080 (compiled default) | **8765** (compiled default) | **8080**, set by `serve.port` in config and the LaunchAgent; the compiled default stays 8765 |
| Updates | Sparkle, `https://raw.githubusercontent.com/steipete/CodexBar/main/appcast.xml`, EdDSA key `AGCY8w5...` | **Off.** No feed, no upstream key. Agent Bar's own feed is a later decision. | Same |
| Signing | Peter Steinberger Developer ID, Team `Y5PE65HELJ` | Ben's Developer ID (recommended, decision (e)) or ad-hoc for local dev | Same |
| Log subsystem | `com.steipete.codexbar` | `com.bensheridanedwards.agentbar` | Same |

**Does the takeover force any other identity change? No.** Checked against this tree: the CLI never branches on the
name it was invoked as (no `argv[0]` / `CommandLine.arguments[0]` use in `Sources/CodexBarCLI`), so a `codexbar` link
runs exactly the `agentbar` binary. Config, defaults, and Keychain names come from `ProductIdentity`, not from the
command name, and the Keychain ACL trusts the helper's real path (`Contents/Helpers/agentbar`), which a link does not
change. The port is a runtime option (`CLIServeCommand.swift:18,822`, `HTTPServerConfiguration.swift:8`), so 8080
needs a config value, not a rebuild. Bundle ID `com.bensheridanedwards.agentbar`, the Keychain prefix, and
`~/.config/agentbar` therefore stay. Consequences to accept: a script that runs `codexbar` after cutover gets Agent
Bar's state and rules (bearer token on every data route, Tailscale bind, `AGENTBAR_SERVE_TOKEN` / `AGENTBAR_CONFIG`; the
upstream `CODEXBAR_CONFIG` and `CODEXBAR_DASHBOARD_TOKEN` stay ignored), and a later `brew install codexbar` (the
upstream cask) would collide with the alias, so the cutover script refuses to overwrite a `codexbar` it did not
create.

### Where identity is baked in today

ws/identity routes every item below through one `ProductIdentity` enum
(`Sources/CodexBarCore/Identity/ProductIdentity.swift`, new) and one `Scripts/product-identity.env` read by the
packaging scripts. Each step must keep the build green.

**Packaging and release (must change, highest risk of clashing):**

| File:line | What |
| --- | --- |
| `Scripts/package_app.sh:18,22` | Default `APP_TEAM_ID=Y5PE65HELJ` and `Developer ID Application: Peter Steinberger (Y5PE65HELJ)` |
| `Scripts/package_app.sh:278,282` | `BUNDLE_ID="com.steipete.codexbar"` / `.debug` |
| `Scripts/package_app.sh:279` | `FEED_URL="https://raw.githubusercontent.com/steipete/CodexBar/main/appcast.xml"` → empty |
| `Scripts/package_app.sh:280` | `AUTO_CHECKS=true` → `false` |
| `Scripts/package_app.sh:286-289` | Ad-hoc builds already blank the feed and disable checks (keep) |
| `Scripts/package_app.sh:290,292` | Widget bundle ID and `APP_GROUP_ID` derived from the above |
| `Scripts/package_app.sh:307` | Release-only branch keyed on the upstream bundle ID and Team ID |
| `Scripts/package_app.sh:315,324` | App group and `iCloud.${BUNDLE_ID}` entitlements |
| `Scripts/package_app.sh:367-370` | `CFBundleName`, `CFBundleDisplayName`, `CFBundleExecutable` = `CodexBar` |
| `Scripts/package_app.sh:377` | `NSHumanReadableCopyright` carries upstream's copyright line; replace with Agent Bar's (upstream notice goes to THIRD_PARTY_NOTICES.md) |
| `Scripts/package_app.sh:378` | `SUFeedURL` → removed |
| `Scripts/package_app.sh:379` | `SUPublicEDKey` (upstream key `AGCY8w5vHirVfGGDGc8Szc5iuOqupZSh9pMj/Qs67XI=`) → removed |
| `Scripts/package_app.sh:380` | `SUEnableAutomaticChecks` → false |
| `Scripts/package_app.sh:387` | UTType `com.steipete.codexbar.menu-layout-item` (also `Sources/CodexBar/MenuBarLayoutEditor.swift:8`) |
| `Scripts/package_app.sh:563` | CLI helper installed as `Contents/Helpers/CodexBarCLI` |
| `Package.swift:207` | `ENABLE_SPARKLE` define. Keep the code path but compile it out for Agent Bar until it has its own feed. |
| `.github/release.json:2-4,10` | Upstream app name, repo, bundle ID, Sparkle key. Agent Bar must not run upstream's release workflow; replace or disable. |
| `Scripts/test_package_info_plist.sh`, `Scripts/test_package_signing.sh`, `Scripts/check-release-assets.sh`, `Scripts/compile_and_run.sh`, `Scripts/cloudkit/deploy_schema.sh`, `.github/scripts/verify-macos.py` | Tests and helpers asserting upstream IDs; update with the above |

**Runtime identity (must change to avoid sharing upstream state):**

| File:line | What |
| --- | --- |
| `Sources/CodexBarCore/AppGroupSupport.swift:7` | `defaultTeamID = "Y5PE65HELJ"` |
| `Sources/CodexBarCore/AppGroupSupport.swift:9-10` | Legacy `group.com.steipete.codexbar` IDs (migration source; Agent Bar must not migrate from them) |
| `Sources/CodexBarCore/AppGroupSupport.swift:43` | Group ID base hardcoded to `\(teamID).com.steipete.codexbar`; derive from bundle ID |
| `Sources/CodexBarCore/AppGroupSupport.swift:114` | `Application Support/CodexBar` fallback |
| `Sources/CodexBarCore/KeychainCacheStore.swift:44-45` | Keychain service `com.steipete.codexbar.cache`, label `CodexBar Cache` |
| `Sources/CodexBarCore/KeychainCacheStore+ApplicationPaths.swift:72` | ACL trusts `Contents/Helpers/CodexBarCLI` |
| `Sources/CodexBarCore/Providers/Claude/ClaudeOAuth/ClaudeOAuthCredentials.swift:93,99` | Defaults domain `com.steipete.codexbar` for OAuth tombstones |
| `Sources/CodexBarCore/Providers/Claude/ClaudeOAuth/ClaudeOAuthKeychainPromptMode.swift:24-25` | Release/debug defaults domains |
| `Sources/CodexBarCore/Providers/Claude/ClaudeOAuth/ClaudeOAuthPendingCacheClearStore.swift:85` | `~/.codexbar` lock directory (the `claude-oauth-cache.lock` seen on the Macs) |
| `Sources/CodexBarCLI/CLIHelpers.swift:213-214,259` | CLI reads the app's defaults from `com.steipete.codexbar(.debug)` |
| `Sources/CodexBarCLI/CLIConfigPreferences.swift:69` | `--defaults-domain` help default |
| `Sources/CodexBarCore/Config/PreferencesDocument.swift:15-16` | Import notification name and defaults domain |
| `Sources/CodexBarCore/Config/CodexBarConfigStore.swift:146,153,160` | `$XDG_CONFIG_HOME/codexbar`, `~/.config/codexbar`, legacy `~/.codexbar` |
| `Sources/CodexBarCore/Config/CodexBarConfigStore.swift:28`; `Sources/CodexBarCLI/CLIServeCommand.swift:774`; `Sources/CodexBar/HTTPServerController.swift:95` | **Identity-bearing env vars.** `CODEXBAR_CONFIG` overrides the config path, so an exported value in Ben's shell would point Agent Bar at upstream's `config.json`; `CODEXBAR_DASHBOARD_TOKEN` would share upstream's serve token. Agent Bar reads `AGENTBAR_CONFIG` and `AGENTBAR_SERVE_TOKEN` instead and ignores both upstream names. |
| `Sources/CodexBar/Sync/CloudSyncEngine.swift:434` | CloudKit container `iCloud.com.steipete.codexbar` |
| `Sources/CodexBar/Sync/CloudSyncPersistence.swift:157`, `Sources/CodexBar/PlanUtilizationHistoryStore.swift:325`, `Sources/CodexBarCore/OpenAIDashboardModels.swift:426` | `Application Support/com.steipete.codexbar/...` directories |
| `Application Support/CodexBar` directory name | `Sources/CodexBarCore/ManagedCodexAccountStore.swift:177`, `Sources/CodexBar/ManagedCodexAccountService.swift:73`, `Sources/CodexBarCore/TokenAccounts.swift:227`, `Sources/CodexBarCore/CookieHeaderCache.swift:941`, `Sources/CodexBarCore/Logging/FileLogHandler.swift:11`, `Sources/CodexBarCore/ProviderSessionStoreFile.swift:26`, `Sources/CodexBarCore/Plugins/UserProviderPlugins.swift:85`, `Sources/CodexBarCore/Providers/Claude/ClaudeStatusProbe.swift:1426`, `Sources/CodexBarCore/Providers/Claude/ClaudeSwap/ClaudeSwapRetainedUsageStore.swift:94`, `Sources/CodexBarCore/Providers/Codex/CodexStatusProbeIsolation.swift:14`, `Sources/CodexBarCore/Providers/Codex/CodexOpenAIWorkspaceIdentityCache.swift:94`, `Sources/CodexBar/CodexAccountUsageSnapshotStore.swift:252`, `Sources/CodexBar/UsageStore+TokenCost.swift:763`, `Sources/CodexBar/HistoricalUsagePace.swift:708`, `Sources/CodexBarCore/ProviderStorageFootprint.swift:317`, `Sources/CodexBarCLI/CLICacheCommand.swift:131` |
| `Caches/CodexBar` directory name | `Sources/CodexBarCore/Plugins/UserProviderPlugins.swift:235`, `Sources/CodexBarCore/PiSessionCostCache.swift:11`, `Sources/CodexBarCore/Vendored/CostUsage/CostUsageClaudeCache.swift:429`, `.../CostUsageStore.swift:241`, `.../ModelsDevPricing.swift:548`, `Sources/CodexBarCore/Vendored/OpenCodexUsage/OpenCodexUsageModels.swift:159`, `Sources/CodexBarCore/Providers/Muse/MuseLocalUsageReader.swift:65-66`, `.../MuseLocalUsageCache.swift:133` |
| `Sources/CodexBarCLI/CLIServeCommand.swift:18,822`; `Sources/CodexBar/HTTPServerConfiguration.swift:8`; `Sources/CodexBarCLI/CLIHelp.swift:279-285,565` | Compiled default port 8080 → 8765. The cutover move back to 8080 is config only (`serve.port`), never a compiled default. |
| `Sources/CodexBar/PreferencesAdvancedPane.swift:84,92-93` | "Install CLI" links `/usr/local/bin/codexbar` and `/opt/homebrew/bin/codexbar` → `agentbar` (must not overwrite an existing `codexbar`). Only the cutover step adds the `codexbar` alias. |
| `Sources/CodexBar/HTTPServerController.swift:21` | Helper path `Contents/Helpers/CodexBarCLI` |
| `Sources/CodexBarCore/RemoteSessionFetcher.swift:98`, `Sources/CodexBarCore/Providers/Codex/RemoteCodexCostFetcher.swift:158` | **Hardcoded `/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI`.** Side by side, Agent Bar would run upstream's CLI on SSH peers. Must change. |
| `Sources/CodexBar/InstallOrigin.swift:42` | Homebrew cask name `codexbar`; Agent Bar has no cask |

**Cosmetic (rename in the same pass, harmless if missed):** dispatch-queue and logger labels such as
`Sources/CodexBar/CodexbarApp.swift:55`, `Sources/CodexBarCore/Logging/CodexBarLog.swift:113`,
`Sources/CodexBarCore/CodexModelsTelemetry.swift:9`, `Sources/CodexBarCLI/CLIServeHeapTrimmer.swift:14`,
`Sources/CodexBar/Sync/ConfigFileWatcher.swift:8`, `Sources/CodexBarCore/Host/Process/SubprocessRunner.swift:45`,
`Sources/CodexBarCore/Plugins/ProviderPluginRuntime.swift:463`, and the remaining `com.steipete.codexbar.*` queue
labels found by `rg 'com\.steipete\.codexbar' Sources`. Two strings are **hash domain separators, not identity**
(`Sources/CodexBarCore/Providers/DeepSeek/DeepSeekSettingsReader.swift:69`,
`.../DeepSeekPlatformBalanceOwner.swift:17`); leave them unchanged so stored hashes stay valid.

**Not renamed in ws/identity:** Swift targets and modules (`CodexBarCore`, `CodexBarCLI`, `CodexBar`,
`CodexBarWidget`, `CodexBarClaudeWatchdog`), type names, `CODEXBAR_*` environment variables other than the two
identity-bearing ones above (provider keys, test and debug switches, hook payload names), and user-facing docs for
upstream providers. A later deep rename can do these; doing them now would make every upstream merge conflict.
New Agent Bar environment variables use the `AGENTBAR_` prefix. The `codexbar` command name in CLI help and usage
text (`Sources/CodexBarCLI/CLIHelp.swift`, throughout) is user-facing and is renamed to `agentbar` in this pass.

### Rename order (each step keeps the build green)

1. Add `ProductIdentity` with the **upstream** values and route every runtime site above through it. No behavior
   change; tests pass unchanged.
2. Add `Scripts/product-identity.env` and make `package_app.sh`, test scripts, and release checks read it. Still
   upstream values.
3. Flip the values to Agent Bar: bundle IDs, names, Keychain prefix, config dir, app support dir, defaults suite, app
   group, CloudKit container, port 8765, helper name `agentbar`. Remove `SUFeedURL`/`SUPublicEDKey`, set
   `SUEnableAutomaticChecks` false, compile Sparkle out. Fix the two hardcoded `/Applications/CodexBar.app` paths.
4. Add a test (`ProductIdentityTests`) asserting no runtime path or Keychain service contains `steipete`,
   `codexbar` (except the allowlisted hash domains, module names, and non-identity `CODEXBAR_*` variables), that the
   compiled default port is 8765 and 8080 is not hardcoded as a serve port in the CLI, app, or help text (unrelated
   literals such as the Antigravity port-detection comment are allowlisted; 8080 is reachable only through `serve.port` /
   `--port`, for cutover), and that `CODEXBAR_CONFIG` / `CODEXBAR_DASHBOARD_TOKEN` in the environment are ignored.
5. Disable the upstream release workflow in the fork and remove the upstream key from `.github/release.json`.

---

## Shared core service layer

**`AgentBarService`** is the single producer of every Agent Bar DTO. It lives in the fork-only SwiftPM library
target **`AgentBarKit`** (`Sources/AgentBarKit/`), which is Foundation-only and has no package dependencies.
**`AgentBarBridge`** depends on `AgentBarKit` and `CodexBarCore`; it supplies provider adapters and file stores.
The CLI uses both targets. App integration remains ws/menubar work.

```
Sources/AgentBarKit/
  Service/AgentBarService.swift        actor AgentBarService: the only entry point
  Service/AgentBarServiceDependencies.swift  injected usage, registry, switcher, clock, lock, lease and state stores
  Service/SwitchEvents.swift            events and pure AccountSwitchState reducer
  DTO/                                 Codable account, usage, chain, recommendation, agent, lease and switch DTOs
  Accounts/AccountInventoryBuilder.swift, AccountRef.swift, AccountUsageView.swift
  Policy/AccountPolicyEngine.swift, FloorLatch.swift, FloorLatchStoring.swift
  Config/AccountPolicy.swift, AccountPolicy+Decoding.swift, PolicyValidation.swift
  Agents/AgentRegistryStore.swift, AgentRegistryLedger.swift, AgentRegistryLimits.swift, PIDLiveness.swift,
         AgentTierResolver.swift
  Switching/AccountSwitcher.swift, SwitchLocking.swift, SwitchAuditRecord.swift, AccountInUseDetector.swift,
            PostCheckStoring.swift
  Leases/Lease.swift, LeaseLedger.swift, LeaseStoring.swift
  Auth/APITokenStore.swift, APIScope.swift
  API/AgentBarOperation.swift, AgentBarOperation+Execute.swift, OperationDeadline.swift
  MCP/                                 bounded JSON-RPC, lifecycle, grants, catalog and tool adapter
```

The switch implementations live in `Sources/AgentBarBridge/Providers/{Codex,Claude,Grok,OpenCodeGo}/`.
`Sources/AgentBarBridge/State/` supplies `FileSwitchLock`, `FileLeaseStore`, `FileAgentRegistryStore`,
`ProcessPIDLiveness`, `JSONLSwitchAuditLog`, `FileFloorLatchStore`, `FilePostCheckStore` and `FileAPITokenStore`.
`SwitchEvent`, `switchEvents()` and the pure `AccountSwitchState` reducer are available for ws/menubar; no app UI
is wired by ws/switching. The surface table below describes the full target interface: accounts, leases and agents
CLI commands, `/api/v1` adapters and MCP tools ship now; policy guard CLI and menu integration remain their
respective workstreams. HTTP and MCP share `AgentBarOperation`: service selection, request caps, apply defaults,
grant-dependent heartbeat/audit flags, redaction and refusal status are defined once in `AgentBarKit/API`.

Adapters (thin, no policy logic):

| Surface | Adapter | Location |
| --- | --- | --- |
| Menu bar | `AgentBarMenuModel` (`@Observable`), converts DTOs to view state | `Sources/CodexBar/AgentBar/` |
| CLI JSON | `agentbar accounts\|agents\|guard\|leases\|peers ... --json` encodes DTOs directly | `Sources/CodexBarCLI/AgentBar/` |
| MCP | `agentbar mcp` (stdio), tools dispatch shared `AgentBarOperation` values | Protocol and tools: `Sources/AgentBarKit/MCP/`; command and I/O: `Sources/CodexBarCLI/AgentBar/MCP/` |
| HTTP | `/api/v1/*` routes in `agentbar serve`, dispatch shared `AgentBarOperation` values | Handler and operations: `Sources/AgentBarKit/API/`; runtime adapter: `Sources/CodexBarCLI/AgentBar/API/` |

Service methods (each returns a DTO; the same DTO is the CLI JSON, the MCP tool result, and the HTTP body):

| Method | DTO | CLI | MCP tool | HTTP |
| --- | --- | --- | --- | --- |
| `accounts(provider:)` | `AccountsDocument` | `agentbar accounts list --json` | `list_accounts` | `GET /api/v1/accounts` |
| `usage(role:agent:)` | `UsageDocument` (accounts with windows, floor state, rank) | `agentbar accounts status --json` | `get_usage` | `GET /api/v1/usage` |
| `chain(role:)` | `ChainDocument` | `agentbar accounts chain --role R --json` | (in `get_usage`) | `GET /api/v1/chain?role=` |
| `recommend(role:agent:current:)` | `RecommendationDocument` | `agentbar accounts recommend --json` | `recommend_account` | `GET /api/v1/recommend?role=` |
| `guardCheck(agentID:role:current:impliedHeartbeat:)` | `GuardResult` | `agentbar guard --policy --json` (deferred) | `guard` | No guard route; HTTP uses `recommend` |
| `switchAccount(_:)` | `SwitchResult` | `agentbar accounts switch --json` | `switch_account` | `POST /api/v1/accounts/switch` |
| `register(_:)` / `heartbeat(_:)` | `AgentDTO` / `HeartbeatResult` | `agentbar agents register\|heartbeat --json` | `register_agent` / `heartbeat` | `POST /api/v1/agents/register\|heartbeat` |
| `unregister(_:)` | `UnregisterAgentResult` | `agentbar agents unregister --json` | `unregister_agent` | `POST /api/v1/agents/unregister` |
| `agents(includeStale:)` | `AgentsDocument` | `agentbar agents list --json` | (in `get_usage`) | `GET /api/v1/agents` |
| `claimLease(_:)` / `leases()` | `LeaseDTO` / `LeasesDocument` | `agentbar leases claim\|list --json` | (implied by `switch_account`) | `POST /api/v1/leases`, `GET /api/v1/leases` |
| `peers()` | `PeersDocument` | `agentbar peers list --json` | none | `GET /api/v1/peers` |

`AgentBarSurfaceParityTests` drives the MCP server over injected line I/O and compares both tool text bytes and
re-encoded structured content with HTTP bodies for accounts, every usage include combination, recommendation,
register, heartbeat, unregister and switch dry run/apply. Fixtures share the same state; audit surfaces are
checked separately. `AgentBarOperationTests` covers the shared operation layer; `MCPToolCatalogTests` pins catalog
schemas to OpenAPI and the tool reference in [mcp.md](mcp.md).

---

## Unified account model

Pure, `Sendable`, `Codable` types in `Sources/AgentBarKit/Accounts/`. No credential material.

```swift
/// Stable reference to one signed-in account on THIS machine; carries no credential material.
public struct AccountRef: Hashable, Codable, Sendable {
    public let provider: UsageProvider      // .codex, .claude, .grok, .opencodego
    public let source: String               // "codex-managed", "codex-system", "claude-swap", "token-account",
                                            // "grok-managed", "grok-system", "opencodego-ambient"
    public let opaqueID: String             // UUID, slot number, or token-account UUID
    public var accountId: String { get }    // "<source>:<opaqueID>"; machine-local
}

/// Cross-machine name for the same subscription, configured identically on both Macs: "codex-1", "claude-2".
public struct AccountKey: Hashable, Codable, Sendable { public let rawValue: String }  // ^[a-z0-9][a-z0-9-]{0,31}$

public enum QuotaWindowKind: String, Codable, Sendable { case session, weekly, monthly, credits }

public struct AccountWindowView: Codable, Sendable {
    public let kind: QuotaWindowKind
    public let remainingPercent: Double?    // clamp(100 - usedPercent, 0...100); nil when unknown or synthetic
    public let resetsAt: Date?
    public let windowMinutes: Int?
}

public struct AccountUsageView: Codable, Sendable {
    public let ref: AccountRef
    public let accountKey: AccountKey?      // nil until mapped in config
    public let label: String                // alias or ordinal ("Codex 2"), privacy-aware
    public let isActive: Bool               // the credential a new unscoped process on this Mac will use
    public let isDisplaySelected: Bool      // upstream's /accounts "active"
    public let canSwitchTo: Bool
    public let credentialState: CredentialState   // ok | expired | needsReauth | unknown
    public let windows: [AccountWindowView]
    public let dataConfidence: String?
    public let measuredAt: Date?
    public let measuredBy: String?          // machine id that measured it (local or peer)
    public let error: String?               // generic, privacy-safe
}
```

**`accountId` vs `accountKey`.** Each Mac has its own sign-ins, so the same Codex subscription has a different
managed-home UUID on each Mac. `accountId` is local and opaque. `accountKey` is the shared name Ben assigns in config
(the same on both Macs) and is what peers, leases, FLEET, and the chain use. Agent Bar checks the mapping with a
**principal fingerprint**: `HMAC-SHA256(peerSecret, provider + ":" + normalizedPrincipal)`, where the principal is
the account email or user ID already read for display. Peers compare fingerprints, never raw emails. A mismatch shows
"codex-1 is a different account on Mac Studio" and blocks lease sharing for that key.

**`isActive`** (per Mac):

| Provider | `isActive` means | Determined by |
| --- | --- | --- |
| Codex | Identity matches `$CODEX_HOME/auth.json` or `~/.codex/auth.json` | `DefaultCodexSystemAccountObserver` + `CodexIdentityMatcher`; unmatched → synthetic `codex-system:live` |
| Claude | claude-swap slot with `active: true` | `ClaudeSwapAccountProjection` |
| Grok | Owner of `~/.grok/auth.json` | `GrokCredentialsStore.load` (`user_id`), matched to managed homes |
| OpenCode Go | Selected token account or ambient key | Token-account `activeIndex` / env |

**`AccountInventoryBuilder`** (pure) takes managed Codex metadata (no token reads) plus per-account usage outcomes,
the claude-swap snapshot list, token-account outcomes, later Grok managed-home outcomes, and peer usage snapshots. It
produces `[AccountUsageView]`. Usage fan-out uses a **drained `withThrowingTaskGroup`**, one child per account; one
failure becomes `error` on that row only. All fetches use `ProviderInteractionContext.background`, so they never
prompt.

**Peer usage.** Quotas are account-level, so both Macs measure the same numbers. Each Mac fetches its own accounts
with its own credentials. When the local measurement is missing or older than `maxUsageAgeSeconds`, the builder uses
the peer's fresher snapshot for the same `accountKey` (fingerprints must match) and sets `measuredBy` to the peer.

---

## Policy engine

`AccountPolicyEngine` (`Sources/AgentBarKit/Policy/`): pure, no I/O, `now` injected.

### Remaining % and binding window

```
remaining(w)      = clamp(100 - w.usedPercent, 0, 100), or nil if unknown, synthetic
                    (RateWindow.isSyntheticPlaceholder), or dataConfidence == "estimated" while a floor applies
bindingWindows    = policy.bindingWindows(provider)    // default ["session","weekly"]; Grok ["credits"];
                                                       // OpenCode Go ["session","weekly","monthly"]
bindingWindow     = argmin over bindingWindows with known remaining (tie: later resetsAt wins)
remainingBinding  = remaining(bindingWindow)
floorPercent      = policy.floor(provider)              // 15; nil for OpenCode Go
atOrBelowFloor    = floorPercent != nil && remainingBinding != nil && remainingBinding <= floorPercent
exhausted         = remainingBinding != nil && remainingBinding <= 0
```

After provider exclusions and manual restrictions, unknown usage (fetch failed, stale, estimated-only) makes a floored account **not eligible**
(`allowedNow: false`, `reason: "usage-unknown"`). OpenCode Go with unknown usage stays `allowedNow: true` (P4).

**Cooldown.** An account an agent left at the floor becomes eligible again only when
its binding window resets. Without a valid reset time, a fresh reading above floor plus `hysteresisPercent` (default 5) or one window length ends the cooldown.
The CLI persists latches in `floor-latches.json`, so separate invocations retain hysteresis. Applied switches
refresh usage and re-plan under the switch lock before claiming a lease or invoking an adapter. Live usage is the
default; `--cached` uses saved observations only, and stale or missing data still refuses a floored target.

### Per-account fields

| Field | Rule |
| --- | --- |
| `preferenceRank` | 1-based position in the caller role's expanded chain; `null` if not in the chain |
| `allowedNow` | Always false for `policy.excludedProviders` and manual restrictions. Otherwise OpenCode Go (unrestricted): always `true` unless `exhausted`. Floored: `credentialState == ok && remainingBinding known && !atOrBelowFloor && hysteresis satisfied` |
| `shouldSwitch` | The caller is on this account and it is `atOrBelowFloor` or `exhausted` |
| `unrestricted`, `requiresApproval` | From provider policy (OpenCode Go: `true`, `false`) |
| `eligibleAt` | Null for excluded providers and manual restrictions. Otherwise, for an account at or below the floor: the latest `resetsAt` among its windows at or below the floor |
| `claims` | Live, non-expired leases on this `accountKey` across both Macs |

### Manual annotations

`status`, `expiresAt` and `note` live on the account mapping. They are not measured quota and they are
not the live `isActive` flag. A missing status means no manual restriction.

| Code | When |
| --- | --- |
| `account-disabled` | The mapping says `disabled`, or its status or expiry failed to parse. The mapping is kept and disabled. |
| `account-expired` | The injected snapshot time is at or after `expiresAt`. A date-only value expires at the following midnight UTC. |
| `account-exhausted` | The mapping says `exhausted`. A quota reset does not clear it. |

Precedence is disabled, then expired, then manually exhausted, then the existing credential, quota and
lease checks. `active` does not override expiry. Floor override, allow-in-use, machine scope and an
already-on-target request do not override these codes. Blocked rows stay in the diagnostic chain with
`allowedNow: false`, a reason and no `eligibleAt`. A recommendation that leaves a blocked current account
uses `current-account-disabled`, `current-account-expired` or `current-account-exhausted` and does not
invent a reset. `agentbar accounts annotate` previews by default and writes only with `--apply`.
Menu badges for these states are deferred to ws/menubar.

### Roles and chains

A chain is an ordered list of links. A link names account keys or a provider selector:

```jsonc
{ "accountKey": "codex-1" }
{ "provider": "grok", "accounts": "all" }      // every mapped Grok account, highest remainingBinding first
```

Each role has its own settings under `accountPolicy.roles.<role>`:

| Setting | Meaning |
| --- | --- |
| `chain` | Ordered links, or the name of another role to copy. Order is `preferenceRank`. |
| `onExhausted` | `"fallback"` or `"wait"`: what happens when no link in `chain` is eligible. Default `"fallback"` for every role. |
| `fallbackChain` | Links (or a role name) tried after `chain` when `onExhausted: "fallback"`. Ranks continue after `chain`. |
| `maxWaitMinutes` | Only with `"wait"`: if the earliest reset in `chain` is further away than this, fall back instead. Default `null` (always wait). |

| Role | Stored shipped chain | `onExhausted` | Floor | Status |
| --- | --- | --- | --- | --- |
| `executor` | codex-1 → codex-2 → claude-1 → claude-2 → opencodego → opencodego-2 | `fallback` (no fallback chain, so `wait`) | 15% for Codex and Claude; none for OpenCode Go | Fixed (P2) |
| `subagent` | codex-1 → codex-2 → claude-1 → claude-2 → opencodego → opencodego-2, its own explicit list | same as executor | Same | **DECIDED** (a), 2026-10-23 16:01 BST |
| `planner` | claude-1 → claude-2 | `fallback` to opencodego → opencodego-2 | 25 | **DECIDED** (b), 2026-10-23 16:01 BST |
| `reviewer` | `"planner"` (copies planner's chain and settings) | same as planner | 25 | Same as planner |

Excluded rows retain their chain positions. OpenCode Go has
`preferenceRank: 5`, while the default executor/subagent order is Codex 1 → Codex 2 → Claude 1 → Claude 2 → OpenCode Go.
Callers without a role get `executor`, flagged `roleDefaulted: true`.

**Decision (a) in config: sub-agent ranking.** `roles.subagent.chain` is an explicit list, not an alias of
`executor`, so flipping OpenCode Go's position only reorders that list:

| Option | `roles.subagent.chain` | Consequences |
| --- | --- | --- |
| **Last but always allowed** (decided default) | codex-1 → codex-2 → claude-1 → claude-2 → opencodego → opencodego-2 | Sub-agents get Codex models while Codex has headroom and compete with executors for it (the configurable lease cap defaults to 1000 per account, imposing no practical cap). Once Codex accounts reach the floor, sub-agents move to Claude (Opus), requiring a machine-wide provider handoff and manual login. OpenCode Go follows once both Codex and Claude accounts are at the floor. A sub-agent may still pick OpenCode Go explicitly at any time. |
| **First** | opencodego → codex-1 → codex-2 | Codex headroom is kept for main executors; the paid OpenCode Go subscription does the bulk of sub-agent work. OpenCode Go has no floor, so it reaches zero sooner (warning at 10%); at 0 it is `exhausted` and sub-agents move on to codex-1. Sub-agent output comes from OpenCode Go models, a different quality profile. A sub-agent that fell back to Codex is told to return to OpenCode Go only at its next boundary (`atNextBoundary`, a provider handoff), which in practice is its next spawn. |

In both options OpenCode Go stays `allowedNow: true` unless `exhausted`, needs no approval, and has no floor or lease
cap. The engine has no OpenCode Go special case for ranking; position comes only from the chain.

**Decision (b) in config: planners when both Claude accounts are low.** `roles.planner.onExhausted`:

The table records the earlier executor-chain fallback choice, which remains configurable. The shipped default
uses an explicit OpenCode Go fallback chain (`opencodego` then `opencodego-2`), preserving Codex headroom.

| Option | Config | `recommend` / `guard` output | Consequences |
| --- | --- | --- | --- |
| **Fall back** (recorded choice; configurable alternative) | `"onExhausted": "fallback"`, `"fallbackChain": "executor"` | `action: "switch-provider"`, `handoffRequired: true`, target the first eligible in the effective order codex-1 → codex-2 → opencodego → opencodego-2 (Claude accounts already in the planner chain are skipped for executor or subagent fallback), `reason: "planner-fallback"`, `waitUntil` = when Claude is eligible again (informational) | Planning keeps going. Plans come from a non-Claude model. Planners take Codex headroom that executors would use (the lease cap and floor still apply). Each fallback is a task handoff with a handoff note. When a Claude window resets, the planner is told to move back at its next boundary. |
| **Wait** | `"onExhausted": "wait"` (optional `"maxWaitMinutes"`) | `action: "wait"`, `waitUntil` = earliest `eligibleAt` among claude-1/claude-2, `target.accountKey` = the account that frees first, `reason: "planner-wait"`, `detail: "Wait until 16:40 (Claude 1 session resets)"` | Plans stay on Claude/Opus. Planners (and executors waiting on new plans) idle until the reset, which can be days for a weekly window; `maxWaitMinutes` bounds that by falling back when the reset is too far away. No planner traffic on executor accounts. |

Reviewers copy the planner setting unless `roles.reviewer` sets its own `onExhausted`.

### Recommendation algorithm

```
input: role, inventory, policy, leases, now, current (caller's accountKey, optional)
1. primary    = expand(policy.chain(role), inventory)                  // assigns preferenceRank 1..n
   eligibleP  = primary.filter(allowedNow && !exhausted)
2. if eligibleP non-empty        → candidates = primary
   else switch policy.onExhausted(role):
     "fallback"                  → candidates = primary + expand(policy.fallbackChain(role))   // ranks n+1..
     "wait"                      → resetAt = min(eligibleAt over primary)
                                   if maxWaitMinutes != nil && resetAt - now > maxWaitMinutes → as "fallback"
                                   else return "wait", waitUntil = resetAt, reason "<role>-wait",
                                        target = the primary account with that eligibleAt
3. eligible   = candidates.filter(allowedNow && !exhausted)
4. if current ∈ eligible:
       best = eligible.first
       best == current           → "stay", urgency "none"
       best.rank < current.rank  → "switch-account"/"switch-provider", urgency "atNextBoundary"  // move back up
       else                      → "stay"
5. else if current is atOrBelowFloor or exhausted:
       → target eligible.first, urgency "now"
6. else if eligible non-empty    → eligible.first ("now" if no current)
7. else                          → "wait", waitUntil = min(eligibleAt over candidates, OpenCode Go reset)
```

A fallback result (step 2, `"fallback"`) carries `reason: "<role>-fallback"` and an informational `waitUntil`: the
time the role's own chain becomes eligible again, so the agent knows when step 4 will move it back.

- `urgency: "now"` means **finish the current atomic step** (commit, tool call, test run), then switch. It never
  means killing a process. The 15% floor exists to absorb that in-flight burn.
- `switch-account` = same provider. `switch-provider` = task handoff (`handoffRequired: true`).
- Explicit choices bypass the ranking. A switch to OpenCode Go always succeeds, with no approval (if it is
  `exhausted`, the result carries an `opencodego-exhausted` warning). A switch to a floored account at or
  below the floor is refused unless `overrideFloor: true` with a `reason`; the override is audited.
- Planner fallback to a non-Claude provider is always `switch-provider` with a handoff.
- `recommend` does not choose a switch `scope`; `switch_account` does (from the request, else
  `switching.defaultScope.<provider>`). See [Scopes](#scopes).

Worked examples use a configured `switchFloorPercent: 25`; the default is 15.

### Worked example (executor)

| Account | session | weekly | binding | floor | at/below | rank | allowedNow |
| --- | --- | --- | --- | --- | --- | --- | --- |
| codex-1 (current) | 22 | 61 | session 22 | 25 | yes | 1 | no |
| codex-2 | 64 | 40 | weekly 40 | 25 | no | 2 | yes |
| opencodego | 91 | 70 (monthly 88) | weekly 70 | none | n/a | 3 | yes |

Result: `switch-account` to codex-2, urgency `now`. When codex-2 also reaches 25%, it becomes `switch-provider` to
OpenCode Go with reason `current-at-floor`;
if OpenCode Go reports 0, `wait` until the earliest `eligibleAt`.

For `role: subagent` with the same numbers: under the decided default chain the result is the same (codex-2). If
configured with "OpenCode Go first", it is `switch-provider` to opencodego (rank 1), urgency `now`.

### Worked example (planner, both Claude accounts low)

claude-1 session 18% (resets 16:40), claude-2 weekly 12% (resets in 3 days); Codex as in the executor example.

| `onExhausted` | Result |
| --- | --- |
| `fallback` (decided default) | `switch-provider` to codex-2 (rank 4: claude-1, claude-2, codex-1, codex-2, ...), `handoffRequired: true`, `reason: "planner-fallback"`, `waitUntil: 16:40` (when claude-1 is eligible again) |
| `wait` | `wait`, `waitUntil: 16:40`, target claude-1, `reason: "planner-wait"`, detail "Wait until 16:40 (Claude 1 session resets)" |
| `wait`, `maxWaitMinutes: 60`, now 14:02 | 158 minutes to the reset > 60, so it falls back as in the first row |

Cooldown ends at the reset: claude-1 is eligible at 16:40 because its binding window resets.

An account at the floor stays on cooldown until the latest reset of its low windows. Stale or unknown readings never start or extend a cooldown and never count as at the floor. Without a future reset time, fresh headroom above floor plus `hysteresisPercent` (default 5) or one window length ends it. The JSON reason remains `hysteresis`.

---

## Agent registry

### Schema (`agentbar.agent/v1`)

This replaces draft 1's simpler registration. The JSON Schema below is normative; the OpenAPI `Agent` schema mirrors
it.

```json
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "$id": "https://agentbar.local/schemas/agent-v1.json",
  "title": "Agent Bar registered agent",
  "type": "object",
  "additionalProperties": false,
  "required": ["id", "name", "origin", "machine", "role", "executor", "lastHeartbeat", "expiresAt"],
  "properties": {
    "id": { "type": "string", "pattern": "^[a-z0-9][a-z0-9._-]{0,47}$",
            "description": "Client-chosen stable id, or server-issued agt-<12 base32>. Unique per machine; globally machine/id." },
    "avatar": {
      "type": ["string", "null"],
      "maxLength": 43800,
      "description": "One emoji grapheme (≤16 scalars), https URL (≤2048 chars, no userinfo), or data:image/(png|jpeg|webp);base64 URI (≤32 KiB decoded). Raw input ≤43800 UTF-8 bytes.",
      "anyOf": [
        { "type": "null" },
        { "pattern": "^https://[^\\s@/]+(/[^\\s]*)?$", "maxLength": 2048 },
        { "pattern": "^data:image/(png|jpeg|webp);base64,[A-Za-z0-9+/]+={0,2}$" },
        { "type": "string", "minLength": 1, "maxLength": 16, "description": "One emoji grapheme" }
      ]
    },
    "name": { "type": "string", "minLength": 1, "maxLength": 64 },
    "origin": { "type": "string", "minLength": 1, "maxLength": 32,
                "description": "Free text: GrokBot, Claude Code, Codex, Hermes, T3 Code, ..." ,
                "examples": ["GrokBot", "Claude Code", "Codex", "Hermes", "T3 Code"] },
    "machine": { "type": "string", "pattern": "^[a-z0-9][a-z0-9-]{0,31}$",
                 "description": "Set by the server from config (machine.id); clients cannot choose it." },
    "role": { "enum": ["planner", "reviewer", "executor", "subagent"] },
    "currentTask": { "type": ["string", "null"], "maxLength": 140 },
    "planner": { "$ref": "#/$defs/modelSlot" },
    "executor": { "$ref": "#/$defs/modelSlot" },
    "current": {
      "type": ["object", "null"],
      "additionalProperties": false,
      "required": ["provider"],
      "properties": {
        "provider": { "enum": ["claude", "codex", "grok", "opencodego"] },
        "accountKey": { "type": ["string", "null"], "pattern": "^[a-z0-9][a-z0-9-]{0,31}$" },
        "accountId": { "type": ["string", "null"], "minLength": 1, "maxLength": 128, "pattern": "^[!-~]+$",
                       "description": "Printable ASCII without whitespace; machine-local and omitted in peer replicas" }
      }
    },
    "tier": { "enum": ["codex", "grok", "opencodego", "claude", "off-chain"], "readOnly": true,
              "description": "Derived from executor.provider" },
    "plannerTier": { "enum": ["claude", "codex", "grok", "opencodego", "off-chain", null], "readOnly": true },
    "preferenceRank": { "type": ["integer", "null"], "readOnly": true },
    "registeredAt": { "type": "string", "format": "date-time", "readOnly": true },
    "lastHeartbeat": { "type": "string", "format": "date-time", "readOnly": true },
    "expiresAt": { "type": "string", "format": "date-time", "readOnly": true },
    "stale": { "type": "boolean", "readOnly": true },
    "handoffFrom": { "type": ["string", "null"] }
  },
  "$defs": {
    "modelSlot": {
      "type": ["object", "null"],
      "additionalProperties": false,
      "required": ["model", "provider"],
      "properties": {
        "model": { "type": "string", "minLength": 1, "maxLength": 64 },
        "provider": { "enum": ["claude", "codex", "grok", "opencodego"] },
        "accountKey": { "type": ["string", "null"], "pattern": "^[a-z0-9][a-z0-9-]{0,31}$" }
      }
    }
  }
}
```

Example (`GET /api/v1/agents` item):

```json
{
  "id": "exec-auth-refactor",
  "avatar": "https://avatars.githubusercontent.com/u/9919?s=64",
  "name": "Auth refactor",
  "origin": "Claude Code",
  "machine": "mini",
  "role": "executor",
  "currentTask": "Split CLIServeAuth into scoped token checks",
  "planner": { "model": "claude-opus", "provider": "claude" },
  "executor": { "model": "gpt-5-codex", "provider": "codex" },
  "current": { "provider": "codex", "accountKey": "codex-2", "accountId": "codex-managed:6F0C2A1E-0000-4000-8000-000000000002" },
  "tier": "codex",
  "plannerTier": "claude",
  "preferenceRank": 2,
  "registeredAt": "2026-10-23T13:40:02Z",
  "lastHeartbeat": "2026-10-23T14:01:55Z",
  "expiresAt": "2026-10-23T14:11:55Z",
  "stale": false,
  "handoffFrom": null
}
```

A Grok bot registers with `"origin": "GrokBot"` and `"executor": {"model": "grok-code", "provider": "grok"}`.

### Validation and sanitising

- Raw UTF-8 byte caps are checked before sanitising: 1024 bytes for short text (`id`, `name`, `origin`, slot `model`
  and `accountKey`, current `accountKey` and `accountId`, and `handoffFrom`); 4096 bytes for `currentTask`; 43,800 bytes
  for `avatar`. Over-cap input is rejected (400), before Unicode normalisation or scanning for control characters.
- Display strings use Unicode NFC, strip control and bidi-override characters, trim, then enforce scalar limits:
  `name` and slot `model` ≤ 64, `origin` ≤ 32. Within its raw cap, `currentTask` is truncated to 140 scalars with `…`.
  Registration and heartbeat request schemas permit up to 4096 characters, with the stricter UTF-8 byte cap enforced
  by validation; the response schema stays at 140. Other over-long values are rejected, not truncated.
- Slot `accountKey` is optional and uses the same account-key pattern as `current.accountKey`; nil is omitted when
  encoded. `current.accountId`, when present, must contain 1…128 printable ASCII scalars (`0x21…0x7E`), with no
  whitespace or control characters. A local registration `pid` must be in `2…2147483647` and is never replicated.
- `avatar`:
  - One emoji grapheme, at most 16 scalars. The first scalar must have emoji presentation, be an emoji followed by
    VS16, or form a regional-indicator pair. All scalars must be emoji, ZWJ, VS16, or emoji tag characters.
  - `https` only, no userinfo, ≤ 2048 chars. File paths, `file:` URLs, relative paths, and `~` expansion are rejected.
  - `data:` URIs must be `image/png`, `image/jpeg`, or `image/webp`, canonical base64, ≤ 32 KiB decoded; magic bytes
    must match the declared type. SVG, GIF, HEIC, and anything else are rejected.
  - The registry validates references and bounded inline bytes only; it never fetches, decodes, re-encodes, or reads
    avatar files. ImageIO decoding and metadata-stripping re-encoding to 64×64 PNG belong to the future menu-bar
    render path. That path must fetch with an ephemeral `URLSession` (no cookies or credentials), a 5 s timeout and
    a 256 KiB cap, allow remote loading to be disabled, and show a monogram on rendering failure.
- `origin` is free text but is shown as a label, never interpreted. `machine` is never client-supplied.
- Tier is derived, not stored: `AgentTierResolver(role, executor.provider, current, chain)`. The planner slot gets its
  own `plannerTier` from `planner.provider`.

### Storage, TTL, heartbeats

The CLI uses `FileAgentRegistryStore` in `AgentBarBridge`, with pure validation and ledger rules in `AgentBarKit`.
The root is injected through `AgentBarStatePaths`; its production default is
`~/Library/Application Support/Agent Bar/`. The registry lives in state, beside the lease store, rather than in
the config directory. The app will use the same store and root in ws/menubar; it is not wired to the registry yet.

```text
<state dir>/
    leases.json                                  0600
    agents/                                      0700
        registry.json                            0600
        registry.json.lock                       0600, never unlinked
        peers/<machine>.json                     reserved for ws/sync; not read or written yet
```

The file envelope has `schemaVersion: 1`, `kind: "agentbar.agent-registry"`, a monotonically increasing `revision`
below `Int.max`, and an `agents` array. Records contain registration fields and timestamps plus local-only `pid`;
nil fields are omitted and dates use ISO 8601. Derived `tier`, `plannerTier`, `preferenceRank`, `stale` and transient
`processExited` are not stored. For example:

```json
{
  "schemaVersion": 1,
  "kind": "agentbar.agent-registry",
  "revision": 1,
  "agents": [
    {
      "id": "grok-reviewer-1", "avatar": "🤖", "name": "Grok reviewer", "origin": "GrokBot",
      "machine": "mini", "role": "executor", "currentTask": "Review PR 12",
      "executor": { "model": "grok-code", "provider": "grok", "accountKey": "grok-1" },
      "current": { "provider": "grok", "accountKey": "grok-1", "accountId": "grok-system:live" },
      "pid": 41237,
      "registeredAt": "2026-10-24T09:00:00Z", "lastHeartbeat": "2026-10-24T09:02:00Z",
      "expiresAt": "2026-10-24T09:12:00Z"
    }
  ]
}
```

- Every read and write holds `registry.json.lock` with a bounded non-blocking `flock` retry (500 ms by default,
  injectable). Writes prune first, validate the result, then use `CredentialFileWriter.writePrivate` through
  `PrivateFile` for a private temporary file, fsync and atomic rename. Path components are opened without following
  symlinks; unsafe ownership, hardlinked files and non-regular files are refused, and private modes are enforced.
  Missing registry data reads as empty; a no-op prune does not create `registry.json` or consume a revision.
- Bounds: `accountPolicy.agents.maxAgents` supports 1…64 local agents; out-of-range values produce a policy issue
  and use the default of 64. Each encoded record is at most 64 KiB (65,536 bytes, including its avatar);
  the entire file is capped at 5 MiB (5,242,880 bytes).
  Bounded reads inspect the file size and read at most the cap plus one byte. Foreign-machine records left after
  a `machine.id` change remain hidden and do not count toward local capacity; they are pruned by time.
- Invalid JSON, invalid envelope metadata or an oversized file is moved byte-for-byte to
  `registry.json.corrupt-<milliseconds>-<uuid>` and recovery starts empty. In a valid document, invalid entries
  are dropped individually and the first valid entry for each machine/id wins. Before writing the salvaged
  document, the original bytes are copied to quarantine. Unknown schema versions are refused as
  `registry-unavailable` without quarantine or overwrite. Quarantine files are retained and can accumulate.
- Recovery is reported after releasing the lock. The CLI emits a loud `Agent Bar warning: registry-recovered`
  on stderr and logs the recovery, without paths or registration contents. Valid salvaged agents survive;
  affected agents receive `unknown-agent` on heartbeat and must re-register.
- `accountPolicy.agents.ttlSeconds` defaults to 600; supported values are 30…86,400. Invalid values produce a
  policy issue and use the default. Heartbeat every 120 s is recommended, not a separate config key.
  `expiresAt = lastHeartbeat + ttl`; staleness starts at `now >= expiresAt`, hiding the agent unless
  `includeStale` and excluding it from in-use checks. A heartbeat before the prune boundary can revive it.
  Writes prune at `now >= lastHeartbeat + 2 × (expiresAt - lastHeartbeat)`, using each record's stored TTL.
- A local `pid` that no longer exists (`kill(pid, 0)` → `ESRCH`) makes the entry stale immediately. `EPERM` means
  running; unknown liveness leaves TTL behavior unchanged. This check sends no signal and does not rewrite
  `expiresAt` or move the prune deadline. PID reuse can keep a record live until its TTL expires.
- Registration, heartbeat and listing still work when usage is unavailable: mappings supply the policy tier and
  rank. Heartbeats report `usage-unavailable` / `usage-unknown` warnings and suppress usage-based `shouldSwitch`
  when the current account's usage is unknown; a lease conflict still sets it. Use `accounts recommend`
  (live by default; omit `--cached`) for a fresh policy decision. `agents` commands read saved usage by default;
  `--live` opts into fetching.
- **Implied heartbeats:** service recommend, guard and switch methods default `impliedHeartbeat` to false.
  The CLI opts in for `accounts recommend --agent` and `accounts switch`. Recommend/guard refresh timestamps
  only; an applied same-provider switch also updates `current` under the switch lock. A successful dry run may
  refresh timestamps but does not change `current`; provider handoffs do not update the registration. A failed
  implied write adds `registry-update-failed` without undoing an applied switch. MCP/HTTP adapters opt in only
  with `agents:write`; a `read`-only caller cannot
  keep an agent alive or change its registration through these calls.

---

## Switching and switch safety

### Principles

1. **Never switch under a running process.** A switch affects the next process.
2. **One credential, one live home (single writer).** Assume refresh tokens rotate on use (Codex, Claude, Grok; a
   [risk to verify](#risks-to-verify)). Two copies of one credential invalidate each other.
3. **Every switch has a scope.** `scope: agent` changes only that agent's next process; `scope: machine` changes the
   Mac's active account, which every new unscoped process gets. The machine-wide active account always exists, in
   both options for (c). When a Codex agent omits `scope`, config defaults to `agent`, its own `CODEX_HOME`
   (**DECIDED** (c)).
4. **Dry-run by default; audited when applied.** With the shipped `dryRunByDefault: true`, the CLI applies only
   with `--apply`. Omitting `--apply` follows that policy; setting `dryRunByDefault: false` opts into applying by
   default. `accounts map` and `config migrate-secrets` still require their own `--apply`.

### Scopes

| `scope` | Mechanism | Affects | Use |
| --- | --- | --- | --- |
| `agent` | Returns `env: {CODEX_HOME: ...}` or `{GROK_HOME: ...}` for the agent's next process, plus `unset` entries for overriding credentials. The live home's credentials are not changed. | That agent's next process | Codex. Claude: not supported until the `CLAUDE_CONFIG_DIR` [risk](#risks-to-verify) is verified (refused with `scope-unsupported`) |
| `machine` | Codex: `CodexAccountPromotionTransaction` rewrites the live home's `auth.json` (`CODEX_HOME`, otherwise `~/.codex`). The CLI never restarts the daemon; a live-auth change returns `codex-app-server-restart-recommended`. Claude: `cswap --switch-to <slot> --json`. | Every new unscoped process on this Mac (and running Claude Code after claude-swap's cache interval) | Claude; Codex when configured machine-wide or the request says so. Codex promotion is macOS-only. Menu routing through the service remains ws/menubar work. |

Scope resolution: the request's `scope` if given, else `switching.defaultScope.<provider>` from config. The planned
menu adapter uses `machine`. A provider change (Codex → OpenCode Go, or a planner fallback) changes no
credential: the result has `handoffRequired: true` and reports `scope: "agent"`, because only that agent is affected.
Codex handoff targets return their home environment too. OpenCode Go switches are always handoffs.
Claude handoffs check the live cswap slot inside the switch lock. A target that is not live, or an unresolved
live slot, is refused with `handoff-target-not-live` (retryable, exit 75); no machine switch is performed.

**Decision (c): what a Codex switch does by default.** **DECIDED**, Ben, 2026-10-23 16:01 BST: per agent,
its own `CODEX_HOME`. Both options remain supported through `switching.defaultScope.codex`.

| Option | Config | Consequences |
| --- | --- | --- |
| **Per agent** (decided default) | `"codex": "agent"` | Two agents on one Mac can run on Codex 1 and Codex 2 at the same time, so both accounts' headroom is usable in parallel. Switches never disturb other agents, the Codex desktop app, or unscoped `codex`. The orchestrator must apply both `env.CODEX_HOME` and `env.unset` to the next process. `codex resume` does not cross homes. A target that is already live returns `uses-default-home`, unsets the home override and claims a machine-scoped lease (D3). More homes refresh tokens (one per managed account). |
| **Machine-wide** | `"codex": "machine"` | Agents need no env plumbing; every new `codex` process (agents, the desktop app, Ben's shell) follows the switch. Only one Codex account is effectively in use per Mac at a time, so parallel agents can't split across Codex 1 and Codex 2. A switch is refused (exit 75) while any agent or unclaimed `codex` process is on the live account, unless `allowInUse`; with many agents, refusals are frequent. Carries the promote [rotation hazard](#rotation-hazards-that-already-exist-upstream) and the `switch-reverted` post-check on every agent switch. |

Either way, an agent may pass `scope` explicitly (for example a per-agent switch while the default is machine), and
the machine-wide active account can always be set from the menu bar or `agentbar accounts switch --scope machine`.

### Leases

One lease type covers both needs (single-writer homes on one Mac, and capacity claims across Macs):

```json
{ "leaseId": "lse_7Q2M4K", "accountKey": "codex-2", "machine": "mini", "agentId": "exec-auth-refactor",
  "kind": "claim", "scope": "agent", "claimedAt": "2026-10-23T14:02:00Z", "expiresAt": "2026-10-23T14:12:00Z" }
```

- An applied switch claims a lease on the target `accountKey`; claiming another target releases the
  caller's previous local claim. `agentbar leases list|renew|release` manages local leases. A successful explicit
  `agents heartbeat` renews the agent's live local leases after the registry write succeeds. A claim expires at
  `expiresAt` if not renewed; there is no background renewal.
- `agents unregister` removes the registration and releases that agent's local leases under the switch lock.
  It returns `registered` and `releasedLeases`; an absent record with remaining local leases still succeeds with
  `registered: false`. If neither exists, it returns `unknown-agent` (exit 1). Other agents' and peer-machine
  leases remain untouched. Each released mapped lease is audited as `leaseRelease` when auditing is enabled.
- Pruning at `2 × ttl`, rather than initial staleness, triggers local lease cleanup. The registry lock is released
  before acquiring the switch lock for cleanup. If cleanup cannot acquire its locks, pruning stays committed,
  `lease-release-deferred` is reported, and unrenewed leases expire by their own TTL.
- **Concurrent claims:** unlimited on every account. The legacy `maxClaimsPerAccount` key is deprecated and
  ignored on decode, including low values such as 1 or 2, and is omitted from encoded policy.
- **Races:** simultaneous claims on either Mac are valid; sharing an account does not create lease conflicts.
- **Single writer on one Mac (D3):** an agent-scoped request for the live Codex or Grok account is applied with
  `uses-default-home` and `env.unset` containing `CODEX_HOME` or `GROK_HOME` (plus the provider's token override).
  The result still reports the requested agent scope; the stored lease uses `scope: machine`. No credential copy
  is made. A machine-scoped promote to X is refused while any live agent-scoped lease targets X, even with
  `allowInUse`.

ws/switching persists local leases in `leases.json`. Peer replication across both Macs requires ws/sync.

### In-use detection

`AccountInUseDetector` (pure over inputs) combines live local registry agents and leases with
`LocalAgentSessionScanner` processes (an unclaimed provider process is assumed to use the live home). The scanner
excludes the caller's ancestors, live locally registered PIDs and the Codex app-server daemon. The CLI reads the
persistent file registry on every invocation. An agent's `current` and both slots with an explicit `accountKey`
count as account uses; provider-only slots do not block. The caller's own registration, stale agents and agents
whose process exited do not block. The process scan is macOS-only.

For a registered `--agent`, recommend and switch infer the current account from its saved `current.accountKey`;
`--current <accountKey>` remains an optional override. A registry read failure fails closed: busy maps to
`lock-busy` (75) during apply, unavailable to `adapter-failed` (69). A failed PID lookup yields no exclusions from
the process scan. Read-only usage can omit `agents` with `registry-unavailable` rather than failing
the entire usage response.

| Situation | `scope: machine` | `scope: agent` |
| --- | --- | --- |
| Nothing on the live account | allowed | allowed |
| Registered agent other than the caller has `current`, planner or executor account on the live account (or same provider when live identity is unknown) | refused (`live-account-in-use`, 75) unless `allowInUse` | allowed |
| Another agent holds an unexpired local lease at any scope on the live account, or on this provider when the live identity is unknown | refused (`live-account-in-use`, 75) unless `allowInUse` | allowed |
| Unclaimed provider process detected | refused unless `allowInUse` | allowed |
| Target holds a live agent-scoped lease | refused, including with `allowInUse` | allowed without a claim cap |

`allowInUse` never kills or restarts a process in the CLI switching flow.

### Locking and audit

- `account-switch.lock` in `~/Library/Application Support/Agent Bar/`, same discipline as `ManagedCodexAccountLock`.
  The switch lock retries non-blocking `flock` every 25 ms for
  `switching.lockTimeoutMilliseconds` (500 ms by default), then refuses `lock-busy` (exit 75); the provider lock stays
  non-blocking. Unsafe lock paths are refused too.
- Registry operations and lease mutations have their own bounded file locks. The lock order is:

  | Lock | File / implementation | Order | Budget |
  | --- | --- | --- | --- |
  | L1 switch | `account-switch.lock` | Outer | `switching.lockTimeoutMilliseconds` (default 500 ms) |
  | L2 registry | `agents/registry.json.lock` | Leaf | 500 ms, injectable |
  | L2 lease | `leases.json.lock` | Leaf | 500 ms |
  | Provider | `ManagedCodexAccountLock`, provider adapters | Under L1 | Non-blocking |

  L1 may enclose either L2, but registry and lease locks never overlap and L1 is never acquired while holding L2.
  Recovery callbacks run after their leaf lock is released. Principal operation sequences are:

  | Operation | Sequence (each registry/lease operation releases its leaf lock before the next) |
  | --- | --- |
  | Switch apply | L1 → registry read → lease read/mutation → adapter → optional registry implied heartbeat → release L1 |
  | Unregister | L1 → registry prune/remove → local lease release and audit → release L1 |
  | Register/heartbeat pruning | Registry prune → release registry lock → L1 → local lease release → release L1; defer cleanup if unavailable |
  | Explicit heartbeat | Prune/cleanup → registry lookup → lease conflict read → registry heartbeat → live lease renewal |
  | Registry list | Registry read only; tier evaluation occurs outside that lock |

- Audit log `account-switch-audit.jsonl` (0600, rotate at 1 MiB, keep 3). Opaque IDs only: no emails, tokens, home
  paths, or labels. Applied attempts are audited by default; dry runs only with `audit.logDryRuns`. An audit write
  failure adds `audit-unavailable` without changing a completed switch's success. File stores use private
  directories (0700), private files (0600) and reject unsafe paths.
- Inside the switch lock: refresh usage, re-plan, check in-use inputs, claim a lease, perform, record a machine
  post-check and audit. Adapter failure restores the caller's prior lease; failure to restore is reported as
  `lease-rollback-failed`.

```json
{"ts":"2026-10-23T14:03:02Z","machine":"mini","actor":{"kind":"agent","agentId":"exec-auth-refactor","role":"executor"},
 "surface":"mcp","action":"switch","scope":"agent","scopeSource":"default","applied":true,"provider":"codex",
 "from":"codex-1","to":"codex-2","policy":{"fromBinding":22,"toBinding":40,"floor":25,"override":false},
 "lease":"lse_7Q2M4K","inUse":{"blocking":false},"result":"ok"}
```

### Rotation hazards that already exist upstream

- After a promote, the target's bytes exist in both `~/.codex/auth.json` and its managed home. While an account is
  live, Agent Bar must not use its managed home for anything that can refresh. The usage fetch for the live account
  uses the live home.
- A running `codex` that refreshes after a promote can write the old account's rotated token over the new one. A
  machine-wide switch therefore refuses while the live account is in use, unless explicitly overridden.
- **Persisted post-checks (D4):** machine switches record `switch-postchecks.json`, due after
  `switching.postCheckSeconds` (600 by default). Every service refresh evaluates due checks; there is no timer or
  daemon in this workstream. Seeing the previous account adds `switch-reverted`; seeing another known account adds
  `switch-diverged`. Both produce an audit event. Missing live identity is retried; the expected account clears the
  check. Warnings persist until recovery, a later switch supersedes the check, or it expires at six times the delay.
  `accounts status` and other service-backed account reads expose these warnings on the next invocation.

### Provider switches are task handoffs

| State | Transferable? |
| --- | --- |
| Repo, branch, worktree, working tree | Yes: same cwd; commit or stash WIP at the boundary |
| Task, plan, progress, failing tests | Yes: in a handoff note |
| Transcript | Summary only |
| Model context, hidden reasoning, approvals, sandbox grants | No |
| `codex resume` | Same provider; works across accounts with `scope: machine`, not across agent-scoped homes |

Handoff note (written by the outgoing agent; validation by a future `agentbar agents handoff` command is deferred):

```markdown
---
handoff: agentbar/v1
fromAgent: exec-auth-refactor
fromProvider: codex
toProvider: grok
reason: all-codex-at-floor
worktree: /Users/fixture-user/Projects/<repo>/.worktrees/<task>
branch: feat/xyz
head: 1a2b3c4
dirty: false
createdAt: 2026-10-23T15:10:00Z
---
## Task
## Done so far
## Next steps
## Failing tests / commands
## Notes and decisions
```

Agent Bar never starts the new agent. The orchestrator does, and the new agent registers with `handoffFrom`.

### Per-provider notes

| Provider | Switch | Credential storage | Risks |
| --- | --- | --- | --- |
| Claude | `scope: machine` only: `cswap --switch-to <slot> --json` (exact argv, `ClaudeSwapSwitchParser`, serialized, never cancelled). Requires enabled claude-swap and its executable path; tcr is read-only. | claude-swap owns it. Agent Bar stores nothing beyond `claudeSwap*` config keys. | A switch changes identity under running Claude Code after the claude-swap cache interval, so it is refused while another planner/reviewer is on the live slot (unless `allowInUse`). `SSH_CONNECTION` or `SSH_TTY` yields `gui-session-required` before invoking cswap. An unconfirmed active slot yields `switch-not-observed`. `scope: agent` through `CLAUDE_CONFIG_DIR` is a [risk to verify](#risks-to-verify). |
| Codex | `scope: agent` (`CODEX_HOME`) or `scope: machine` (promote into `~/.codex`); default from `switching.defaultScope.codex` (default `agent`, own `CODEX_HOME`, **DECIDED** (c)) | Per-account `CODEX_HOME` owned by the Codex CLI (0700 / 0600). Prefer the CLI's keyring credential store where available (risk to verify). | Running `codex` keeps its identity; external `codex login` ignores Agent Bar's lock; `liveHomeIsManaged` and workspace-mismatch refusals stay. |
| Grok | `scope: agent` (`GROK_HOME`); `scope: machine` unsupported. Managed homes and `agentbar grok-accounts list\|add\|remove` are implemented. Zero managed homes yields `grok-system:live`. | Per-account `GROK_HOME` owned by the Grok CLI, following #3742/#4738 lessons: shared projection, principal-bound owner (`user_id`), fail closed, always scrub `GROK_OAUTH_TOKEN`. Pasted token accounts retain precedence for usage. | `grok agent stdio` for usage in a managed home might refresh tokens there; the live account's usage uses the live home. Real CLI login behavior still needs Ben's separate validation. |
| OpenCode Go | Always a provider handoff (`handoffRequired: true`, no credential change); no floor or approval by default. Explicit exhausted handoffs succeed with `opencodego-exhausted`. | API key or token account stays in config by default; opt-in H5 migration moves it to an Agent Bar Keychain item. | Can reach its limit (no floor by default): it then shows `exhausted`, executors get `wait` or the next eligible account, and agents treat provider 429s as a normal boundary. A floor can be configured. |

---

## Agent interface

### One interface, three transports

The eight tools below are implemented by `agentbar mcp` over stdio. Corresponding CLI JSON commands and
`/api/v1` routes use the same `AgentBarService`; policy guard CLI remains deferred and there is no HTTP guard
route. The [MCP guide](mcp.md) contains client setup snippets, input/output examples and the protocol contract.
Agent Bar never registers itself in Claude Code or Codex configuration files.

**ACP evaluation.** ACP connects an editor to a coding agent over JSON-RPC stdio: initialization, session
creation, prompts, streamed updates, permissions and filesystem/terminal callbacks. Agent Bar has no prompts,
edits or terminal sessions to own. An ACP server would have to pretend to be a coding agent; an ACP client would
have to drive other agents. Neither is part of account coordination. ACP's `session/new` can pass `mcpServers`
to an agent, so an ACP editor such as Zed can supply the `agentbar` MCP/context server to a compatible agent.
Grok's upstream ACP usage client remains unrelated. No ACP code is added; revisit only if a standard quota or
guard extension appears.

**MCP server.** `agentbar mcp` runs as the local user, named `agentbar`, and calls shared operations in-process.
It opens no MCP network listener. `CLIServeAPIBackend` supplies the same fresh runtime per call and usage cache
as HTTP: `--refresh-interval` defaults to 60 seconds, while an applied switch fetches live usage. Protocol lines
go only to stdout; diagnostics and grant notices go to stderr. Requests run sequentially; reads have a 30-second
deadline and writes are never cancelled. EOF exits 0, invalid startup arguments exit 64, and a closed output
stream exits 74.

| Startup input | Grant |
| --- | --- |
| Default; absent or false `mcp.allowSwitch` | `read`, `agents:write` |
| Config `"mcp": {"allowSwitch": true}` | `read`, `agents:write`, `accounts:switch` |
| `--allow-switch` | Adds `accounts:switch`, overriding config |
| `--no-allow-switch` | Removes `accounts:switch`, overriding config |
| `--read-only` | `read` only, including when config enables switching |

`--allow-switch` conflicts with `--no-allow-switch` and with `--read-only` (exit 64). Grants are fixed at startup:
flag > `mcp.allowSwitch` > false; restart the client-managed process to change its grant. `peer` is never granted.
All eight tools remain listed, with descriptions explaining the current grant. A denied valid call returns an
`isError` result containing `ErrorDTO` (`error: "insufficient-scope"`, `requiredScope`) after argument validation
and before backend access, usage fetch, lock, lease, audit or heartbeat.

`switch_account` defaults omitted `apply` to false regardless of `switching.dryRunByDefault`. A dry run needs
only `read`, including with `--read-only`; `apply: true` requires `accounts:switch`. This intentionally differs
from HTTP, whose switch route requires `accounts:switch` for both. Dry runs do not switch credentials or create
leases/env; only a grant containing `agents:write` permits implied heartbeats and configured dry-run audit writes.
`recommend_account` and `guard` likewise refresh a registered agent's heartbeat only with `agents:write`.

Supported protocol versions are `2025-11-25`, `2025-06-18`, `2025-03-26` and `2024-11-05`. Initialization echoes a
supported version, otherwise offers `2025-11-25`. Versions from `2025-06-18` receive structured content, output
schemas and titles; `2025-03-26` adds annotations; older results contain text only. Batches are rejected for all
versions. Successful text is the exact redacted HTTP DTO JSON; switch refusals return the same `SwitchResult`
with `isError: true`. `ErrorDTO` results are text-only. There are no resources or prompts: initialization returns
static register/guard/heartbeat/switch instructions. Generated policy instructions, `agentbar://policy` and
network MCP are deferred.

Claude Code project snippet (paste into `.mcp.json` yourself):

```json
{ "mcpServers": { "agentbar": { "type": "stdio",
                                "command": "/Applications/Agent Bar.app/Contents/Helpers/agentbar",
                                "args": ["mcp"] } } }
```

Use `agentbar` as the command when it is on `PATH` before cutover. Codex uses a TOML `[mcp_servers.agentbar]`
entry instead; both client formats and the explicit switch opt-in variant are in [mcp.md](mcp.md).

### Tools

| Tool | Scope | Purpose | CLI |
| --- | --- | --- | --- |
| `get_usage` | read | Every account with windows, floor state, rank, claims; optional agents and chains | `agentbar accounts status --json` |
| `list_accounts` | read | Lean inventory: key, provider, label, active, credential state | `agentbar accounts list --json` |
| `recommend_account` | read (+ implied heartbeat with `agents:write`) | Next account for a role | `agentbar accounts recommend --json` |
| `switch_account` | accounts:switch (apply) / read (dry run) | Plan or apply a switch with `scope: agent \| machine`; returns env for `scope: agent` | `agentbar accounts switch [--scope agent\|machine] --json` |
| `register_agent` | agents:write | Register with the registry schema | `agentbar agents register --json` |
| `heartbeat` | agents:write | Renew TTL, update task/current account, renew lease | `agentbar agents heartbeat --json` |
| `unregister_agent` | agents:write | Remove an agent and release its local leases | `agentbar agents unregister --json` |
| `guard` | read (+ implied heartbeat with `agents:write`) | Lean pre-run check: proceed, switch/handoff or wait | `agentbar guard --policy --json` (deferred) |

`guard` requires `agentId`; optional `role` and `current` default to the registration's role and current account.
An unregistered agent without `current` receives `unknown-agent`. The core uses the same recommendation outcome
as `recommend_account`: `action`, `urgency`, `reason`, `detail` and `waitUntil` agree for the same role/current.
`target` contains the recommended account/provider/handoff fields when the action is not `stay` and a target is
available; otherwise it is null. `ok` is true exactly when `action == "stay"` and `leaseConflict == false`.
Call it before each unit of work, switch or hand off only at step boundaries, and follow `waitUntil` for a wait action. Register at start, heartbeat
every 120 seconds, and unregister at exit.

### Tool schemas

These abbreviated shapes illustrate the DTOs. Every actual input schema rejects unknown properties (including
nested registration objects); bounds and complete examples are in [mcp.md](mcp.md) and the OpenAPI components.

```jsonc
// get_usage
"input":  { "type": "object", "additionalProperties": false, "properties": {
            "role": { "enum": ["planner","reviewer","executor","subagent"] },
            "agentId": { "type": "string" },
            "include": { "type": "array", "items": { "enum": ["agents","chains","peers","leases"] } },
            "provider": { "enum": ["claude","codex","grok","opencodego"] } } }
"output": UsageDocument   // see /api/v1/usage; agents/chains populate; peers/leases add no data yet

// list_accounts
"input":  { "type": "object", "additionalProperties": false, "properties": { "provider": { "enum": ["claude","codex","grok","opencodego"] } } }
"output": { "schemaVersion": 1, "machine": "mini",
            "accounts": [ { "accountKey": "codex-1", "accountId": "codex-managed:...", "provider": "codex",
                            "label": "Codex 1", "isActive": true, "credentialState": "ok", "canSwitchTo": true } ] }

// recommend_account
"input":  { "type": "object", "additionalProperties": false, "properties": {
            "role": { "enum": ["planner","reviewer","executor","subagent"] },
            "agentId": { "type": "string" },
            "current": { "type": "string", "description": "accountKey the caller is on" } } }
"output": RecommendationDocument  // { schemaVersion, machine, role, roleDefaulted, recommendedNext, fallbackChain }

// switch_account
"input":  { "type": "object", "additionalProperties": false, "required": ["agentId"], "properties": {
            "agentId": { "type": "string" },
            "target": { "type": "string", "description": "accountKey, or \"recommended\"" },
            "provider": { "enum": ["claude","codex","grok","opencodego"] },
            "role": { "enum": ["planner","reviewer","executor","subagent"] },
            "scope": { "enum": ["agent","machine"],
                       "description": "Omitted: switching.defaultScope.<provider> (default codex: agent; claude: machine)" },
            "apply": { "type": "boolean", "default": false, "description": "Omitted: always a dry run" },
            "overrideFloor": { "type": "boolean", "default": false },
            "reason": { "type": "string", "maxLength": 200 },
            "allowInUse": { "type": "boolean", "default": false } } }
"output": { "schemaVersion": 1, "applied": true, "scope": "agent", "scopeSource": "default", "provider": "codex",
            "from": "codex-1", "to": "codex-2",
            "env": { "CODEX_HOME": "/Users/fixture-user/Library/Application Support/Agent Bar/managed-codex-homes/6F0C...",
                     "unset": ["OPENAI_API_KEY"] },
            "lease": { "leaseId": "lse_7Q2M4K", "expiresAt": "2026-10-23T14:12:00Z" },
            "policy": { "targetRemainingBinding": 40, "floorPercent": 25, "allowed": true },
            "handoffRequired": false, "warnings": [], "refusal": null }

// register_agent
"input":  { "type": "object", "additionalProperties": false, "required": ["name","origin","role","executor"],
            "properties": { "id": {...}, "avatar": {...}, "name": {...}, "origin": {...}, "role": {...},
                            "currentTask": {...}, "planner": {...}, "executor": {...}, "current": {...},
                            "pid": { "type": "integer" }, "handoffFrom": { "type": "string" } } }
            // field rules exactly as the registry schema; machine and timestamps are server-set
"output": Agent   // the stored record, with tier, expiresAt

// heartbeat
"input":  { "type": "object", "additionalProperties": false, "required": ["agentId"], "properties": {
            "agentId": { "type": "string" }, "currentTask": { "type": ["string","null"], "maxLength": 140 },
            "current": { "type": "object" }, "executor": { "type": "object" }, "planner": { "type": "object" } } }
"output": { "schemaVersion": 1, "ok": true, "expiresAt": "...", "tier": "codex", "preferenceRank": 2,
            "shouldSwitch": false, "leaseConflict": false }   // HeartbeatResult

// guard
"input":  { "type": "object", "additionalProperties": false, "required": ["agentId"], "properties": {
            "agentId": { "type": "string" },
            "role": { "enum": ["planner","reviewer","executor","subagent"] },
            "current": { "type": "string", "description": "accountKey; defaults to the agent's registered current" } } }
"output": { "schemaVersion": 1, "ok": false, "action": "switch-account", "urgency": "now",
            "current": { "accountKey": "codex-1", "remainingBinding": 22, "floorPercent": 25 },
            "target": { "accountKey": "codex-2", "provider": "codex", "handoffRequired": false },
            "leaseConflict": false, "waitUntil": null, "warnings": [] }   // GuardResult in the OpenAPI file

// guard, planner with onExhausted: "wait" (both Claude accounts at the floor)
"output": { "schemaVersion": 1, "ok": false, "action": "wait", "urgency": "now", "reason": "planner-wait",
            "current": { "accountKey": "claude-2", "remainingBinding": 12, "floorPercent": 25 },
            "target": { "accountKey": "claude-1", "provider": "claude", "handoffRequired": false },
            "waitUntil": "2026-10-23T16:40:00Z", "detail": "Wait until 16:40 (Claude 1 session resets)",
            "leaseConflict": false, "warnings": [] }

// guard, same state with onExhausted: "fallback"
"output": { "schemaVersion": 1, "ok": false, "action": "switch-provider", "urgency": "now", "reason": "planner-fallback",
            "current": { "accountKey": "claude-2", "remainingBinding": 12, "floorPercent": 25 },
            "target": { "accountKey": "codex-2", "provider": "codex", "handoffRequired": true },
            "waitUntil": "2026-10-23T16:40:00Z", "detail": "Claude is at the floor until 16:40; plan on Codex 2",
            "leaseConflict": false, "warnings": [] }
```

`switch_account` has no `mode` and no `handoff` value: a provider change is detected from the target and reported as
`handoffRequired: true`. `scope` applies only to same-provider credential switches. An unsupported scope (for
example `scope: agent` for Claude) is refused with `refusal.code: "scope-unsupported"`. `scopeSource` in the result is
`request` or `default`, so an agent can tell which rule applied.

### Profiles

**Opus planner (read-heavy).** At session start and before each planning round:

1. `register_agent` with `role: planner`, `planner: {model: "claude-opus", provider: "claude"}`, and the executor slot
   it intends to use.
2. `get_usage` with `include: ["agents","chains","leases"]` for the local overview: accounts, registered agents,
   and headroom. Peer data and usage-document leases remain deferred.
3. Plan work so executors land on accounts with headroom: call `recommend_account(role: "executor")` before spawning
   each executor and pass the result into the executor's launch env.
4. Follow the returned recommendations and guard actions, which reflect the loaded config. The static MCP
   `instructions` explain the lifecycle and step-boundary rule; they do not contain generated policy. Claude
   switches are `scope: machine` and refused while another planner is on the live slot.
5. **When both Claude accounts are low** (`guard` returns `ok: false`): with `onExhausted: "wait"` (`action: "wait"`),
   finish the current step, record progress, and pause planning until `waitUntil`; with `"fallback"`
   (`action: "switch-provider"`), write a handoff note and let the orchestrator continue planning on the target
   provider, moving back to Claude at the next boundary after `waitUntil`. Decision (b) sets `fallback` as the
   default; config can still select `wait`, and the planner follows `action`, not a hardcoded rule.

**Codex executor (lean).**

1. **Pre-run check:** `guard(agentId)` before each unit of work (task, plan step, sub-agent spawn). Output is small:
   `ok: true`, or `ok: false` with one target.
2. **Switch at the floor:** on `ok: false`, finish the current atomic step, then call
   `switch_account(agentId, target: "recommended", apply: true)` (no `scope`, so the configured default applies).
   With `scope: "agent"` it gets `env.CODEX_HOME` and starts the next `codex exec` with it; with `scope: "machine"`
   `env` is null and the next unscoped `codex exec` picks up the new account from `~/.codex`.
3. **Safe mid-task handoff:** for `handoffRequired: true` (provider change), commit or stash WIP, write the handoff
   note, exit cleanly, and let the orchestrator start the new provider's CLI with the note. Never kill an in-flight
   tool call to switch.

Proposed CLI loop once the policy guard adapter ships (not available today):

```sh
agentbar guard --policy --agent "$AGENT_ID" --role executor --json \
  || eval "$(agentbar accounts switch --agent "$AGENT_ID" --target recommended --apply --format sh)"
```

### CLI exit codes

| Command | 0 | 1 | 64 | 69 | 75 |
| --- | --- | --- | --- | --- | --- |
| `accounts recommend` / `status` | Computed (including `wait`) | n/a | Bad args | Usage/state unavailable (including registry errors) | n/a |
| `accounts switch` | Planned or applied | Policy refusal or `gui-session-required` | Bad args / `unknown-target` | `switcher-unavailable`, `adapter-failed`, `registry-unavailable` or usage unavailable | `registry-busy`, `lock-busy`, `live-account-in-use`, `handoff-target-not-live` or `lease-conflict` |
| `agents *` | OK | `unknown-agent` | Bad args / `invalid-request` (validation, mismatch, too-large) | `registry-unavailable` | `registry-busy` or `registry-full` |
| `tokens create\|list\|revoke` | OK | `token-exists` or `unknown-token` | Bad args | `store-unavailable` | `store-busy` or `token-limit` |
| `guard --policy` | ok | switch or wait needed | Bad args | Usage unavailable | n/a |

The `agents register|heartbeat|list|unregister` commands ship now. Only the `guard --policy` row describes a future
CLI adapter. The existing `agentbar guard` keeps its upstream flags and semantics; the service's policy guard
blocks remaining ≤ floor (15% exactly is blocked).

---

## Agent Bar API (/api/v1)

`agentbar serve` serves the Agent Bar API through thin adapters over the same `AgentBarService` functions as the
CLI. Routing, authorization, strict decoding and response handling live in the Foundation-only
`AgentBarKit/API`; the CLI supplies transport, token hashing and an injected runtime. The full contract is
[docs/openapi/agentbar-v1.yaml](openapi/agentbar-v1.yaml). Upstream routes (`/usage`, `/cost`, `/accounts`,
`/dashboard/v1/snapshot`) keep their shapes for compatibility but now need a `read` token; new features go only into
`/api/v1`.

### Endpoints

| Method | Path | Scope | Returns |
| --- | --- | --- | --- |
| GET | `/health` | read | `{schemaVersion: 1, ok: true, status: "ok", version}`; `status` retained for legacy clients |
| GET | `/api/v1/version` | read | `VersionDocument`: `schemaVersion`, `machine`, app `version`, `apiVersion` |
| GET | `/api/v1/accounts?provider=` | read | `AccountsDocument`, including unmapped rows with `accountKey: null` and canonical Agent Bar `accountId`, as in the CLI |
| GET | `/api/v1/usage?role=&agent=&provider=&include=` | read | `UsageDocument`: accounts with windows, floor state, rank, claims; `include=agents,chains` adds agents with tiers and fallback chains; `peers,leases` are accepted but add no data yet |
| GET | `/api/v1/chain?role=` | read | `ChainDocument` (one role, or all roles without `role`) |
| GET | `/api/v1/recommend?role=&agent=&current=` | read | `RecommendationDocument` |
| GET | `/api/v1/agents?includeStale=&since=` | read | `AgentsDocument` (local agents); nonempty `since` returns 410 |
| GET | `/api/v1/peers` | read | 501 `not-implemented` after auth; peer sync deferred |
| GET | `/api/v1/leases?since=` | read | `LeasesDocument`; nonempty `since` returns 410 |
| GET | `/api/v1/events` | read | 501 `not-implemented` after auth; SSE deferred |
| POST | `/api/v1/agents/register` | agents:write | `Agent` |
| POST | `/api/v1/agents/heartbeat` | agents:write | `HeartbeatResult` |
| POST | `/api/v1/agents/unregister` | agents:write | `UnregisterAgentResult` |
| POST | `/api/v1/accounts/switch` | accounts:switch for both dry run and apply | `SwitchResult`; dry run unless `apply: true` |
| POST | `/api/v1/leases` | accounts:switch | 501 `not-implemented` after auth; standalone claim deferred |
| GET | `/api/v1/peer/state` | peer | 501 `not-implemented` after auth; ordinary tokens receive 403 |

The switch scope is checked before decoding or acting on its body: a `read` or `agents:write` token cannot even
dry-run a switch. Read-only clients plan with `GET /api/v1/recommend`. HTTP treats absent or false `apply` as a
dry run regardless of `switching.dryRunByDefault`; the CLI keeps its configured default.

Unknown, duplicate or empty query parameters return 400 `invalid-request`. POSTs require `Content-Length`
(411 if missing) and no `Transfer-Encoding` (400). Implemented write handlers require JSON content type (415
otherwise). The transport rejects lengths above 64 KiB with 413 before reading the body. After auth,
switch/unregister are capped at 16 KiB and
register/heartbeat at 64 KiB. Strict JSON rejects unknown keys, invalid types, invalid UTF-8, BOMs, excess nesting
and oversized strings. There are no CORS grants; implemented POST handlers require a supplied `Origin` to equal
`http://<Host>` or return 403. Deferred lease claims return 501 after auth without handler-level body validation;
transport framing and caps still apply.

Every error has `schemaVersion: 1` and an `error` code, except switch policy refusals, which return `SwitchResult`
with 409 (conflict/busy), 422 (policy/request refusal) or 503 (adapter unavailable). Busy conflicts include
`Retry-After: 1`. Unknown paths return 404, and unsupported methods return 405 with `Allow`, before auth. A 304
has no body. See the OpenAPI operation responses for the full status and schema contract.

### Examples

`GET /api/v1/usage?role=executor`

```json
{
  "schemaVersion": 1,
  "generatedAt": "2026-10-23T14:02:11Z",
  "machine": "mini",
  "role": "executor",
  "roleDefaulted": false,
  "policy": { "switchFloorPercent": 25, "hysteresisPercent": 5, "maxUsageAgeSeconds": 600 },
  "accounts": [
    {
      "accountKey": "codex-1", "accountId": "codex-managed:6f0c2a1e-0000-4000-8000-000000000001",
      "provider": "codex", "label": "Codex 1", "tier": "codex",
      "isActive": true, "canSwitchTo": true, "credentialState": "ok",
      "windows": {
        "session": { "remainingPercent": 22, "resetsAt": "2026-10-23T16:40:00Z", "windowMinutes": 300 },
        "weekly":  { "remainingPercent": 61, "resetsAt": "2026-10-27T09:00:00Z", "windowMinutes": 10080 }
      },
      "bindingWindow": "session", "remainingPercentBinding": 22,
      "floorPercent": 25, "atOrBelowFloor": true, "exhausted": false,
      "eligibleAt": "2026-10-23T16:40:00Z",
      "preferenceRank": 1, "allowedNow": false, "reason": "at-floor",
      "unrestricted": false, "requiresApproval": false,
      "claims": 1, "inUseBy": ["mini/exec-auth-refactor"],
      "dataConfidence": "exact", "measuredAt": "2026-10-23T14:01:30Z", "measuredBy": "mini", "usageFresh": true,
      "error": null
    },
    {
      "accountKey": "opencodego", "accountId": "opencodego-ambient:default",
      "provider": "opencodego", "label": "OpenCode Go", "tier": "opencodego",
      "isActive": true, "canSwitchTo": true, "credentialState": "ok",
      "windows": {
        "session": { "remainingPercent": 91, "resetsAt": "2026-10-23T15:30:00Z", "windowMinutes": 300 },
        "weekly":  { "remainingPercent": 70, "resetsAt": "2026-10-26T00:00:00Z", "windowMinutes": 10080 },
        "monthly": { "remainingPercent": 88, "resetsAt": "2026-11-05T00:00:00Z", "windowMinutes": null }
      },
      "bindingWindow": "weekly", "remainingPercentBinding": 70,
      "floorPercent": null, "atOrBelowFloor": false, "exhausted": false, "eligibleAt": null,
      "preferenceRank": 4, "allowedNow": true, "reason": null,
      "unrestricted": true, "requiresApproval": false,
      "claims": 0, "inUseBy": [],
      "dataConfidence": "exact", "measuredAt": "2026-10-23T14:01:45Z", "measuredBy": "mini", "usageFresh": true,
      "error": null
    }
  ]
}
```

`GET /api/v1/chain?role=executor`

```json
{ "schemaVersion": 1, "machine": "mini", "role": "executor",
  "fallbackChain": [
    { "rank": 1, "accountKey": "codex-1", "provider": "codex", "tier": "codex", "allowedNow": false, "remainingPercentBinding": 22 },
    { "rank": 2, "accountKey": "codex-2", "provider": "codex", "tier": "codex", "allowedNow": true, "remainingPercentBinding": 40 },
    { "rank": 3, "accountKey": "opencodego", "provider": "opencodego", "tier": "opencodego", "allowedNow": true, "remainingPercentBinding": 70 }
  ] }
```

`GET /api/v1/recommend?role=executor&agent=exec-auth-refactor`

```json
{ "schemaVersion": 1, "machine": "mini", "role": "executor", "roleDefaulted": false,
  "recommendedNext": { "action": "switch-account", "provider": "codex", "accountKey": "codex-2",
                       "preferenceRank": 2, "urgency": "now", "reason": "current-at-floor",
                       "detail": "Codex 1 session is at 22% (floor 25%). Codex 2 has 40% on its binding weekly window.",
                       "waitUntil": null, "handoffRequired": false } }
```

`GET /api/v1/agents` returns `{schemaVersion, machine, agents: [Agent...], removed: []}`; revisions and cursors
are omitted until incremental sync exists. An authorized `GET /api/v1/peers` or `/api/v1/events` currently returns
HTTP 501:

```json
{ "schemaVersion": 1, "error": "not-implemented" }
```

`POST /api/v1/accounts/switch` body `{"agentId":"exec-auth-refactor","target":"recommended","apply":true}` returns the
`switch_account` output shown above (scope from `switching.defaultScope`); add `"scope":"machine"` or
`"scope":"agent"` to choose explicitly. Both this request and a dry run need `accounts:switch`.
`POST /api/v1/leases` is reserved and returns 501 after the same scope check; applied switches already claim
leases through the shared core transaction.

### Versioning

- Paths are versioned (`/api/v1`). Every document, result, and error body has `schemaVersion: 1`; the bare `Agent`
  returned by register follows its own schema and carries no `schemaVersion`. Standalone lease claims are deferred.
- Within v1, changes are additive only: new optional fields, new endpoints, new enum values documented as such.
  Clients must ignore unknown fields and treat unknown enum values as "other".
- A breaking change ships as `/api/v2`, with v1 served alongside for at least one release.
- The OpenAPI file's `info.version` follows the API, not the app version. It is currently `1.0.0-draft.5`, also
  returned as `apiVersion` by `/api/v1/version`.

### Change feed

- **ETag / If-None-Match** on successful v1 GETs and `/health`: a strong ETag is the first 32 hex characters of
  SHA-256 of the redacted body, quoted. A match returns `304 Not Modified`, an empty body and the same ETag.
  `Cache-Control: no-store` remains; programmatic clients retain ETags themselves. `/usage` includes `generatedAt`,
  so it rarely returns 304 even when cached provider observations are unchanged.
- **`?since=<cursor>`** on `/api/v1/agents` and `/api/v1/leases` always returns `410 cursor-expired` for now;
  refetch without `since`. Responses omit `revision` and `cursor`. Incremental sync is deferred.
- **SSE** `GET /api/v1/events` returns 501 after auth until ws/sync; poll supported GETs instead.
- **Webhooks:** later, not v1.

### Auth and scopes

The shared authorizer and route-to-scope table in `AgentBarKit/Auth` and the `AgentBarKit/API` gate serve both
legacy and v1 routes. Scopes are independent; the token CLI always includes `read` when creating a token.

| Scope | Grants | Typical holder |
| --- | --- | --- |
| `read` | Ordinary GETs, legacy data routes and `/health`; peers/events authorize then return 501. Planning uses `/recommend`. No register, heartbeat, unregister, switch (including dry run), or lease claim. | FLEET, dashboards, other readers |
| `agents:write` (CLI alias `register`) | Register, heartbeat, unregister; permits implied heartbeat on recommend and, with `accounts:switch`, switch. Also permits configured dry-run audit records for switch. | Agents and harnesses |
| `accounts:switch` (CLI alias `switch`) | Dry-run and applied switches; standalone lease claims authorize then return 501. | Agents allowed to switch (never FLEET) |
| `peer` | `/api/v1/peer/state` authorizes then returns 501; token CLI refuses this scope until ws/sync. | Future peer pairing |

- Every route needs `Authorization: Bearer <token>`, **including loopback**, `/health` and static web UI assets.
  Query-string tokens are never accepted. Startup without a configured token is refused; the authorizer also fails closed.
  `--web-ui` is opt-in: `/` and `/icons/*` require a bearer token with `read` scope, and anonymous requests receive 401.
  Without `--web-ui`, authorized requests to those paths return 404. A plain browser tab cannot open the dashboard.
  Browser access from the app’s Preferences through a session mechanism, never a token in the URL, is planned
  for a later release.
- **Token sources:** `serve` automatically loads the token store and merges it with `AGENTBAR_SERVE_TOKEN` and
  `--token-file PATH`. Env/raw-file tokens grant only `read`; JSON files contain named SHA-256 digest records with
  scopes, `createdAt` and optional `expiresAt`. External token files must be regular, owned by the effective user,
  at most 64 KiB, with no group/other permissions (0600 or 0400); symlinks are rejected. See the
  [file format](dashboard-api.md#configuring-the-token).
- Generate tokens with at least 32 random bytes; the CLI validates a minimum length of 32 characters, not entropy.
  `--dashboard-token` is rejected because argv exposes secrets. `CODEXBAR_DASHBOARD_TOKEN` remains ignored.
  The app stores its raw helper token in its own Keychain item and sends it through the helper environment only
  (`a23b6e9bd`); it is no longer encoded in `http-server.json`.
- **Token management:** `agentbar tokens create --name fleet` prints a generated `abt_` token once; store it in
  the client's secret store. `tokens list [--json]` shows metadata without tokens or digests;
  `tokens revoke --name fleet` removes the record. `--scope register` adds `agents:write`; `--scope switch` adds
  `accounts:switch`; comma-separated or repeated scopes and wire names are accepted. No expiry is set unless
  `--expires-in-days N` is supplied. Names are bounded lowercase identifiers; `env` and `token-file` are reserved.
- **Digest store:** `~/Library/Application Support/Agent Bar/api-tokens/tokens.json`, with only SHA-256 digests,
  never raw tokens. The directory is 0700; the file and lock are 0600. Writes are locked and atomic, limited to
  64 records/64 KiB, and refuse unsafe paths, symlinks, hardlinks, wrong ownership or permissions. The root and
  clock are injected in tests. This file store replaces the planned API-token Keychain store; the app's separate
  helper-token Keychain item is unchanged. Menu token controls remain future work.
- **Reload:** the store is checked on each request, so creation/revocation takes effect on the next request
  without restarting. Env and external `--token-file` credentials remain startup snapshots. If the store becomes
  unreadable, store tokens fail closed while static credentials remain available. Static records win duplicate
  names/digests with a warning; pointing `--token-file` at the store loads it once.
- Missing, malformed, invalid or expired tokens receive 401 with `WWW-Authenticate: Bearer`; invalid/expired
  tokens add `error="invalid_token"`. Missing scopes receive 403 with `error: "insufficient-scope"` and
  `requiredScope`. All these errors carry `schemaVersion: 1`.
- Authenticated requests, including 403 insufficient-scope refusals, use a bucket per principal name and the
  route’s required scope. Reads allow burst 20, refill 10 requests/second. Failed authentication
  is limited per source IPv4: burst 10, refill one attempt every six seconds. An exhausted address is checked
  before authorization, even for a subsequent valid token. Limits return 429 with `Retry-After` in whole seconds
  and `{ "schemaVersion": 1, "error": "rate-limited" }`. Agent writes use burst 20/refill 10 per second;
  `accounts:switch` uses burst 1/refill 1 per second for both dry run and apply.
- CLI default bind: `--host tailscale`, auto-detecting exactly one IPv4 in 100.64.0.0/10 on `utun*` (macOS) or
  `tailscale*` (Linux). An explicit Tailscale IP must also belong to such an interface. Explicit `localhost` or
  127.0.0.0/8 selects local-only mode; the app-managed helper defaults to explicit loopback. Wildcard, LAN, other
  public addresses and IPv6 are refused. `--allowed-host NAME` adds a validated MagicDNS hostname only with a
  Tailscale bind; `--allow-plain-http` is a deprecated no-op.
- Port precedence at startup is `--port` > config `serve.port` > 8765; 8080 is a future
  [cutover](#cutover-per-mac-with-bens-approval) setting. The app helper passes `--port`, so its setting wins.
  Agent Bar serves HTTP; Tailscale encrypts the overlay link. See [Security hardening](#security-hardening).

| Token source | Effective scopes |
| --- | --- |
| `AGENTBAR_SERVE_TOKEN` | `read` |
| Raw `--token-file` | `read` |
| JSON `--token-file` | Exactly the recorded scopes |
| Auto-loaded token store | `read`, plus requested `agents:write` and/or `accounts:switch` |
| App-managed helper | Its env token grants `read` |
| FLEET (`tokens create --name fleet`) | `read` only |

Read-only API requests never register, heartbeat, claim leases or switch accounts. Service refresh can still
persist floor latches and evaluate post-checks (including `switch-reverted` audits); provider fetches can refresh
credentials and caches. GETs and agent writes share usage observations for `--refresh-interval` (default 60 s).
Applied switches fetch fresh, uncached usage. GETs can return 504 `timeout`; a shared fetch may finish afterward.
Write operations run to completion rather than being cancelled at the read deadline.

### How FLEET connects

[FLEET](https://github.com/BenSheridanEdwards/FLEET) is Ben's workflow planner. It plans which agents do what; it
never runs an agent runtime itself.

- On each Mac, run `agentbar tokens create --name fleet`. It prints a **`read`-only token once**; put that token
  in FLEET's secret store, exposed to the client as `AGENTBAR_FLEET_TOKEN`.
- Base URL: `http://<mac's Tailscale IPv4>:8765/api/v1`. A MagicDNS name works when the server is started with
  `--allowed-host NAME`. The approved cutover changes `serve.port` to 8080 and FLEET's URL to match.
- Read `/usage`, `/chain`, `/recommend`, `/agents`, `/accounts`, `/leases` and `/version` under that base URL.
  Writes return 403 for this token, including dry-run switches, or 429 when the rate budget is exhausted.
  Use `GET /api/v1/recommend` to plan.
- Poll no faster than `--refresh-interval` (default 60 s). Send the previous ETag in `If-None-Match` and retain
  the previous body on 304, but expect `/usage`'s `generatedAt` to change its ETag often. Read rate limits are
  burst 20/refill 10 per second; honor `Retry-After` on 429.
- A nonempty `since` on agents/leases returns 410: refetch without it. Peers and events return 501 after auth;
  there is no SSE subscription or peer replica feed yet. Read each Mac separately for now.
- It uses headroom (`remainingPercentBinding`, `allowedNow`, `claims`), tiers, and `preferenceRank` to decide which
  agents to assign and where, for example sending heavy work to the Mac whose executors sit on Codex tier with the
  most headroom, or marking a plan "will run on OpenCode Go tier".
- The agents recheck quota and request their own switches at step boundaries. FLEET's view can be stale by a
  refresh interval; the agent's own check is authoritative.

```sh
# Omit If-None-Match on the first request; substitute the previous response's ETag later.
curl -sS -H "Authorization: Bearer $AGENTBAR_FLEET_TOKEN" \
  -H 'If-None-Match: "<etag>"' \
  "http://100.x.y.z:8765/api/v1/usage?role=executor&include=agents"
```

---

## Two machines over Tailscale

### Sign-in per Mac

Every subscription is signed in **separately on each Mac** with an interactive login on that Mac:

| Provider | Per-Mac sign-in |
| --- | --- |
| Codex ×2 | `agentbar codex-accounts add` → `codex login` with that account's Agent Bar `CODEX_HOME` |
| Claude ×2 | claude-swap on that Mac (`cswap` add/login per slot) |
| Grok ×2 / 1 | `grok login --device-auth` with that account's `GROK_HOME` (after managed homes) |
| OpenCode Go | A separate API key per Mac (revocable on its own), entered in the Agent Bar UI on that Mac. If OpenCode allows only one key, reusing it on the second Mac is open question Q17; until Ben decides, only one Mac holds Agent Bar's OpenCode Go usage key, and the other Mac shows OpenCode Go usage from the peer snapshot (same `accountKey`). Agents' own `opencode` CLI login on each Mac is outside Agent Bar and unaffected |

**Why not copy `auth.json`.** OAuth providers commonly rotate refresh tokens: each refresh returns a new refresh token
and invalidates the old one, and reuse of an old token can be treated as theft and revoke the whole session family.
With a copied `auth.json`, the first Mac to refresh breaks the other; worse, both may end up logged out. Separate
logins give each Mac its own token family, so they never interfere. Agent Bar has no command that exports or imports
tokens.

### Local execution

Agents run on the Mac where they were started and use that Mac's interface: CLI, MCP (stdio), or HTTP on that Mac's
Tailscale IP. They switch that Mac's accounts only. A planner on the mini can see executors on the Studio (through the
shared registry) but cannot switch the Studio's accounts.

### What is shared

| Data | Shared? | How |
| --- | --- | --- |
| Credentials | **Never** | n/a |
| Usage | Each Mac measures its own; the peer's fresher snapshot fills gaps for the same `accountKey` | `/api/v1/peer/state` |
| Agent registry | Each Mac owns its agents; the peer keeps a read-only replica | `/api/v1/peer/state` |
| Leases | Each Mac owns its leases; caps count both | `/api/v1/peer/state` |
| Active account | **Per Mac.** Quotas are account-level, so both Macs see the same usage, but each Mac has its own active account. | n/a |
| Policy | Not synced. Configure the same file on both; the API exposes a `policyHash` so a mismatch shows a warning. | n/a |

### Peer protocol

- Each Mac pulls `GET /api/v1/peer/state?since=<cursor>` from the other every 15 s (and on SSE events when available).
  Pull-only means no inbound writes: a Mac never writes another Mac's state.
- **Auth:** a per-peer token with only the `peer` scope. The **pulling** Mac generates its own token
  (`agentbar peers pair --create`), keeps it in its own Keychain (`com.bensheridanedwards.agentbar.peers`), and
  displays only its SHA-256 digest. Ben enters that digest on the other Mac (`agentbar peers pair --add-digest`),
  which stores it like any API token digest. The secret itself never leaves the Mac that uses it, so no token is
  copied between machines. The server also checks that the request's source IP is the configured peer's Tailscale IP. Checking Tailscale identity through
  `tailscale whois` is a later extra.
- **Bind:** the Tailscale IPv4 only. Agent Bar refuses `0.0.0.0`, wildcard, and LAN addresses. Tailnet policy should
  allow TCP 8765 (8080 after cutover; both while only one Mac has cut over) only between the two Macs (and FLEET's
  host).

### Offline behavior

| Situation | Behavior |
| --- | --- |
| Peer unreachable | This Mac keeps working fully on local data. After 3 failed pulls (about 45 s), the peer is `stale`: its agents show greyed with "last seen". |
| Peer's leases while offline | Still counted until their own `expiresAt`, never extended. Then they drop, and the account frees up. |
| Peer's usage snapshots | Used only within `maxUsageAgeSeconds`; then ignored. |
| Both Macs claim while partitioned | Possible. When they reconnect, the [race rule](#leases) picks one claim; the loser re-recommends at its next boundary. |
| Split brain on credentials | Not possible: credentials are never shared, and neither Mac writes the other's state. |
| Peer comes back | Full resync with `since` (or `410` → full fetch); `stale` cleared. |

---

## Menu bar

Annotation badges and menu policy display are deferred to ws/menubar. The CLI, HTTP API and MCP already
honor `account-disabled`, `account-expired` and `account-exhausted`.

### Accounts and switching

Each provider shows every account: Claude ×2, Codex ×2, Grok ×2 (soon 1), OpenCode Go. Each row shows its
binding window remaining %, a floor marker at the configured floor (default 15%), reset time, `claims`, and
"in use by N agents". Rows have **Switch**, which is always `scope: machine` (the Mac's active account),
whatever `switching.defaultScope` says; rows also mark which account is the machine-wide active one and, per
agent, which accounts agents hold through `scope: agent`. The existing Codex "System Account" submenu
(`requestCodexSystemPromotionFromMenu`) and claude-swap "Switch Account…" both go through one app-side
`AccountSwitchCoordinator`, which calls the same service method as the CLI, takes `account-switch.lock`,
writes the audit log (`actor.kind: "user"`), and confirms if agents are on the live account ("2 agents are
using Codex 1. Running sessions keep their account. Switch anyway?").

**Policy settings.** Settings → Accounts shows the three configurable values with Ben's **DECIDED** defaults
(2026-10-23 16:01 BST): sub-agent chain order ((a), "OpenCode Go last but always allowed", with
"OpenCode Go first / last" as a one-click reorder of `roles.subagent.chain`), planner when Claude is low
((b), "Fall back to OpenCode Go", with "Wait for reset" and max wait also supported), and Codex
switch default ((c), "Per agent", its own `CODEX_HOME`, with "Machine-wide" also supported). They write the same
config keys as hand edits; there is no separate code path.

**Planner state.** When planners are configured to `wait` (the alternative for decision (b)), the Claude section shows "Planners waiting
until 16:40 (Claude 1 resets)"; when they have fallen back, it shows "Planners on Codex 2 until Claude resets at
16:40".

**CLI link.** Settings → Advanced "Install CLI" links `agentbar` only. After cutover it also shows the `codexbar`
alias status (installed by the cutover script, pointing at this app's helper).

### Agents section

Model seam (pure, testable): `AgentSectionState` in `Sources/CodexBar/AgentBar/AgentSectionState.swift`, built from
`AgentsDocument` and `UsageDocument` by `AgentSectionState.make(agents:usage:policy:now:hidePersonalInfo:)`.

Each agent row (from both Macs) shows:

- avatar (re-encoded 64 px, monogram fallback), name, origin chip (`GrokBot`, `Claude Code`, ...), machine
  (`mini` / `studio`);
- current task (one line, truncated);
- **planner slot** `claude-opus · Claude` with its tier chip, and **executor slot** `gpt-5-codex · Codex` with its
  **fallback tier chip** (`Codex tier`, `Claude tier`, `OpenCode Go tier`; the chip names the tier only, since OpenCode
  Go's rank depends on the role's configured chain, with decision (a) defaulting to last);
- the current account (`Codex 2`) with its binding remaining % (red/amber below 10%/50% as in
  `AccountMenuLayoutPlanner`), its switch scope (`own home` for `scope: agent`, `machine` otherwise), and **its role's**
  chain from config (for example `Codex 1 › Codex 2 › Grok (excluded) › OpenCode Go`, or
  `OpenCode Go › Codex 1 › ...` for sub-agents if configured "first") with the current link highlighted;
- stale (peer offline / expired) rows greyed with "last seen 3 min ago".

Rows group by machine, then role. The OpenCode Go tier uses an informational style, not an error style. A summary
line reads like "5 agents · 3 Codex tier · 1 Claude tier · 1 OpenCode Go". An `@Observable AgentBarMenuModel` (owned
with `@State`) watches the registry directory and the peer replicas (file-system source plus 15 s poll fallback),
reads off the main actor, and publishes on `@MainActor`. Tests use the state seam only.

---

## Security hardening

Security's static review of upstream v0.80.0 (`~/vet/codexbar/summary.md`) is input data. The findings below
were verified against the pre-hardening tree; they describe the starting exposure, not current behavior. Status
and commit references identify what `ws/hardening` and `ws/switching` implement. Remaining work is explicitly assigned.

### Verified findings and fixes

| # | Finding before hardening | Current fix and remaining work | Status / commit | Owner |
| --- | --- | --- | --- | --- |
| H1 | Loopback `/usage`, `/cost` and `/accounts` skipped auth; `/health` and browser assets were public. | Central scope gate before config/cache reads on every route, including `/health`, on every bind. Startup requires a token and the authorizer fails closed. `--web-ui` is off by default; when enabled, static HTML/icons also require a `read` bearer token. | **Done for current routes**, `75d496471`; scope types/table `8833ac858`. Future handlers must use that table. | ws/hardening; ws/api for new routes |
| H2 | iCloud include-secrets defaulted to true. | Both sync and include-secrets default to false. Explicitly stored true remains true; existing synced data is not removed. | **Done**, `a23b6e9bd` | ws/hardening |
| H3 | Codex `chatgpt_base_url` could send the bearer to an arbitrary initial host. | Authorized usage, reset-credit, workspace-balance, spend-control and PAT URL builders accept only exact `chatgpt.com` or `chat.openai.com`, HTTPS, port absent/443, no userinfo/query/fragment. Invalid overrides fall back to the default and log once without logging the supplied value. No escape hatch. | **URL policy done**, `0e670071b`; provider UI warning deferred. | ws/hardening; ws/menubar for warning UI |
| H4 | `--dashboard-token` exposed argv/history; app saved its token in `http-server.json`; no scoped records or token file. | Env/private token files only; argv tokens rejected. Named SHA-256 records support scopes and expiry. `tokens create\|list\|revoke` manages the 0600 digest file in a 0700 directory; serve reloads it per request. App helper token remains in its separate Keychain item; legacy JSON migrates only after a successful store write, preserving the original on failure. | **Done**, hardening plus ws/api token lifecycle/file store. | ws/hardening; ws/api |
| H5 | Manual keys, cookies and token accounts persist in plaintext 0600 config; several provider writers persist refresh tokens. | Opt-in `config migrate-secrets` moves generic `apiKey`, `secretKey`, `cookieHeader`, `pluginSecrets`, token-account tokens and StepFun `region` into `com.bensheridanedwards.agentbar.secrets` with device-only accessibility and no-UI reads. Config holds per-provider `secretRefs`; migration publishes only after every write is read back successfully. `secretStorage` defaults to `file` (D7). App/helper ACL verification and the provider-specific files below remain open. | **Config mechanism implemented**, `2e299f7a1`; StepFun dump/sync leak fixes `a23b6e9bd`. No live migration or ACL validation claimed. | ws/switching for config storage; signing/ACL validation before opt-in rollout |
| H6 | `--identity redacted` missed `/usage` identities and `/cost` paths; logging redaction is pattern-based. | Legacy routes retain identity modes: usage strips labels/organizations/dashboard emails and cost omits project/source paths in redacted mode; cache keys include mode. Every v1/health response, MCP tool result and service-backed CLI JSON uses the shared `AgentBarRedaction` tree walk for emails, home prefixes, tokens and noncanonical account IDs. Only authorized applied HTTP/MCP switch results preserve `env.CODEX_HOME`/`env.GROK_HOME`; CLI shell output also keeps its environment. `config --show-secrets` stays local-terminal only. | **Done**, legacy `fdc05c42b` plus ws/api shared redaction and leak contracts. | ws/hardening; ws/api |
| H7 | A bearer could query disabled providers. | Legacy `/usage`, `/cost` and snapshot intersect queries with enabled providers; requests naming only disabled providers get 403. Legacy `/accounts` lists saved metadata, including disabled providers. V1 uses the same account service as the CLI: unmapped rows remain visible with `accountKey: null` and canonical Agent Bar `accountId`. | **Done**, legacy `fdc05c42b`; v1 follows the CLI account contract. | ws/hardening; ws/api |
| H8 | Browser localStorage persisted token and snapshots. | Opt-in UI keeps token/snapshot only in page memory, clears them on sign-out, and purges legacy storage keys at load. Reload requires token re-entry; no persisted snapshot is painted. Display preference may still persist. | **Done**, `588056bbc` | ws/hardening |
| H9 | Wildcard/LAN binds were possible; HTTP had no TLS. | CLI defaults to Tailscale IPv4 auto-detection; explicit loopback is allowed. Explicit 100.64.0.0/10 addresses require a matching tunnel interface. Wildcard, LAN, other public addresses and IPv6 are refused. MagicDNS names need `--allowed-host`; `--allow-plain-http` is a deprecated no-op. Tailscale supplies link encryption; built-in TLS remains out of scope. | **Done**, `01ae8e744`; port 8765 was already set by ws/identity. | ws/hardening; ws/rollout for later port cutover |
| H10 | POST bodies add attack surface. | Transport cap 64 KiB, checked from `Content-Length` before body read; implemented POST handlers cap switch/unregister at 16 KiB and register/heartbeat at 64 KiB. Length is required (411); transfer encoding is refused (400); reads retain 5-second idle/10-second total deadlines. `Expect: 100-continue` is supported. Strict JSON, JSON content type (415), and same-origin checks (403); no CORS grants. Scope checks precede handler decoding and side effects. | **Done**, ws/api; socket validation belongs to the orchestrator. | ws/api |
| H11 | Security saw upstream codesign/spctl failures on the mini, including `/bin/ls` assessment trouble. | Verify Agent Bar signing and Gatekeeper acceptance on each Mac before launch. Developer ID decision remains separate. Never bypass quarantine or Gatekeeper. | **Deferred**; hardening does not establish installation clearance. | ws/rollout |
| H12 | No token rate limiting, failed-auth throttling, CSP or frame protection. | Read/agent writes burst 20/refill 10 per second; switches burst 1/refill 1 per second, including dry runs. Valid tokens use the bucket for the route’s required scope even for 403 insufficient-scope refusals. Failed-auth burst 10/refill one per six seconds per IPv4; exhausted IPs are checked before auth. 429 includes `Retry-After`. Every response has `no-store`, nosniff, frame denial, no-referrer, CSP and CORP `same-origin`; HTML also has COOP `same-origin` and permits only hashed scripts/styles, same-origin fetches/images and data images. | **Done**, hardening `588056bbc` plus ws/api headers and write limits. | ws/hardening; ws/api |
| H13 | Plugins, hooks, remote SSH and all-accounts broaden exposure; app has no App Sandbox. | Retain ws/identity defaults and Agent Bar remote-helper paths. Review enabling these features separately; App Sandbox is out of scope. | **Outside this PR**; ws/identity baseline unchanged. | ws/identity; ws/rollout review |

**Implemented:** shared auth/scopes, data-route H1–H4, H6–H10 and H12, plus StepFun dump/sync fixes and the
opt-in H5 config-secret mechanism. H5 remains partial for the provider-owned files and ACL work listed below.
H4 token lifecycle, H6 shared JSON redaction and H10 bounded POST handling now ship with ws/api. See
[Auth and scopes](#auth-and-scopes) for the exact token and bind contracts and [dashboard API](dashboard-api.md)
for headers, error bodies and current endpoints. `AgentBarJSON.encodeRedacted` applies one `AgentBarRedaction`
policy to DTOs at the HTTP/MCP/CLI JSON boundary, including errors and future fields. Canonical Agent Bar IDs survive;
other account IDs become `redacted`. Email/token-shaped text is scrubbed and home prefixes become `~`.
Validated avatars are preserved. Only an applied HTTP/MCP switch with an `accounts:switch` grant may return raw
`env.CODEX_HOME` or `env.GROK_HOME`; CLI JSON scrubs them, while `--format sh` keeps the requesting shell's env.
Legacy identity modes are unchanged.

### Credential audit follow-ups

The audit labels below correspond to the refresh-token persistence review. Ben accepted these deferrals (D15);
none should be read as a claim that all Agent Bar secrets now live only in the Keychain.

| Audit item | Current state after switching | Remaining work / owner |
| --- | --- | --- |
| J1 — StepFun | `a23b6e9bd` closes config-dump and plain CloudKit payload leaks. `2e299f7a1` includes the `region` access/refresh pair in migration and hydration. It remains plaintext with the default `secretStorage: file`. | Ben's opt-in migration after app/helper ACL validation; mechanism complete in ws/switching. |
| J2/J3 — Antigravity | `antigravity/oauth_creds.json` still persists OAuth JSON. Its duplicate token-account config entry is covered by the generic opt-in H5 migration. Explicit include-secrets sync behavior is unchanged. | The OAuth file needs a deferred provider-specific Keychain store; outside Agent Bar's four-provider scope. |
| J4 — Antigravity staging | Scoped fetches still stage credentials in a private temporary file, then delete it. | Deferred provider-specific removal of file staging. |
| J5 — Factory | `factory-session.json` still persists a WorkOS refresh token. | Deferred provider-specific Keychain store. |
| J6/J8 — Gemini | Refresh still rewrites the CLI-owned `oauth_creds.json`; the curl timeout fallback still stages the refresh request body in a temporary file. | Deferred provider-specific storage/transport work. |
| J7 — Codex promote | Machine-wide promotion still copies CLI-owned `auth.json` into the active Codex home. The default agent scope avoids promotion; machine scope requires config or a request selecting it. Codex/Grok CLI-owned credentials remain the documented file exception: 0600 files in 0700 homes, never copied off the Mac. | Per-home CLI keyring support remains a risk to verify; ws/switching makes no claim to have validated it. |
| Claude refresh-failure gate | An unsalted SHA-256 of the refresh token remains in UserDefaults. | Deferred beyond ws/switching: an HMAC needs a Keychain-held key and the same app/helper ACL decision as D7. |

**Opt-in storage (D7).** `agentbar config migrate-secrets --json` previews metadata paths without reading the
Keychain. `--apply` re-loads under the config write lock, writes and verifies each secret, then publishes a 0600
config with `secretStorage: keychain`. Any store or verification failure leaves the original config bytes intact;
successfully written Keychain items may remain for a retry. Normal saves in keychain mode preserve plaintext for a
field whose store write fails and report `store-failed:<path>`. Missing or denied reads preserve the reference,
clear the in-memory value and report `missing-secret:<path>`. Token-account metadata remains, with `token: ""` on
disk. Tests inject in-memory stores; `processDefault()` supplies no real store in a test process.

Automatic migration is off. Ben's recommended default is `secretStorage: file` until signing and app/helper
Keychain ACLs are checked on the mini; no-UI access by both binaries is not established by fixture tests.

Other retained limits: usage fetches can refresh credentials, write caches or invoke provider helpers; service
refresh may persist floor latches and post-check audits. `read` is an authorization scope, not a guarantee of
side-effect-free provider I/O. Legacy email redaction is not the stricter v1 JSON policy. No send timeout was
added, so slow readers can still pressure availability;
request rate limits do not solve that. Codex URL rejection is logged, with the provider warning UI deferred to
ws/menubar. `/health` now returns `{schemaVersion: 1, ok: true, status: "ok", version}` and requires `read`;
`status` remains for older dashboards. Signing, App Sandbox, built-in TLS and local `config --show-secrets` remain
outside ws/api.

### Standing rules

- Nothing installs over or runs against Ben's real credentials until he approves the rollout step.
- Tests never prompt the Keychain, never read real accounts, never probe live providers (see
  [Testing](#testing-and-safety-rules)).
- Agent Bar never reads upstream's Keychain service `com.steipete.codexbar.cache`.

---

## Configuration

`~/.config/agentbar/config.json` (0600). It keeps upstream's `CodexBarConfig` keys (providers, token-account
metadata) and adds fork-only keys decoded by `AgentBarKit`. Unknown top-level values, including fork keys,
survive ordinary app and CLI config saves. `secretStorage` defaults to `file`; the optional
[H5 migration](#credential-audit-follow-ups) replaces owned secrets with per-provider `secretRefs`. The file is
plain JSON; the `//` comments below are annotations for this document only. See the valid JSON
[mapping skeleton](agentbar-config.example.json) for a starting config.

```jsonc
{
  "version": 1,
  "providers": [],
  "secretStorage": "file",
  "machine": { "id": "mini", "displayName": "Mac mini" },
  "accounts": [
    { "accountKey": "codex-1", "provider": "codex", "label": "Codex 1",
      "source": { "kind": "codex-managed", "id": "6F0C2A1E-0000-4000-8000-000000000001" } },
    { "accountKey": "codex-2", "provider": "codex", "label": "Codex 2",
      "source": { "kind": "codex-managed", "id": "6F0C2A1E-0000-4000-8000-000000000002" } },
    { "accountKey": "claude-1", "provider": "claude", "label": "Claude 1", "source": { "kind": "claude-swap", "id": "1" } },
    { "accountKey": "claude-2", "provider": "claude", "label": "Claude 2", "source": { "kind": "claude-swap", "id": "2" } },
    { "accountKey": "grok-1", "provider": "grok", "label": "Grok 1", "source": { "kind": "grok-system", "id": "live" } },
    { "accountKey": "opencodego", "provider": "opencodego", "label": "OpenCode Go",
      "source": { "kind": "token-account", "id": "B1D9..." } }
  ],
  "policy": { "excludedProviders": ["grok"] },
  "accountPolicy": {
    "switchFloorPercent": 15,
    "hysteresisPercent": 5,
    "maxUsageAgeSeconds": 600,
    "bindingWindows": ["session", "weekly"],
    "providers": {
      "codex":      { "floorPercent": 15 },
      "claude":     { "floorPercent": 15 },
      "grok":       { "floorPercent": 15, "bindingWindows": ["credits"] },
      "opencodego": { "unrestricted": true, "floorPercent": null, "requiresApproval": false, "warnPercent": 10,
                      "bindingWindows": ["session", "weekly", "monthly"] }
    },
    "roles": {
      "executor": { "chain": [ { "accountKey": "codex-1" }, { "accountKey": "codex-2" },
                               { "accountKey": "claude-1" }, { "accountKey": "claude-2" },
                               { "accountKey": "opencodego" } ] },
      // DECIDED (a), Ben, 2026-10-23 16:01 BST: OpenCode Go last but always allowed. "First" remains configurable.
      "subagent": { "chain": [ { "accountKey": "codex-1" }, { "accountKey": "codex-2" },
                               { "accountKey": "claude-1" }, { "accountKey": "claude-2" },
                               { "accountKey": "opencodego" }, { "accountKey": "opencodego-2" } ] },
      // DECIDED (b), Ben, 2026-10-23 16:01 BST: "fallback" to OpenCode Go. "wait" remains configurable.
      // Grok is always excluded and cannot be opted back in (1 Nov 2026).
      "planner":  { "chain": [ { "accountKey": "claude-1" }, { "accountKey": "claude-2" } ],
                    "onExhausted": "fallback", "fallbackChain": [ { "accountKey": "opencodego" } ],
                    "maxWaitMinutes": null },
      "reviewer": { "chain": "planner" }
    },
    "defaultRole": "executor",
    "switching": {
      // DECIDED (c), Ben, 2026-10-23 16:01 BST: codex "agent" (own CODEX_HOME). "machine" remains configurable.
      // claude supports only "machine" today. The machine-wide active account always exists; the menu bar uses it.
      "defaultScope": { "codex": "agent", "claude": "machine", "grok": "agent" },
      "dryRunByDefault": true,
      "lockTimeoutMilliseconds": 500,
      "postCheckSeconds": 600
    },
    "agents": { "ttlSeconds": 600, "maxAgents": 64 },
    "leases": { "ttlSeconds": 600 },
    "audit": { "enabled": true, "logDryRuns": false, "maxBytes": 1048576, "keepFiles": 3 }
  },
  // --port overrides this; 8080 is reserved for the approved cutover. bind/webUI config keys are ignored.
  "serve": { "port": 8765 },
  // Stdio MCP switch apply is opt-in; --allow-switch/--no-allow-switch override this at startup.
  "mcp": { "allowSwitch": false },
  "peers": [ { "machine": "studio", "baseURL": "http://100.101.102.103:8765",
               "tokenRef": { "keychainService": "com.bensheridanedwards.agentbar.peers", "keychainAccount": "studio" } } ]
}
```

Rules:

- `floorPercent: null` is allowed only with `unrestricted: true`. Floors are 0–100; 0 is allowed with a warning.
- Setting `providers.opencodego.floorPercent` (e.g. 10) keeps it unrestricted but stops recommendations from driving
  it to zero.
- `requiresApproval: true` makes applied switches need `approvedBy`; default `false` everywhere.
- `accountKey`s must match on both Macs; `source` is per Mac.
- `roles.<role>.onExhausted` is `"wait"` or `"fallback"`; `fallbackChain` is required for `"fallback"` to have an
  effect, and `maxWaitMinutes` (positive integer or `null`) is read only with `"wait"`.
- `switching.defaultScope.<provider>` is `"agent"` or `"machine"`. A value the provider can't do (`"agent"` for
  Claude today) produces a policy issue and is coerced to its supported scope (`"machine"` for Claude).
- `switching.lockTimeoutMilliseconds` is clamped to 25–10,000 with a policy issue. The post-check delay defaults
  to 600 seconds and is evaluated on service refresh, not by a background timer.
- Audit rotation defaults to 1 MiB and three retained files; invalid limits are repaired with a policy issue.
- `secretStorage` accepts `"file"` or `"keychain"`; an invalid value falls back to `file` with a load issue.
- The three configurable values ((a), (b), (c)) must be the same on both Macs; they are part of `policyHash`, so a
  mismatch shows a warning.
- `serve.port` must be an integer from 1 to 65535; invalid values fall back to 8765 with a policy issue. At
  startup, `--port` overrides `serve.port`, which overrides 8765. An unreadable config without a flag warns and
  uses 8765 for the port; v1 routes needing that config still fail closed. The listening message names the port
  source. The app helper always passes `--port`, so its setting wins. The runbook uses 8765 side by side and 8080
  after approved cutover.
- `serve.bind` and `serve.webUI` are reserved, preserved on save and ignored; use `--host` and `--web-ui` instead.
- `mcp.allowSwitch` must be boolean; an invalid value produces a policy issue and disables switch apply.
  Missing config defaults to `read` + `agents:write`. `--allow-switch` / `--no-allow-switch` override config;
  `--read-only` grants only `read`. Grants are fixed at MCP startup, while operation config is reloaded per call.
  An unreadable startup config warns and resolves grants from flags/defaults; config-dependent calls report
  `config-unavailable`.
  Unknown `mcp` keys survive saves, and an entirely unset `mcp` block is omitted when encoding.
- Unknown keys are preserved by config saves and ignored by policy decoding; invalid policy values are repaired
  with issues exposed by service-backed account commands. General config linting is a separate CLI surface.

---

## Rollout and coexistence

### Deployment stages

These are install stages, not a PR plan; the PR plan is the [Workstream plan](#workstream-plan).

1. **Development (side by side).** Agent Bar is built and tested with stubs only. Nothing runs on Ben's real accounts.
2. **Mac mini, side by side** (after Ben approves). Upstream CodexBar keeps running; Agent Bar runs next to it.
3. **Mac Studio, side by side** (after the mini is verified and Ben approves).
4. **Cutover** on each Mac (mini first), once Agent Bar has proven itself in burn-in on that Mac and only with Ben's
   explicit approval for that Mac: upstream is quit and moved aside, and Agent Bar takes over the `codexbar` name and
   port 8080 (decision (d), decided 2026-10-23).

### Per-Mac install (mini first, then Studio)

1. **Signing check.** Install the Agent Bar build signed with Ben's Developer ID (notarized) or, for dev, an ad-hoc
   build. On that Mac run `codesign --verify --deep --strict --verbose=2 "/Applications/Agent Bar.app"`,
   `spctl --assess --type execute -vv "/Applications/Agent Bar.app"`, and `xcrun stapler validate` (Developer ID
   only). If system binaries such as `/bin/ls` also fail `spctl`, the Mac's trust setup is broken (Security's mini
   finding); fix that first and do not bypass Gatekeeper.
2. **Install** to `/Applications/Agent Bar.app`. Upstream `/Applications/CodexBar.app` is untouched. Don't link
   `codexbar` on PATH before cutover; link `agentbar` only if Ben wants it.
3. **First launch** starts with no providers enabled and no reads of upstream state.
4. **Sign in per account** interactively on this Mac (see [Sign-in per Mac](#sign-in-per-mac)). Assign
   `accountKey`s matching the other Mac.
5. **Optional settings import:** `agentbar migrate from-codexbar --dry-run` reads this Mac's
   `~/.config/codexbar/config.json` and prints what it would copy: enabled providers, `claudeSwapEnabled` and its
   executable path, menu and display prefs, token-account **labels**. It never copies tokens, never reads upstream's
   Keychain or `.bak-*` files, and never writes upstream files. `--apply` copies the metadata. For secrets in upstream's
   plaintext config (OpenCode Go token accounts), `--rewrap-secrets` moves the value into an Agent Bar Keychain item on
   **this Mac only**, after Ben confirms; re-entering the key is the alternative. Managed Codex homes are not copied
   (two apps refreshing one token family would collide); sign in again instead.
6. **Serve:** create tokens (`agentbar tokens create`), write the serve token to a 0600 file, and install the
   LaunchAgent `com.bensheridanedwards.agentbar.serve` running
   `"/Applications/Agent Bar.app/Contents/Helpers/agentbar" serve --bind tailscale --port 8765 --token-file ~/.config/agentbar/serve.token`.
7. **Pair peers** (after both Macs are installed): on each Mac, create its outbound `peer` token and enter only its
   digest on the other Mac (see [Peer protocol](#peer-protocol)); no token is copied between the Macs.
8. **Verify:** every account shows usage; `agentbar accounts status --json` and `GET /api/v1/usage` match; a dry-run
   switch plans correctly; an applied `scope: agent` switch on a test agent works (and, only if Ben wants it tested,
   a `scope: machine` switch with no agents on the live account); unauthenticated requests get 401; nothing
   listens on `0.0.0.0` (`lsof -nP -iTCP:8765 -sTCP:LISTEN`).
9. **Burn-in** for a period Ben chooses, then repeat on the Studio.

During side-by-side running, both apps read the same claude-swap and Codex CLI state. Use only Agent Bar to switch
accounts, so the two apps don't race.

### Cutover (per Mac, with Ben's approval)

**Decided by Ben, 2026-10-23:** at cutover Agent Bar takes over the `codexbar` CLI name and upstream's serve port
(8080, upstream's compiled default in `CLIServeCommand.swift:18,822` and `HTTPServerConfiguration.swift:8`, matching
Security's `127.0.0.1:8080` finding). Agent Bar keeps its bundle ID `com.bensheridanedwards.agentbar`, Keychain
prefix, and `~/.config/agentbar`; the code does not need them to change (see
[Target identity](#target-identity)).

**Gate.** Cutover on a Mac runs only after (1) the [verify list](#per-mac-install-mini-first-then-studio) passes and
burn-in on that Mac is complete, and (2) Ben explicitly approves cutover **for that Mac**. Mini first, then the Studio.
The steps run from `Scripts/agentbar-rollout/cutover.sh` (dry run by default, prints every action; `--apply` performs
them). It records what it changed in `~/Library/Application Support/Agent Bar/cutover.json` for rollback.

1. **Pre-checks** (abort on any failure): upstream is version 0.80.0 at `/Applications/CodexBar.app`; nothing but
   Agent Bar's own server listens on TCP 8080 (`lsof -nP -iTCP:8080 -sTCP:LISTEN`; upstream `serve` is not running on
   either Mac today); no `codexbar` exists on PATH, or the only one is upstream's own helper link; the other Mac's
   Agent Bar is reachable (for the peer URL update).
2. **Quit and remove upstream.** Quit it (`osascript -e 'quit app "CodexBar"'`), remove its login item, and move
   `/Applications/CodexBar.app` to `~/Applications/Disabled/CodexBar-0.80.0.app`. Never delete it. If a `codexbar`
   link to upstream's `Contents/Helpers/CodexBarCLI` exists, move it aside and record it.
3. **Leave upstream state in place**: `~/.config/codexbar` and its `.bak-*` files, `~/.codexbar`,
   `~/Library/Application Support/CodexBar`, prefs `com.steipete.codexbar`, group container, and Keychain item
   `com.steipete.codexbar.cache`. Agent Bar still never reads the Keychain item or writes any of these.
4. **Install the `codexbar` alias.** Create a `codexbar` symlink to
   `/Applications/Agent Bar.app/Contents/Helpers/agentbar` in the same directory as the `agentbar` link
   (`/opt/homebrew/bin` or `/usr/local/bin`). The CLI behaves identically under either name. The script refuses to
   overwrite any `codexbar` it did not record in step 2.
5. **Move to port 8080.** Set `serve.port: 8080` in `~/.config/agentbar/config.json`, rewrite the LaunchAgent
   `com.bensheridanedwards.agentbar.serve` with `--port 8080`, and restart it (`launchctl kickstart -k`). The bind stays
   the Tailscale IP and every data route still needs a bearer token.
6. **Point everything at 8080.** On the other Mac, update `peers[].baseURL` for this Mac to `:8080`. Allow TCP 8080 in
   the tailnet policy between the two Macs and FLEET's host; keep 8765 allowed until both Macs have cut over, then
   remove it. Update FLEET's server URL for this Mac. MCP clients are unaffected (stdio).
7. **Verify:** `codexbar --version` and `agentbar --version` print the same Agent Bar version; `GET /api/v1/usage` on
   `:8080` with a `read` token returns 200 and without a token 401; nothing listens on 8765 or on `0.0.0.0`; the peer
   shows `online` on both Macs; FLEET reads this Mac.

### Rollback

Rollback restores upstream CodexBar 0.80.0, its app, its `codexbar` name, and its port; it needs Ben's approval like
cutover. `Scripts/agentbar-rollout/rollback.sh` reads `cutover.json` (dry run by default):

1. **Stop Agent Bar's server and app.** Unload the LaunchAgent
   (`launchctl bootout gui/$UID/com.bensheridanedwards.agentbar.serve`) and quit Agent Bar.
2. **Give back the name.** Remove the `codexbar` alias Agent Bar created (only if it still points at Agent Bar's
   helper). Restore any upstream `codexbar` link recorded in step 2 of cutover. Before cutover there was none on
   either Mac, so by default `codexbar` simply disappears from PATH, matching the original inventory.
3. **Give back the port.** If Agent Bar keeps running side by side, set `serve.port` back to 8765, rewrite and
   reload its LaunchAgent, and put the peer URL, tailnet rule, and FLEET URL back to `:8765`. 8080 is then free for
   upstream's own `codexbar serve` default.
4. **Restore upstream.** Move `~/Applications/Disabled/CodexBar-0.80.0.app` back to `/Applications/CodexBar.app`, re-add
   its login item, and open it. Its state was never changed, so it resumes as before. To stay on 0.80.0, turn off
   its automatic update checks before it checks the upstream feed.
5. Agent Bar's state stays in its own directories and Keychain items; remove them only with Ben's approval.

---

## Licensing

Agent Bar is **private and proprietary**; all rights reserved (see `LICENSE`). It is derived from upstream
[steipete/CodexBar](https://github.com/steipete/CodexBar). Upstream's copyright and license notice are preserved in
`THIRD_PARTY_NOTICES.md`, which lands in a separate PR. That PR also replaces the root `LICENSE`, which on this
branch still carries upstream's text; this document and the README link to `THIRD_PARTY_NOTICES.md` assume it has
merged first, so merge it before (or with) this document. This document does not change licensing. ws/identity replaces
upstream's copyright string in the app's Info.plist (`Scripts/package_app.sh:377`) with Agent Bar's, and the
third-party notice ships with the app.

---

## Workstream plan

Merge order:

```
ws/identity → ws/core → ws/hardening → ws/switching + ws/agents → ws/menubar + ws/mcp + ws/api → ws/sync + ws/rollout
```

Every branch: small PRs, focused tests (`make test-fast FILTER=...`), `make check` before handoff, full suite in PR CI.
No branch reads credentials it doesn't already read today. No branch launches the app against real accounts.

### ws/identity: Agent Bar structure and identity

| | |
| --- | --- |
| Scope | Absorb upstream into an Agent Bar structure: `ProductIdentity` (`Sources/CodexBarCore/Identity/`), `Scripts/product-identity.env`, empty `AgentBarKit` library and `AgentBarKitTests` targets in `Package.swift`. Rename user-facing and identity strings in the [rename order](#rename-order-each-step-keeps-the-build-green): app name, bundle IDs, CLI `agentbar`, Keychain prefix, config dir, app support/caches, defaults suite, app group, CloudKit container, port 8765. Remove the upstream Sparkle feed and key. Fix hardcoded `/Applications/CodexBar.app` paths. Disable the upstream release workflow. Plugins, hooks, and remote collection off by default. |
| Files | Every file in [Where identity is baked in today](#where-identity-is-baked-in-today); `Package.swift`; `.github/` |
| Tests | `ProductIdentityTests` (no `steipete`/`codexbar` in runtime identity; compiled default port 8765 and no hardcoded 8080, which stays reachable through `serve.port` for cutover); updated `Scripts/test_package_info_plist.sh` asserting no `SUFeedURL`/`SUPublicEDKey`; config-path tests for `~/.config/agentbar` with no legacy fallback |
| Depends on | Nothing |
| Done when | A package build has bundle ID `com.bensheridanedwards.agentbar`, no Sparkle feed or upstream key, helper `agentbar`, port 8765, and the grep test passes; build green at every commit |

### ws/core: shared service, account model, policy

| | |
| --- | --- |
| Scope | `AgentBarService` with dependency protocols and DTOs; `AccountRef`, `AccountKey`, `AccountUsageView`, `AccountInventoryBuilder`; `AccountPolicy` config (floor 15, binding window, hysteresis, `preferenceRank`, `allowedNow`, OpenCode Go `unrestricted`/`floorPercent: null`/`requiresApproval: false`, per-role `chain` / `onExhausted` / `fallbackChain` / `maxWaitMinutes`, explicit `roles.subagent.chain`, `switching.defaultScope`); pure `AccountPolicyEngine.evaluate` and `recommend`; read-only `agentbar accounts list\|status\|chain\|recommend --json`; `Redaction` policy; `credentialRef` metadata model (no Keychain writes yet). |
| Files | `Sources/AgentBarKit/{Service,DTO,Accounts,Policy}/`, `Sources/CodexBarCLI/AgentBar/` |
| Tests | Exhaustive policy tables per role (floored, unfloored, exhausted, unknown, stale, hysteresis, ties, estimated OpenCode Go data, OpenCode Go floor set, claims at cap); **both config options for each decided default**: sub-agent chain with OpenCode Go last and first (a), planner `onExhausted` `fallback`, `wait`, and `wait` with `maxWaitMinutes` exceeded, asserting `waitUntil`/target/reason (b), and `defaultScope` resolution for `agent`/`machine`/explicit request/`scope-unsupported` (c); inventory builder with fixture snapshots; config decode/validation; `AgentBarSurfaceParityTests` scaffold; wording test that OpenCode Go is described as a paid subscription with no restrictions |
| Depends on | ws/identity |
| Done when | `recommend` is pure and fully table-tested; CLI JSON matches the OpenAPI schemas (schema test against `docs/openapi/agentbar-v1.yaml`); no credential reads beyond today's background usage fetches |

### ws/hardening: auth, tokens, defaults

| | |
| --- | --- |
| Scope | Shared auth/scopes and route table; H1 all data routes require `read`, including loopback and `/health`, with static web UI opt-in; H2 iCloud include-secrets default false; H3 OpenAI base-URL allowlist/log warning; H4 env/private file tokens, argv rejection, app token Keychain migration; H6 legacy serve redaction/cache separation; H7 enabled-provider fetch boundary; H8 memory-only browser token/snapshot; H9 Tailscale or explicit loopback bind; H12 headers/CSP/rate limits; H5/J1 StepFun dump/sync leak fixes. |
| Files | `Sources/AgentBarKit/Auth/`, `DTO/ErrorDTO.swift`; CLI `CLIServe*`, `CLILocalHTTPServer.swift`, help, payload and dashboard builders; app settings and HTTP server configuration/controller/token store/preferences; core Codex base-URL policy/fetcher, config dump and sync payload; OpenAPI response components, CLI/dashboard/architecture docs. |
| Tests | Scope/expiry/digest matrix and route table; token-file ownership/mode/symlink/size/format; auth before config/cache reads; Tailscale interface/Host allowlist; redaction/cache separation and provider boundaries; memory-only browser state, CSP hashes and all response headers; injected-clock rate limits; Codex URL builders with fake transport; iCloud defaults, in-memory token-store migration success/failure and StepFun dump/sync fixtures. Commit 9 runs `OpenAPIConformanceTests\|ProductIdentityTests` and `make check`. |
| Depends on | ws/core (`AgentBarClock`, DTOs and Foundation-only package); auth/scope types are added here and reused by ws/api/ws/sync. |
| Done when | Commits 1–8 (`8833ac858` through `a23b6e9bd`) plus these docs pass their focused checks: no data route serves without a valid `read` token, all implemented hardening rows above are covered, and H5/J deferrals are explicit. H12 is included now. `/api/v1` handlers/token management, broader credential migration, provider warning UI and rollout remain their named workstreams; no rollout or live-account validation is implied. |

### ws/switching: switches, locks, audit, leases (local)

| | |
| --- | --- |
| Status | **Draft 2**, proposed; revised 2026-10-23 with Ben's decisions. Policy defaults fixed by Ben are in [Policy](#policy). Decisions (a), (b), and (c) are **DECIDED** (Ben, 2026-10-23 16:01 BST): sub-agents rank OpenCode Go last but always allowed; planners fall back to OpenCode Go; Codex switches default to per agent with its own `CODEX_HOME`. Both options remain supported through config. The [1 Nov work policy](#policy) always excludes Grok; it cannot be opted back in. Decision (d), cutover takes over the `codexbar` name and port, is **DECIDED**. Decision (e) remains **PENDING BEN** in [Open decisions](#open-decisions). |
| Scope | `CompositeAccountSwitcher` dispatches to `CodexAccountSwitcher` (per-agent home or macOS promotion), `ClaudeSwapSwitcher` (exact `cswap --switch-to <slot> --json`), `GrokHomeSwitcher` and `OpenCodeGoHandoff`. Default scopes are Codex agent, Claude machine, Grok agent. Local switch lock, leases, in-use checks, audit, persisted floor latches and post-checks are wired into the CLI. `accounts list\|status\|chain\|recommend\|map\|switch`, `leases list\|renew\|release`, `grok-accounts list\|add\|remove` and `config migrate-secrets` ship here. Unknown config keys survive writes. H5 config storage is opt-in. |
| Files | Pure service, switching, leases and event reducer in `Sources/AgentBarKit/`; provider adapters, observation mapping and file stores in `Sources/AgentBarBridge/`; runtime and commands in `Sources/CodexBarCLI/AgentBar/`; managed Grok homes and injected config secret stores in `Sources/CodexBarCore/`. |
| Tests | Fixture usage, fake `cswap`/`grok` executables, temporary homes/config/state, synthetic `auth.json` and in-memory secret stores. Covers both Codex scopes, default-home single writer, lock contention/unsafe paths, apply-time re-plan, lease rollback/caps/conflicts, in-use tables, shell quoting, post-check recovery, audit rotation, config preservation and migration failure retention. Commit 10 runs `OpenAPIConformanceTests\|ProductIdentityTests\|ProviderArchitectureGatekeeperTests\|ProcessEnvironmentStorageTests`, then `make check`; the orchestrator owns background full-suite and dashboard socket checks. |
| Depends on | ws/core, ws/hardening |
| Done when | Dry-run and applied switches work against fixtures; every applied switch is locked and audited with default audit policy, and audit failure is visible. Persisted state survives CLI invocations. Focused checks and `make check` pass; the orchestrator records full-suite/dashboard results separately. |
| Remaining boundaries | ws/agents now supplies the CLI's persistent registry, slot-account in-use checks and implied heartbeats; registered callers can omit `--current`. Peer leases are ws/sync. Menu routing and policy guard CLI remain their named workstreams; MCP now ships in ws/mcp and `/api/v1` handlers in ws/api. D3 applies live targets through default-home env unsets and machine leases; D4 evaluates persisted post-checks on refresh; D7 keeps migration off by default until Ben validates signing/ACLs. Provider-owned credential files and the Claude refresh-gate HMAC remain deferred. |

### ws/agents: registry

| | |
| --- | --- |
| Status | **Draft 2**, proposed; revised 2026-10-23 with Ben's decisions. Policy defaults fixed by Ben are in [Policy](#policy). Decisions (a), (b), and (c) are **DECIDED** (Ben, 2026-10-23 16:01 BST): sub-agents rank OpenCode Go last but always allowed; planners fall back to OpenCode Go; Codex switches default to per agent with its own `CODEX_HOME`. Both options remain supported through config. The [1 Nov work policy](#policy) always excludes Grok; it cannot be opted back in. Decision (d), cutover takes over the `codexbar` name and port, is **DECIDED**. Decision (e) remains **PENDING BEN** in [Open decisions](#open-decisions). |
| Scope | Bounded registration, emoji/https/inline avatars and optional slot accounts; pure registry ledger and liveness protocol; `FileAgentRegistryStore` with bounded locks/reads, atomic writes, TTL, salvage and quarantine; usage-independent tier/rank; local lease cleanup on unregister/prune; slot-account in-use checks; `agentbar agents register\|heartbeat\|list\|unregister --json`. Service implied heartbeats support recommend/guard/switch; CLI recommend/switch opt in. Agents commands use saved usage by default (`--live` to fetch). |
| Files | `Sources/AgentBarKit/{Agents,Service,DTO}/`, `Sources/AgentBarBridge/State/` and `AgentBarStatePaths`, `Sources/CodexBarCLI/AgentBar/`, CLI routing/help, architecture/CLI/OpenAPI docs. |
| Tests | Input/emoji/slot/policy boundary tables; injected-clock TTL/PID liveness; concurrent file-store instances with separate lock descriptors; capacity, atomicity, unsafe paths, salvage and future-schema refusal; usage-unavailable tiers and planner fallback; lease lifecycle and lock-order fakes; persistent in-use detection and implied heartbeat failures; CLI parse/JSON/exit-code/saved-usage checks. Commit 7 runs `OpenAPIConformanceTests\|ProductIdentityTests\|ProviderArchitectureGatekeeperTests\|ProcessEnvironmentStorageTests\|CLIAgentsCommandTests`, then `make check`; the orchestrator owns the background full suite. |
| Depends on | ws/core, ws/hardening, ws/switching |
| Done when | CLI registry DTOs match OpenAPI; local registrations survive runtime instances; unsafe reads fail closed for switching; focused checks and `make check` pass. The core remains Foundation-only with injected storage and clocks. |
| Remaining boundaries | B4: PNG decoding, metadata stripping and re-encoding are deferred to ws/menubar; the registry never reads avatar paths or fetches images. B6: `agents handoff` and handoff-note validation are deferred; `handoffFrom` registration remains supported. App UI, policy guard CLI and peers remain their named workstreams. MCP now ships in ws/mcp; HTTP handlers, token management and B5's register/heartbeat body caps are implemented in ws/api. |

### ws/menubar

| | |
| --- | --- |
| Scope | `AgentBarMenuModel`, `AgentSectionState`, agents section with avatars, both slots, tier, per-role chain, switch scope and usage; per-account rows with floor markers; planner wait/fallback state; `AccountSwitchCoordinator` routing existing promote/cswap menu actions through the service with `scope: machine`; Settings controls for the three configurable values ((a), (b), (c)) writing config |
| Files | `Sources/CodexBar/AgentBar/`, `StatusItemController+Menu.swift` |
| Tests | State-seam tests only (`AgentSectionStateTests`), no live `NSMenu`/`NSStatusBar` |
| Depends on | ws/switching, ws/agents |
| Done when | Menu state for fixture registries and usage matches expectations; synthetic screenshots for the PR |

### ws/mcp

| | |
| --- | --- |
| Status | **Draft 2**, proposed; revised 2026-10-23 with Ben's decisions. Policy defaults fixed by Ben are in [Policy](#policy). Decisions (a), (b), and (c) are **DECIDED** (Ben, 2026-10-23 16:01 BST): sub-agents rank OpenCode Go last but always allowed; planners fall back to OpenCode Go; Codex switches default to per agent with its own `CODEX_HOME`. Both options remain supported through config. The [1 Nov work policy](#policy) always excludes Grok; it cannot be opted back in. Decision (d), cutover takes over the `codexbar` name and port, is **DECIDED**. Decision (e) remains **PENDING BEN** in [Open decisions](#open-decisions). |
| Scope | Foundation-only `agentbar mcp` stdio server named `agentbar`; bounded JSON-RPC lifecycle and four protocol versions; eight strict-schema tools; default `read` + `agents:write`, read-only mode and explicit switch opt-in; static instructions; HTTP DTO/redaction parity; shared operations and cached usage backend. MCP dry run needs `read`; apply needs `accounts:switch`. |
| Files | `Sources/AgentBarKit/API/AgentBarOperation*` and `OperationDeadline.swift`; `Sources/AgentBarKit/MCP/`; `Sources/AgentBarKit/Config/`; `Sources/CodexBarCLI/AgentBar/MCP/`, CLI routing/help and shared signal handling; [mcp.md](mcp.md), CLI/config/OpenAPI/architecture docs. |
| Tests | `MCPGrantTests`, `MCPLineFramerTests`, `MCPServerLifecycleTests`, `MCPToolCatalogTests`, `MCPReadToolTests`, `MCPWriteToolTests`, `MCPScopeTests`, `MCPRedactionLeakTests`, `CLIMCPCommandTests` and `AgentBarSurfaceParityTests`. Transcript assertions cover response IDs, lifecycle/errors, exact HTTP result bytes, schemas, no-effect scope refusals, identity leaks, notifications, EOF and stdout discipline. Commit 7 runs conformance/catalog/parity/config/architecture/environment filters and `make check`; the orchestrator owns the background full suite. |
| Depends on | ws/core, ws/hardening, ws/switching, ws/agents, ws/api |
| Done when | Focused tests/build and final checks pass; tools return the same DTO JSON and redaction as HTTP for fixture state, grants gate writes before effects, and the docs match the catalog. |
| Remaining boundaries | Generated policy instructions and the `agentbar://policy` resource, network MCP, `GET /api/v1/guard`, policy guard CLI and MCP agent menu presentation are deferred. ACP remains documentation-only unless a standard quota/guard extension emerges. No new package dependency. |

### ws/api

| | |
| --- | --- |
| Status | **Draft 2**, proposed; revised 2026-10-23 with Ben's decisions. Policy defaults fixed by Ben are in [Policy](#policy). Decisions (a), (b), and (c) are **DECIDED** (Ben, 2026-10-23 16:01 BST): sub-agents rank OpenCode Go last but always allowed; planners fall back to OpenCode Go; Codex switches default to per agent with its own `CODEX_HOME`. Both options remain supported through config. The [1 Nov work policy](#policy) always excludes Grok; it cannot be opted back in. Decision (d), cutover takes over the `codexbar` name and port, is **DECIDED**. Decision (e) remains **PENDING BEN** in [Open decisions](#open-decisions). |
| Scope | `/api/v1` accounts, usage, chain, recommend, agents, leases and version; authenticated `/health`; register/heartbeat/unregister and switch (both dry run and apply require `accounts:switch`); token create/list/revoke with live store reload; shared CLI/HTTP redaction, status mapping and usage cache; bounded POSTs; ETag/304; `serve.port` precedence. Unmapped accounts follow the CLI contract. |
| Files | `Sources/AgentBarKit/API/`, `Auth/`, `DTO/AgentBarRedaction.swift`, service leases/cache/status seams; `Sources/AgentBarBridge/State/FileAPITokenStore.swift`; `Sources/CodexBarCLI/AgentBar/API/`, tokens CLI, `CLIServe*.swift`, `CLILocalHTTPServer.swift`; API/CLI/dashboard docs and OpenAPI. |
| Tests | In-process behavioral router/CLI parity tests; scope matrix (FLEET `read` gets 403 on writes, including switch dry runs, while its rate budget remains); ETag/304 and `since`/410; schema-driven contract/identity-leak tests; strict body/framing, private store/reload and port tests. Final filter: `OpenAPIConformanceTests\|APIRouteScopeTests\|AgentBarAPIContractTests\|ProductIdentityTests\|ProviderArchitectureGatekeeperTests\|ProcessEnvironmentStorageTests`, then `make check`; orchestrator owns socket tests and background full suite. |
| Depends on | ws/switching, ws/agents, ws/hardening |
| Done when | Implemented routes and authorized 501 deferrals match OpenAPI; build, focused tests and checks pass without real credentials, sockets or app launch. |
| Deferrals | Peers, peer-state, SSE and peer tokens belong to ws/sync; standalone lease claim awaits a core claim operation. These routes authorize then return 501. Incremental cursors/revisions are not emitted; nonempty `since` returns 410. Token menu controls and deployment/cutover remain separate work. |

### ws/sync: two Macs

| | |
| --- | --- |
| Scope | `PeerDirectory`, `PeerSyncClient` pulling `/api/v1/peer/state`; peer tokens in the Keychain; source-IP check; replicas; cross-Mac lease caps and race rule; principal fingerprints; peer usage fallback; stale marking; `agentbar peers list\|pair` |
| Files | `Sources/AgentBarKit/Peers/`, API `peer` routes |
| Tests | Two in-process services with a fake transport: partition, reconnect, lease race, fingerprint mismatch, peer offline with lease expiry |
| Depends on | ws/api |
| Done when | Fixture runs show no split-brain writes and correct offline behavior |

### ws/rollout

| | |
| --- | --- |
| Scope | Signing setup (Ben's identity or ad-hoc), `agentbar migrate from-codexbar` (dry run default, metadata only, same-Mac Keychain re-wrap with confirmation), LaunchAgent template (port parameter), per-Mac checklist, `cutover.sh` (pre-checks, quit and move upstream aside, `codexbar` alias, move to port 8080, peer/FLEET/tailnet URL updates, `cutover.json` record) and `rollback.sh` (remove alias, restore upstream link and app 0.80.0, port back to 8765); both dry run by default, only move files and links, never delete upstream state |
| Files | `Scripts/agentbar-rollout/`, `docs/` runbook, `Sources/CodexBarCLI/AgentBar/Migrate/` |
| Tests | Migration against a synthetic upstream config in a temp home (no real files); dry-run output snapshot; cutover and rollback against a temp home and temp bin dir with a fake `CodexBar.app` (alias created, foreign `codexbar` refused, port rewritten in config and LaunchAgent plist, rollback restores the recorded state); never run against `/Applications` in tests |
| Depends on | ws/sync (for pairing), ws/hardening, ws/menubar, ws/mcp, ws/api (the verify list exercises all of them) |
| Done when | Ben approves, then the mini passes the verify list and burn-in; with Ben's separate approval the mini cuts over (name and port); later the Studio |

---

## Testing and safety rules

- **No Keychain prompts, no real accounts, no live probes.** Fixtures, stubs, test Keychain stores,
  `KeychainNoUIQuery`. Switch tests use a fake `cswap` and temp `CODEX_HOME`s with synthetic `auth.json`.
- **Never launch or install the app** for validation in these workstreams; use state seams and CLI tests.
- **Concurrency:** registry lock races, switch while the registry is locked, corrupt registry, lease races across two
  in-process peers.
- **Model names** in fixtures: released or clearly fictitious only (`claude-opus`, `gpt-5-codex`, `grok-code`,
  `opencode`).
- **Wording:** a test checks OpenCode Go labels say it's a paid subscription with no restrictions, never implying it
  costs nothing.
- **App-group / SettingsStore tests** follow the `AGENTS.md` isolation rules; the registry and leases are outside the
  app group and tests inject their directories.
- **Spec conformance:** every JSON example in this doc and the OpenAPI file is validated against the OpenAPI schemas
  in CI.

---

## Open decisions

Ben's decisions of 2026-10-23: (d) is **DECIDED**; (a), (b), and (c) are **DECIDED** as of 16:01 BST. The
design supports both options for each through config. (e) stays **PENDING BEN** (recommended: Developer ID).

### PENDING BEN

**(e) Code signing:** Ben's Apple Developer ID, or local builds on his Macs only? **Recommended: Developer ID**
(notarized, verifiable on both Macs, needed for app groups/CloudKit).

### DECIDED

**(a), (b), and (c): Ben, 2026-10-23 16:01 BST.**

The decisions below preserve the historical wording; the current role chains above supersede it. Grok is never used for work; Ben’s Grok subscription is reserved for Grok Bot (1 Nov 2026).

**(a) Sub-agents: does OpenCode Go rank FIRST, or LAST but always allowed?**

| Option | Consequences |
| --- | --- |
| **First** | Saves Codex headroom for main executors; the paid OpenCode Go subscription carries most sub-agent work. With no floor it reaches zero sooner (warning at 10%, then `exhausted` and sub-agents fall to codex-1). Sub-agent output comes from OpenCode Go models. Sub-agents that fell back return to OpenCode Go at their next boundary. |
| **Last but always allowed** (no approval, no floor) | Sub-agents use Codex first and compete with executors for it (lease cap 2 limits this); OpenCode Go headroom is often unused until Codex are at the floor. Any sub-agent may still choose OpenCode Go explicitly at any time. |

Config: `accountPolicy.roles.subagent.chain` (order = `preferenceRank`). **Chosen answer and default: last but
always allowed** (`codex-1 → codex-2 → claude-1 → claude-2 → opencodego → opencodego-2`). Ranking OpenCode Go first remains supported. See
[Roles and chains](#roles-and-chains).

**(b) Planners when both Claude accounts are low: WAIT or FALL BACK?**

This table records the earlier policy discussion. The shipped default now falls directly to the configured
OpenCode Go accounts, as shown in [Roles and chains](#roles-and-chains) and the configuration example above.

| Option | Consequences |
| --- | --- |
| **Wait** until a Claude window resets | Plans stay on Claude/Opus. Planners, and executors waiting for plans, idle until `waitUntil`; for a weekly window that can be days (bounded by optional `maxWaitMinutes`). `recommend`/`guard` return `action: "wait"`, `waitUntil: <reset time>`, target the Claude account that frees first. No planner load on executor accounts. |
| **Fall back** along Codex 1 → Codex 2 → OpenCode Go | Planning continues on a non-Claude model, as a provider handoff with a handoff note. Planners consume executor headroom (floor and lease cap still apply). `recommend`/`guard` return `action: "switch-provider"` to the first eligible fallback account, with `waitUntil` showing when Claude frees up so the planner moves back at its next boundary. |

Config: `accountPolicy.roles.planner.onExhausted: "wait" | "fallback"` (plus `fallbackChain`, `maxWaitMinutes`);
reviewers copy it. **Chosen answer and default: `"fallback"`**, along Codex 1 → Codex 2 → OpenCode Go.
Waiting remains supported. See [Roles and chains](#roles-and-chains).

**(c) Codex switch: MACHINE-WIDE or PER AGENT?**

| Option | Consequences |
| --- | --- |
| **Machine-wide** (rewrite `~/.codex`, the Mac's active account) | No env plumbing; every new `codex` (agents, desktop app, Ben's shell) follows. One Codex account in use per Mac at a time, so agents can't split across Codex 1 and 2. Refused while anything is on the live account unless `allowInUse`; carries the promote rotation hazard and `switch-reverted` check. |
| **Per agent** (its own `CODEX_HOME`) | Agents on one Mac can use Codex 1 and Codex 2 at once; nobody else is disturbed. The orchestrator must apply the returned home and `unset` entries; `codex resume` doesn't cross homes. A live-account target uses the default home and a machine-scoped lease (D3). |

Either way the machine-wide active account exists and the menu bar switches it. Config:
`accountPolicy.switching.defaultScope.codex: "agent" | "machine"`; every switch request (MCP `switch_account`,
`POST /api/v1/accounts/switch`, `agentbar accounts switch --scope`) can carry `scope` explicitly. **Chosen answer and
default: `"agent"`, its own `CODEX_HOME`.** Machine-wide remains supported. See [Scopes](#scopes).

| # | Decision | Ruling |
| --- | --- | --- |
| (d) | At cutover, does Agent Bar take over the `codexbar` command name and upstream's serve port? | **Yes** (Ben, 2026-10-23). Before cutover: `agentbar` and port 8765, side by side. At cutover, once Agent Bar has proven itself and with Ben's explicit approval per Mac: quit and move aside upstream, install a `codexbar` alias to Agent Bar's CLI, move `serve` to upstream's port 8080. Bundle ID, Keychain prefix, and config dir stay Agent Bar's (`com.bensheridanedwards.agentbar`, `~/.config/agentbar`); the code does not require otherwise. Rollback restores upstream CodexBar 0.80.0, its name, and its port. See [Cutover](#cutover-per-mac-with-bens-approval) and [Rollback](#rollback). |

### Other open questions (carried from draft 1, still open)

| # | Question | Proposed default |
| --- | --- | --- |
| Q1 | Should `recommend` ever auto-apply a switch, or always return advice? | Advice only; applying needs `switch_account` with `apply: true` |
| Q3 | Treat the weekly window differently (lower weekly floor), since weekly resets are days away? | Same 15% for both |
| Q4 | Include OpenCode Go's monthly window in its binding window? | Yes |
| Q6 | With Grok going to one account, skip machine-wide Grok switching and managed homes? | Managed homes and per-agent switching shipped in ws/switching; zero homes degrades to the system account. Machine-wide Grok switching stays unsupported. |
| Q8 | Agent TTL 600 s, heartbeat 120 s, lease TTL 600 s: right for the longest tool runs? | Yes |
| Q10 | Enable `requiresApproval` for any provider (e.g. Claude, to protect planner capacity)? Who approves? | Off everywhere |
| Q11 | Propose the provider-neutral account projection upstream as an issue? | Keep Agent Bar private; at most an upstream issue for the projection idea if Ben wants it |
| Q12 | Concurrent claim limit across both Macs? | None; legacy `maxClaimsPerAccount` is deprecated and ignored |
| Q13 | Allow a custom `chatgpt_base_url` behind an explicit config flag? | No |
| Q14 | Keep the browser dashboard with an in-memory token? | Decided: off by default; `--web-ui` enables static assets requiring a `read` bearer token, as do data fetches. Plain browser access awaits a session mechanism from Preferences in a later release; tokens never go in URLs. |
| Q15 | Agent Bar's own update channel (own Sparkle feed and key) after cutover? Must not reuse upstream's `codexbar` cask name, which the cutover alias now occupies. | Later; manual installs until then |
| Q16 | "No account may ever hit zero" vs OpenCode Go's "no floor": add a soft OpenCode Go floor (e.g. `floorPercent: 5`) that only stops *recommending* it, keeping it unrestricted? | No floor (Ben's rule); warn at 10%, stop recommending at 0 (P4) |
| Q17 | If OpenCode allows only one API key per subscription, may the same key be entered by hand on both Macs, given "tokens are never copied between machines"? | Ask Ben; until then sign OpenCode Go in on one Mac only |

Resolved since draft 1: draft 1's Q9 (loopback register without a token) is resolved by H1: every data route needs a
token. Draft 1's D1 is now (a); Q2 is now (b); Q7 is now (c); Q5 is now a risk below. (d) was decided by Ben on
2026-10-23 (takeover of the `codexbar` name and port 8080 at cutover).

---

## Risks to verify

| Risk | Why it matters | How to verify (no real credentials) |
| --- | --- | --- |
| Do Codex, Claude, and Grok **rotate refresh tokens** on use (and revoke on reuse)? | Drives the single-writer rule, per-Mac sign-in, and the ban on copying `auth.json` | Provider docs and CLI source; a controlled test only with Ben's approval on a throwaway account |
| Does **`CLAUDE_CONFIG_DIR`** give Claude Code a separate Keychain entry (and `.credentials.json`)? | If yes, planners could switch per agent like Codex instead of machine-wide via cswap | Claude Code docs/source; a sandboxed test with Ben's approval |
| Security's **codesign/spctl failure on the mini** (upstream "invalid signature", "internal Code Signing error", `/bin/ls` also failing) | Could block Agent Bar's verification on the mini too, or point to a broken trust setup | Run the [signing check](#per-mac-install-mini-first-then-studio) on the mini with Ben; compare with the Studio |
| Does the Codex CLI's keyring credential store work with per-account `CODEX_HOME`s (one Keychain entry per home)? Does the Grok CLI have one? | Decides whether "refresh tokens in the Keychain only" ([H5](#verified-findings-and-fixes)) can cover CLI-owned tokens, or stays limited to secrets Agent Bar holds | Codex CLI docs/source |
| Does OpenCode allow several API keys per subscription? | Separate per-Mac keys are revocable on their own | OpenCode docs |
| Can two separate logins to the same account (upstream app and Agent Bar during side by side; or two Macs) coexist? | Some providers cap concurrent sessions | Provider docs; observe during burn-in |
| Does `cswap --switch-to` ever prompt the Keychain headlessly? | Agent-triggered Claude switches must not prompt | claude-swap source |
| Ad-hoc builds can't use app groups or CloudKit | Widget snapshot and sync need Developer ID | Check `AppGroupSupport` fallback with an ad-hoc dev build |
| Is TCP 8080 free on both Macs at cutover, and does anything (scripts, FLEET, tools) already call `codexbar` or `:8080` expecting upstream's unauthenticated loopback behavior? | Cutover moves Agent Bar to 8080 with bearer auth and a Tailscale bind; old callers would get 401 or no route | Cutover pre-checks (`lsof` on 8080, `command -v codexbar`); grep Ben's scripts and FLEET config for `codexbar` / `:8080` |
