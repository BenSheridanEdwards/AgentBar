---
summary: "ADR: multi-account usage, buffer-aware account/provider switching for agents, agent registry, and menu tier display for the CodexBar-MultiAccount fork."
read_when:
  - Designing or reviewing multi-account support across Claude, Codex, Grok, and OpenCode Go
  - Implementing `codexbar accounts recommend|switch|status` or `codexbar agents ...`
  - Changing `codexbar serve` account, usage, or agent routes
  - Changing `codexbar guard` policy behavior
---

# ADR: Multi-account usage and agent-safe account switching

| Field | Value |
| --- | --- |
| Status | **Proposed**. Policy defaults fixed by Ben (see [Fixed policy decisions](#fixed-policy-decisions)); open questions listed at the end. |
| Fork | [BenSheridanEdwards/CodexBar-MultiAccount](https://github.com/BenSheridanEdwards/CodexBar-MultiAccount), downstream of [steipete/CodexBar](https://github.com/steipete/CodexBar) (MIT) |
| Date | 2026-10-23 |
| Supersedes | Nothing. Extends [claude-multi-account-and-status-items.md](claude-multi-account-and-status-items.md) and the managed Codex account design in [codex.md](codex.md) / [cli.md](cli.md#managed-codex-accounts-macos). |
| Prior art | Upstream closed-unmerged PRs [#3742](https://github.com/steipete/CodexBar/pull/3742) and [#4738](https://github.com/steipete/CodexBar/pull/4738) (Grok managed accounts) |

## Table of contents

1. [Context](#context)
2. [Decision](#decision)
3. [Consequences](#consequences)
4. [Alternatives considered](#alternatives-considered)
5. [Fixed policy decisions](#fixed-policy-decisions)
6. [What exists today](#what-exists-today)
7. [Unified account model](#unified-account-model)
8. [Policy engine: floor, binding window, fallback chains, roles](#policy-engine)
9. [Agent-facing JSON schema](#agent-facing-json-schema)
10. [CLI surface](#cli-surface)
11. [`codexbar serve` surface](#codexbar-serve-surface)
12. [`codexbar guard` integration](#codexbar-guard-integration)
13. [Switch safety](#switch-safety)
14. [Provider switches are task handoffs](#provider-switches-are-task-handoffs)
15. [Per-provider credential and switching notes](#per-provider-credential-and-switching-notes)
16. [Agent registry](#agent-registry)
17. [Menu bar: accounts and agent tiers](#menu-bar-accounts-and-agent-tiers)
18. [Configuration](#configuration)
19. [Phased implementation plan](#phased-implementation-plan)
20. [Testing and safety rules](#testing-and-safety-rules)
21. [Open questions for Ben](#open-questions-for-ben)

---

## Context

Ben runs several coding agents at once against several paid subscriptions:

- **Claude**: 2 accounts (planner/reviewer agents running Claude Code on Opus).
- **Codex**: 2 accounts (main executor agents).
- **Grok**: currently 2 accounts, soon 1 (Grok Build CLI).
- **OpenCode Go**: 1 paid subscription.

CodexBar already shows usage for several of these and can switch the *system* account for two of them:

- **Codex**: managed accounts with per-account `CODEX_HOME` directories, and an explicit
  `codexbar codex-accounts promote` that atomically replaces `~/.codex/auth.json`
  (`Sources/CodexBarCore/Providers/Codex/CodexAccountPromotionTransaction.swift`).
- **Claude**: an opt-in `claude-swap` adapter that lists accounts with `cswap --list --json` and switches with exactly
  `cswap --switch-to <slot> --json` (`Sources/CodexBarCore/Providers/Claude/ClaudeSwap/ClaudeSwapAccountReader.swift`).

Today's gaps:

1. **Account models are provider-specific.** `CodexAccountUsageSnapshot`, `TokenAccountUsageSnapshot`, and the
   claude-swap `ProviderAccountUsageSnapshot` are parallel types. Only claude-swap produces the provider-neutral
   `ProviderAccountUsageSnapshot` (`Sources/CodexBarCore/ProviderAccountSnapshot.swift:22`).
2. **Agents only see one account per provider.** `codexbar usage --json` and `GET /usage` return the selected account
   unless `--all-accounts` is passed. `GET /accounts` (`Sources/CodexBarCLI/CLIServeAccounts.swift`) lists saved
   accounts **without usage**. Its `active` field means the *configured display selection*, not the live credential
   new processes will use.
3. **Nothing computes "how close to empty" in policy terms.** `codexbar guard` checks one provider and one window
   against `--min-remaining` (default 10) and returns ok/blocked. It doesn't pick a binding window, recommend
   anything, or know about roles or fallback chains.
4. **Switching is human-only.** Both switch paths are explicit user actions. Neither can be driven by an agent with
   floor checks, in-use checks, or an audit trail.
5. **Nothing records which agent is on which account**, so the menu can't show it and switch safety can't consult it.

Hard constraints from `AGENTS.md`:

- Never trigger macOS Keychain prompts in tests or background work. Use `KeychainNoUIQuery` and the background
  `ProviderInteractionContext`.
- Keep provider data siloed: no identity or plan field from one provider may be shown on another.
- Prefer a drained `withThrowingTaskGroup` over sibling `async let` when one child is optional.
- Use `@Observable` models with `@State` / `@Bindable`.
- Test menus through state/model seams, not live `NSStatusBar` code.

## Decision

We will build **one provider-neutral account layer with a pure policy engine on top**, and keep credential handling in
the existing provider-specific adapters:

1. **Unified account model (`AccountRef`, `AccountUsageView`).** This is a read-only projection over the existing
   sources: managed Codex accounts, the live Codex home, claude-swap slots, token accounts, and (later) managed Grok
   homes. It holds no credential material. It builds on the existing `ProviderAccountIdentity` /
   `ProviderAccountUsageSnapshot` instead of adding another parallel type.
2. **Pure policy engine (`AccountPolicyEngine`).** The engine works on one rule: the binding window is the window
   with the lowest remaining %. From that it computes `floorPercent` (default **25**), `atOrBelowFloor`,
   `shouldSwitch`, `preferenceRank`, and `allowedNow` per account. From the per-role fallback chains it computes
   `recommendedNext`. It is deterministic, has no I/O, and is unit-tested with fixtures.
3. **Switch adapters behind one `AccountSwitcher` protocol.** Each adapter reuses an existing path:
   - Codex: `CodexAccountPromotionTransaction`.
   - Claude: `ClaudeSwapAccountReader.switchAccount`.
   - Grok: managed `GROK_HOME`, later.
   - OpenCode Go: a no-op handoff, because it has one account and is a provider switch.

   Switches are **dry-run by default**. An applied switch takes a cross-process switch lock, runs in-use checks, and
   appends to an audit log.
4. **Prefer process-scoped selection over global swaps for agents.** The preferred way for an agent to "switch" is to
   start its *next* process with a scoped home (`CODEX_HOME`, later `GROK_HOME`), using `codexbar accounts env`. A
   global swap (promote/cswap) changes what every new unscoped process gets, so it needs a stricter in-use check.
5. **Agent registry.** A small JSON file under `~/Library/Application Support/CodexBar/agents/`, written atomically
   under an `flock`. It is shared by the CLI, `serve`, and the app. Agents register a name, role, and model family,
   send heartbeats, and report their current provider/account. Entries expire after a TTL (default 10 min).
6. **Agent-facing view.** A versioned JSON document (`codexbar.accounts.agent/v1`) served by
   `codexbar accounts status --json`, `GET /accounts?view=agent`, and `GET /usage?view=agent`. The default shapes of
   the existing `/usage` and `/accounts` stay as they are for upstream compatibility.
7. **Menu.** A new "Agents" section shows each live agent's tier (Codex / Grok / OpenCode Go last resort, or Claude
   for planner/reviewer), its chain, and the binding remaining % next to the existing usage cards. It is built from a
   pure `AgentTierSectionState` seam.

## Consequences

**Positive**

- Agents get one call (`recommend`) that encodes Ben's buffer policy, so no agent can burn an account to zero by
  accident.
- Usage for **every** signed-in account becomes visible to agents, not only the active one.
- Existing switch code (promotion transaction, claude-swap contract) is reused unchanged, including its validation,
  atomic writer, and lock.
- The policy is pure, so it can be tested exhaustively without credentials, Keychain, or network.
- The registry makes in-use detection and the menu tier display possible across processes.

**Negative / costs**

- Fetching usage for all accounts costs more requests per refresh. Codex already caps the menu fan-out at 6
  (`tokenAccountMenuSnapshotLimit`); the agent view reuses the serve cache and its `--refresh-interval`.
- Fork divergence. The new config key, routes, and registry are fork-only. Additive JSON and opt-in query
  parameters keep upstream shapes intact so rebases stay manageable.
- `serve` must accept POST bodies for the first time (`CLILocalHTTPServer` currently reads no body), which widens its
  attack surface. Mitigations are in [serve security](#security-for-mutating-routes).
- In-use detection is best-effort. CodexBar deliberately does not read other processes' environments
  ([agent-sessions-design.md](agent-sessions-design.md#privacy-and-safety)), so it can't prove which `CODEX_HOME` a
  running `codex` uses. The registry fills that gap only for cooperating agents.

**Neutral**

- Provider switches (Codex → Grok → OpenCode Go) are task handoffs, not hot swaps. CodexBar recommends and records
  them; the orchestrator (or the agent itself) starts the new process.

## Alternatives considered

| Alternative | Why not |
| --- | --- |
| **CodexBar-owned credential vault** (store every account's OAuth tokens in CodexBar Keychain items and inject them) | Contradicts the accepted Claude decision (the "first-party OAuth account vault" was deferred), creates a second copy of every refresh token (rotation hazards below), and adds Keychain prompt risk. Rejected. |
| **Hot-swap credentials under running agents** | Running CLIs cache their identity and may write rotated tokens back over the swapped file (Codex), or silently change identity mid-run (Claude Code re-reads its Keychain item). Unsafe; rejected. |
| **Hard-block providers outside the chain** | Ben's chain is a *preference ordering*. Blocking would stop subagents from using OpenCode Go and stop a human from overriding. Rejected; the chain is advisory except for the floor on floored accounts. |
| **Enumerate Claude Code Keychain entries for multi-account** | Already rejected in [claude-multi-account-and-status-items.md](claude-multi-account-and-status-items.md#source-options) (undocumented enumeration, prompt and identity hazards). |
| **Separate per-provider stores and refresh loops (as in #3742/#4738)** | steipete closed #4738 because it added "a separate Grok account store, credential-home lifecycle, refresh loop and menu cache next to the shared account pipeline", causing history/selection ownership gaps. This design keeps one projection and one principal-bound owner per account. |
| **Put policy in each agent's prompt** | It's not enforceable, drifts between agents, and can't see other agents' accounts. Rejected in favor of a central `recommend`. |
| **Use `hooks` (`quota_low`) to drive switching** | Hooks are edge-triggered, fire from the app or `hooks watch`, and can't answer a synchronous "what should I use now?". Hooks stay useful for notifications; recommendation is request/response. |

---

## Fixed policy decisions

These are defaults; every one is configurable (see [Configuration](#configuration)).

| # | Decision | Default |
| --- | --- | --- |
| P1 | **Buffer floor.** Remaining % of the binding window, which is the lowest remaining among the account's quota windows (session, weekly). At or below the floor, an account must be switched away from. No floored account may be driven to zero. | `switchFloorPercent: 25` (global), optional per-provider override |
| P2 | **Executor (main agent) chain.** Active Codex → other Codex → Grok → OpenCode Go. Grok is recommended only when every Codex account is at or below the floor. OpenCode Go is recommended only when every Codex and Grok account is at or below the floor. | `roles.executor.chain` |
| P3 | **The chain is a preference ordering, never a hard block.** It drives `recommend` and automatic fallback only. | n/a |
| P4 | **Exhaustion.** If nothing floored is usable and OpenCode Go is also exhausted, `recommend` returns `action: "wait"` with the earliest time any account becomes eligible again. | n/a |
| P5 | **OpenCode Go is unrestricted.** It is a paid subscription like the others. "Unrestricted" means no approval step, no 25% floor, and no extra sign-off. An explicit switch to it always succeeds. It still ranks last for executors. Usage is tracked and shown like every other account. A floor can be applied by config. | `providers.opencodego: {unrestricted: true, floorPercent: null, requiresApproval: false}` |
| P6 | **Roles.** `planner`/`reviewer` use Claude: active Claude → other Claude, 25% floor. `executor` uses the P2 chain. `subagent` may use OpenCode Go at any time. | see [Roles](#roles-and-chains) |
| P7 | **Agent registry with heartbeat and TTL.** Exposed via CLI and serve, and read by the menu bar to show each agent's tier. | `agents.ttlSeconds: 600` |

---

## What exists today

### Managed Codex accounts

| Concern | Today |
| --- | --- |
| Registry | `~/Library/Application Support/CodexBar/managed-codex-accounts.json`, `FileManagedCodexAccountStore.defaultURL()` (`Sources/CodexBarCore/ManagedCodexAccountStore.swift:173`), schema `currentVersion = 3`, `ManagedCodexAccountSet` / `ManagedCodexAccount` (`Sources/CodexBarCore/CodexManagedAccounts.swift`) |
| Per-account homes | `~/Library/Application Support/CodexBar/managed-codex-homes/<UUID>/auth.json`, created by `ManagedCodexHomeFactory` (`Sources/CodexBar/ManagedCodexAccountService.swift`) / `CLICodexManagedHomeFactory` (`Sources/CodexBarCLI/CLICodexAccountsCommand.swift`) |
| Atomic writes | `CredentialFileWriter.writePrivate(_:to:beforePublish:)` (`Sources/CodexBarCore/CredentialFileWriter.swift:29`): 0700 staging dir, `O_CREAT\|O_EXCL` 0600 file, fsync, `rename(2)` |
| Lock | `ManagedCodexAccountLock` (`Sources/CodexBarCore/ManagedCodexAccountLock.swift`): `managed-codex-accounts.json.lock`, `O_NOFOLLOW`, owner/link checks, `flock(LOCK_EX\|LOCK_NB)`, throws `.busy`, re-entrant via `@TaskLocal` |
| Live/system identity | `DefaultCodexSystemAccountObserver`, `DefaultCodexAccountReconciler`, `CodexIdentityMatcher` (fingerprint → identity match; `CodexAuthFingerprint` = SHA-256 of `auth.json` bytes) |
| Display selection | `CodexActiveSource` = `.liveSystem \| .managedAccount(id:) \| .profileHome(path:)` (`Sources/CodexBarCore/Config/CodexActiveSource.swift`), config key `codexActiveSource`. **Selecting a row in the menu only changes this; it does not touch `~/.codex/auth.json`.** |
| System switch | `codex-accounts promote` → `CodexAccountPromotionTransaction`: preserve displaced live auth (`CodexDisplacedLivePreservationPlanner`/`Executor`), verify target/live bytes are unchanged, then swap via `DefaultCodexLiveAuthSwapper` (atomic). The app additionally restarts a running Codex app-server daemon (`CodexAppServerDaemon.restartIfRunning`). Interactive `codex` sessions are not touched. |
| Audit | One `codex-accounts` log entry per registry mutation (`promotion-append`, `promotion-refresh`, ...), with no identifiers or tokens. No audit file. |
| All-account usage | App: `refreshCodexVisibleAccountsForMenu`, gated by `shouldFetchAllCodexVisibleAccounts()`, capped at 6. Persisted to `codex-account-snapshots.json` (`Sources/CodexBar/CodexAccountUsageSnapshotStore.swift`). CLI: `usage --all-accounts`. |

### Claude

| Concern | Today |
| --- | --- |
| Ambient OAuth | `ClaudeOAuthCredentialsStore` (`Sources/CodexBarCore/Providers/Claude/ClaudeOAuth/ClaudeOAuthCredentials.swift`). Sources: `CODEXBAR_CLAUDE_OAUTH_TOKEN` env override → CodexBar cache (`com.steipete.codexbar.cache`, `oauth.claude` / `claude.profile.*`) → `~/.claude/.credentials.json` → Claude Code Keychain item `Claude Code-credentials` (read-only, gated by prompt policy + `KeychainNoUIQuery`) |
| Config dirs | `ClaudeConfigPaths` (`CLAUDE_CONFIG_DIR`, `CLAUDE_SECURESTORAGE_CONFIG_DIR`, `<root>/.credentials.json`) |
| Multi-account source | Opt-in claude-swap / tcr adapter: `ClaudeSwapAccountSource`, `ClaudeSwapAccountReader` (`--list --json`, `--switch-to <slot> --json`, `--version`), `ClaudeSwapListParser` (`schemaVersion == 1`), `ClaudeSwapAccountProjection` → `ProviderAccountUsageSnapshot` with identity `claude-swap:<slot>` |
| Usage per account | Directly from `cswap --list --json` (5h, 7d, scoped weekly). CodexBar makes no per-account API calls and never reads cswap or Claude Code credential storage. |
| Switch | `UsageStore.switchClaudeSwapAccount` (`Sources/CodexBar/Providers/Claude/UsageStore+ClaudeSwapRefresh.swift`): serialized, never cancelled once launched, then reconciles ambient usage and the list |
| Token accounts | `ProviderTokenAccount` (`Sources/CodexBarCore/TokenAccounts.swift:3`) in `providers[].tokenAccounts`: session cookie / OAuth access token / Admin key. **No refresh token**, so not durable for subscriptions. |

### Grok

| Concern | Today |
| --- | --- |
| Credentials | `GrokCredentialsStore` (`Sources/CodexBarCore/Providers/Grok/GrokAuth.swift`): `$GROK_HOME/auth.json` or `~/.grok/auth.json`. Map keyed by OIDC scope URL; fields `key`, `refresh_token`, `expires_at`, `email`, `team_id`, `user_id`, ... Token lifetime about 7 days; refreshed only by the `grok` CLI. |
| Other | `GROK_OAUTH_TOKEN` env; grok.com browser cookies (Keychain-backed cookie cache); "SuperGrok tokens" token accounts (`GrokCredentialRouting`) |
| Usage | ACP `_x.ai/billing` over `grok agent stdio`, then the CLI-proxy credits REST, then grok.com gRPC-web. **One** Credits window (weekly or monthly by period length), no 5-hour session window. |
| Multi-account | Pasted token accounts only. No managed homes (both upstream attempts closed). |

### OpenCode Go

| Concern | Today |
| --- | --- |
| Credentials | `OPENCODE_API_KEY` / `providers[].apiKey` (`OpenCodeGoSettingsReader`), opencode.ai cookies (`auth`, `__Host-console_session`), "OpenCode Go accounts" token accounts (`OpenCodeGoProviderDescriptor.swift`) |
| Usage | `GET https://opencode.ai/zen/go/v1/usage` (5-hour / weekly / monthly percent), Console `go/status` meters, local SQLite estimate (`dataConfidence: "estimated"`, $12/$30/$60 denominators; **not** account quota) |
| Multi-account | Supported through token accounts (`--all-accounts`). Ben has one. |

### Agent-facing surfaces

| Surface | Today |
| --- | --- |
| `codexbar usage --json` | `[ProviderPayload]` (`Sources/CodexBarCLI/CLIPayloads.swift`), `UsageSnapshot` with `primary`/`secondary`/`tertiary` `RateWindow` (`usedPercent`, `windowMinutes`, `resetsAt`; computed `remainingPercent`, `Sources/CodexBarCore/UsageFetcher.swift:97`) |
| `codexbar serve` | GET only: `/`, `/health`, `/usage`, `/cost`, `/accounts`, `/accounts/<id>`, `/dashboard/v1/snapshot`. Other methods get 405. No request body is read. Loopback data routes are unauthenticated; the dashboard always needs a bearer token; non-loopback needs a token and `--allow-plain-http`. |
| `/accounts` | `{schemaVersion: 1, accounts: [{id, provider, source: "token-account"\|"codex-managed", label, active, identity?}]}`. IDs `token-account:<provider>:<uuid>`, `codex-managed:<uuid>`. No usage. |
| `codexbar guard` | `--provider`, `--min-remaining` (10), `--window session\|weekly`, `--timeout`, `--fail-open`, `--json`. Exit 0 ok / 1 blocked / 69 unavailable / 64 usage. Read-only, background interaction. |
| Hooks | `quota_low`, `quota_reached`, `quota_reset`, ... (`Sources/CodexBarCore/Hooks/HookEvent.swift`), run by the app or `hooks watch` |
| Process discovery | `LocalAgentSessionScanner` (`Sources/CodexBarCore/LocalAgentSessionScanner.swift`): Codex/Claude/Pi processes plus cwd via libproc. **Never reads process environments.** |

---

## Unified account model

All new types live in `Sources/CodexBarCore/Accounts/` (new folder) and are `Sendable`, `Codable`, and pure.

```swift
/// Stable reference to one signed-in account; carries no credential material.
/// `source` + `opaqueID` reuse ProviderAccountIdentity conventions.
public struct AccountRef: Hashable, Codable, Sendable {
    public let provider: UsageProvider      // .codex, .claude, .grok, .opencodego
    public let source: String               // "codex-managed", "codex-system", "claude-swap", "token-account", "grok-managed", "grok-system", "opencodego-ambient"
    public let opaqueID: String             // UUID, slot number, or token-account UUID

    /// Wire form used everywhere: "<source>:<opaqueID>" (token accounts: "token-account:<provider>:<uuid>").
    public var accountId: String { get }
    public var identity: ProviderAccountIdentity { ProviderAccountIdentity(source: source, opaqueID: opaqueID) }
}

public enum QuotaWindowKind: String, Codable, Sendable { case session, weekly, monthly, credits }

public struct AccountWindowView: Codable, Sendable {
    public let kind: QuotaWindowKind
    public let remainingPercent: Double?    // clamp(100 - usedPercent, 0...100); nil when unknown/synthetic
    public let resetsAt: Date?
    public let windowMinutes: Int?
}

/// One account as seen by the policy engine. Built by AccountInventoryBuilder from existing snapshots.
public struct AccountUsageView: Codable, Sendable {
    public let ref: AccountRef
    public let label: String                // alias / ordinal ("Codex 2") unless identity=full
    public let isActive: Bool               // live credential new unscoped processes will use (see below)
    public let isDisplaySelected: Bool      // app/config selection (today's /accounts "active")
    public let canSwitchTo: Bool            // adapter can make this live or scope a process to it
    public let credentialState: CredentialState // ok | expired | needsReauth | unknown
    public let windows: [AccountWindowView]
    public let dataConfidence: String?      // passes UsageSnapshot.dataConfidence through
    public let measuredAt: Date?
    public let error: String?               // generic, privacy-safe
}
```

### `isActive` versus `isDisplaySelected`

The existing `/accounts` `active` field means the *configured selection* (`clampedActiveIndex()` or
`codexActiveSource`). Agents need to know **which credential a freshly started, unscoped CLI will use**:

| Provider | `isActive` means | How it's determined |
| --- | --- | --- |
| Codex | The account whose identity matches `$CODEX_HOME/auth.json` or `~/.codex/auth.json` | `DefaultCodexSystemAccountObserver` + `DefaultCodexAccountReconciler` (fingerprint, then `CodexIdentityMatcher`). If unmatched, a synthetic `codex-system:live` ref. |
| Claude | The claude-swap slot with `active: true` in `cswap --list --json` | `ClaudeSwapAccountProjection` (`isActive`). tcr reports no active slot, so all are `false`. |
| Grok | The account that `~/.grok/auth.json` belongs to | `GrokCredentialsStore.load` (`email` / `user_id`), matched to managed homes by principal (later PR) |
| OpenCode Go | The selected token account, or the ambient API key | Token-account `activeIndex` / env |

Both fields are emitted, so existing consumers of `active` keep their meaning.

### Inventory builder

`AccountInventoryBuilder` (Core, pure) takes:

- managed Codex metadata (`FileManagedCodexAccountStore().loadAccountMetadata()`, no token reads) plus per-account
  usage outcomes;
- the claude-swap `ProviderAccountUsageSnapshot` list;
- token-account usage outcomes (`TokenAccountUsageSnapshot` in the app, `TokenAccountCLI` in the CLI);
- later, Grok managed-home outcomes.

It produces `[AccountUsageView]`. It never decodes credentials. Identity comes from metadata already used by
`/accounts`. Provider data stays siloed: a view's label, plan, and windows come only from its own provider's source.

Usage fan-out in the CLI and `serve` uses a **drained `withThrowingTaskGroup`**: one child per account; the result for
one account never fails the others, and partial failure becomes `error` on that row. All fetches use
`ProviderInteractionContext.background`, the same as `guard`, so they never prompt.

---

## Policy engine

`AccountPolicyEngine` (Core, pure: no I/O, no clock reads; `now` is injected).

### Remaining % and binding window

For each account:

```
remaining(w)      = clamp(100 - w.usedPercent, 0, 100), or nil if the window is unknown, synthetic
                    (RateWindow.isSyntheticPlaceholder), or dataConfidence == "estimated" while a floor applies
bindingWindows    = policy.bindingWindows(provider)    // default ["session","weekly"]; Grok ["credits"];
                                                       // OpenCode Go ["session","weekly","monthly"] (Q4)
bindingWindow     = argmin over bindingWindows with known remaining (ties: the later resetsAt wins,
                    because it blocks longer)
remainingBinding  = remaining(bindingWindow)
floorPercent      = policy.floor(provider)              // 25; nil if unrestricted and no floor configured
atOrBelowFloor    = floorPercent != nil && remainingBinding != nil && remainingBinding <= floorPercent
exhausted         = remainingBinding != nil && remainingBinding <= 0     // matters for unrestricted accounts
```

If `remainingBinding` is unknown (fetch failed, stale beyond `maxUsageAgeSeconds`, estimated-only data), a floored
account is **not eligible** for recommendation (`allowedNow: false`, `reason: "usage-unknown"`). It is never assumed
healthy. An unrestricted account with unknown usage stays `allowedNow: true` (P5).

### Hysteresis

Once an agent has been moved off an account because it hit the floor, that account becomes eligible again only when:

- `remainingBinding > floorPercent + hysteresisPercent` (default `5`, so above 30%), **or**
- the binding window's `resetsAt` has passed.

This stops flapping between two accounts near 25%.

### Per-account flags

| Field | Rule |
| --- | --- |
| `preferenceRank` | 1-based position of this account in the caller role's expanded chain; `null` if the account isn't in the chain |
| `allowedNow` | Unrestricted: always `true`. Floored: `credentialState == ok && remainingBinding known && !atOrBelowFloor && (hysteresis satisfied)` |
| `shouldSwitch` | `isActive` (or `isCurrentForCaller`) `&& atOrBelowFloor`. Also `true` for an unrestricted account that is `exhausted`. |
| `unrestricted` | From provider policy (OpenCode Go: `true`) |
| `requiresApproval` | From provider policy (default `false` for all; OpenCode Go explicitly `false`) |
| `eligibleAt` | For a floored account at or below the floor: the latest `resetsAt` among its windows at or below the floor (all of them must recover). `null` if unknown. |

### Roles and chains

A chain is an ordered list of links. A link expands to accounts:

```jsonc
{ "provider": "codex", "accounts": "active" }   // the live account
{ "provider": "codex", "accounts": "others" }   // the rest, ordered by remainingBinding descending
{ "provider": "grok",  "accounts": "all" }      // active first, then others by remainingBinding
{ "provider": "codex", "accounts": ["codex-managed:6F0C..."] }  // explicit ids
```

| Role | Default chain | Floor | Notes |
| --- | --- | --- | --- |
| `executor` (main agent) | codex active → codex others → grok all → opencodego all | 25 for Codex and Grok; OpenCode Go unrestricted | Fixed decision P2 |
| `planner` | claude active → claude others | 25 | Ends with Claude by default; a configurable fallthrough is open question Q2 |
| `reviewer` | claude active → claude others | 25 | Same as planner |
| `subagent` | **opencodego all** → codex active → codex others → grok all | OpenCode Go unrestricted; others 25 | **Proposed default; decision D1 for Ben.** Putting OpenCode Go first keeps Codex/Grok headroom for main agents. The alternative is the executor chain with OpenCode Go merely `allowedNow`. |

Callers that don't state a role get `executor` and `role: "executor", roleDefaulted: true` in the response.

### Recommendation algorithm

```
input: role, inventory [AccountUsageView], policy, now, current (caller's provider+account, optional)
1. candidates = expand(policy.chain(role), inventory)                 // assigns preferenceRank
2. eligible   = candidates.filter(allowedNow && !exhausted)
3. if current is set and current ∈ eligible:
       best = eligible.first
       if best == current                     → action "stay",   urgency "none"
       else if best.rank < current.rank       → action "switch-*", urgency "atNextBoundary"   // move back up the chain
       else                                   → action "stay"
4. else if current is set and current is atOrBelowFloor or exhausted:
       → action "switch-account" (same provider) or "switch-provider", target eligible.first, urgency "now"
5. else if eligible is non-empty               → recommend eligible.first (urgency "now" if no current)
6. else                                         → action "wait",
                                                  waitUntil = min(eligibleAt over candidates, resetsAt of the
                                                  unrestricted accounts' binding windows), reason "all-exhausted"
```

- `urgency: "now"` means *finish the current atomic step* (commit, tool call, test run), then switch. It **never**
  means killing a process; see [Switch safety](#switch-safety). The 25% floor exists to absorb that in-flight burn.
- `switch-account` = same provider, different account. `switch-provider` = task handoff.
- Explicit choices bypass the chain. `switch --provider opencodego` always succeeds (P5). For a floored account,
  `switch` refuses targets at or below the floor unless `--override-floor --reason "..."` is given. The override is
  audited and still never needs approval (`requiresApproval: false`), unless Ben configures otherwise.

### Worked example (executor)

| Account | session rem. | weekly rem. | binding | floor | atOrBelowFloor | rank | allowedNow |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Codex 1 (active) | 22 | 61 | session 22 | 25 | yes | 1 | no |
| Codex 2 | 64 | 40 | weekly 40 | 25 | no | 2 | yes |
| Grok 1 | n/a | 80 (credits) | credits 80 | 25 | no | 3 | yes |
| OpenCode Go | 91 | 70 | weekly 70 (monthly 88) | null | n/a | 4 | yes |

Result: `shouldSwitch` on Codex 1 → `recommendedNext = Codex 2` (`switch-account`, `urgency: now`). When Codex 2
also drops to 25 or below, the recommendation becomes Grok 1 (`switch-provider`). When Grok drops to 25 or below,
it becomes OpenCode Go. If OpenCode Go then reports 0 remaining, the result is `wait` until the earliest `eligibleAt`.

---

## Agent-facing JSON schema

Document type `codexbar.accounts.agent/v1`. It is returned by:

- `codexbar accounts status --json [--role R] [--agent ID]`
- `GET /accounts?view=agent[&role=R][&agent=ID]`
- `GET /usage?view=agent[&role=R]`, which is the same document. Plain `/usage` keeps its `[ProviderPayload]` array.

### Schema (JSON Schema, abridged)

```jsonc
{
  "$id": "codexbar.accounts.agent/v1",
  "type": "object",
  "required": ["schemaVersion", "generatedAt", "role", "fallbackChain", "accounts", "recommendedNext"],
  "properties": {
    "schemaVersion": { "const": 1 },
    "generatedAt": { "type": "string", "format": "date-time" },
    "role": { "enum": ["planner", "reviewer", "executor", "subagent"] },
    "roleDefaulted": { "type": "boolean" },
    "policy": {
      "type": "object",
      "properties": {
        "switchFloorPercent": { "type": "number" },
        "hysteresisPercent": { "type": "number" },
        "maxUsageAgeSeconds": { "type": "integer" }
      }
    },
    "fallbackChain": {                       // ordered, for the requested role
      "type": "array",
      "items": {
        "type": "object",
        "required": ["rank", "provider", "accountId"],
        "properties": {
          "rank": { "type": "integer", "minimum": 1 },
          "provider": { "type": "string" },
          "accountId": { "type": "string" },
          "tier": { "enum": ["codex", "grok", "opencodego", "claude"] }
        }
      }
    },
    "fallbackChains": {                      // optional: every role's chain, with ?chains=all
      "type": "object",
      "additionalProperties": { "$ref": "#/properties/fallbackChain" }
    },
    "accounts": { "type": "array", "items": { "$ref": "#/$defs/account" } },
    "recommendedNext": { "$ref": "#/$defs/recommendation" },
    "recommendedNextProvider": { "type": ["string", "null"] },
    "caller": {                              // present when ?agent= or --agent is given
      "type": "object",
      "properties": {
        "agentId": { "type": "string" },
        "provider": { "type": "string" },
        "accountId": { "type": "string" },
        "tier": { "type": "string" }
      }
    }
  },
  "$defs": {
    "window": {
      "type": "object",
      "properties": {
        "remainingPercent": { "type": ["number", "null"] },
        "resetsAt": { "type": ["string", "null"], "format": "date-time" },
        "windowMinutes": { "type": ["integer", "null"] }
      }
    },
    "account": {
      "type": "object",
      "required": ["provider", "accountId", "label", "isActive", "floorPercent", "atOrBelowFloor",
                   "shouldSwitch", "preferenceRank", "allowedNow", "unrestricted", "requiresApproval"],
      "properties": {
        "provider": { "type": "string" },
        "accountId": { "type": "string" },
        "label": { "type": "string" },
        "isActive": { "type": "boolean" },
        "isDisplaySelected": { "type": "boolean" },
        "canSwitchTo": { "type": "boolean" },
        "credentialState": { "enum": ["ok", "expired", "needsReauth", "unknown"] },
        "remainingPercent": {
          "type": "object",
          "properties": {
            "session": { "type": ["number", "null"] },
            "weekly": { "type": ["number", "null"] },
            "monthly": { "type": ["number", "null"] },
            "credits": { "type": ["number", "null"] }
          }
        },
        "windows": { "type": "object", "additionalProperties": { "$ref": "#/$defs/window" } },
        "bindingWindow": { "enum": ["session", "weekly", "monthly", "credits", null] },
        "remainingPercentBinding": { "type": ["number", "null"] },
        "floorPercent": { "type": ["number", "null"] },
        "atOrBelowFloor": { "type": "boolean" },
        "exhausted": { "type": "boolean" },
        "shouldSwitch": { "type": "boolean" },
        "resetsAt": { "type": ["string", "null"], "format": "date-time" },  // binding window reset
        "eligibleAt": { "type": ["string", "null"], "format": "date-time" },
        "preferenceRank": { "type": ["integer", "null"] },
        "allowedNow": { "type": "boolean" },
        "unrestricted": { "type": "boolean" },
        "requiresApproval": { "type": "boolean" },
        "dataConfidence": { "type": ["string", "null"] },
        "measuredAt": { "type": ["string", "null"], "format": "date-time" },
        "usageFresh": { "type": "boolean" },
        "inUseBy": { "type": "array", "items": { "type": "string" } },     // registered agent ids
        "error": { "type": ["string", "null"] }
      }
    },
    "recommendation": {
      "type": "object",
      "required": ["action"],
      "properties": {
        "action": { "enum": ["stay", "switch-account", "switch-provider", "wait"] },
        "provider": { "type": ["string", "null"] },
        "accountId": { "type": ["string", "null"] },
        "preferenceRank": { "type": ["integer", "null"] },
        "urgency": { "enum": ["none", "now", "atNextBoundary"] },
        "reason": { "type": "string" },   // machine-readable code, e.g. "current-at-floor", "chain-preferred", "all-exhausted"
        "detail": { "type": "string" },   // human-readable sentence
        "waitUntil": { "type": ["string", "null"], "format": "date-time" },
        "handoffRequired": { "type": "boolean" }   // true for switch-provider
      }
    }
  }
}
```

### Example (`GET /accounts?view=agent&role=executor&agent=exec-1`)

```json
{
  "schemaVersion": 1,
  "generatedAt": "2026-10-23T14:02:11Z",
  "role": "executor",
  "roleDefaulted": false,
  "policy": { "switchFloorPercent": 25, "hysteresisPercent": 5, "maxUsageAgeSeconds": 600 },
  "fallbackChain": [
    { "rank": 1, "provider": "codex", "accountId": "codex-managed:6F0C2A1E-0000-4000-8000-000000000001", "tier": "codex" },
    { "rank": 2, "provider": "codex", "accountId": "codex-managed:6F0C2A1E-0000-4000-8000-000000000002", "tier": "codex" },
    { "rank": 3, "provider": "grok", "accountId": "grok-system:live", "tier": "grok" },
    { "rank": 4, "provider": "opencodego", "accountId": "opencodego-ambient:default", "tier": "opencodego" }
  ],
  "accounts": [
    {
      "provider": "codex",
      "accountId": "codex-managed:6F0C2A1E-0000-4000-8000-000000000001",
      "label": "Codex 1",
      "isActive": true,
      "isDisplaySelected": true,
      "canSwitchTo": true,
      "credentialState": "ok",
      "remainingPercent": { "session": 22, "weekly": 61 },
      "windows": {
        "session": { "remainingPercent": 22, "resetsAt": "2026-10-23T16:40:00Z", "windowMinutes": 300 },
        "weekly": { "remainingPercent": 61, "resetsAt": "2026-10-27T09:00:00Z", "windowMinutes": 10080 }
      },
      "bindingWindow": "session",
      "remainingPercentBinding": 22,
      "floorPercent": 25,
      "atOrBelowFloor": true,
      "exhausted": false,
      "shouldSwitch": true,
      "resetsAt": "2026-10-23T16:40:00Z",
      "eligibleAt": "2026-10-23T16:40:00Z",
      "preferenceRank": 1,
      "allowedNow": false,
      "unrestricted": false,
      "requiresApproval": false,
      "dataConfidence": "exact",
      "measuredAt": "2026-10-23T14:01:30Z",
      "usageFresh": true,
      "inUseBy": ["exec-1"],
      "error": null
    },
    {
      "provider": "codex",
      "accountId": "codex-managed:6F0C2A1E-0000-4000-8000-000000000002",
      "label": "Codex 2",
      "isActive": false,
      "isDisplaySelected": false,
      "canSwitchTo": true,
      "credentialState": "ok",
      "remainingPercent": { "session": 64, "weekly": 40 },
      "windows": {
        "session": { "remainingPercent": 64, "resetsAt": "2026-10-23T18:10:00Z", "windowMinutes": 300 },
        "weekly": { "remainingPercent": 40, "resetsAt": "2026-10-25T12:00:00Z", "windowMinutes": 10080 }
      },
      "bindingWindow": "weekly",
      "remainingPercentBinding": 40,
      "floorPercent": 25,
      "atOrBelowFloor": false,
      "exhausted": false,
      "shouldSwitch": false,
      "resetsAt": "2026-10-25T12:00:00Z",
      "eligibleAt": null,
      "preferenceRank": 2,
      "allowedNow": true,
      "unrestricted": false,
      "requiresApproval": false,
      "dataConfidence": "exact",
      "measuredAt": "2026-10-23T14:01:31Z",
      "usageFresh": true,
      "inUseBy": [],
      "error": null
    },
    {
      "provider": "grok",
      "accountId": "grok-system:live",
      "label": "Grok 1",
      "isActive": true,
      "isDisplaySelected": true,
      "canSwitchTo": true,
      "credentialState": "ok",
      "remainingPercent": { "credits": 80 },
      "windows": { "credits": { "remainingPercent": 80, "resetsAt": "2026-10-28T00:00:00Z", "windowMinutes": 10080 } },
      "bindingWindow": "credits",
      "remainingPercentBinding": 80,
      "floorPercent": 25,
      "atOrBelowFloor": false,
      "exhausted": false,
      "shouldSwitch": false,
      "resetsAt": "2026-10-28T00:00:00Z",
      "eligibleAt": null,
      "preferenceRank": 3,
      "allowedNow": true,
      "unrestricted": false,
      "requiresApproval": false,
      "dataConfidence": "exact",
      "measuredAt": "2026-10-23T14:01:40Z",
      "usageFresh": true,
      "inUseBy": [],
      "error": null
    },
    {
      "provider": "opencodego",
      "accountId": "opencodego-ambient:default",
      "label": "OpenCode Go",
      "isActive": true,
      "isDisplaySelected": true,
      "canSwitchTo": true,
      "credentialState": "ok",
      "remainingPercent": { "session": 91, "weekly": 70, "monthly": 88 },
      "windows": {
        "session": { "remainingPercent": 91, "resetsAt": "2026-10-23T15:30:00Z", "windowMinutes": 300 },
        "weekly": { "remainingPercent": 70, "resetsAt": "2026-10-26T00:00:00Z", "windowMinutes": 10080 },
        "monthly": { "remainingPercent": 88, "resetsAt": "2026-11-05T00:00:00Z", "windowMinutes": null }
      },
      "bindingWindow": "weekly",
      "remainingPercentBinding": 70,
      "floorPercent": null,
      "atOrBelowFloor": false,
      "exhausted": false,
      "shouldSwitch": false,
      "resetsAt": "2026-10-26T00:00:00Z",
      "eligibleAt": null,
      "preferenceRank": 4,
      "allowedNow": true,
      "unrestricted": true,
      "requiresApproval": false,
      "dataConfidence": "exact",
      "measuredAt": "2026-10-23T14:01:45Z",
      "usageFresh": true,
      "inUseBy": ["sub-3"],
      "error": null
    }
  ],
  "recommendedNext": {
    "action": "switch-account",
    "provider": "codex",
    "accountId": "codex-managed:6F0C2A1E-0000-4000-8000-000000000002",
    "preferenceRank": 2,
    "urgency": "now",
    "reason": "current-at-floor",
    "detail": "Codex 1 session window is at 22% remaining (floor 25%). Codex 2 has 40% remaining on its binding weekly window.",
    "waitUntil": null,
    "handoffRequired": false
  },
  "recommendedNextProvider": "codex",
  "caller": {
    "agentId": "exec-1",
    "provider": "codex",
    "accountId": "codex-managed:6F0C2A1E-0000-4000-8000-000000000001",
    "tier": "codex"
  }
}
```

### Identity and privacy in the agent view

- `accountId` values are opaque (UUIDs, slot numbers). They never contain emails or tokens.
- `label` defaults to the user alias or a provider ordinal (`Codex 2`), following "Hide personal information" the
  same way `/accounts` does. `--identity full` / `identity=full` adds `identity.accountEmail` on loopback only.
- Errors are generic, as in `--all-accounts` dashboards.

---

## CLI surface

All new commands live in `Sources/CodexBarCLI/CLIAccountsCommand.swift` and `CLIAgentsCommand.swift`. They follow the
existing `--json` / `--pretty` conventions and the `ExitCode` enum (`Sources/CodexBarCLI/CLIExitCode.swift`).

| Command | Purpose | Writes? |
| --- | --- | --- |
| `codexbar accounts list [--provider P] [--json]` | Account inventory without usage (same data as `GET /accounts`, plus `isActive`) | No |
| `codexbar accounts status [--role R] [--agent ID] [--provider P] [--json]` | Full agent view (document above) | No |
| `codexbar accounts recommend [--role R] [--agent ID] [--current P:ACCOUNT] [--json]` | Only `role`, `recommendedNext`, `recommendedNextProvider`, and the chain | Updates the registry heartbeat if `--agent` is given |
| `codexbar accounts switch --provider P [--account ID \| --recommended] [--role R] [--agent ID] [--mode scoped\|global] [--apply] [--override-floor --reason TEXT] [--allow-in-use] [--json]` | Plans (default) or applies a switch | Only with `--apply` |
| `codexbar accounts env --provider P --account ID [--format sh\|json]` | Prints the environment for a **scoped** process (`CODEX_HOME=...`, later `GROK_HOME=...`, with the ambient token env vars unset) | Takes a lease in the registry |
| `codexbar agents register --name N --role R --model-family F [--pid N] [--cwd DIR] [--json]` | Registers and returns `agentId` | Registry |
| `codexbar agents heartbeat --agent ID [--provider P --account ID] [--json]` | Refreshes the TTL and reports the current account | Registry |
| `codexbar agents unregister --agent ID` | Removes the entry (also expires by TTL) | Registry |
| `codexbar agents list [--include-stale] [--json]` | Lists agents, their tier, and their chain position | No |

### Exit codes

| Command | 0 | 1 | 64 | 69 | 75 (`EX_TEMPFAIL`) |
| --- | --- | --- | --- | --- | --- |
| `accounts recommend` / `status` | Computed (even if `action: wait`) | n/a | Bad args | No usage could be read for any chain account | n/a |
| `accounts switch` | Dry-run planned, or applied | Refused by policy (floor, unknown usage, credential state) | Bad args | Adapter unavailable (e.g. `cswap` not configured) | Switch lock busy, or target/live account in use without `--allow-in-use` |
| `agents *` | OK | Unknown agent id | Bad args | n/a | Registry lock busy after retry budget |

`accounts recommend` deliberately returns 0 for `wait`, so scripts branch on the JSON `action`. Exit codes are for
failures to compute.

### Example: dry-run switch output

```json
{
  "schemaVersion": 1,
  "applied": false,
  "mode": "global",
  "provider": "codex",
  "from": "codex-managed:...0001",
  "to": "codex-managed:...0002",
  "policy": { "targetRemainingBinding": 40, "floorPercent": 25, "allowed": true },
  "inUse": { "liveAccountInUseBy": ["exec-2"], "processesDetected": 3, "blocking": true },
  "steps": [
    "acquire account-switch.lock",
    "re-read live ~/.codex/auth.json fingerprint",
    "CodexAccountPromotionTransaction: preserve displaced live auth into codex-managed:...0001",
    "CodexAccountPromotionTransaction: atomically publish codex-managed:...0002 to ~/.codex/auth.json",
    "verify live identity == codex-managed:...0002",
    "append audit record"
  ],
  "warnings": [
    "Registered agent exec-2 is using the live Codex account; running Codex processes keep their old identity and may write a refreshed token back to ~/.codex/auth.json. Prefer --mode scoped."
  ],
  "refusal": { "code": "live-account-in-use", "exitCode": 75 }
}
```

---

## `codexbar serve` surface

### New routes

| Method | Route | Auth (loopback) | Auth (non-loopback) | Notes |
| --- | --- | --- | --- | --- |
| GET | `/accounts?view=agent&role=&agent=` | open (like `/accounts`) | bearer | Agent view. Without `view=agent`, `/accounts` is unchanged (`schemaVersion: 1`). |
| GET | `/usage?view=agent&role=` | open | bearer | Same document. Plain `/usage` is unchanged. |
| GET | `/accounts/recommend?role=&agent=&current=` | open | bearer | Recommendation subset |
| POST | `/accounts/switch` | **bearer always** | bearer | Body: same fields as the CLI flags; `apply` defaults to `false` |
| POST | `/accounts/env` | **bearer always** | bearer | Returns the scoped env and takes a lease |
| GET | `/agents` | open | bearer | Registry list |
| POST | `/agents/register` | agent header (below) | bearer | Body `{name, role, modelFamily, pid?, cwd?}` → `{agentId, ttlSeconds}` |
| POST | `/agents/heartbeat` | agent header | bearer | Body `{agentId, provider?, accountId?}` |
| DELETE | `/agents/<id>` | agent header | bearer | Unregister |

Account usage for the agent view is cached by the existing `CLIServeResponseCache` /
`CLIServeOperationCoordinator`. The cache key is `agent:<role>` plus the config hash, with stale-while-revalidate as
`/usage` has today. `switch` always re-fetches the target's usage (bounded by `--request-timeout`) before applying, so
it never acts on a cached number older than `maxUsageAgeSeconds`.

### Security for mutating routes

`CLILocalHTTPServer` reads no request bodies today and answers non-GET with 405. Adding POST requires:

1. **Bounded body reads.** At most 16 KiB, `Content-Length` required, no chunked encoding, with the existing
   5 s / 10 s read deadlines.
2. **CSRF from browsers.** A web page can send a "simple" cross-origin POST to `127.0.0.1`. All POST/DELETE routes
   require `Content-Type: application/json`. Registry routes also require the custom header `X-CodexBar-Agent: 1`.
   Either one forces a CORS preflight, and `serve` never answers preflights with permissive CORS. Requests carrying
   an `Origin` header are rejected unless it is absent or `null`.
3. **Switching always needs the bearer token**, even on loopback, because it mutates credentials. Reuse
   `CLIServeDashboardAuth` (constant-time SHA-256 compare, header only, never a query string). With no token
   configured, `/accounts/switch` and `/accounts/env` fail closed with 401, as `/dashboard/v1/snapshot` does today.
4. **DNS rebinding** is already mitigated by the `CLIServeSecurity.allowedHosts` Host allowlist. Keep it.
5. Responses carry `Cache-Control: no-store`.
6. `--allow-account-switch` is a serve startup flag (default **off**). Without it, `POST /accounts/switch` with
   `apply: true` returns 403 and dry-run still works. The app-managed HTTP server gets a matching toggle in Settings →
   Advanced → HTTP server (follow-up PR).

---

## `codexbar guard` integration

`guard` keeps its upstream semantics by default (`--min-remaining 10`, `--window session`). New, opt-in flags:

| Flag | Effect |
| --- | --- |
| `--policy` | Use `accountPolicy`: threshold = `floorPercent` for the provider (25), window = binding window. Unrestricted providers always return `ok` unless `exhausted`. |
| `--window binding` | Binding window without the rest of the policy |
| `--account ID` | Check a specific account (today guard uses the first configured token account) |
| `--role R --recommend` | Adds `recommendedNext` to the JSON when blocked |
| `--agent ID` | Heartbeats the registry and records `provider`/`accountId` for that agent |

The JSON stays a superset of `GuardResultPayload` (`Sources/CodexBarCLI/CLIGuardCommand.swift`): it adds
`bindingWindow`, `floorPercent`, `accountId`, and optionally `recommendedNext`. Exit codes are unchanged
(0 ok / 1 blocked / 69 unavailable). The comparison stays inclusive in the policy's direction: **remaining ≤ floor is
blocked**. Today's guard computes `remaining ≥ threshold → ok`; with `--policy`, 25% exactly is blocked, matching
Ben's "at or below 25%".

Typical agent loop:

```sh
# before each unit of work (task, plan step, subagent spawn)
codexbar guard --provider codex --policy --agent "$AGENT_ID" --role executor --recommend --json \
  || codexbar accounts recommend --role executor --agent "$AGENT_ID" --json
```

---

## Switch safety

### Principles

1. **Never switch under a running process.** A switch affects the *next* process. Running CLIs keep their identity
   (Codex), or change it unpredictably (Claude Code re-reads its Keychain item after claude-swap's cache interval).
   Neither is safe mid-task.
2. **One credential, one live home (single-writer rule).** A refresh token must be usable from exactly one place at a
   time. If OAuth refresh tokens rotate on use (assume they do for Codex, Claude, and Grok; this is unverified per
   provider), two copies of one credential will invalidate each other when one refreshes.
3. **Prefer scoped over global.** Scoped: start the next process with `CODEX_HOME=<managed home>`. Global:
   promote/cswap into the default location, which changes *every* future unscoped process.
4. **Dry-run by default, audited when applied.**

### Modes

| Mode | Mechanism | Affects | When to use |
| --- | --- | --- | --- |
| `scoped` | `codexbar accounts env` prints `CODEX_HOME=<managed-codex-homes/UUID>` (later `GROK_HOME`). The orchestrator starts the next agent process with it. Nothing global changes. | Only the new process | **Default for agents.** Codex now; Grok after the managed-homes PR. Claude only if Q5 is resolved. |
| `global` | Codex: `CodexAccountPromotionTransaction`. Claude: `cswap --switch-to <slot> --json`. | Every new unscoped process (and, for Claude, running Claude Code after its cache interval) | Human menu switches; Claude in general (no verified scoped mode yet) |
| `handoff` | No credential change. Returns a plan to start a different provider's CLI. | Nothing | Provider switches (Codex → Grok → OpenCode Go) |

### Leases (single-writer enforcement)

The registry holds **account leases**. `accounts env` / scoped switch records
`{accountRef, homePath, agentId, leasedAt}`.

- A scoped lease on account X is **refused** while X is the *live* account. The response returns `mode: global-live`
  and tells the caller to use the default home, because using X's managed home at the same time as `~/.codex` would
  create two writers.
- A global promote **to** X is refused while X has a scoped lease held by a live agent. It's fine afterwards: the
  existing promotion preserves the displaced live copy back into its managed home (`refreshExisting`), so rotated
  tokens from the live home flow back.
- Several agents may share one lease (same home, same `auth.json`). That's one writer location, and the CLI itself
  serializes refreshes within a home (assumed; unverified).
- Leases expire with their agent's TTL.

### Rotation hazards that already exist

- After `promote`, the target account's bytes exist both in `~/.codex/auth.json` and in
  `managed-codex-homes/<id>/auth.json`. If the live copy refreshes, the managed copy is stale. That's harmless as long
  as nothing uses the managed copy until the next promote preserves the live copy back. **Rule:** while an account is
  live, CodexBar must not use its managed home for anything that can refresh. CodexBar never refreshes Codex tokens
  ([codex-oauth.md](codex-oauth.md)), but the CLI RPC strategy (`codex app-server` with a scoped `CODEX_HOME`) might.
  The usage fan-out for a *live* account must use the live home, not the managed home.
- A running `codex` that refreshes after a promote can write account A's rotated token over the newly promoted B in
  `~/.codex/auth.json`. This is why `global` switching refuses while the live account is in use. After every applied
  global switch, the switch also schedules a post-check: if the live fingerprint no longer matches the target within
  10 minutes, raise a `switch-reverted` audit record and a menu warning.

### In-use detection

`AccountInUseDetector` (Core, pure over inputs) combines:

1. **The registry:** non-stale agents whose reported `provider` + `accountId` equals the account, or who hold a lease
   on it.
2. **Processes:** `LocalAgentSessionScanner` results for the provider. CodexBar never reads process environments, so
   a detected `codex` process with no registry claim is **assumed to use the live home** (conservative).
3. **The Codex daemon:** `CodexAppServerDaemon` pid files (`app-server-daemon/{daemon.pid,app-server.pid}`).

| Situation | Global switch | Scoped switch |
| --- | --- | --- |
| No agents/processes on the live account | allowed | allowed |
| Registered agent on the live account | refused (75) unless `--allow-in-use` | allowed (doesn't touch live) |
| Unclaimed provider process detected | refused unless `--allow-in-use` | allowed |
| Target holds a live scoped lease | refused | allowed (shares the lease) |

`--allow-in-use` never kills or restarts anything except what the app already restarts (the Codex app-server daemon).
It records the warning in the audit log.

### Locking

- **`account-switch.lock`** in `~/Library/Application Support/CodexBar/`. Same discipline as `ManagedCodexAccountLock`:
  `O_NOFOLLOW`, regular file, owner check, one hard link, `flock(LOCK_EX|LOCK_NB)`, released on crash. It serializes
  switches across the CLI, serve, and the app. The menu's promote and claude-swap actions take it too (follow-up PR).
  Lock order: `account-switch.lock` → provider lock (`ManagedCodexAccountLock`). Both are non-blocking, so there is
  no deadlock, only `busy`.
- **Registry lock** `agents/registry.json.lock`. Blocking `flock` with a short retry budget (e.g. 20 × 25 ms). Writers
  hold it only while doing read → modify → `CredentialFileWriter.writePrivate`.
- External tools (`codex login`, `cswap` used directly, `grok login`) don't participate. This is documented, and
  fingerprint re-checks before publish catch most races (the existing promotion transaction already does this).

### Audit log

`~/Library/Application Support/CodexBar/account-switch-audit.jsonl`: `0600` in the `0700` CodexBar directory.
Records are appended with `O_APPEND` while holding `account-switch.lock`. It rotates at 1 MiB and keeps 3 files.

```json
{"ts":"2026-10-23T14:03:02Z","actor":{"kind":"agent","agentId":"exec-1","name":"exec-1","role":"executor","pid":4242},
 "surface":"cli","action":"switch","mode":"global","applied":true,"provider":"codex",
 "from":"codex-managed:...0001","to":"codex-managed:...0002",
 "policy":{"fromBinding":22,"toBinding":40,"floor":25,"override":false},
 "inUse":{"blocking":false,"allowInUse":false},"result":"ok","error":null}
```

It holds no emails, tokens, home paths, or labels: only opaque account IDs. Dry-runs are not logged by default
(`audit.logDryRuns: false`). Menu-initiated switches use `actor.kind: "user"`. The existing `codex-accounts` log
category keeps its entries.

---

## Provider switches are task handoffs

Codex, Grok Build, OpenCode, and Claude Code are **different agent programs**, each with its own tools, sandbox,
session format, and model. A provider switch therefore means: stop at a boundary, write a handoff, start a new
process on the other CLI.

### What can be handed over locally

| State | Transferable? | How |
| --- | --- | --- |
| Repository, branch, worktree, working tree changes | Yes | Same cwd. The new process starts in the same worktree. Commit or stash WIP at the boundary. |
| Task statement, plan, progress checklist | Yes | A handoff note (below) |
| Test/build results, failing commands | Yes | Put them in the handoff note |
| Transcript | Summary only | The outgoing agent writes a summary; raw transcripts stay in their own stores (`~/.codex/sessions`, `~/.claude/projects`, `~/.grok/sessions`, opencode SQLite) |
| Model context / KV cache, hidden reasoning | **No** | n/a |
| In-flight tool calls, approvals, sandbox grants | **No** | The new process re-requests them |
| `codex resume` / `claude --resume` sessions | Same provider only. With **global** mode the home is unchanged, so resume works across accounts. With **scoped** mode the rollout lives in the old home's `sessions/` and can't be resumed under another `CODEX_HOME` without copying (not proposed). | n/a |

### Handoff note (proposed format, later PR)

`codexbar agents handoff --agent ID --to grok --note-file PATH` writes or validates a Markdown file with front matter:

```markdown
---
handoff: codexbar/v1
fromAgent: exec-1
fromProvider: codex
toProvider: grok
reason: all-codex-at-floor
repo: /Users/chief/Projects/<repo>
worktree: /Users/chief/Projects/<repo>/.worktrees/<task>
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

CodexBar doesn't start the new agent. The orchestrator does, and passes the note as the initial prompt. CodexBar
records the handoff in the audit log and updates the registry when the new agent registers with
`--handoff-from exec-1`.

### Same-provider switches (Codex 1 → Codex 2)

These still need a new process: scoped (`CODEX_HOME`) or after a global promote. Within one orchestrator loop that's
cheap. The agent finishes its step, exits, and the next `codex exec` starts with the new env. No handoff note is
required, but one is recommended for long tasks.

---

## Per-provider credential and switching notes

### Claude

| Aspect | Detail |
| --- | --- |
| Credentials today | `Claude Code-credentials` Keychain item (owned by Claude Code; CodexBar reads only via gates + `KeychainNoUIQuery`); `~/.claude/.credentials.json` (or `$CLAUDE_CONFIG_DIR/.credentials.json`); CodexBar cache `com.steipete.codexbar.cache` / `oauth.claude`, `claude.profile.<id>`; env `CODEXBAR_CLAUDE_OAUTH_TOKEN`; claude.ai `sessionKey` cookies (cache `cookie.claude`); optional Claude.app cookies; token accounts |
| Multi-account storage | **claude-swap owns it** (its own backup/Keychain storage; `~/.claude-swap-backup/sessions/<slot>-<label>/` for session profiles). CodexBar stores nothing beyond existing config keys (`claudeSwapEnabled`, `claudeSwapExecutablePath`, `claudeSwapSource`). |
| Switch | Global only: `cswap --switch-to <slot> --json` via `ClaudeSwapAccountReader.switchAccount`, validated by `ClaudeSwapSwitchParser`, serialized, never cancelled. The agent-facing switch reuses this exact argv. |
| Usage for every account | Already available from `cswap --list --json`. CLI `cards` expands it; serve `/usage` doesn't today. The agent view adds it. |
| Risky | Running Claude Code sessions pick up the new account after claude-swap's Keychain cache interval, so a global switch **changes identity under running planners/reviewers**. Global Claude switches must require "no registered planner/reviewer on the live slot" or `--allow-in-use`. `cswap` itself may access the Keychain; CodexBar can't guarantee a headless `cswap --switch-to` never prompts (that's cswap's behavior). Agent-triggered Claude switches should therefore run only from the user's GUI session. |
| Impossible / not proposed | Enumerating Claude Code Keychain entries; CodexBar-owned Claude OAuth vault; scoped `CLAUDE_CONFIG_DIR` switching. Unverified whether Claude Code keys its Keychain item by config dir; see Q5. |
| Permissions | n/a (CodexBar writes no Claude credentials) |

### Codex

| Aspect | Detail |
| --- | --- |
| Credentials today | `$CODEX_HOME/auth.json` or `~/.codex/auth.json` (`CodexHomeScope.ambientHomeURL`): `tokens{id_token, access_token, refresh_token, account_id}`, `last_refresh`, optional `OPENAI_API_KEY`. No Keychain for OAuth tokens. Keychain only for the OpenAI web-cookie cache (`cookie.codex`). Managed homes `managed-codex-homes/<UUID>/auth.json`; `codexProfileHomePaths` profile homes (read-only). |
| Multi-account storage | **Per-account `CODEX_HOME` dirs owned by the Codex CLI.** Already implemented: 0700 dirs, 0600 files via `CredentialFileWriter.writePrivate`, metadata in `managed-codex-accounts.json` v3. No change needed for PR1. |
| Switch (global) | `CodexAccountPromotionTransaction` under `ManagedCodexAccountLock`. It preserves displaced live auth, re-checks bytes, publishes atomically, and optionally restarts the app-server daemon (app only). |
| Switch (scoped) | `CodexHomeScope.scopedEnvironment` already builds `CODEX_HOME=<home>` for fetches. `accounts env` exposes it to agents. |
| Usage for every account | App: `refreshCodexVisibleAccountsForMenu` (gated by layout; the agent view needs it ungated in CLI/serve). CLI: `usage --provider codex --all-accounts`. Endpoint `chatgpt.com/backend-api/wham/usage` with `ChatGPT-Account-Id`. |
| Risky | Running `codex` processes keep their identity and may write refreshed tokens over a promoted `auth.json`. Duplicate token copies after promote (see [rotation hazards](#rotation-hazards-that-already-exist)). External `codex login` doesn't take CodexBar's lock. `liveHomeIsManaged` refusal when `CODEX_HOME` points into a managed home. Workspace mismatch refusal (`targetManagedAccountWorkspaceDiffersFromAuthDefault`). |
| Impossible | Changing the identity of a running Codex session; resuming a session across scoped homes without copying rollouts |

### Grok

| Aspect | Detail |
| --- | --- |
| Credentials today | `$GROK_HOME/auth.json` or `~/.grok/auth.json` (`GrokCredentialsStore.grokHomeURL`/`authFileURL`), scope-keyed entries with `key`, `refresh_token`, `expires_at`, `email`, `user_id`, `team_id`; about 7-day tokens refreshed by `grok` only. `GROK_OAUTH_TOKEN` env; grok.com cookies (Keychain cookie cache); "SuperGrok tokens" token accounts. |
| Multi-account storage (proposed) | **Per-account `GROK_HOME` dirs owned by the Grok CLI**, like Codex: `managed-grok-homes/<UUID>/`, 0700/0600, metadata only. Login via `grok login --device-auth` with `GROK_HOME` set (the approach validated in #3742/#4738). |
| Lessons from #3742/#4738 (must follow) | (1) Go through the shared account projection (this ADR's `AccountInventoryBuilder`), not a parallel store/refresh loop/menu cache. (2) Bind history, selection, caches, and deferred updates (reset coupons) to one **principal-bound owner** (`user_id`, with `email` as display); re-auth into a different principal gets a new owner; the System row gets its own principal key, not a constant. (3) Fail closed: an unreadable registry or missing home never falls back to ambient `~/.grok` / `GROK_OAUTH_TOKEN`. (4) Always scrub `GROK_OAUTH_TOKEN` and set `GROK_HOME` explicitly; the System row ignores an exported `GROK_HOME` consistently for fetch *and* re-auth. (5) Decide coexistence: pasted token accounts win when selected; managed homes otherwise. (6) Keep the PR small, localize strings, add fresh-install/upgrade proofs. |
| Switch | Scoped (`GROK_HOME`) preferred. Global = atomic copy of the managed `auth.json` to `~/.grok/auth.json` via a Grok promotion transaction modeled on Codex's (preserve displaced, verify, publish). Global is low value once Ben has 1 Grok account, so **defer global Grok switching** (Q6). |
| Usage for every account | Fetch per home with `GROK_HOME` scoped env (ACP / CLI-proxy). Single Credits window → `bindingWindow: "credits"`. |
| Risky | Rotation hazards as with Codex; `grok agent stdio` spawned by CodexBar for usage with a managed `GROK_HOME` *might* refresh tokens in that home, so the usage fan-out for the live account must use the live home. Team principals return identity-only usage (`remainingPercentBinding: null`, so not eligible for floored recommendation). |
| Impossible | Hot-swapping a running Grok session; transferring Codex context into Grok |

### OpenCode Go

| Aspect | Detail |
| --- | --- |
| Credentials today | `OPENCODE_API_KEY` env / `providers[].apiKey`; token accounts ("OpenCode Go accounts": API key → env override with ambient scrubbed, or Cookie header); opencode.ai cookies (`auth`, `__Host-console_session`); `CODEXBAR_OPENCODEGO_WORKSPACE_ID`. The opencode CLI keeps its own login under `~/.local/share/opencode/` (`auth.json`; CodexBar reads it only to classify missing history). |
| Multi-account storage | Token accounts in config (already supported). Ben has one account, so no new storage. |
| Switch | Always a **handoff** to the opencode CLI. `switch --provider opencodego` returns `applied: true, mode: "handoff"` without touching credentials, and **always succeeds**: no floor, no approval (P5). With several OpenCode Go accounts in future, a scoped `OPENCODE_API_KEY` env from `accounts env` would be the mechanism. |
| Usage | API (`/zen/go/v1/usage`), Console meters, or local estimate. **Estimated data (`dataConfidence: "estimated"`) is never treated as real headroom** ([opencodego.md](opencodego.md)). With no floor it's ignored for gating; with a configured floor, estimated-only usage means "unknown". |
| When OpenCode Go runs out | With no floor (the default), OpenCode Go *can* reach its limit. Then: (1) the account shows `exhausted: true`, `shouldSwitch: true`; (2) `recommend` for executors returns `wait` with `waitUntil` = the earliest of every chain account's `eligibleAt` and OpenCode Go's binding `resetsAt`; for subagents it falls through its chain to Codex/Grok if they are above floor; (3) agents must treat provider limit errors (HTTP 429 / quota messages from opencode) as a normal outcome: stop at a boundary, write a handoff, call `recommend`; (4) setting `providers.opencodego.floorPercent` (e.g. `5`) makes it behave like other accounts and avoid hitting zero. `unrestricted` stays true (no approval) unless also changed. |
| Risky | Local estimates mislead; OpenCode Go's monthly window can bind before the weekly one (included in binding by default, Q4). |

---

## Agent registry

### Storage

```
~/Library/Application Support/CodexBar/agents/           0700
    registry.json                                        0600, CredentialFileWriter.writePrivate
    registry.json.lock                                   0600, flock
```

- Every writer (CLI, serve, app) holds the lock for read → mutate → atomic write. Readers don't lock; atomic rename
  guarantees a complete document.
- The file is outside the app-group container, matching the managed Codex store. The widget doesn't need it.
- Size bound: at most 64 agents (oldest stale entries are evicted first); 64 KiB document limit.
- Fails closed: a corrupt document is renamed to `registry.json.corrupt-<ts>` and a fresh one is started. Agents simply
  re-register on their next heartbeat (`unknown agent` → re-register).
- Not synced and not exported. The app's Hide Personal Info setting applies to labels in the menu.

### Data model

```swift
public enum AgentRole: String, Codable, Sendable, CaseIterable { case planner, reviewer, executor, subagent }

public enum FallbackTier: String, Codable, Sendable { case claude, codex, grok, opencodego, offChain }

public struct AgentRegistration: Codable, Sendable, Identifiable {
    public let id: String                 // "agt_" + 12 random base32 chars, issued by register
    public var name: String               // caller-supplied, ≤ 64 chars, control chars stripped
    public var role: AgentRole
    public var modelFamily: String        // caller text ≤ 32 chars, e.g. "claude-opus", "gpt", "grok"
    public var pid: Int32?
    public var cwd: String?               // display-only, hidden in menu unless enabled
    public var provider: UsageProvider?   // last reported
    public var accountId: String?         // last reported AccountRef.accountId
    public var lease: AccountLease?       // scoped home lease, if any
    public var handoffFrom: String?
    public var registeredAt: Date
    public var lastHeartbeatAt: Date
    public var lastReportSource: String   // "register" | "heartbeat" | "guard" | "recommend" | "switch"
}

public struct AccountLease: Codable, Sendable {
    public let accountId: String
    public let mode: String               // "scoped"
    public let leasedAt: Date
}

public struct AgentRegistryDocument: Codable, Sendable {
    public var schemaVersion: Int         // 1
    public var ttlSeconds: Int            // copied from config at write time, for readers without config
    public var agents: [AgentRegistration]
}
```

A registration's **tier** is derived, not stored: `AgentTierResolver(role, provider, accountId, chain)` →
`FallbackTier` plus `preferenceRank`. Stored tiers would go stale when the config changes.

### TTL

- Default `ttlSeconds: 600` (10 min); heartbeat recommended every 120 s. Long agent turns (multi-minute tool runs)
  shouldn't expire an agent. 10 min covers a typical long test run, and every `guard`/`recommend`/`switch` call with
  `--agent` also refreshes the heartbeat.
- Stale entries (`now - lastHeartbeatAt > ttl`) are hidden from `agents list` (unless `--include-stale`), excluded
  from in-use detection, and pruned on the next write after `2 × ttl`.
- If `pid` is set and the process no longer exists (`kill(pid, 0)` → `ESRCH`), the entry is stale immediately. The
  check never signals anything.

### API summary

| CLI | Serve | Result |
| --- | --- | --- |
| `codexbar agents register --name exec-1 --role executor --model-family gpt --pid $$ --json` | `POST /agents/register` | `{"agentId":"agt_K3...","ttlSeconds":600}` |
| `codexbar agents heartbeat --agent agt_K3 --provider codex --account codex-managed:... --json` | `POST /agents/heartbeat` | `{"ok":true,"tier":"codex","preferenceRank":1}` |
| `codexbar agents list --json` | `GET /agents` | `{"schemaVersion":1,"agents":[{..., "tier":"codex","preferenceRank":1,"chain":["codex","grok","opencodego"],"stale":false}]}` |

---

## Menu bar: accounts and agent tiers

### Account switching (generalized)

Today the menu has a Codex "System Account" submenu (`requestCodexSystemPromotionFromMenu` →
`CodexAccountPromotionCoordinator.promote`) and claude-swap "Switch Account…" cards (`startClaudeSwapAccountSwitch`).
Both move behind one app-side `AccountSwitchCoordinator` (`Sources/CodexBar/Accounts/`). It:

- calls the same `AccountSwitcher` adapters as the CLI;
- takes `account-switch.lock` and writes the audit log (`actor.kind: "user"`);
- shows an in-use confirmation if registered agents use the live account ("2 agents are using Codex 1. Running
  sessions keep their account. Switch anyway?");
- keeps existing guarantees: claude-swap switches never cancelled, Codex daemon restart, `isInteractionBlocked`.

### Agents section (follow-up PR)

The model seam (pure, testable) is `AgentTierSectionState` in `Sources/CodexBar/Agents/AgentTierSectionState.swift`:

```swift
struct AgentTierSectionState: Equatable {
    struct Row: Equatable, Identifiable {
        let id: String              // agentId
        let name: String
        let roleBadge: String       // "Executor", "Planner", ...
        let modelFamily: String
        let tier: FallbackTier
        let chain: [FallbackTier]   // e.g. [.codex, .grok, .opencodego]; current tier highlighted
        let accountLabel: String?   // "Codex 2" (privacy-aware)
        let remainingBinding: Double?
        let atOrBelowFloor: Bool
        let isStale: Bool
    }
    let rows: [Row]
    let summary: String             // "3 agents · 2 Codex tier · 1 OpenCode Go last-resort tier"
}
```

Built by `AgentTierSectionState.make(registry:inventory:policy:now:hidePersonalInfo:)`.

The view is SwiftUI `AgentTierSectionView`, hosted in the menu the same way existing card views are. It is driven by
an `@Observable AgentRegistryModel` owned with `@State`.

- The model watches `agents/registry.json` with a `DispatchSource` file-system object source on the directory
  (atomic rename replaces the inode), with a 15 s poll fallback. Reads happen off the main actor; state is published
  on `@MainActor`.
- Rows are grouped by role: Planner/Reviewer (Claude tier), then Executors, then Subagents.
- Each row shows: name, role badge, model family, a **tier chip** (`Codex tier` / `Grok tier` /
  `OpenCode Go · last resort` / `Claude tier`), the chain `Codex › Grok › OpenCode Go` with the current link
  emphasized, the account label, and binding remaining % with the same red/amber thresholds as
  `AccountMenuLayoutPlanner` (below 50% / 10%), plus a floor marker at 25%.
- An executor on the OpenCode Go tier uses an informational (not error) style. A subagent on OpenCode Go has no
  last-resort styling, because that's its default first link (if D1 is accepted).
- The section is hidden when there are no live agents. A Settings → Menu toggle "Show agents" defaults to on in the
  fork.
- Tests use the state seam only (`AgentTierSectionStateTests`), with no live `NSMenu`/`NSStatusBar`, per `AGENTS.md`.

Per-account status items stay as designed in
[claude-multi-account-and-status-items.md](claude-multi-account-and-status-items.md#per-account-status-item-behavior)
and are out of scope here.

---

## Configuration

New top-level key `accountPolicy` in `CodexBarConfig` (`Sources/CodexBarCore/Config/CodexBarConfig.swift`). It is
optional; absence means defaults. It's decoded leniently (unknown keys ignored, invalid values fall back to defaults
with a `config validate` warning).

```json
{
  "version": 1,
  "providers": [],
  "accountPolicy": {
    "switchFloorPercent": 25,
    "hysteresisPercent": 5,
    "maxUsageAgeSeconds": 600,
    "bindingWindows": ["session", "weekly"],
    "providers": {
      "codex":      { "floorPercent": 25 },
      "claude":     { "floorPercent": 25 },
      "grok":       { "floorPercent": 25, "bindingWindows": ["credits"] },
      "opencodego": { "unrestricted": true, "floorPercent": null, "requiresApproval": false,
                      "bindingWindows": ["session", "weekly", "monthly"] }
    },
    "roles": {
      "planner":  { "chain": [ { "provider": "claude", "accounts": "active" },
                               { "provider": "claude", "accounts": "others" } ] },
      "reviewer": { "chain": [ { "provider": "claude", "accounts": "active" },
                               { "provider": "claude", "accounts": "others" } ] },
      "executor": { "chain": [ { "provider": "codex", "accounts": "active" },
                               { "provider": "codex", "accounts": "others" },
                               { "provider": "grok", "accounts": "all" },
                               { "provider": "opencodego", "accounts": "all" } ] },
      "subagent": { "chain": [ { "provider": "opencodego", "accounts": "all" },
                               { "provider": "codex", "accounts": "active" },
                               { "provider": "codex", "accounts": "others" },
                               { "provider": "grok", "accounts": "all" } ] }
    },
    "defaultRole": "executor",
    "switching": {
      "defaultMode": "scoped",
      "dryRunByDefault": true,
      "allowGlobalWhenInUse": false
    },
    "agents": { "ttlSeconds": 600, "maxAgents": 64 },
    "audit": { "enabled": true, "logDryRuns": false, "maxBytes": 1048576, "keepFiles": 3 }
  }
}
```

Rules:

- `providers.<id>.floorPercent` overrides `switchFloorPercent`. `null` means no floor, which is allowed only with
  `unrestricted: true`. `unrestricted: false` with `floorPercent: null` is a validation error.
- Setting `providers.opencodego.floorPercent` (e.g. `10`) keeps it unrestricted (no approval) but stops `recommend`
  from driving it to zero.
- `requiresApproval: true` (any provider) makes `switch --apply` refuse unless `--approved-by TEXT` is passed. The
  value is recorded in the audit log. It defaults to false everywhere and is reserved for Ben's future use.
- Floors are 0–100. A floor of 0 is permitted but warned about ("accounts may reach zero").
- Upstream compatibility: `CodexBarConfig` must round-trip the key. It's fork-only and documented in
  [configuration.md](configuration.md) when PR1 lands.

---

## Phased implementation plan

Each PR is small and reviewable, with focused tests plus `make check`. The full suite runs in CI. No PR reads
credentials it doesn't already read today.

| PR | Scope | Risk | Key files |
| --- | --- | --- | --- |
| **PR1: Data model + policy config + registry storage** | `AccountRef`, `AccountWindowView`, `AccountUsageView`, `AgentRole`, `FallbackTier`, `AccountPolicy` (decode/defaults/validation) on `CodexBarConfig`, `AgentRegistryDocument` + `FileAgentRegistryStore` (flock + `writePrivate`, TTL pruning, corrupt-file recovery), `codexbar agents list --json` (read-only), `codexbar config validate` warnings. Pure; no credential reads; no network. | Low | `Sources/CodexBarCore/Accounts/*`, `Sources/CodexBarCore/Agents/*`, `CodexBarConfig.swift`, `Sources/CodexBarCLI/CLIAgentsCommand.swift`; tests `AccountPolicyConfigTests`, `AgentRegistryStoreTests` (temp dirs, injected clock) |
| **PR2: Per-account usage + floor/binding fields in CLI and serve** | `AccountInventoryBuilder` (managed Codex, live Codex, claude-swap, token accounts incl. OpenCode Go and Grok token accounts); binding window/floor computation (`AccountPolicyEngine.evaluate`); `codexbar accounts list\|status --json`; `GET /accounts?view=agent`, `GET /usage?view=agent`; drained task-group fan-out; background interaction context. Default `/usage` and `/accounts` are unchanged. | Low–medium (more fetches) | `Sources/CodexBarCLI/CLIAccountsCommand.swift`, `CLIServeAccounts.swift`, `CLIServeCommand.swift` router; tests with stubbed fetch outcomes and fixtures |
| **PR3: Buffer-aware `recommend` + `switch` (Codex, Claude)** | `AccountPolicyEngine.recommend` (chains, roles, hysteresis, wait/`eligibleAt`); `codexbar accounts recommend`; `GET /accounts/recommend`; `codexbar accounts switch` (dry-run default) with `CodexPromoteSwitcher` (wraps `CodexAccountPromotionTransaction`) and `ClaudeSwapSwitcher` (wraps `ClaudeSwapAccountReader.switchAccount`, exact argv); `account-switch.lock`; audit log; `accounts env` scoped Codex mode; in-use detector over registry + `LocalAgentSessionScanner`. | Medium | `Sources/CodexBarCore/Accounts/AccountPolicyEngine.swift`, `AccountSwitcher.swift`, `AccountSwitchLock.swift`, `AccountSwitchAuditLog.swift`; tests: exhaustive policy tables, fake cswap executable, temp Codex homes (no real accounts) |
| **PR4: Registry writes + serve POST** | `agents register/heartbeat/unregister`; bounded POST body support in `CLILocalHTTPServer`; CSRF headers; `POST /agents/*`; heartbeat from `recommend`/`switch`/`guard --agent`; leases. | Medium (new server surface) | `CLILocalHTTPServer.swift`, `CLIServeAuth.swift`, `CLIServeCommand.swift` |
| **PR5: Menu Agents section + generalized switch coordinator** | `AgentTierSectionState`, `AgentRegistryModel` (`@Observable`), `AgentTierSectionView`; `AccountSwitchCoordinator` wrapping existing promote/cswap actions with lock, audit, and in-use confirmation | Medium (UI) | `Sources/CodexBar/Agents/*`, `StatusItemController+Menu.swift` |
| **PR6: `guard` integration** | `--policy`, `--window binding`, `--account`, `--role --recommend`, `--agent` | Low | `CLIGuardCommand.swift`, `CLIOptions.swift` |
| **PR7: `POST /accounts/switch` + `/accounts/env`** | Bearer-always, `--allow-account-switch` serve flag, app HTTP server toggle | Medium | serve files, `SettingsStore` |
| **PR8: Grok managed homes** | Following #3742/#4738 lessons: principal-bound owner, shared projection, fail closed, scoped `GROK_HOME` only; global Grok promote deferred | Medium–high | `Sources/CodexBarCore/Providers/Grok/*` |
| **PR9: OpenCode Go policy polish + handoff** | `switch --provider opencodego` handoff result, optional floor, limit-error guidance; `agents handoff` note writer/validator | Low | `CLIAccountsCommand.swift`, `CLIAgentsCommand.swift` |
| **PR10: Post-switch verification** | `switch-reverted` detection (fingerprint watch after a global switch), menu warning | Low–medium | `Sources/CodexBar/Accounts/*` |

---

## Testing and safety rules

- **No Keychain prompts, no real accounts, no live probes.** Policy and inventory tests use fixtures.
  - Switch tests use a fake `cswap` executable (as the existing claude-swap tests do) and temp `CODEX_HOME`
    directories with synthetic `auth.json` files.
  - Registry tests use temp dirs and an injected clock.
  - Serve tests use the existing router/handler seams without binding sockets where possible.
- **Policy tables.** For each role, cover combinations of floored/unfloored/exhausted/unknown/stale accounts,
  hysteresis, ties, missing resets, estimated OpenCode Go data, and an OpenCode Go floor configured.
- **Concurrency.** Two processes racing `register` (lock contention), a switch while the registry is locked, and a
  corrupt registry.
- **Model names in fixtures**: released or clearly fictitious names only (`gpt`, `claude-opus`, `grok`, `opencode`).
- **Wording guard.** A unit test asserts the OpenCode Go policy JSON and labels describe it as `unrestricted` and
  never use pricing words that suggest it costs nothing (paid subscription).
- **App-group / SettingsStore tests** follow the `AGENTS.md` isolation rules. The registry isn't in the app group,
  so ordinary tests inject the registry directory.

---

## Open questions for Ben

| # | Question | Proposed default |
| --- | --- | --- |
| **D1** | Subagent default: should OpenCode Go rank **first** for `role=subagent` (saving Codex/Grok for main agents), or should subagents use the executor chain with OpenCode Go merely `allowedNow`? | **OpenCode Go first** |
| Q1 | Should `recommend` ever *auto-apply* a switch (agent calls one endpoint, CodexBar switches), or always return advice that the agent/orchestrator acts on? | Advice only; apply needs an explicit `switch --apply` |
| Q2 | Planner/reviewer fallthrough: when both Claude accounts are at or below the floor, should planners fall back to Codex (or another model), or `wait`? | `wait` (keep Claude/Opus planning quality) |
| Q3 | Should hitting the floor on the **weekly** window be treated differently from the session window (e.g. a lower weekly floor), given weekly resets are days away? | Same 25% for both |
| Q4 | Include OpenCode Go's **monthly** window in its binding window? | Yes |
| Q5 | Claude scoped mode: is it worth verifying whether `CLAUDE_CONFIG_DIR` gives Claude Code an independent credential (Keychain item / `.credentials.json`) so planners can be scoped per process instead of using global `cswap` switches? | Investigate in a spike; until then global only, refused while planners are in use |
| Q6 | With Grok going to one account, skip global Grok switching entirely and only add managed homes if a second account returns? | Yes, skip; read-only usage for the single account is enough |
| Q7 | Default switch mode for Codex agents: `scoped` (per-process `CODEX_HOME`, no global effect, but `codex resume` across accounts breaks) or `global` (promote; resume works, but affects every unscoped process)? | `scoped` |
| Q8 | Agent TTL 600 s and heartbeat 120 s: right for your longest tool runs? | Yes |
| Q9 | Should the serve `POST /agents/register` on loopback require the bearer token too (stricter), or only the `X-CodexBar-Agent` header? | Header only on loopback; token for switch |
| Q10 | Should `requiresApproval` ever be enabled for any provider (e.g. Claude, to protect planner capacity), and who approves: a menu confirmation or a CLI flag? | Off everywhere |
| Q11 | Upstreaming: propose the provider-neutral account projection and agent view upstream (as an issue with this ADR, per steipete's request on #4738), or keep it fork-only? | Open an upstream issue for the projection only; keep policy/registry fork-only |
