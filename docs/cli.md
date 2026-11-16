---
summary: "CodexBar CLI for fetching usage from the command line."
read_when:
  - "You want to call CodexBar data from scripts or a terminal."
  - "Adding or modifying Commander-based CLI commands."
  - "Aligning menubar and CLI output/behavior."
---

# CodexBar CLI

A lightweight Commander-based CLI that mirrors the menu bar app’s provider fetchers and config file.
Use it when you need usage numbers in scripts, CI, or dashboards without UI.

Startup builds option metadata only for the selected command family. `--version` exits before command metadata and
provider descriptors are built; provider discovery and fetching retain their existing behavior for other commands.

## Install
- In the app: **Settings → Advanced → Install CLI** creates links in existing, writable `/usr/local/bin` and `/opt/homebrew/bin` directories. It preserves existing entries and reports each destination, including protected directories it cannot write. **Agent Bar Help** below the result opens this guide.
- From the repo, after installing `Agent Bar.app` in `/Applications`: `./bin/install-codexbar-cli.sh`. This separate installer requests macOS administrator approval and replaces both target entries.
- Manual, for a missing link in an existing directory: `ln -s "/Applications/Agent Bar.app/Contents/Helpers/agentbar" /usr/local/bin/agentbar`. Use `sudo` in Terminal if that directory requires administrator access; preserve any unrelated existing entry.

One successfully installed link on your shell's `PATH` is enough to use `agentbar`. The in-app installer
uses your current account's write permissions and reports protected destinations alongside working links.

The bundled macOS CLI identifies its running executable and containing app through the operating system, even
when launched through these symlinks. Mutable external aliases are not added to new credential-cache trust lists.
Existing signature validation, disabled-access settings, and no-prompt rules still apply; standalone development
binaries do not gain access to the app's persistent cache.

The repo installer requires an executable `/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI`; a missing
helper is an error. It starts the system POSIX shell with `-p` to ignore inherited functions and startup hooks
before helper validation or failure handling. This shell mode does not elevate privileges; macOS administrator
approval is still required. The installer uses absolute system tools, clears the inherited environment before
requesting approval, and stops on installation failure. The in-app installer is separate and uses Foundation symlinks.

### Release tarball install (macOS/Linux)
- Homebrew formula (Linux today): `brew install steipete/tap/codexbar`.
- Download release tarballs from GitHub Releases:
  - macOS: `CodexBarCLI-v<tag>-macos-arm64.tar.gz`, `CodexBarCLI-v<tag>-macos-x86_64.tar.gz`
  - Linux (glibc): `CodexBarCLI-v<tag>-linux-aarch64.tar.gz`, `CodexBarCLI-v<tag>-linux-x86_64.tar.gz`
  - Linux (static musl): `CodexBarCLI-v<tag>-linux-musl-aarch64.tar.gz`, `CodexBarCLI-v<tag>-linux-musl-x86_64.tar.gz`
- Extract and run `./codexbar` (symlink) or `./CodexBarCLI`.

```
tar -xzf CodexBarCLI-v0.17.0-macos-x86_64.tar.gz
./codexbar --version
./codexbar usage --format json --pretty
```

## Build
- `./Scripts/package_app.sh` (or `./Scripts/compile_and_run.sh`) bundles `CodexBarCLI` into `CodexBar.app/Contents/Helpers/CodexBarCLI`.
- Standalone: `swift build -c release --product CodexBarCLI` (binary at `./.build/release/CodexBarCLI`).
- Dependencies: Swift 6.2+, Commander package (`https://github.com/steipete/Commander`).

## Configuration
Agent Bar reads the resolved config file for provider settings, secrets, ordering and account policy.
The default is `~/.config/agentbar/config.json`; an absolute `XDG_CONFIG_HOME` selects
`$XDG_CONFIG_HOME/agentbar/config.json`, and `AGENTBAR_CONFIG` selects an explicit file.
Saves preserve `machine`, `accounts`, `accountPolicy` and other unknown top-level keys.
See [Configuration](configuration.md) for the schema and [Providers](providers.md) for every registered provider's
sources and setup guide. The [provider ID list](provider-ids.md) is generated from the registry;
`agentbar config providers` lists providers and their configured enablement without fetching usage.
Start account mappings and policy from [the Agent Bar example](agentbar-config.example.json).

With `--json`, built-in entries also include `authentication` metadata from their registered descriptors:
`sourceModes`, `supportsConfigAPIKey`, `supportsConfigCookieHeader`, and `environmentVariables` (the names of
config-projected variables, never their values). Optional `loginCommand` and `tokenAccounts` (`title`, `setupHint`)
describe existing setup routes; Copilot advertises `agentbar config login --provider copilot`.
These are supported inputs, not a complete required-setup checklist or a credential-health check. Source modes
describe fetching, not authentication methods, and cookie support can be optional enrichment. Environment aliases
not declared by the descriptor are not enumerated. User-plugin entries currently omit this metadata. Listing it
does not read credentials, launch login flows, import cookies, or contact providers; `enabled` keeps its existing meaning.

`setup` separately describes provider-owned setup routes. Copilot declares device login and token routes,
OpenAI API distinguishes Admin access from legacy balance access, and Azure OpenAI requires a key, endpoint,
and deployment. ElevenLabs declares an API-key route with `user_read` permission, including both environment
names and the selected saved-account alternative. Its stdin command saves a standalone key; a selected saved
account takes priority. DeepInfra also declares its existing API-key route with standalone config,
selected saved accounts, and both environment names. Other providers and user plugins report `status: "unknown"`,
which means guidance has not been declared, not that credentials are unnecessary or unsupported.
Existing `authentication` fields stay unchanged.

Routes are alternatives; all `requiredInputs` in one route are required together. Each input lists alternative
config fields and environment variable names, never values or precedence. Config paths are relative to a provider
entry; `tokenAccounts.accounts[].token` denotes a selected token account. `platforms` describes where the route
works and is not filtered by the machine printing the inventory. Optional `command` describes an existing action;
listing a route never executes it. An interactive route can obtain its credential during that action.

`optionalCapabilities` describes enrichment, not requirements for primary usage. Copilot budgets require an explicit
opt-in in the macOS app, a matching public GitHub browser account, and cookies; quota usage needs no cookies.
OpenAI organization usage needs an Admin API key, whereas ordinary keys provide only best-effort legacy balance;
configured project scoping suppresses that fallback. Azure refresh performs a potentially billable deployment
validation, not a usage-history query. Hints describe these constraints; they are not readiness checks.

For example, an undeclared provider returns:

```json
{"status":"unknown","routes":[],"optionalCapabilities":[]}
```

For Claude Platform setup or renewal, pipe a Console Cookie header containing `sessionKey` privately into
`agentbar config login --provider claudeplatform --stdin --json` (`claude-platform` also works). It validates the
candidate before replacing a saved cookie. See [validated session import](cli-configuration.md#claude-platform-session-import).

Arguments are parsed strictly: unknown options, missing option values, and extra positional arguments
fail before the command runs. For example, `codex-accounts promote` accepts one account identifier;
a second identifier is an error. For an option value beginning with a dash, use the equals form
(for example, `--output=-snapshot.json`).

## Command
- `codexbar` defaults to the `usage` command.
  - Multi-provider usage fetches run up to three providers concurrently. Text, JSON, and diagnostics retain selection order; a failed provider does not prevent the others from finishing. Refreshed credentials share a command-scoped writer, while externally changed credentials remain protected.
  - `--format text|json|toon` (default: text).
  - Text output and full terminal cards include history already supplied by the selected provider, such as OpenRouter Activity spend or Grok local token totals. They preserve the source period, currency, known zero values, and reported/estimated cost labels. This live history remains separate from the ordinary usage JSON schema and the `cost` command.
  - Codex usage JSON can supplement a fresh measurement with an ownership-compatible cached `openaiDashboard`.
    Cached dashboards are attached only when their `updatedAt` is no more than one hour old at attachment time,
    with a 60-second allowance for future timestamps due to clock skew. Older caches and caches more than 60 seconds
    in the future are omitted without deleting the shared cache. Live web dashboard results are unaffected.
  - Usage JSON includes optional `resetCredits` with `available` and `nextExpiresAt`, derived from the shared unexpired, available reset-credit inventory. This compact summary contains no credit identifiers; an absent inventory omits the summary.
  - Usage JSON includes optional `rateWindowLabels` for present windows from built-in providers. Consumers can use these display labels when a window omits its cadence; missing windows and unknown provider IDs do not gain invented labels.
  - JSON uses the generic `usage.details` array for provider-specific information. Each section contains an optional
    `title`, `rows` (`label`, `value`, and optional `secondaryValue`), and an optional `bars` or `line` chart. The same
    shape is returned by `GET /usage` from `agentbar serve`, subject to the identity redaction described below.
  - Legacy provider-specific keys such as `openRouterUsage`, `clawRouterUsage`, and `sub2APIUsage` are not compatibility
    aliases; clients must read `usage.details`. Unknown legacy keys in cached or iCloud-synced snapshots are ignored
    when decoding.
  - `--format toon` emits the same payload as `--format json` (and implies `--json`'s credits/no-color behavior),
    rendered as [TOON](https://github.com/toon-format/spec) instead: uniform arrays of scalar-only objects (for
    example `usage.details[].rows`) collapse into a compact `rows[N]{label,value}:` table, everything else falls
    back to an indented list form. This is a presentation-only mapping of the existing JSON schema — no new fields,
    no denormalization — intended for agents that want a token-cheaper alternative to parsing JSON. `usage --format
    toon` is the only command that supports it; every other command still advertises and accepts only
    `--format text|json`, and treats `toon` like any other unrecognized value.
  - Claude observes the current Claude Code login. Run `claude`, then `/login` in your own terminal;
    the running app discovers identity every 30 seconds. Neither app nor CLI launches Claude or refreshes its tokens.
  - The CLI reads identity from the live account config, including over SSH. It reuses a fresh, email/account-matched
    measurement from `claude-native-usage.json` before accessing credentials or HTTP, keeping its original age.
    Otherwise, an unexpired access token permits read-only usage/profile GET requests under a shared persisted
    ten-minute cadence and 60-second minimum. Expiry/401 waits for Claude Code; unreadable credentials produce
    neutral usage unavailability. Shared Retry-After deadlines also gate profile attestation, and Keychain denial
    or timeout suppresses background reads for six hours unless the user explicitly refreshes.
  - Claude automatic, OAuth and CLI source selections all use native observation. An explicitly requested Admin API
    source remains a separate administrative capability and never supplies native account-row identity.
- `codexbar cost` prints token cost usage for Claude, Codex, Cursor, Antigravity, Muse Code, and Pi.
  - Claude and Codex are scanned from local session logs without web/CLI access.
  - [Pi](pi.md) reads supported Pi/OMP local assistant history. Selecting Pi alongside Claude/Codex keeps those providers native-only so combined totals count each source once.
  - Muse Code reads bounded local session logs and reports recorded token history without credentials, provider requests, or invented dollar costs. Partial and unavailable history remain distinct from measured zero (see [Muse Code](muse.md)).
  - Antigravity reads supported local token history without provider CLI or credential access. Known models receive API-price estimates from the pricing catalog, which may be refreshed from public models.dev data over the network; unknown models remain unpriced. These estimates are not Antigravity charges or credit deductions. Unsupported timestamps leave history unavailable. An incomplete scan still reports the rows it decoded, with every total marked a lower bound (see `docs/antigravity.md`). `serve /cost` and dashboard cost collection use these sources for enabled providers.
    Text output labels priced results as local estimates and token-only results as token history, and distinguishes unavailable or lower-bound history from a complete period with no recorded usage.
  - Cursor is fetched from the cookie-authenticated cursor.com dashboard API (macOS only; see `docs/cursor.md`) and honors the configured cookie source: a non-empty Manual header is required and forwarded, while Off fails explicitly instead of silently omitting Cursor.
  - `--format text|json` (default: text). `--json` includes the same cost concepts as Settings → Usage & Spend (token mix, `provenance`, coverage), but it is not the dashboard Export JSON schema. CLI places mix fields under each provider's `totals` and emits `provenance`/`coverage` on that provider object; Export JSON nests `tokenMix`, `provenance`, and `coverage` under `groups[]`.
  - OpenCodex appears as a separate `opencodex` payload only when **Include OpenCodex usage logs** is on in Settings. That payload does not invent `projects` (OpenCodex logs have no workspace path).
    It refreshes cached models.dev prices before estimating recorded provider/model usage. OpenRouter model namespaces
    remain scoped to OpenRouter, and missing usage or price fields remain unknown rather than zero. See [model pricing](model-pricing.md).
  - `--refresh` ignores cached scans.
  - `--breakdown` adds Claude-only daily and top-model details to text output. Both sections use the same last seven calendar days (or the shorter requested interval); when that interval has no rows, both explicitly label the latest recorded days. Incomplete attribution is marked partial. Ordinary text, other providers, and JSON output are unchanged.
  - `--group-by project` labels incomplete local history with the same notice as the default text report, including when no project rows are available.
  - `--group-by project|session` applies to Codex, Claude, and [Pi](pi.md) local history. Other providers are skipped in text output with a notice; JSON keeps every requested provider. Codex and Claude session grouping shows native conversations only and warns when Pi/OMP usage is omitted; selecting Pi includes those sessions separately.
  - `--provider-native-only` is experimental and excludes pi and OMP session mirrors from Claude and Codex history.
  - `--provider codex --remote <ssh-host>` produces one manual report with separate local and remote summaries. Histories are never added together, since sessions can overlap across machines. SSH uses the host's existing trusted configuration and noninteractive authentication, without agent or port forwarding. It requires an already trusted host key and a remote CLI supporting `--summary-only`.
    Each successful text report shows `Snapshot updated:` using that source summary's `updatedAt` as an absolute ISO 8601 timestamp in UTC (`Z`). This is the source snapshot time, not the last usage event, command execution time, or SSH receipt time. Day boundaries retain each host's own timezone.
  - `--provider codex --format json --summary-only` emits a one-element, versioned summary array with no account identity, project paths, model rows, or session content. Schema version 1 retains `updatedAt`, `bucketTimeZone`, `historyDays`, `currencyCode`, `historyCoverageIsEstablished`, and separate `today`/`history` totals with optional `totalTokens`/`costUSD`, incomplete-request counts, coverage categories, and provenance. Missing totals remain unavailable.
  - Host reports always scan native Codex history only. `--days` and `--refresh` apply on both hosts; each host retains its own calendar and pricing. Both modes reject `--group-by` and `--breakdown`; `--remote` and `--summary-only` cannot be combined. Ordinary `cost` output remains compatible.
  - Remote capture is bounded to 16 KiB per stream during execution, with a 60-second client process timeout. Unsupported versions, invalid totals, overflow, and unexpected output fail closed. Remote failure retains a successful local row and exits nonzero; JSON remains one document. Ctrl-C and termination signals cancel collection and await local SSH subprocess cleanup. The remote scanner follows its SSH server's disconnect behavior and may finish after the client exits.
- `codexbar cost --provider codex --identified-only --format json --days 30` exports an experimental,
  versioned native request ledger. Local-only output contains per-request rows, without `costUSD` or
  `unpricedRequestCount`. Repeat `--remote` to return source reports and a combined
  **identified-request subtotal** from this machine and every requested SSH host, for example:
  `agentbar cost --provider codex --identified-only --format json --remote build-a --remote build-b`.
  Every host needs a CLI supporting schema 2. `--identified-end <Unix milliseconds>` pins the inclusive end;
  the start is UTC midnight
  `days - 1` days earlier. Saved periods and time zones do not change this window.
  - Only owned native `token_usage_record` events with session/thread and response IDs contribute.
    Legacy token-count events and unidentified usage are excluded; this subtotal is not complete account usage.
  - Identical copies count once. Timestamp or token contradictions permanently exclude an identity,
    including after a later matching copy. Identities are length-framed SHA-256 hashes; exported rows contain
    timestamps, token categories, exact billing model identifier, pricing mode (`standard` / `priority` / null),
    and an `includedInPlan` Boolean, without conversation text, account identifiers, paths or raw session IDs.
    Model, mode or inclusion disagreements retain tokens but permanently clear pricing evidence, even after
    later clean copies or re-export. Copying rollout history without equivalent trace evidence can retain
    tokens while combined dollars remain unknown. Schema 1 sources are unavailable until their CLI is
    updated to schema 2; successful local sources survive with a nonzero exit status.
  - Combined `costUSD` is an API-equivalent estimate, calculated after deduplication using one collector
    catalog/custom-rate snapshot and each request's timestamp and token threshold. Source-computed dollars
    are never added. Unknown prices produce explicit `costUSD: null` and an `unpricedRequestCount`;
    an empty accepted set is $0. Price incompleteness alone does not set the coverage flag `partial`.
    Qualified Auto-review usage is included at $0 unless the collector supplies custom rates. Unknown native
    tiers, missing tier records and unsupported Priority rates stay unpriced; retained traces only add Priority.
    The last recorded tier is an estimate and can lag unmaterialized live `/fast` changes.
    Collection uses the existing one-shot SSH safeguards, with no persistent ledger. Exports are limited to
    50,000 records and conflict IDs and 32 MiB; exceeding a limit rejects the source rather than truncating usage.
    Sources are collected locally first, then sequentially in argument order, including repeated aliases.
    Each report has a `host`, a `source` origin (`local` or `ssh`), and either a ledger or a sanitized error.
    Successful reports have `collectedAt`, the collector's ISO 8601 scan/fetch completion time; failed
    reports omit it. It is not the source snapshot time or the time of its last request. An SSH alias
    named `local` still has `source: "ssh"`.
    An unavailable, invalid or overflowing source retains successful source data, marks the result partial,
    and exits nonzero. Collection continues with later hosts. When every source fails, `subtotal` is omitted.
    Available sources with exclusions or conflicts can be partial without a failure exit.
    Without `--remote`, successful output remains a bare ledger. Ordinary summaries accept only one host.
    Readable empty history is available; damaged or disappearing files mark the available data partial.
    Files are read and validated even for a short window; reducing `--days` does not skip older files.
  - Requires explicit `--provider codex` and JSON. Do not combine with `--summary-only`,
    `--period`, `--group-by` or `--breakdown`; the existing separate-host summary command is unchanged.
- `codexbar cards` prints a one-shot usage snapshot as a responsive terminal card grid.
  - Reuses the same provider, source, account, credits, and status flags as `codexbar usage`.
  - Account lines and plan badges are included in the card grid by default.
  - `--brief` renders a compact table (Provider / Usage / Reset) instead of the card grid.
  - Antigravity quota-summary text and full cards show each visible quota bucket, including weekly limits. Unknown usage is shown as unavailable without a percentage or bar; brief cards retain an unavailable first quota and its reset context. Idle-family filtering is display-only, and raw usage JSON retains every window. Legacy model-quota responses keep their family labels.
  - Stdout is always rendered text; `--json-output` only affects stderr logs (no JSON card payload).
  - Failed providers are summarized in a footer (not rendered as error cards).
  - Claude cards, dashboard and server output use the same native account inventory. Every configured row stays
    visible; non-live rows offer terminal login guidance and never activate credentials. Native cards show login
    state independently from retained measurement age and shared retry deadlines.
  - Honors `$COLUMNS` for layout; falls back to 80 columns. Use `--no-color` for plain output.
  - Kitty, Ghostty, WezTerm, and other truecolor terminals auto-enable enhanced gradients/outlines.
  - Force enhanced mode elsewhere with `CODEXBAR_CARDS_ENHANCED=1`.
  - Exit code is non-zero when any provider fetch fails.
- `codexbar dashboard` prints one dashboard-v1 JSON snapshot and exits.
  - Honors enabled providers in stable order, carries configured display sort keys, and defaults to full account identity; `--identity redacted` hides email local parts.
  - Provider failures remain row-level errors alongside healthy rows; a valid partial snapshot exits `0`.
  - Claude's unavailable per-model breakdown adds `providers[].warnings: ["model-breakdown-unavailable"]` while retaining session and all-model weekly quotas. This optional schema-v1 field carries fixed codes only, never provider notice text, in every identity mode. It is omitted after recovery and from shell rows; an account with no model-specific limit does not receive the warning.
  - Stdout contains only the snapshot document. Diagnostics and optional `--json-output` logs go to stderr.
  - `--pretty` formats the document. `--timeout <seconds>` accepts `0...86400`, defaults to `30`, and uses `0` to disable the command deadline.
  - `--output <path>` atomically writes the snapshot to a file (`0644`) instead of stdout — staged in the destination directory, fsync'd, then renamed over the target so readers never observe a partial document. The parent directory must already exist (it is not created), and stdout stays silent on success.
  - Starts no HTTP server and requires no dashboard bearer token. See `docs/dashboard-api.md` for the shared payload contract.
- `agentbar serve` starts a foreground HTTP server for the Agent Bar `/api/v1` API, legacy usage/cost/account routes, and dashboard snapshots. The static dashboard assets are opt-in.
  - Every data route, including `/health`, requires `Authorization: Bearer <token>` on both loopback and Tailscale binds. Reads require `read`; agent registration, heartbeat and unregister require `agents:write`; account switching requires `accounts:switch` for both dry run and apply. Tokens are never accepted in query strings. Startup is refused when no token is configured.
  - Run `agentbar tokens create --name fleet` to create a read-only token; `serve` automatically loads the private token store. See [API tokens](#api-tokens) for scopes, expiry and revocation. Store changes take effect on the next request without restarting.
  - You can also supply a raw token through `AGENTBAR_SERVE_TOKEN` or `--token-file PATH`. Raw tokens must contain at least 32 characters after trimming and grant only `read`; use a cryptographically random token. These startup sources may be combined with the token store.
  - A token file must be a regular file owned by the current user, at most 64 KiB, with no group or other permissions (`0600` or `0400`); symlinked paths and hardlinks are rejected. Its first non-empty trimmed line can contain a raw token. Alternatively, use a schema-version-1 JSON document of named SHA-256 digest records, scopes, creation dates, and optional expiry dates. Duplicate names/digests in startup sources or unknown scopes fail startup; store records duplicating a startup record are dropped with a warning. See [token files](dashboard-api.md#configuring-the-token) for the format and reload rules.
  - `--dashboard-token` is rejected because it exposes the token in process arguments. `CODEXBAR_DASHBOARD_TOKEN` is ignored; use `AGENTBAR_SERVE_TOKEN`.
  - `--host tailscale` is the default. It requires exactly one local IPv4 address in `100.64.0.0/10` on a `utun*` interface (macOS) or `tailscale*` interface (Linux). An explicit address in that range must belong to such an interface too. Auto-detection fails if none or multiple are found; use `--host <ip>` to select one. For local-only access, explicitly pass `--host 127.0.0.1`, another `127.0.0.0/8` address, or `localhost` (normalized to `127.0.0.1`). Wildcard, LAN, other public, and IPv6 binds are refused.
  - Port selection at startup is `--port <port>` > config `serve.port` > `8765`; valid ports are integers from 1 through 65535. Invalid config ports or an unreadable config fall back to `8765` with a warning when no flag overrides them. The listening message names the source. The app-managed helper always passes `--port`, so its setting wins. Config `serve.bind` and `serve.webUI` are reserved and ignored; use `--host` and `--web-ui`.
  - `--allowed-host NAME` is repeatable and adds a MagicDNS hostname to the HTTP Host allowlist for a Tailscale bind only. Names accept ASCII letters, digits, hyphens, and dots, without a scheme, port, or path. Loopback Host names are accepted; a Tailscale bind also accepts its bound IP and explicitly allowed names. Other Host headers receive `403`.
  - `--allow-plain-http` is a deprecated no-op with a notice; it cannot bypass the bind policy. The listener speaks HTTP, with Tailscale providing link encryption for remote access. No built-in CORS, TLS, or daemon mode.
  - `--web-ui` is opt-in. Like every route, the static HTML at `/` and provider icons at `/icons/*` require a bearer token with `read` scope; anonymous requests receive `401`. With `--web-ui` off, authorized requests receive `404`. A plain browser tab cannot open the dashboard. Browser access from the app’s Preferences, using a session mechanism and never a token in the URL, is planned for a later release.
  - Every response, including errors and icons, carries `Cache-Control: no-store`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, `Cross-Origin-Resource-Policy: same-origin`, and a restrictive Content Security Policy. HTML adds `Cross-Origin-Opener-Policy: same-origin`; its policy permits only its exact hashed script/style and same-origin connections, without `unsafe-inline`.
  - Authenticated requests, including `403 insufficient-scope` refusals, share a bucket per token record name and the route’s required scope: reads and agent writes allow burst 20, refilling at 10 requests/second; switch-scoped requests allow burst 1, refilling at 1/second, including dry runs. Failed authentication has a separate bucket per remote IP: burst 10, refilling one attempt every six seconds. Exhaustion returns `429` with `Retry-After` seconds and `{"schemaVersion":1,"error":"rate-limited"}`. Missing, invalid, or expired tokens return `401` with `WWW-Authenticate`; a valid token missing the route's scope returns `403` while its rate budget remains, with `error: "insufficient-scope"` and `requiredScope`.
  - POST requires one decimal `Content-Length` (`411` if absent); implemented write handlers require `Content-Type: application/json` with optional `charset=utf-8` (`415` otherwise). The transport rejects lengths over 64 KiB with `413` before reading the body. Register/heartbeat accept up to 64 KiB; unregister/switch accept up to 16 KiB. Transfer encoding, duplicate/invalid lengths, and GET bodies return `400`; valid `Expect: 100-continue` receives one interim response. JSON must be a UTF-8 object with no BOM, unknown keys, invalid types, or nesting beyond six levels; strings are bounded to 48 KiB plus field-specific limits. Duplicate JSON keys are not separately detected. Implemented POST handlers require a supplied `Origin` to match `http://<Host>` or return `403 origin-forbidden`; there are no CORS grants. Deferred lease claims return 501 before handler-level body validation; transport framing still applies.
  - `--all-accounts` expands visible Codex profiles and configured token accounts in dashboard snapshots, with neutral numbered labels, no identity and generic errors by default. Explicit `--identity full` includes identifying details; `--identity redacted` exposes only masked emails/plan labels, not account aliases or raw errors. It is a startup opt-in, not a query parameter; it does not change account enumeration in `/usage` or `/cost`.
  - `GET /accounts` and `GET /accounts/<id>` discover saved provider token accounts and managed Codex accounts without fetching usage or exporting credentials. IDs are stable opaque lookup keys; `active` means the configured selection. Discovery includes saved accounts for disabled providers, excludes system/profile-home discovery, follows the identity setting, and requires `read` authentication. See [account discovery](dashboard-api.md#account-discovery).
  - Web usage bars follow the app's **Usage bars fill** setting, read per request on macOS. Dashboard snapshots from both `serve` and `agentbar dashboard` expose it as `host.usageBarsShowUsed`. An absent setting defaults to remaining percentages, including on Linux; quota values are unchanged.
  - Ordinary snapshots, `/accounts`, `/usage`, and `/cost` follow the app's **Hide personal information** setting when `--identity` is absent. Pass `--identity redacted` or `--identity full` to pin the mode. Redacted usage masks email local parts as `redacted@domain`, removes account labels, organizations and dashboard emails, and scrubs email-shaped text in diagnostics/errors. Redacted cost omits project/source paths and scrubs email-shaped text in their names; other project names remain visible. This is identity redaction, not a general secret scrubber. Cache keys include identity mode so a privacy change cannot replay a full-identity response.
  - `/usage`, `/cost`, and `/dashboard/v1/snapshot` restrict `?provider=` to enabled providers. `all` and `both` expand only within that set; a selection with no enabled providers returns `403` with `error: "provider not enabled"`. Account discovery retains the saved-account inventory described above.
  - `--refresh-interval <seconds>` defaults to `60`. It controls the legacy response cache and the shared usage-observation cache for v1 reads and agent writes; applied switches fetch live, uncached usage. Config is reloaded per request and cache keys include the loaded config. Poll no faster than this interval.
  - `--request-timeout <seconds>` defaults to `30` and bounds reads before returning `504 Gateway Timeout`; use `0` to keep waiting indefinitely. Shared fetches continue after the deadline and can serve a retry. V1 writes run to completion so a deadline cannot interrupt an account or lease transaction.
  - Legacy transient refresh failures fall back to the last good response for up to ten refresh intervals (minimum five minutes); disabled when `--refresh-interval 0`. V1 usage failures are not cached.
  - After a cached legacy `/usage` or `/cost` response expires, `serve` returns the last-good response immediately while rebuilding it in the background. Dashboard snapshots wait for a rebuild after their normal refresh interval, including when returning to a previously cached used/remaining mode; request deadlines and last-good fallback on failure still apply. `--refresh-interval 0` keeps every request blocking.
  - Add `refresh=1` to `/usage` or a full `/dashboard/v1/snapshot` request to wait for a new usage measurement inside the cache interval. Concurrent requests join an active measurement, and forced usage measurements wait at least five seconds between starts for each provider, including across those two endpoints. Normal authentication, deadlines, and last-good fallback still apply; shell-only dashboard requests remain metadata-only.
  - On glibc Linux, `serve` periodically returns freed heap pages to the operating system (30-second maintenance interval). Allocator arena settings remain controlled by the environment. macOS and musl keep their normal allocator behavior. Exited Codex and Grok RPC children release their output pipes after each refresh; child-tree cleanup also reads empty procfs child lists without retaining Foundation read buffers.
  - Under `/api/v1`, read endpoints are `GET /accounts`, `/usage`, `/chain`, `/recommend`, `/agents`, `/leases`, and `/version`; write endpoints are `POST /agents/register`, `/agents/heartbeat`, `/agents/unregister`, and `/accounts/switch`. HTTP handlers call the same AgentBarKit services as the CLI. See the [OpenAPI contract](openapi/agentbar-v1.yaml) for query parameters and schemas.
  - `POST /api/v1/accounts/switch` always requires `accounts:switch`, checked before body validation or side effects. An absent or false `apply` always means dry run, regardless of the CLI policy default. Read-only clients plan with `GET /api/v1/recommend`; FLEET's read token cannot register or switch, even for a dry run.
  - `GET /api/v1/peers`, `/api/v1/events`, `/api/v1/peer/state`, and `POST /api/v1/leases` are deferred and return `501 not-implemented` after authentication and their scope check. Peer state requires `peer`, which token creation does not issue; lease claim requires `accounts:switch`. On agents/leases reads, a nonempty `since` cursor returns `410 cursor-expired`: refetch without it. Unknown, duplicate, or empty query parameters (including `since=`) return `400`.
  - V1 GET successes include an ETag of the redacted body; matching `If-None-Match` returns `304` with an empty body and the ETag. `Cache-Control: no-store` remains; clients may retain ETags themselves. Usage includes `generatedAt`, so its ETag often changes even when quotas do not.
  - Every v1 and health body uses the shared identity redactor, also used by account/agent/lease CLI JSON. It scrubs emails, home paths and token-shaped text, keeps canonical Agent Bar account IDs and validated avatars, and replaces other account identifiers with `redacted`. Only an applied switch response to an `accounts:switch` principal preserves `env.CODEX_HOME`/`env.GROK_HOME`; CLI `--format sh` also preserves the requesting shell's environment. Unmapped accounts appear as in the CLI with `accountKey: null`.
  - Legacy endpoints remain `GET /accounts`, `/accounts/<id>`, `/usage`, `/cost`, and `/dashboard/v1/snapshot` with their existing identity modes and query parameters. `/` and `/icons/*` require `--web-ui` and a `read` bearer token. See [dashboard API](dashboard-api.md) for payloads and [API errors](dashboard-api.md#v1-request-and-error-contract) for status handling.
  - `GET /health` returns `{"schemaVersion":1,"ok":true,"status":"ok","version":…}`; `version` is a string or `null`. The legacy `status` key is retained. `GET /api/v1/version` adds the configured `machine` and `apiVersion` (`1.0.0-draft.5`). Both require `read`.
  - Codex usage responses include every visible Codex account, matching the menu bar switcher. Read scope limits HTTP operations; fetching usage can still invoke provider tools, refresh credentials, and update local caches.
- `codexbar cache clear` clears local CodexBar caches.
  - `--cookies` removes cached browser-cookie headers from the CodexBar Keychain cache.
  - `--cookies --provider <id>` removes browser-cookie cache entries for that provider, including managed Codex account scopes.
  - `--cost` removes local cost-usage scan caches.
  - `--all` clears both cookies and cost caches. `--provider` is cookie-only and cannot be combined with `--cost` or `--all`.
- `codexbar cookie refresh` ignores the provider's current cookie caches while importing a replacement through its web strategy. A failed or interrupted import leaves existing cookies intact.
  - Choose exactly one of `--provider <id>` or `--all`; provider support comes from shared browser-cookie metadata rather than a fixed CLI list.
  - Prompt-capable Chromium imports require `--allow-keychain-prompt`. Without it, the command fails before cache mutation with an interactive-retry hint.
  - Selected-profile providers use only their configured browser for that check. Safari needs no Chromium Keychain acknowledgment; a validated nonpersistent refresh succeeds without storing cookies.
  - A six-hour Keychain-denial cooldown also applies to menu and settings Refresh actions; only that explicit acknowledgment flag bypasses it. The command shares one interactive browser read across its selected providers. Output never includes cookie values.
  - Classified provider failures distinguish rejected sessions, permissions, rate limits, outages, network errors, and unreadable responses. Missing credentials retain the browser sign-in hint; disabled or denied Keychain access takes precedence. Hints never echo raw provider error messages.
  - Providers configured for Manual or Off cookie sources are skipped.
- `agentbar guard --provider <id> [--account <key>]` gates automation on remaining quota.
  - `--account <key>` selects exactly that configured Agent Bar account. It checks the policy binding window
    and enforces the policy floor, exhaustion, hysteresis latch and manual account restrictions
    (exhausted, disabled or expired) in addition to `--min-remaining`. Credential failures return unknown
    usage under the same unavailable/fail-open contract.
    Named-account checks use the binding window even if `--window` is supplied.
  - A provider with multiple configured accounts requires `--account`; omission exits 64 and lists the keys.
    Unknown keys and keys belonging to another provider also exit 64. Unqualified single-account providers
    retain the existing provider/window behavior.
  - `--min-remaining <percent>` sets the inclusive threshold (default: `10`; valid range: `0...100`).
  - `--window session|weekly` selects the primary/session window or secondary/weekly window (default: `session`).
  - `--timeout <seconds>` bounds the complete fetch (range: `0...86400`; default: `60`; `0` disables this guard-level deadline while provider-specific timeouts still apply).
  - `--json` emits the provider, window, remaining quota, threshold, decision, unavailable reason, and exit code; named checks also include `accountKey` and use `window: "binding"`. Add `--pretty` for formatted JSON.
  - Stable guard exit codes: `0` means safe, `1` means below threshold or blocked by account policy, `64` (`EX_USAGE`) means invalid arguments, and `69` (`EX_UNAVAILABLE`) means the quota could not be checked or the selected window is unavailable. `--fail-open` changes only unavailable results from `69` to `0`; JSON still reports `decision: "unknown"` and the reason.
  - Guard fetches are read-only and use background interaction policy, matching `codexbar usage`; they never request interactive Keychain access.
- `--provider <id|both|all>` (default: enabled providers in config; falls back to defaults when missing).
  - Accepts raw IDs from `codexbar config providers --format json` as well as CLI names and aliases. For example, `alibabatokenplan` and `alibaba-token-plan` select the same provider; existing CLI names and aliases take precedence if names overlap.
  - Use a registered [provider ID](provider-ids.md) or CLI alias. Enabled providers and ordering live in the config file.
  - With three or more providers enabled, the default stays scoped to enabled providers; use `--provider all` to query
    every registered provider.
  - `--account <label>` / `--account-index <n>` / `--all-accounts` (token accounts from config, or all visible Codex accounts for Codex; requires a single provider).
  - `--no-credits` (hide Codex credits in text output).
  - `--pretty` (pretty-print JSON).
  - `--status` (fetch provider status pages and include them in output).
  - `--antigravity-plan-debug` (debug: print Antigravity planInfo fields to stderr).
- `--source <auto|web|cli|oauth|api>` (default: `auto`).
    - `auto`: provider-specific fallback order from `docs/providers.md`.
    - `web`: web-only where that provider exposes an explicit web source; no CLI/API fallback. Browser import is macOS-only, while supported providers can use configured manual cookies on Linux.
    - `cli`: CLI/local-helper source where the provider exposes one (for example Codex RPC/PTy, Claude PTY, Kilo CLI fallback, Kiro CLI, local probes).
    - `oauth`: OAuth-backed source where supported (Codex, Claude, Vertex AI).
    - `api`: API-backed flow where supported; credentials may be API keys or existing tokens. See the complete [provider source table](providers.md#fetch-strategies-current) and each provider's guide for supported modes.
    - Output `source` reflects the strategy actually used (`openai-web`, `web`, `oauth`, `api`, `local`, `cli`, `Claude Code`, or provider CLI label; `codexbar-app` with `ageSeconds` when SSH falls back to the app's cache, see [SSH sessions](#ssh-sessions-macos)).
    - Codex web: OpenAI web dashboard (usage limits, credits remaining, code review remaining, usage breakdown).
        - `--web-timeout <seconds>` (default: 60)
        - `--web-debug-dump-html` (writes HTML snapshots to `/tmp` when data is missing)
    - Claude web: claude.ai API (session + weekly usage, account metadata, and prepaid Usage credits balance when
      available).
      CLI Auto falls back to the installed Claude executable when web credentials are unavailable (on Linux, readable
      Claude Code OAuth credentials are tried first). This foreground
      command delegates authentication to Claude Code; the app keeps its stricter prompt-free background availability
      gate for scheduled refreshes.
    - Command Code auto: `COMMAND_CODE_API_KEY`/config `apiKey` when set, otherwise commandcode.ai browser session cookies on macOS or a configured manual cookie on Linux. Explicit `api`/`web` pins that source.
    - OpenCode Go auto: local SQLite cost history on macOS and Linux with API usage-window enrichment when
      `OPENCODE_API_KEY` is configured, plus legacy manual-cookie web fallback.
    - Kilo auto: app.kilo.ai API first, then CLI auth fallback (`~/.local/share/kilo/auth.json`) on missing/unauthorized API credentials.
    - Linux: automatic browser import is not supported. Cursor `auto`/`cli` can read the signed-in app token, including Cursor and Grok Bot usage; explicit Cursor `web` requires a manual cookie. Other local sources and configured manual-cookie paths remain available where documented.
- Global flags: `-h/--help`, `-V/--version`, `-v/--verbose`, `--no-color`, `--log-level <trace|verbose|debug|info|warning|error|critical>`, `--json-output`, `--json-only`.
  - `--json-output`: JSONL logs on stderr (machine-readable).
  - `--json-only`: suppress non-JSON output; errors become JSON payloads.
- `codexbar config validate` checks the resolved config file for invalid fields.
  - `--format text|json`, `--pretty`, and `--json-only` are supported.
  - Warnings keep exit code 0; errors exit non-zero.
- `codexbar config dump` prints normalized config JSON with secrets redacted by default. `--show-secrets` explicitly includes raw credentials; `--pretty` formats the output.
- `codexbar hooks list` shows the local hook configuration; `--format json` and `--pretty` are supported.
- `codexbar hooks enable|disable` changes the explicit top-level opt-in switch in the local config file.
- `codexbar hooks test <event> --provider <id>` invokes matching enabled rules with a representative event. Hook
  commands run directly without a shell and receive `CODEXBAR_*` variables plus JSON on stdin. `--format json` and
  `--json-only` return structured per-rule results. See
  `docs/configuration.md#external-event-hooks` for the event, payload, timeout, and security contract.
- The macOS app and `hooks watch` emit `usage_updated` after a successful current refresh, throttled to at most
  one attempt per 600 seconds for each provider/account. Its primary and secondary positional quota windows include their cadence in
  minutes. Synthetic placeholder windows are omitted. When the provider reported a raw plan identifier, the same
  payload also carries `plan`, `planSource`, and `planObservedAt`; see the sampled plan-observation contract in
  `docs/configuration.md#external-event-hooks`.
- `codexbar hooks watch` polls enabled providers and fires matching hooks on real quota and status transitions.
  Without it, hook rules only ever fire from the macOS app, so a headless install can configure hooks that never run.
  - `--interval <seconds>`: poll period. Default `300`, minimum `60`; a smaller value is rejected rather than
    clamped, because each tick fetches every selected provider. Nonfinite values and intervals that cannot fit the
    rounded nanosecond sleep timer are also rejected before config reads or provider fetches.
  - `--provider <id|both|all>`: restrict polling; repeatable. Defaults to every enabled provider. `both` selects the primary providers; `all` selects every registered provider, including providers not enabled in the config.
  - `--format json`/`--json`/`--pretty`: emit each attempted event as JSON, excluding throttled candidates.
  - Events are edge-triggered against the previous poll, so a condition that merely persists (a saturated window,
    an ongoing outage) does not re-fire every tick. State is in-memory only: a restart re-establishes baselines and
    the first poll establishes each lane's transition baseline. A successful first poll can immediately attempt
    `usage_updated`. Repeated attempts within 600 seconds are dropped, including after command failure; no latest-value
    queue or trailing delivery is scheduled. Private account throttle keys are never included in event payloads.
  - Run `watch` as one continuous process. Repeated one-shot invocations cannot preserve transition baselines or event
    rate limits between polls.
  - Runs read-only, like `codexbar guard`: it never prompts for credentials. A failed refresh reports
    `refresh_failed` with a coarse category (`timeout`, `offline`, `auth_required`, `network_error`) and never
    forwards the raw provider error.
  - Stops cleanly on `SIGINT`/`SIGTERM`/`SIGHUP`.

### API tokens

```sh
# Read-only token for FLEET; save the one-time stdout value in FLEET's secret store
agentbar tokens create --name fleet
# Agent registration plus reads
agentbar tokens create --name worker --scope register
# Account switching, agent writes and reads, expiring after 30 days
agentbar tokens create --name operator --scope switch,register --expires-in-days 30
agentbar tokens list --json
agentbar tokens revoke --name worker
```

`tokens create` defaults to `read` and always includes it. Repeat `--scope` or use a comma-separated list.
The CLI aliases `register` and `switch` mean wire scopes `agents:write` and `accounts:switch`; the wire names
are also accepted. `peer` is reserved for future sync and cannot be created. The switch scope covers both
HTTP dry runs and apply; it does not grant agent writes unless `register` is also requested.

Names match `^[a-z0-9][a-z0-9._-]{0,47}$`; `env` and `token-file` are reserved. Tokens have no expiry unless
`--expires-in-days N` is supplied (`1...36500`). A token is 32 random bytes encoded as an `abt_`-prefixed
base64url string. Creation prints it exactly once: text stdout is only the token line, while `--json` returns
`{schemaVersion, name, scopes, createdAt, expiresAt, token}`. Save it immediately; it cannot be recovered.
`tokens list [--json]` prints metadata only, including expiry status, never tokens or digests. Revocation accepts
`--json` too. A second revoke returns exit `1` with `unknown-token`.

The store is `~/Library/Application Support/Agent Bar/api-tokens/tokens.json`: SHA-256 digests and metadata only,
with no Keychain dependency. The directory is `0700`; the JSON and lock files are `0600`. Writes are atomic under
a file lock. Symlinks, hardlinks, unsafe paths, wrong ownership or permissions are refused. The store is limited
to 64 records and 64 KiB. It is separate from provider credentials and the app-managed helper's token.

`serve` automatically merges the store with environment and explicit file records:

| Source | Granted scopes |
| --- | --- |
| `AGENTBAR_SERVE_TOKEN` | `read` only. |
| Raw `--token-file` | `read` only. |
| JSON `--token-file` | The scopes recorded in the file. |
| `tokens create` store | `read`, plus requested `agents:write` and/or `accounts:switch`. |
| App-managed helper's environment token | `read` only. |
| `tokens create --name fleet` | `read` only. |

Store changes, including revocation, take effect on the next request. An unreadable or corrupt store disables
its tokens while valid startup tokens continue working. Duplicate store records lose to startup records with a
warning; `--token-file` pointing to the store loads it once and retains live reload. Other explicit files and
environment tokens are startup snapshots: change the source and restart to rotate them. See
[token configuration](dashboard-api.md#configuring-the-token) and [exit codes](#exit-codes).

### Token accounts
The CLI reads multi-account tokens from the same resolved config file as the app.
- Select a specific account: `--account <label>` (matches the label/email in the file).
- Select by index (1-based): `--account-index <n>`.
- Fetch all accounts for the provider: `--all-accounts`.
Account selection flags require a single provider (`--provider claude`, etc.).
For Claude, token accounts accept either `sessionKey` cookies or OAuth access tokens (`sk-ant-oat...`).
OAuth usage requires the `user:profile` scope; inference-only tokens will return an error.

### Codex accounts
For Codex, `--all-accounts` and `agentbar serve` enumerate the same visible accounts as the app switcher:
managed Codex accounts from `managed-codex-accounts.json` plus the live system account when present.
Each fetch is scoped to that account's Codex home before the normal Codex web/OAuth/CLI strategy runs. Terminal
usage JSON includes the visible account label in `account`; serve omits it in redacted mode.

### Account policy and switching

See the [work provider exclusion policy](configuration.md#work-provider-exclusions) for the default
Grok exclusion, effective role order and explicit re-enablement.

`agentbar accounts` provides the shared account inventory and policy for Codex, Claude, Grok and OpenCode Go:

```sh
agentbar accounts list --cached --json
agentbar accounts status --role executor --json
agentbar accounts chain --role executor --json
agentbar accounts recommend --role executor --agent worker-1 --json
agentbar accounts map --key codex-2 --account codex-system:live --label "Codex 2"
agentbar accounts map --key codex-2 --account codex-system:live --label "Codex 2" --apply
```

`list` and `status` accept `--provider`; `status` and `recommend` accept `--agent`; `chain`, `status` and
`recommend` accept `--role planner|reviewer|executor|subagent|verify|experiment`; plan/build/review alias planner/executor/reviewer. JSON uses the shared
[Agent Bar v1 schemas](openapi/agentbar-v1.yaml). Text is the default; `--format json`, `--json` and
`--pretty` are supported. Machine-local account IDs come from `list`; shared keys such as `codex-1` name the
same subscription across Macs. `map` previews one `accounts[]` entry and requires `--apply` to save it.

`recommend --json` adds `modelHint`: `opus` for Claude (never Haiku), `best` for other providers;
wait responses omit the hint. `exhausted` is always present and is true only on wait when no evaluated
chain account is eligible. Only exhausted responses include `exhaustedReason`: `no-chain-accounts`
for an empty chain, `all-at-floor` when every account's reason is at-floor, exhausted, hysteresis or
account-exhausted, otherwise `all-unavailable`. A policy wait with an eligible evaluated fallback and a stay on
an off-chain account are not exhausted. Existing action, reason, detail and reset fields are unchanged.
HTTP `/recommend` and MCP `recommend_account` return the same fields.

`agentbar accounts annotate --key <key>` previews status, expiry and a private note.
`--apply` saves them under the shared config lock and leaves every other config value untouched.
Pass at least one of `--status active|exhausted|disabled`, `--expires`, `--clear-expires`, `--note`
or `--clear-note`. `--expires` accepts a date through the end of that UTC day, or an ISO-8601
timestamp with seconds and a `Z` or numeric offset. A date-only value such as `2026-10-24` stays in
the config file as that date and expires at the following midnight UTC. `--note` is a private local
note. Annotate JSON withholds the text and reports `[redacted]` when a note is present. `accounts list`,
`accounts status`, the HTTP API and MCP return the note after the shared identity redaction, which
removes emails, home paths and token-like strings. Annotate does not fetch usage, read credentials
or refresh provider plugins. Exit 0 is a preview or a saved edit, including an identical edit.
Exit 64 is an invalid option or a missing or ambiguous key. Exit 69 is unreadable or malformed config,
or a failed write. Exit 75 is config-lock contention.

Manual `disabled`, an expiry the snapshot time has reached, and manual `exhausted` block chain
selection, recommendations and switches. `--override-floor`, `--allow-in-use` and an already-current
target do not bypass them. Measured quota exhaustion stays a separate reason. Clearing the restriction
restores ordinary eligibility. Text `accounts chain` keeps blocked accounts in configured order and
marks each `key (skipped: reason)`. Menu badges for these states are deferred to `ws/menubar`.

Account reads, including `recommend` and `switch`, fetch live usage by default using background interaction.
`--cached` uses saved snapshots only; missing, stale (over 600 seconds by default), or synthetic
usage does not make a floored account eligible; a retained measurement still follows its original freshness window. The CLI has saved usage for managed Codex accounts
and email-bound native Claude measurements. Cached Claude reads always rediscover local identity; they never reuse
persisted signed-in status. Measurement freshness determines eligibility independently of retry scheduling.
Other providers retain their existing refresh behavior.

The default floor is **15% remaining in the tighter of the session and weekly windows** for Codex and Claude;
Grok uses its credits window. An account at or below the floor is ineligible. A persisted cooldown
keeps it out of automatic recommendations until its window resets (one window length at most when no reset time is reported). The stored
plan/review/verify chains: `claude-1 → claude-2 → opencodego → opencodego-2`; build: `codex-1 → codex-2 → claude-1 → claude-2 → opencodego → opencodego-2`.
Experiment: `opencodego → opencodego-2`; subagent: same order as build. Unmapped `opencodego-2` emits an `unmapped-account-key` warning and is skipped. OpenCode Go ranks fifth for build and subagent.
Within each provider group, recommend picks the account with the most room above its floor (`accountPolicy.selection`, default `balanced`); `"selection": "priority"` drains accounts in chain order.

Grok is never used for work; Ben’s Grok subscription is reserved for Grok Bot (1 Nov 2026).
`policy.excludedProviders` defaults to `["grok"]`.

OpenCode Go is a paid subscription with no floor
and is last in the default chain. Exhausted accounts are skipped by automatic recommendations,
but an explicit OpenCode Go handoff remains allowed with `opencodego-exhausted`; credentials still need to be
usable.

```sh
# Register worker-1 with its current account first (see Agent registry below).
# Preview under the shipped dryRunByDefault: true policy.
agentbar accounts switch --agent worker-1 --target recommended --json
# Apply an explicit per-agent target.
agentbar accounts switch --agent worker-1 --target codex-2 --scope agent --apply --json
# Explicit machine-wide Codex promotion (macOS).
agentbar accounts switch --agent worker-1 --target codex-2 --scope machine --apply --json
```

`--agent` is required for `switch`; omitting `--target` means `recommended`. A registered agent supplies its
current account and role for recommendations and switches. `--current` remains an explicit override, and can
supply the current account for an unregistered caller. `--role` selects a chain and defaults to executor
when no role is known. `--provider` requires the target to belong to that provider. Switching is a dry run by
default; `--apply` executes it. If `accountPolicy.switching.dryRunByDefault` is set to `false`, omitting
`--apply` also executes the switch. `--override-floor` needs a non-empty `--reason` (up to 200 characters);
it bypasses the floor, not missing/stale usage, credential checks or locks.

| Target | Default scope and result |
| --- | --- |
| Codex | `agent`: returns the managed `CODEX_HOME` and unsets `OPENAI_API_KEY`; does not promote credentials. Explicit `machine` promotes into the live home and preserves the displaced account. |
| Claude | Always refuses with `manual-login-required` (exit 69, HTTP 422), including dry-run and forced requests. Log in with `claude /login` in your own terminal, then refresh. |
| Grok | `agent`: returns the managed `GROK_HOME` and unsets `GROK_OAUTH_TOKEN`. `machine` scope is unsupported. See [managed Grok accounts](grok.md#managed-grok-accounts-in-agent-bar). |
| OpenCode Go | Handoff only: no credential or environment change. The caller launches the destination provider. |

A cross-provider result sets `handoffRequired`; Codex/Grok destinations return their per-agent environment.
Claude destinations also require manual login; no Claude switch or handoff acquires a lease, records a switch audit,
or changes an agent's current account.
The CLI does not launch the destination agent or alter its parent shell. Existing processes keep their current
environment. A Codex machine promotion that changes auth returns `codex-app-server-restart-recommended`;
the CLI does not restart the app-server daemon.

When an agent-scoped Codex/Grok target is the live account, CLI output keeps `scope: agent` and explicitly
exports the live home while unsetting the provider's token override. HTTP/MCP agent-scoped Codex switches also
return an explicit `CODEX_HOME`; Codex switches never unset it. The system Codex home is always
`<user home>/.codex`, independent of any `CODEX_HOME` inherited by Agent Bar. Usage and status
collection use that same system home, keeping the system and managed accounts separate.
The lease uses `scope: machine` so that the live identity has one credential home rather than a refreshable copy.
After policy and scope checks pass, a target equal to the resolved current account is a no-op:
`applied: false`, without another lease.

`--format sh` emits quoted `export CODEX_HOME=…`, `export GROK_HOME=…` and allowlisted `unset` commands
for every permitted target, including dry runs, already-on-target no-ops and `stay` recommendations.
CLI JSON preserves the same complete `env` even when `applied` is false. System/live targets explicitly
export their absolute home; launchers never have to infer the default login from an omitted variable.
No-ops still avoid another switch or lease. Refusals leave shell stdout empty. If the environment cannot
be resolved, the command exits 69 with an explanation on stderr. Providers such as Claude/claude-swap
and OpenCode Go have no per-process environment; shell/JSON results report this and exit 69, so a
launcher cannot mistake a machine switch or handoff for an isolated login. Unsupported process environments
are refused before applying a machine switch. Text output remains available
for those operations. Warnings and handoff notices go to stderr. Preserve the exit status before evaluation:

```sh
if switch_env=$(agentbar accounts switch --agent worker-1 --target codex-2 --scope agent --apply --format sh); then
  eval "$switch_env"
fi
```

Applied switches take `account-switch.lock`, refresh usage and re-plan inside the lock, check in-use state,
claim a lease, and audit the result. Lock retries are bounded by `switching.lockTimeoutMilliseconds` (500 ms
by default). Machine switches refuse a live account used by another agent or an unclaimed provider process
unless `--allow-in-use` is supplied. The persistent registry contributes each live local agent's `current`
account and planner/executor slots with an account key; provider-only slots do not block. Stale agents and
the caller's own registration do not block. Caller ancestry, the app-server daemon and live registered PIDs
are excluded from unclaimed process counts. An agent-scoped lease on the target always blocks machine
promotion, including with `--allow-in-use`. An adapter failure rolls back the lease. An unreadable or busy
registry refuses the switch instead of treating other agents as absent.

Machine switches persist a post-check in `switch-postchecks.json`. After `switching.postCheckSeconds`
(default 600 seconds), the next service refresh, such as `accounts status`, checks the live identity.
A return to the previous account produces `switch-reverted`; another identity produces `switch-diverged`.
Warnings also appear in the audit. There is no timer daemon: checks run on refresh and expire after six
post-check intervals. Audit is enabled by default, uses opaque account/agent keys, rotates at 1 MiB with
three retained files, and reports `audit-unavailable` if it cannot write. State files live in
`~/Library/Application Support/Agent Bar/` with private permissions.

The CLI shares a file-backed registry across invocations. `accounts recommend --agent` refreshes a registered
agent's heartbeat. An applied same-provider switch also updates its registered `current` account; successful
dry runs may refresh timestamps without changing `current`, and cross-provider handoffs leave registration
unchanged. A failed implied update reports
`registry-update-failed` without undoing an applied switch. HTTP handlers now use the same service, with the
scope gates described under `serve`. The [MCP server](#mcp-server) exposes the same operations to local agents.
Peer synchronization, `agents handoff` and handoff-note validation, and menu UI remain separate workstreams.

#### Floor breach check
`agentbar floor-check [--json [--pretty]]` reads saved Codex/Claude session/weekly usage without the app or `serve` running; it privately saves continued use after a floor crossing to `floor-breaches.json` (0600). Readings older than `maxUsageAgeSeconds` (default 600 seconds) are ignored; saved active breaches remain reportable. Detection runs on app, `serve`, and account-command refreshes as well as `floor-check`; fresh readings are needed at the crossing and afterwards, or a breach can be missed.
The menu app claims each breach once and posts through the existing notification authorisation. CLI and
`serve` refreshes only record breaches. No provider fetch, credential read, or process inspection is started
for notifications. Stale, unknown, estimated readings and Grok never create a breach.

Bots can select an account, run a step, then check the saved readings:

```sh
if switch_env=$(agentbar accounts switch --agent worker-1 --target codex-1 --scope agent --apply --format sh); then
  eval "$switch_env"
else
  exit 1
fi
# Run the bot step here.
agentbar floor-check --json
```

| JSON fields | Values |
| --- | --- |
| `schemaVersion`, `generatedAt`, `status`, `breaches` | 1, UTC time, clean/breach, active breaches |
| Breach `id`, `accountKey`, `provider`, `floorPercent`, `window`, `baseline`, `latest`, `detectedAt` | Account/window/reset identity; key; codex/claude; remaining floor; kind/minutes/resetsAt; usedPercent/measuredAt readings; first detection UTC |
### Agent registry

Register a local agent once, then send a heartbeat every 120 seconds and unregister when it finishes:

```sh
agentbar agents register --id worker-1 --name "Codex worker" --origin Codex --role executor \
  --avatar "🤖" --executor-provider codex --executor-model gpt-5 \
  --executor-account codex-1 --current codex-1 --json
agentbar agents heartbeat --agent worker-1 --task "Review changes" --json
agentbar agents list --json
agentbar agents list --include-stale --json
agentbar agents heartbeat --agent worker-1 --clear-task --json
agentbar agents unregister --agent worker-1 --json
```

`register` requires `--name`, `--origin` and `--role planner|reviewer|executor|subagent|verify|experiment`; plan/build/review alias planner/executor/reviewer. Origin is a display
label, such as GrokBot, Claude Code, Codex, Hermes or T3 Code. The machine comes from Agent Bar configuration.
Omit `--id` to generate an `agt-…` ID, or supply an ID matching `^[a-z0-9][a-z0-9._-]{0,47}$`.
Re-registering an existing local ID replaces its fields while preserving `registeredAt` until it is pruned.

Both model slots are optional. Each supplied slot needs `--planner-provider` with `--planner-model`, or
`--executor-provider` with `--executor-model`. Providers are `codex`, `claude`, `grok` and `opencodego`;
`--planner-account` and `--executor-account` optionally identify the slot's account key. `--current` requires
a mapped account key and takes its provider and account ID from configuration. A mapped slot key must agree
with the supplied provider. `--pid` records a local PID from 2 through 2147483647; it is not exposed in output.
`--handoff-from` records the previous agent ID, optionally prefixed with `machine/`; it does not launch an agent
or validate a handoff note.

`heartbeat` requires `--agent` and accepts `--task`, `--current` and the same slot flags. Omitted fields stay
unchanged. Use `--clear-task`, `--clear-current`, `--clear-planner` or `--clear-executor` to clear a field;
setting and clearing the same field in one request is an error. To change name, origin, avatar, role or PID,
re-register the same ID.

`register --stdin` and `heartbeat --stdin` accept a JSON request up to 96 KiB instead of field flags, including
`--agent`. They can be combined with output flags and `--live`. Registration JSON requires `name`, `origin`,
`role` and `executor` (which may be `null`). Heartbeat JSON requires `agentId`; an omitted update field keeps
its value, while explicit `null` clears it:

```sh
printf '%s\n' '{"name":"Review worker","origin":"GrokBot","role":"reviewer","avatar":"🤖","executor":{"model":"grok-code","provider":"grok","accountKey":"grok-1"}}' \
  | agentbar agents register --stdin --json
printf '%s\n' '{"agentId":"worker-1","currentTask":null}' | agentbar agents heartbeat --stdin --json
```

`--avatar` accepts one emoji grapheme (up to 16 Unicode scalars), an HTTPS URL without user credentials
(up to 2048 scalars), or a canonical base64 PNG/JPEG/WebP data URI (up to 32 KiB decoded bytes). The raw avatar
cap is 43,800 UTF-8 bytes. File paths, `file:` URLs and `@file` expansion are not supported. The registry never
fetches URLs, opens avatar files or decodes/re-encodes images; rendering and PNG re-encoding are deferred to
the menu UI. Name and model limits are 64 scalars; origin is 32. Short text inputs are bounded to 1024 raw
UTF-8 bytes before sanitizing. Tasks accept at most 4096 raw bytes and truncate to 140 scalars with `…`.

These commands read **saved usage by default**; `register`, `heartbeat` and `list` accept `--live` to fetch
usage. Registration, heartbeat and listing still work when usage is unavailable, deriving tiers and preference ranks
from configured account mappings. Heartbeats report `usage-unavailable` or `usage-unknown` as appropriate.
Unknown or stale usage alone does not set `shouldSwitch`; a lease conflict still can. Use
`accounts recommend --agent <id>` (live by default) for a current switching decision.

The default TTL is 600 seconds, configured by `accountPolicy.agents.ttlSeconds` within 30–86,400 seconds.
At expiry an agent is stale, hidden from `list` unless `--include-stale` is supplied, and excluded from in-use
checks. A known-exited PID also makes it stale without moving its expiry. A heartbeat can revive a record
before its prune deadline at twice its stored TTL after the last heartbeat. Writes prune records at that
deadline; a later heartbeat returns `unknown-agent` and requires registration again.

`agents heartbeat` renews the agent's live local leases. `unregister` removes its registration and releases
its local leases under the switch lock, returning `registered` and the released lease IDs. It succeeds with
`registered: false` if only stray leases remained; no registration and no leases gives `unknown-agent`.
Pruning also attempts local lease cleanup. If cleanup cannot acquire its locks, it reports
`lease-release-deferred` and the unrenewed leases expire by their own TTL.

The registry is stored at `<state dir>/agents/registry.json`, beside the state root's `leases.json`, using
0600 files in a 0700 `agents` directory. Reads and atomic writes use `registry.json.lock` with a bounded
500 ms wait. Unsafe paths, including symlinks, are refused. `accountPolicy.agents.maxAgents` defaults to 64
and is bounded to 1–64 local agents; each encoded record is limited to 64 KiB and the file to 5 MiB.
Corruption preserves the original bytes in `registry.json.corrupt-*`, salvages valid entries where possible,
and emits `Agent Bar warning: registry-recovered` on stderr. Affected agents must re-register. Unknown
schema versions are refused without overwriting the file. Quarantine files are retained for inspection.

Text output lists agents sorted by ID as `id role tier rank current name (origin) [stale]`; avatars are omitted.
All four commands accept `--format text|json`, `--json`, `--json-only` and `--pretty`. JSON returns `Agent` for
register, `HeartbeatResult` for heartbeat, `AgentsDocument` for list and `UnregisterAgentResult` for unregister,
using the [v1 schemas](openapi/agentbar-v1.yaml). JSON errors are `ErrorDTO` objects on stdout; warnings go to
stderr. See [exit codes](#exit-codes) for unknown agents, validation failures and registry errors.

### MCP server

`agentbar mcp` serves eight tools over newline-delimited JSON-RPC on stdin/stdout for local agents such as
Claude Code and Codex. It opens no listening socket. The tools use the same account policy, service, DTOs,
JSON encoder and identity redaction as `/api/v1`. See [MCP setup and tool reference](mcp.md) for client
configuration snippets, input/output examples, limits and ACP editor integration. Agent Bar never edits
Claude Code or Codex configuration files.

```sh
"/Applications/Agent Bar.app/Contents/Helpers/agentbar" mcp
"/Applications/Agent Bar.app/Contents/Helpers/agentbar" mcp --allow-switch
"/Applications/Agent Bar.app/Contents/Helpers/agentbar" mcp --no-allow-switch
"/Applications/Agent Bar.app/Contents/Helpers/agentbar" mcp --read-only --refresh-interval 120
```

Use `agentbar` on `PATH` if that is how the helper is installed before app-bundle cutover.

| Option | Effect |
| --- | --- |
| Default (no opt-in) | Grants `read` and `agents:write`; applied switches require explicit opt-in. |
| `--allow-switch` | Adds `accounts:switch` for this session. |
| `--no-allow-switch` | Disables applied switches even if config enables them. |
| `--read-only` | Grants only `read`, including when config enables switching. Cannot be combined with `--allow-switch`. |
| `--refresh-interval <seconds>` | Finite, non-negative usage cache TTL, default 60 seconds; `0` disables the cache. Applied switches always refresh live usage. |

The config opt-in is `"mcp": {"allowSwitch": true}`. Flag precedence is
`--allow-switch`/`--no-allow-switch` > `mcp.allowSwitch` > `false`; the two switch flags cannot be combined.
Grants are fixed when the process starts, so restart the client's MCP server after changing the opt-in.
Other configuration is reloaded for each operation. `peer` is never granted.

All eight tools remain listed under every grant. Denied calls return `isError: true` with an
`insufficient-scope` error and `requiredScope`, before any operation side effect. MCP `switch_account`
dry runs need only `read`; `apply: true` needs `accounts:switch`. Missing `apply` always means a dry run,
regardless of `accountPolicy.switching.dryRunByDefault`. HTTP continues to require `accounts:switch` for
both dry runs and apply. With `agents:write`, recommendations, guards and switches refresh registered
agents' heartbeats, and switch dry runs may audit when `logDryRuns` is enabled.

Agents should register at startup, call `guard` before each unit of work, follow its switch/handoff/wait
decision at a step boundary, heartbeat every 120 seconds, and unregister at exit. The MCP `guard` is a
policy decision using `guardCheck`; the existing CLI `guard --provider --min-remaining` remains a quota gate.
There is no `/api/v1/guard` route; HTTP callers use `/api/v1/recommend`.

Supported protocol versions are `2025-11-25`, `2025-06-18`, `2025-03-26` and `2024-11-05`.
`2025-06-18` and `2025-11-25` include structured successful results and switch refusals alongside the JSON
text; older versions receive text. `ErrorDTO` results are text-only for every version.
Batch requests are rejected for every version. Initialization supplies static instructions; resources,
generated policy instructions and network MCP are deferred.

Stdout carries only MCP protocol messages. Startup grant notices, warnings and argument errors go to
stderr. Tool errors stay within JSON-RPC results and do not stop the server; EOF exits cleanly. See
[exit codes](#exit-codes) for startup and output failures.

### Account leases

```sh
agentbar leases list --json
agentbar leases list --agent worker-1 --account codex-2 --json
agentbar leases renew --agent worker-1 --account codex-2 --json
agentbar leases release --agent worker-1 --json
```

`list` shows live claims and accepts either filter. `renew` and `release` require `--agent`, act only on this
machine's claims, and apply immediately; `--account` narrows the operation. `renew` returns one `Lease` and
fails if no matching live lease exists. `list` and `release` return `LeasesDocument`; release also reports
removed lease IDs. Renewing extends expiry by `accountPolicy.leases.ttlSeconds` (600 seconds by default).
A new account claim replaces that agent's prior claim on this Mac. Accounts allow unlimited concurrent
claims. The legacy `accountPolicy.leases.maxClaimsPerAccount` key is deprecated and ignored, including values
of `1` or `2`; it does not limit claims or switches and is omitted when policy is encoded. Expired claims no
longer count. There is no background renewal;
`agents heartbeat` renews the registered agent's live local claims.

### Config secret migration (H5)

```sh
agentbar config migrate-secrets --json
# Opt in after validating Keychain access for both the signed app and its helper.
agentbar config migrate-secrets --apply --json
```

`secretStorage` defaults to `"file"`; migration is never automatic. The preview lists paths only and does
not access the secret store. Apply reloads under the config write lock, writes each secret to the macOS
Keychain service `com.bensheridanedwards.agentbar.secrets`, verifies it by reading it back, then publishes
`secretRefs` and `secretStorage: "keychain"` in a `0600` config file. Token-account entries retain an empty
`token` field. Reports contain `moved`, `kept` and `failed` paths, never secret values.

If any move fails, the command exits 1 and leaves the config file byte-for-byte unchanged; successfully
written Keychain items may remain for a retry. Loading references hydrates secrets in memory. A missing or
denied item keeps its reference and reports `missing-secret:<path>` without prompting. Subsequent saves in
Keychain mode write and verify edited secrets before removing plaintext; a failed field stays available in
plaintext with `store-failed:<path>`. App/helper Keychain access still needs the signing/ACL check before
opting in; leave file mode enabled until that is verified.

Migration covers provider `apiKey`, `secretKey`, `cookieHeader`, `pluginSecrets`, token-account tokens and
StepFun's token pair in `region`. It does not migrate CLI-owned Codex/Grok `auth.json`, Antigravity's OAuth
file or staging files, Factory's session cache, Gemini-owned credentials/curl bodies, or the Claude
refresh-failure gate. See [security status](MULTI_ACCOUNT_ARCHITECTURE.md#security-hardening) for the remaining work.

### Cost JSON payload
`codexbar cost --format json` emits an array of payloads (one per provider).

The saved app reporting period applies by default. `--period month-to-date|all` selects a calendar month or available source history; `--days N` always overrides it with rolling days. `/cost` follows the saved selection without restarting the server. See [cost reporting periods](cost-reporting-periods.md).

- `reportingPeriod`, `historyLabel`: semantic selection and its display label; `totals` describes that selected window.
- `provider`, `source` (`local` for Claude/Codex log scans, `web` for Cursor dashboard data), `updatedAt`
- `sessionTokens`, `sessionCostUSD`
- `last30DaysTokens`, `last30DaysCostUSD`: for histories longer than 30 days, totals for the latest 30 local calendar dates ending at `updatedAt` (today and the preceding 29 days). Histories of 30 days or fewer retain their available/requested-history totals. Missing amounts remain unavailable.
- `historyCoverageIsEstablished`: `true` when the displayed Codex history covers the requested window, including an established same-scope snapshot retained while a newer bounded scan catches up; `false` when only incomplete history is available.
- Cursor only: `meteredCostUSD` — what Cursor's plan actually deducts over the full requested window, alongside the API-rate estimate in `totals.totalCost`.
- `daily[]`: `date`, `inputTokens`, `outputTokens`, `cacheReadTokens`, `cacheCreationTokens`, `totalTokens`, `totalCost`, `modelsUsed`, `modelBreakdowns[]` (`modelName`, `cost`)
- Codex, Claude, and Pi: `projects[]`: `name`, `path`, `totalTokens`, `totalCost`, `daily[]`, `modelBreakdowns[]`, `sources[]` (always empty for Pi)
- `totals`: `inputTokens`, `outputTokens`, `cacheReadTokens`, `cacheCreationTokens`, `totalTokens`, `totalCost`. These totals, `daily[]`, and `projects[]` retain the full requested window described by `historyDays`.
- Claude/Vertex preliminary proxy records without final usage are excluded from totals. A positive optional `incompleteRequestCount` appears on the provider, `totals`, affected `daily[]`, and affected `modelBreakdowns[]`; complete-only payloads keep their previous shape. Known amounts remain partial subtotals, while incomplete-only amounts stay unavailable. Text output and the web dashboard mark these subtotals **Incomplete**. Usage & Spend exports include the same optional count on affected currency groups, providers, and model rows.
- `error`: structured provider error when a fetch fails (for example Cursor requested while its cookie source is Off).

## Manage the HTTP server from the Mac app

In **Settings → Advanced → HTTP server**, enable the server, generate a token,
and click **Apply**. App defaults are off, `127.0.0.1:8765`, a 60-second cache,
a 30-second request timeout, and redacted identity. Unlike terminal `agentbar serve`,
the app selects loopback explicitly and does not enable `--web-ui`: its copied URL is
an API base URL, and an authorized request to `/` returns `404`. Even with `--web-ui`, a plain browser tab
cannot open the dashboard because static assets require a `read` bearer token. Browser access from the app’s
Preferences through a session mechanism, never a token in the URL, is planned for a later release.
Apply saves the settings and restarts only the app's own bundled CLI helper. A port conflict appears as a
startup failure in Settings.

For another device, enter the Mac's Tailscale IPv4 address in `100.64.0.0/10`; the
helper checks that it belongs to a Tailscale interface. Wildcard, LAN, and IPv6 binds
are refused. The token is required on every data route, including loopback `/health`.
API clients send `Authorization: Bearer <token>` to `/usage`, `/cost`, `/accounts`,
or `/dashboard/v1/snapshot`; no provider login is needed on the remote device.
The redacted identity setting also applies to usage and cost, with the limits described
above. Requests to fetch usage, cost, or snapshots can select only enabled providers.

The Mac must remain awake with Agent Bar running. Quitting Agent Bar stops its
managed server; reopening starts it again if enabled. **Show**, **Generate**, and
**Copy** manage the token locally. After generating a replacement, click Apply and
update your clients. The token lives in Agent Bar's Keychain store and reaches the
helper through `AGENTBAR_SERVE_TOKEN`, never process arguments. Non-secret server
settings remain in owner-only `http-server.json` beside the app's resolved provider
config, outside sync and settings export payloads. On startup, a legacy file token
is saved to the Keychain before the file is rewritten without it. A failed Keychain
migration leaves the file intact and the server stopped with an error status.

The listener speaks HTTP; Tailscale encrypts the remote link. It does not install
certificates or configure a TLS proxy. A separately configured HTTPS proxy must preserve
bearer authentication and forward an allowed Host header. All data routes remain
authenticated even when the proxy connects through loopback. The app setting does not
change a separate `agentbar serve` process.

## Example usage
```
codexbar                          # text, respects app toggles
codexbar --provider claude        # force Claude
codexbar --provider all           # query all registered providers
codexbar --format json --pretty   # machine output
codexbar --format json --provider both
codexbar cost                     # saved app period, otherwise 30 days + today
codexbar cost --period month-to-date --json
codexbar cost --period all --json
codexbar cost --days 90           # choose a 1...365 day cost window
codexbar cost --provider codex --group-by project
codexbar cost --provider codex --group-by session
agentbar cost --provider claude --group-by project
agentbar cost --provider pi --group-by session
codexbar cost --provider claude --format json --pretty
agentbar guard --provider codex --account codex-1 --min-remaining 20 --json
codexbar cost --provider cursor   # Cursor dashboard cost (API-rate + Cursor-metered)
codexbar dashboard | jq '.providers[] | {id, windows, error}'
agentbar serve --token-file /private/path/serve-token # Tailscale IPv4, port 8765; private file required
agentbar serve --host 127.0.0.1 --token-file /private/path/serve-token # explicit local-only API
agentbar serve --web-ui --token-file /private/path/serve-token # opt-in static dashboard assets; read bearer required
agentbar serve --allowed-host mini.tail1234.ts.net --token-file /private/path/serve-token
agentbar serve --request-timeout 0 # uses an already exported AGENTBAR_SERVE_TOKEN; no deadline
COPILOT_API_TOKEN=... codexbar --provider copilot --format json --pretty
codexbar --status                 # include status page indicator/description
codexbar --provider codex --source oauth --format json --pretty
codexbar --provider codex --source web --format json --pretty
codexbar --provider codex --all-accounts --format json --pretty
codexbar --provider claude --account steipete@gmail.com
codexbar --provider claude --all-accounts --format json --pretty
codexbar --json-only --format json --pretty
codexbar --provider gemini --source api --format json --pretty
KILO_API_KEY=... codexbar --provider kilo --source api --format json --pretty
MOONSHOT_API_KEY=... codexbar --provider moonshot --source api --format json --pretty
codexbar config validate --format json --pretty
codexbar config dump --pretty
printf '%s' "$OPENAI_ADMIN_KEY" | codexbar config set-api-key --provider openai --stdin
pbpaste | agentbar config set-cookie --provider claude --stdin
agentbar config clear-credential --provider claude --cookie
codexbar config enable --provider grok
codexbar config set-source --provider claude --source cli
codexbar config set-source --provider claude --source auto
codexbar cache clear --cookies
codexbar cache clear --cookies --provider claude
codexbar cache clear --all --format json --pretty
codexbar cookie refresh --provider opencodego --allow-keychain-prompt
```

`config set-source` writes the provider's `source` in the resolved config file, using the same
store as Settings. It accepts the provider names and aliases used by `config enable`, and rejects
sources not offered by that provider's fetch plan. `--source auto` removes the override. Provider
enablement, credentials, and other config fields are preserved. JSON output includes `provider`,
`displayName`, `enabled`, `source`, and `configPath`; `source` reports `auto` after clearing an override.
Invalid arguments are rejected before reading or writing the config, leaving any existing file byte-identical.
Successful writes use the shared store's normal defaults and JSON formatting; setter output contains no credentials.

### Sample output (text)
```
== Codex 0.6.0 (codex-cli) ==
Session: 72% left [========----]
Pace: 12% in deficit | Expected 16% used | Projected empty in 2h 30m
Resets today at 2:15 PM
Weekly: 41% left [====--------]
Pace: 6% in reserve | Expected 47% used | Lasts until reset
Resets Fri at 9:00 AM
Credits: 112.4 left

== Claude Code 2.0.58 (web) ==
Session: 88% left [==========--]
Pace: On pace | Expected 13% used | Lasts until reset
Resets tomorrow at 1:00 AM
Weekly: 63% left [=======-----]
Pace: On pace | Expected 37% used | Runs out in 4d
Resets Sat at 6:00 AM
Sonnet: 95% left [===========-]
Account: user@example.com
Plan: Pro

== Kilo (cli) ==
Credits: 60% left [=======-----]
40/100 credits
Plan: Kilo Pass Pro
Activity: Auto top-up: visa
Note: Using CLI fallback
```

### Sample output (JSON, pretty)
```json
{
  "provider": "codex",
  "version": "0.6.0",
  "source": "openai-web",
  "status": { "indicator": "none", "description": "Operational", "updatedAt": "2025-12-04T17:55:00Z", "url": "https://status.openai.com/" },
  "usage": {
    "primary": { "usedPercent": 28, "windowMinutes": 300, "resetsAt": "2025-12-04T19:15:00Z" },
    "secondary": { "usedPercent": 59, "windowMinutes": 10080, "resetsAt": "2025-12-05T17:00:00Z" },
    "tertiary": null,
    "updatedAt": "2025-12-04T18:10:22Z",
    "identity": {
      "providerID": "codex",
      "accountEmail": "user@example.com",
      "accountOrganization": null,
      "loginMethod": "plus"
    },
    "accountEmail": "user@example.com",
    "accountOrganization": null,
    "loginMethod": "plus"
  },
  "pace": {
    "primary": { "stage": "ahead", "deltaPercent": 12, "expectedUsedPercent": 16, "willLastToReset": false, "etaSeconds": 9000, "summary": "12% in deficit | Expected 16% used | Projected empty in 2h 30m" },
    "secondary": { "stage": "slightlyBehind", "deltaPercent": -6, "expectedUsedPercent": 47, "willLastToReset": true, "summary": "6% in reserve | Expected 47% used | Lasts until reset" }
  },
  "credits": { "remaining": 112.4, "updatedAt": "2025-12-04T18:10:21Z" },
  "antigravityPlanInfo": null,
  "openaiDashboard": {
    "signedInEmail": "user@example.com",
    "codeReviewRemainingPercent": 100,
    "creditEvents": [
      { "id": "00000000-0000-0000-0000-000000000000", "date": "2025-12-04T00:00:00Z", "service": "CLI", "creditsUsed": 123.45 }
    ],
    "dailyBreakdown": [
      {
        "day": "2025-12-04",
        "services": [{ "service": "CLI", "creditsUsed": 123.45 }],
        "totalCreditsUsed": 123.45
      }
    ],
    "updatedAt": "2025-12-04T18:10:21Z"
  }
}
```

Grok purchased Extra Usage Credits appear in usage JSON as `usage.providerCost.balance` with
`currencyCode: "USD"` when the CLI proxy supplies a valid wallet. The amount is dollars (`1446` cents → `14.46`),
separate from quota percentages; zero is retained and unavailable or invalid balances are omitted. The balance-only
`used`/`limit` fields are zero and do not describe spending or a budget. See [Grok](grok.md#purchased-credits-in-cli-json).

An explicit unrecognized `--provider` value in `usage`, `cost`, `cards`, or `diagnose` is an argument error
(exit 1; commands supporting JSON report `kind: "args"`). Omitting `--provider` still uses the enabled providers; valid names,
aliases, `both`, and `all` retain their existing meanings.

## Exit codes
- 0: success
- 2: provider missing (binary not on PATH)
- 3: provider response parse/format error
- 4: CLI timeout
- 1: unexpected failure
Floor-check exits: 0 clean; 1 breach; 64 invalid arguments; 69 unavailable config, usage or state (corrupt state untouched).

Account switching uses these exit codes:

| Code | Meaning |
| --- | --- |
| 0 | Planned, applied or already current; inspect `applied` and `handoffRequired`. |
| 1 | Policy refusal: `at-floor`, `usage-unknown`, `credential`, `scope-unsupported`, `override-reason-required`, `approval-required`, `no-recommendation`, or `gui-session-required`. |
| 64 | Invalid arguments or `unknown-target`. |
| 69 | Usage/state unavailable, `registry-unavailable`, `switcher-unavailable`, or `adapter-failed`. |
| 75 | Retryable `registry-busy`, `lock-busy`, `live-account-in-use`, `handoff-target-not-live` or `lease-conflict`. |

Agent registry commands use these exit codes:

| Code | Meaning |
| --- | --- |
| 0 | Registered, heartbeated, listed or unregistered successfully. |
| 1 | `unknown-agent`: heartbeat or unregister found no registration (and unregister released no leases). |
| 64 | Bad arguments or `invalid-request`, including size limits, incomplete slots and provider mismatches. |
| 69 | `registry-unavailable` or other unavailable state; unsafe paths and unsupported schema versions are refused. |
| 75 | Retryable `registry-busy` or `registry-full`; retry after contention or after capacity is freed. |

`agentbar mcp` uses these exit codes:

| Code | Meaning |
| --- | --- |
| 0 | Input EOF after queued requests have been answered. |
| 64 | Invalid arguments, including conflicting grant flags or an invalid refresh interval; diagnostics go to stderr. |
| 69 | Local state is unavailable during startup. |
| 74 | Stdout is closed or an output write failed. |

Tool errors and policy refusals are MCP results with `isError: true`; they do not terminate the process.
Unreadable configuration produces a stderr warning and allows startup; tool calls retry configuration
loading and return `config-unavailable` while it remains unreadable.

API token commands use these exit codes:

| Code | Meaning |
| --- | --- |
| 0 | Created, listed or revoked successfully. |
| 1 | `token-exists` or `unknown-token`. |
| 64 | Invalid token arguments, name, scope or expiry (`invalid-request`). |
| 69 | `store-unavailable`, including unsafe paths or permissions. |
| 75 | `store-busy` or `token-limit`; retry after contention or revoke an unused token. |

For `codexbar dashboard`, `0` includes a valid partial snapshot whose provider rows contain errors. The command exits
non-zero only when it cannot produce a valid snapshot document.

## Notes
- CLI uses the config file for enabled providers, ordering, and secrets.
- Ordinary `usage` fetches use noninteractive browser-cookie access, with or without a TTY. Browser Safe Storage
  access requiring a new grant is skipped; missing sessions fall back or return a provider error.
- On macOS, set `CODEXBAR_DISABLE_KEYCHAIN_ACCESS=1` in the CLI launcher's environment to block Agent Bar-owned
  Keychain operations and Chromium Safe Storage decryption. Provider-owned CLIs may still use their own credentials
  and prompt. See [CLI and external dashboards](keychain-prompts.md#cli-and-external-dashboards) for setup and the
  relationship to the app preference.
- CLI binary discovery checks explicit overrides, captured login PATH, inherited PATH, and known install paths before falling back to an interactive shell probe.
- Automatic executable discovery and child PATHs use absolute directories only; empty, `.` and relative entries are ignored. Install CLIs in an absolute PATH directory. Explicit executable overrides and shell startup files remain trusted user configuration.
- Bundled helpers and plugin resources are located relative to the resolved running executable, including symlinked CLI installations, rather than the invocation directory.
- Shell discovery drains stdout and stderr within its existing timeout, but rejects incomplete captures and stdout larger than 1 MiB instead of parsing a truncated path. Keep shell startup output quiet if automatic binary discovery fails.
- Reset lines follow the in-app reset time display setting when available (default: countdown).
- Text output uses ANSI colors when stdout is a rich TTY; disable with `--no-color` or `NO_COLOR`/`TERM=dumb`.
- Copilot CLI queries require an API token via config `apiKey` or `COPILOT_API_TOKEN`.
- OpenAI API charts require an Admin API key for organization costs/usage. Normal API keys can only use the legacy balance fallback.
- Claude Admin API charts require an Anthropic Admin API key (`sk-ant-admin...` or `ANTHROPIC_ADMIN_KEY`).
- Codex CLI `auto` tries the OpenAI web dashboard, then Codex CLI RPC/PTy; the app’s Codex `auto` path prefers OAuth when credentials are present, then CLI.
- Claude CLI `auto` tries web, then CLI PTY; the app’s Claude `auto` path prefers OAuth, then CLI, then web.
- Kilo text output splits identity into `Plan:` and `Activity:` lines; in `--source auto`, resolved CLI fetches add
  `Note: Using CLI fallback`.
- Kilo auto-mode failures include a fallback-attempt summary line in text mode (API attempt then CLI attempt).
- OpenAI web requires a signed-in `chatgpt.com` session in a supported browser or a manual cookie header. No passwords are stored; CodexBar reuses cookies.
- Safari cookie import may require granting CodexBar Full Disk Access (System Settings → Privacy & Security → Full Disk Access).
- The `openaiDashboard` JSON field is normally sourced from the app’s cached dashboard snapshot; `--source auto|web` refreshes it live via WebKit using a per-account cookie store.

## SSH sessions (macOS)

When the login keychain is locked, keychain-backed providers can fail over SSH while the app has fresh
numbers. Set `"shareUsageWithCLI": true` in `config.json` (off by default) and the app writes a private cache
(`~/Library/Application Support/Agent Bar/CLIUsageCache/usage.json`, `0600` in a `0700` directory) holding rate
windows (including extra quota rows) and fetch times, without credentials, costs, or account identity. Provider-supplied text such as reset descriptions and
window titles is stored as received. In a non-GUI session, when a default-account
fetch without `--source` hits a locked keychain and ends with a missing-credential or cookie-access error (for example
`No Claude session key found in browser cookies.`), `usage` and `cards` report the app's
numbers instead (at most one hour old) as `"source": "codexbar-app"` with `"ageSeconds"` (whole seconds since the app fetched them). Other failures (timeouts, parse errors, HTTP rejections), token
accounts, managed Codex accounts/profile homes, explicit account selections, and GUI sessions keep their normal behavior.
Future-dated, corrupt, incorrectly owned, non-private, and symlinked cache files are ignored. Disabling sharing removes
the file; providers that no longer have an eligible default-account snapshot are withdrawn on the next publication.

## Managed Codex accounts (macOS)

`agentbar codex-accounts list [--json]` lists managed account UUIDs, emails, an optional local alias,
and whether each readable saved identity matches the current system authentication. It never emits
tokens or private home paths.

`agentbar codex-accounts add [--label <text>] [--json]` signs in to a new Agent Bar-managed Codex home.
The optional label is a local alias of 1–128 Unicode scalars. It is not the provider workspace label
and it does not create an `accounts[]` mapping. Login instructions go to stderr. JSON prints one row
with `id`, `email`, a nullable `label`, and `isSystemAccount: false`. When several workspaces are
discovered, add keeps the exact authenticated workspace and refuses an unresolved choice.
Ctrl-C cancels the login, stops the Codex process, and removes the uncommitted home. No registry row is saved.

`agentbar codex-accounts remove <exact-uuid-or-email> --confirm [--json]` removes that managed account
and its private home. `--confirm` is required before any registry or filesystem access. The selector is
an exact UUID or an unambiguous email. A missing home still removes the registry row. If cleanup of the
quarantined home fails after the registry update, the command exits 0 and reports a cleanup warning.

`agentbar codex-accounts promote <exact-uuid-or-email> [--json]` explicitly promotes one managed account
to system authentication. Use the exact UUID when several accounts share an email. Promotion preserves
the current live credentials in their managed account (or imports that account) before publishing the
target's authentication through the private atomic writer. Missing, unreadable, conflicting, or
workspace-mismatched state fails without replacing live authentication. Participating app/CLI
account-store writers share a nonblocking process lock and report contention rather than waiting for
each other. The operating system releases the lock if a process exits or crashes; do not delete the
lock file. A changed live or selected managed auth file detected before replacement requires retrying
the operation. External writers do not share this lock.

Homes are direct UUID children of `~/Library/Application Support/Agent Bar/managed-codex-homes/`.
The registry is `~/Library/Application Support/Agent Bar/managed-codex-accounts.json` (schema v3).
Owned directories are mode 0700. The registry, lock and new regular files in a managed home are mode
0600. These commands do not change the mode of shared ancestors. They protect the default Codex home
and the ambient `CODEX_HOME`, including aliases. A separate managed copy of the same identity may be
removed. The promotion destination must be separate from every managed home, including aliases.

These commands do not change the app's display selection, rotate accounts automatically, or restart
existing Codex processes. Already-running processes may retain their old identity. There is no
`codex-accounts reauth` command. Add and remove do not read provider plugins or Agent Bar usage.
List, add, remove and promote use local account metadata only: they do not access Keychain, import
browser cookies, or make provider requests other than the scoped login that `add` runs.

| Exit | Meaning |
| --- | --- |
| 0 | Saved, including a reported post-commit cleanup warning |
| 1 | Login failure, cancellation, missing identity, unsafe deletion, or an unresolved workspace |
| 2 | The Codex executable is missing |
| 4 | Login timed out |
| 64 | Invalid syntax or label, missing `--confirm`, or an unknown or ambiguous selector |
| 69 | The registry is unreadable or the write failed |
| 75 | The managed registry lock is busy |

Promotion does not renew expired credentials. Reauthenticate that managed row from Settings. Ordinary
browser login remains available when device-code login is disabled.

Codex account list/status JSON exposes `creditBalance` (null when unknown). Text shows known balances.
The fixed low-credit threshold is 10 credits: balances strictly below it produce `credits-low`
warnings in recommend/guard/switch output for the current or target account, not in list/status output.
Credits never affect eligibility, ranking, quota floors or recommendations. A zero or low balance never blocks work.
Shared workspace balances are excluded.
