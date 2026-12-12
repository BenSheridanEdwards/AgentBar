---
summary: "Dashboard-v1 snapshot contract for one-shot CLI and HTTP clients, including serve auth and transport."
read_when:
  - "Building a dashboard or adapter against Agent Bar"
  - "Using agentbar dashboard from scripts"
  - "Configuring --token-file, --host, --allowed-host, or --web-ui"
  - "Reviewing the serve auth or transport security model"
---

# Dashboard v1 Snapshot

Agent Bar exposes one versioned, display-oriented snapshot contract through two transports:

```bash
# One JSON document on stdout, then exit
agentbar dashboard
```

```text
# Long-running HTTP endpoint
GET /dashboard/v1/snapshot
Authorization: Bearer YOUR_TOKEN
```

Both transports use the same producer and schema-v1 payload. The one-shot command starts no server and needs no token.

The dashboard and legacy reads require a bearer token with the `read` scope, including on loopback: `/health`,
`/accounts`, `/accounts/<id>`, `/usage`, `/cost`, and `/dashboard/v1/snapshot`. The same server also exposes the
[Agent Bar v1 API](openapi/agentbar-v1.yaml) for FLEET and agents, with scoped writes as described below.
Startup is refused when no token is configured, and the authorizer also fails closed. Tokens are accepted only
in the `Authorization` header; query parameters such as `token` and `access_token` are never accepted.
Authorization runs before config reads, provider work, or response-cache access.

Every response, including static assets and errors, carries `Cache-Control: no-store` and the security headers
[described below](#browser-security-headers). The HTTP server defaults to the machine's Tailscale IPv4 on port 8765;
local-only clients must select `--host 127.0.0.1` explicitly. Port precedence at startup is `--port`, then config
`serve.port`, then `8765`. The app-managed helper passes `--port`, so its setting wins.

## Agent Bar v1 API

FLEET uses `http://<mac's Tailscale IPv4>:8765/api/v1`, or a MagicDNS name explicitly allowed with
`--allowed-host`. Set `serve.port` to `8080` for the later port cutover; it is not the current default.
Create a token on each Mac with `agentbar tokens create --name fleet` and save the one-time output in FLEET's
secret store. This defaults to `read` only. The API uses the same AgentBarKit services and DTOs as the CLI.

| Operation | Required scope | Behavior |
| --- | --- | --- |
| `GET /api/v1/accounts`, `/api/v1/usage`, `/api/v1/chain`, `/api/v1/recommend`, `/api/v1/agents`, `/api/v1/leases`, `/api/v1/version` | `read` | Account policy, usage, recommendations, agent tiers, leases, and version. |
| `POST /api/v1/agents/register`, `/api/v1/agents/heartbeat`, `/api/v1/agents/unregister` | `agents:write` | Register, heartbeat or unregister an agent through the shared service. |
| `POST /api/v1/accounts/switch` | `accounts:switch` | Both dry run and apply require this scope before the body is validated or acted on. Omitted or false `apply` always means dry run. |
| `GET /api/v1/peers`, `/api/v1/events` | `read` | Deferred: `501 not-implemented` after authorization. |
| `GET /api/v1/peer/state` | `peer` | Deferred: `501` after authorization; an ordinary read token gets `403`. |
| `POST /api/v1/leases` | `accounts:switch` | Deferred lease claim: `501` after authorization. |

Read-only clients plan with `GET /api/v1/recommend`; FLEET's token receives `403` on writes, including a
switch dry run, or `429` when the rate budget is exhausted. It cannot register or switch accounts. Recommend does not heartbeat for a read-only principal;
an `agents:write` principal may heartbeat. Reads may still refresh provider credentials/caches, persist floor
latches, and evaluate post-check audit state; they do not authorize account switching or agent registration.

```sh
curl -sS -H "Authorization: Bearer $AGENTBAR_FLEET_TOKEN" \
  -H 'If-None-Match: "<etag>"' \
  'http://100.x.y.z:8765/api/v1/usage?role=executor&include=agents'
```

Omit `If-None-Match` on the first request. GET successes include an ETag of the redacted body; a matching
conditional request returns `304` with no body and the ETag. `Cache-Control: no-store` remains, so programmatic
clients retain ETags themselves. Usage includes `generatedAt`, so its ETag often changes without quota changes.
Poll no faster than `--refresh-interval` (default 60 seconds). V1 reads and agent writes share a usage cache;
applied switches fetch uncached usage. GET deadlines return `504 timeout`; shared fetches can complete for a
later retry. Write handlers run to completion. Nonempty agents/leases `since` cursors currently return
`410 cursor-expired`: refetch without `since`; an empty cursor returns 400. Cursor/revision fields are omitted
until delta support exists.

Every v1 and health response, including errors, uses one shared redactor, also used by account/agent/lease CLI
JSON. Emails, home paths and token-shaped text are scrubbed. Canonical Agent Bar account IDs remain; other
account identifiers become `redacted`. Validated avatars are preserved. Unmapped accounts appear as in the CLI
with `accountKey: null`.
Only an applied switch response to an `accounts:switch` principal preserves `env.CODEX_HOME`/`env.GROK_HOME`.
The legacy dashboard, `/accounts`, `/usage` and `/cost` keep their identity modes below; `--identity full` does
not disable v1 redaction.

`GET /health` requires `read` and returns `{"schemaVersion":1,"ok":true,"status":"ok","version":…}`.
`version` is a string or `null`; the legacy `status` field remains for older dashboards.
`GET /api/v1/version` returns `{schemaVersion, machine, version, apiVersion}` with API version `1.0.0-draft.5`.

## Built-in web UI

The web UI is **off by default**: authorized requests to `/` and `/icons/*` return `404`. Pass `--web-ui` to
enable these static assets. Like every route, they require a bearer token with `read` scope; an anonymous
request receives `401` with a JSON error rather than HTML or an icon. A plain browser tab cannot open the dashboard.
Browser access from the app’s Preferences, using a session mechanism and never a token in the URL, is planned
for a later release.

When loaded by an authenticated client, the page sends its data-request token in the `Authorization` header.
The token and snapshots live only in page memory. Reloading requires entering the token again and starts with no
saved account data. At load the page removes the legacy localStorage keys `codexbar.dashboardToken` and
`codexbar.lastSnapshot` from the current origin. It then fetches the config-only shell and streams concurrent
per-provider snapshot updates into the page as they finish. A snapshot `401` clears displayed data; signing out
clears both the in-memory token and snapshot.

Usage labels and bar widths follow the app's **Usage bars fill** preference through `host.usageBarsShowUsed`: `true`
shows used percentages; `false` shows remaining percentages. On macOS the server reads the preference for each request,
so changes apply without restarting `serve`. The default is remaining when no preference exists, including on Linux;
older server payloads without this field also use remaining. Earlier web dashboards always showed used
percentages. The numeric `usedPercent` and `remainingPercent` fields retain their existing meanings.

The **Usage display** control defaults to **Follow server**. **Used** and **Remaining** override labels and bar widths
only in this browser, persisted under `codexbar.dashboard.usageDisplay` in localStorage. Choosing **Follow server**
removes the override. Unknown values or unavailable storage fall back to the server preference on load; if saving
fails, selections still work for the current page. Warning and critical levels always use consumption, regardless
of display mode. This preference does not change the API payload, identity policy, or provider data.
The same control works for Linux servers and older server payloads without a host fill hint or remaining percentage;
**Follow server** still defaults to remaining, deriving it from consumption when needed. The control adds no external assets.

The UI uses the same transport as API clients: HTTP on an explicit loopback bind or over Tailscale. Tailscale
encrypts traffic between peers; Agent Bar does not terminate TLS itself.

## One-shot command semantics

- `agentbar dashboard` reads enabled providers from Agent Bar config, emits them in stable order, and carries configured
  ordering through each row's `display.sortKey`.
- Identity defaults to full account emails. Pass `--identity redacted` to hide email local parts. Provider failures stay
  in their rows without discarding healthy rows.
- `agentbar serve` differs on one point: without `--identity` it follows the app's "Hide personal information" setting
  per request, so the web UI matches the menu UI. `agentbar dashboard` always defaults to full identity.
- A valid full, partial, empty, or all-error snapshot exits `0`. Command-wide setup or encoding failure writes a
  diagnostic to stderr and exits non-zero without writing a substitute document to stdout.
- Stdout contains exactly one JSON document plus a trailing newline. `--pretty` changes formatting only;
  `--json-output` controls optional logs on stderr.
- `--timeout <seconds>` accepts `0...86400` and defaults to `30`; `0` disables the command deadline.
- The one-shot payload reports `host.refreshIntervalSeconds` as `0` because it has no response cache.
  `staleAfterSeconds` keeps the schema's 180-second minimum.
- Both transports include the fill preference in host metadata; one-shot snapshots resolve it when collected.

## Optional live multi-account snapshots

`agentbar serve --all-accounts` fetches visible Codex accounts/profile homes and configured token accounts into
`providers[].accounts[]`. Without this flag, managed Codex entries still come from saved metadata and usage as
specified below. One-shot `agentbar dashboard` keeps that saved-account behavior. Claude-swap remains authoritative
when enabled, including empty results and whole-adapter failures; unused Claude token accounts are not fetched.

Expanded snapshots default to no identity, neutral numbered account labels, and generic account/provider/adapter
errors, independently of the app privacy setting. This includes the selected provider row. `--identity full`
explicitly includes emails, aliases and error details. `--identity redacted` retains masked email domains and plan
labels, but keeps labels neutral and errors generic. Numbering follows discovery order; correlate accounts by ID.

Managed Codex IDs remain `codex-managed:<uuid>` in both modes and survive promotion to the live source. Token
accounts use persisted UUIDs. Other Codex IDs hash durable source metadata (normalized profile-home path or live
workspace ID); they never expose raw paths, emails, cache keys or credential fingerprints. Moving a profile home
changes its ID. An unmanaged live source without a workspace ID has a system-scope ID, not a person-specific ID.
These IDs are correlation handles, not an anonymity guarantee.

Each provider appears once; its top-level usage, identity, credits and error describe the selected account, with
first-discovered fallback only when no active account is identified. Account rows retain independent usage/errors;
a failed selected account is never replaced by a healthy sibling. Completed results survive a sibling reaching the
existing provider deadline. Unfinished accounts receive timeout errors without borrowing cached usage. More
accounts can take longer. Provider cost collection is unchanged and is not apportioned across accounts.

Unreadable inventory or missing configured token accounts produces the generic `Account list incomplete` warning
while retaining available rows. A represented failure or timeout is not missing inventory. Whole-adapter failure
omits `accounts`; a successful empty adapter response keeps `accounts: []`, with no token-account fallback.

The flag is startup-only, with separate response-cache keys and provider-operation fingerprints. Ordinary snapshots
keep their existing identity policy. `/usage` retains its existing Codex enumeration; `/cost`, authentication and
transport behavior are unchanged. No account creation, selection or credential-storage policy is added.

## Configuring the token

The default workflow creates a named token and lets `serve` discover its digest store:

```sh
agentbar tokens create --name fleet
agentbar tokens list --json
agentbar serve
# Revoke later; the next request using this token returns 401
agentbar tokens revoke --name fleet
```

Creation prints the raw `abt_` token exactly once; save it in the client's secret store. `create --json` includes
the one-time `token` alongside metadata. `list` never returns a token or digest. Tokens have no expiry unless
`--expires-in-days N` is supplied (`1...36500`). Use `--scope register` for `agents:write` and `--scope switch`
for `accounts:switch`; the wire names are accepted too. Repeated flags or comma-separated scopes combine them,
and every created token includes `read`. `peer` cannot be created yet. See [API tokens](cli.md#api-tokens) for
name rules, output shapes and exit codes.

The store is `~/Library/Application Support/Agent Bar/api-tokens/tokens.json`, containing SHA-256 digests and
metadata only. It has mode `0600` in a `0700` directory, with a `0600` lock file. Atomic writes occur under that
lock. Symlinked paths, hardlinks, wrong ownership/permissions and nonregular files are refused. The store is
bounded to 64 records and 64 KiB and has no Keychain dependency.

Alternative startup sources are supported:

```bash
# Generate 32 random bytes as a 64-character hexadecimal token without putting it in argv
export AGENTBAR_SERVE_TOKEN="$(openssl rand -hex 32)"
agentbar serve --identity redacted

# Local-only server with optional static dashboard assets (read bearer required)
agentbar serve --host 127.0.0.1 --web-ui --identity redacted
```

Use `agentbar serve --token-file /path/to/serve-token` for an explicit file. It must be a regular file owned by the
current user, with no group or other permissions (0600 or 0400), no symlinked path or hardlink, and at most
64 KiB. These checks apply to raw-token files and JSON files holding only digests, because editing a digest
file can grant access.

| Source | Scopes |
| --- | --- |
| `AGENTBAR_SERVE_TOKEN` | One `read` token named `env`. |
| Raw `--token-file` | One `read` token named `token-file`, from its first non-empty trimmed line. |
| JSON `--token-file` | As recorded. |
| Auto-loaded store | `read`, plus requested `agents:write` and/or `accounts:switch` from token creation. |
| App-managed helper's environment token | `read` only. |
| `tokens create --name fleet` | `read` only. |

- Raw tokens must contain at least 32 characters after trimming. Generate at least 32 random bytes; the minimum
  character count does not measure entropy.
- A JSON token file has `schemaVersion: 1` and a non-empty `tokens` array. Each record contains `name`,
  `digest: "sha256:<64 hex characters>"`, `scopes`, ISO-8601 `createdAt`, and optional `expiresAt`. It stores no raw
  token. Known wire scopes are `read`, `agents:write`, `accounts:switch`, and `peer`. CLI aliases do not appear in
  digest files. The auto-loaded store uses the same format and permits an empty `tokens` array after revocation.
- Environment and file records may be combined. Names and digests must be unique across both sources. Invalid
  startup records or unknown scopes refuse startup. Store records duplicating a startup name or digest are dropped
  with a warning; the startup record remains authoritative.
- `--dashboard-token` is rejected because it exposes the token in process arguments. `CODEXBAR_DASHBOARD_TOKEN`
  is ignored; it is not a fallback.
- Environment and explicit token files are startup snapshots; change the source and restart to rotate them.
  The auto-loaded store is checked on every request and reloaded when it changes, so creation and revocation
  take effect on the next request. An unreadable/corrupt store disables its tokens while valid startup tokens
  continue working. Pointing `--token-file` at the store loads it once and retains live reload.

The digest document has this shape (the digest below is a placeholder, not a usable record):

```json
{
  "schemaVersion": 1,
  "tokens": [
    {
      "name": "fleet",
      "digest": "sha256:<64 hex characters>",
      "scopes": ["read"],
      "createdAt": "2026-10-24T09:00:00Z",
      "expiresAt": null
    }
  ]
}
```

The app-managed server's separate token remains in Agent Bar's Keychain item and reaches the helper through
`AGENTBAR_SERVE_TOKEN`; saved HTTP server JSON excludes the token. Legacy JSON tokens are removed only after a
successful migration to the Keychain. This environment token grants only `read`; the helper also auto-loads the
scoped file store described above.

## Bind policy and transport

The default is `--host tailscale`, port `8765`. Auto-detection requires exactly one IPv4 address in `100.64.0.0/10`
on a `utun*` interface on macOS or a `tailscale*` interface on Linux. If none is found, startup fails with guidance
to start Tailscale or select loopback. If multiple addresses are found, pass the intended address explicitly.

`--port` overrides `serve.port` in the resolved Agent Bar config, which otherwise defaults to `8765`. Config
ports must be integers in `1...65535`; invalid values or an unreadable config fall back to `8765` with a warning
when no flag overrides them. The listening message identifies the source. `serve.bind` and `serve.webUI` are
reserved and ignored; use `--host` and `--web-ui`.

| `--host` value | Behavior |
| --- | --- |
| `tailscale` (default) | Auto-detect one Tailscale IPv4 address. |
| An explicit `100.64.0.0/10` address | Must be assigned to a matching Tailscale interface on this machine. |
| `localhost` or `127.0.0.0/8` | Explicit local-only bind; `localhost` resolves to `127.0.0.1`. |
| Wildcard, LAN, link-local, other public addresses, or IPv6 | Refused. |

A Tailscale bind accepts `Host` headers for its bound IPv4 and loopback names. Add repeatable
`--allowed-host mini.tail1234.ts.net` options for MagicDNS names clients will use. Names must contain only ASCII
letters, digits and hyphens separated by dots, with no scheme, port or path; they are normalized to lowercase.
A loopback bind accepts only loopback Host values and rejects `--allowed-host`. Other Host values receive `403`.
`--allowed-host` changes the Host allowlist, not which interface receives connections.

`--allow-plain-http` is accepted only for compatibility: it is a no-op with a deprecation notice, and never permits
a wildcard or LAN bind. HTTP over Tailscale relies on the overlay's encryption; Agent Bar itself has no TLS.
Restrict tailnet access to intended clients and do not expose the listener through public forwarding or Funnel.
Environment variables and private token files still depend on the security of the local account.

Read-token holders can read legacy account metadata, usage and costs. Pin `--identity redacted` when full
identity is not needed instead of relying on the app's privacy setting, which can change while the server runs.
Redaction retains email domains and plan labels; it is not an anonymity guarantee. The server compares the
presented SHA-256 digest against every configured record with constant-time digest comparison.

## Browser security headers

Every HTTP response, including icons, auth failures, `404`, `405`, `429`, and parser errors, includes:

```text
Cache-Control: no-store
X-Content-Type-Options: nosniff
X-Frame-Options: DENY
Referrer-Policy: no-referrer
Cross-Origin-Resource-Policy: same-origin
```

Data and error responses use this Content Security Policy:

```text
default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'
```

The enabled dashboard HTML instead allows its exact inline script and style through SHA-256 hashes computed from
the rendered content, same-origin images plus `data:` images, and same-origin fetches. It retains
`default-src 'none'`, `frame-ancestors 'none'`, `base-uri 'none'`, and `form-action 'none'`, with no `unsafe-inline`
or external assets. Only the non-sensitive usage-display preference persists in localStorage.
HTML also carries `Cross-Origin-Opener-Policy: same-origin`.

## Auth failures and rate limits

Missing or malformed credentials produce:

```text
HTTP/1.1 401 Unauthorized
WWW-Authenticate: Bearer
Cache-Control: no-store
Content-Type: application/json; charset=utf-8

{"schemaVersion":1,"error":"unauthorized"}
```

A wrong or expired token also returns `401`, with `WWW-Authenticate: Bearer error="invalid_token"`. A valid token
without the route's scope returns `403` while its rate budget remains, with
`{"schemaVersion":1,"error":"insufficient-scope","requiredScope":"read"}` for reads, or
`requiredScope: "agents:write"`, `"accounts:switch"`, or `"peer"` for the corresponding route.
These responses also carry the browser security headers above.

Authenticated requests, including `403 insufficient-scope` refusals, share a budget per token name and the
route’s required scope: reads, agent writes and peer operations allow a burst of 20, refilling at 10 requests
per second. Switch-scoped requests, including dry runs, allow a burst of 1, refilling at 1 request per second.
Failed authentication has a separate budget per source IPv4: a burst of 10, refilling one attempt every six seconds. An exhausted source-address budget is checked before token
authorization, so even a valid token from that address
must wait. The address comes from the socket, not forwarded headers.

An exhausted budget returns `429 Too Many Requests`, `Retry-After: <seconds>` (rounded up), and
`{"schemaVersion":1,"error":"rate-limited"}`. Clients should wait for the indicated delay before retrying. These
limits bound request floods; they do not add a socket send timeout or eliminate slow-client availability risks.

## V1 request and error contract

POST requires a single decimal `Content-Length`; implemented write routes require `Content-Type: application/json`
with optional `charset=utf-8`. The transport rejects lengths over 64 KiB before reading the body;
register/heartbeat accept 64 KiB while unregister/switch accept 16 KiB. Transfer encoding and GET bodies are refused. A valid
`Expect: 100-continue` receives one interim response. JSON must be a UTF-8 object with no BOM, unknown keys,
invalid field values, or nesting beyond six levels; each string is capped at 48 KiB and field limits still apply.
Duplicate JSON keys are not separately detected. Unknown, duplicate and empty query parameters are refused.
Implemented POST handlers require a supplied `Origin` to equal `http://<Host>`; the server grants no CORS access.
Deferred lease claims return 501 before handler-level body validation; transport framing still applies.
Unsupported methods, including HEAD and OPTIONS, return `405` with `Allow`; unknown paths return `404` before authorization.

V1, health and transport errors use `{schemaVersion: 1, error, detail?, requiredScope?}`. Switch policy refusals
instead return the documented `SwitchResult` with `refusal` at status `409`, `422` or `503`; the switch route's
`409`/`503` responses may also carry an ordinary error. Legacy route-specific errors retain their existing
`{error}` shape. A `304` has no body.

| Status | Code or response | Client action |
| --- | --- | --- |
| 400 | `invalid-request`, `unsupported-transfer-encoding` | Correct query, framing or JSON fields. |
| 401 | `unauthorized`, with `WWW-Authenticate` | Supply a valid unexpired token. |
| 403 | `insufficient-scope`, `origin-forbidden`, `forbidden-host` | Use the required scope or correct Origin/Host. |
| 404 | `not-found`, `unknown-agent` | Correct the route or registration. |
| 405 | `method-not-allowed`, with `Allow` | Use a documented method. |
| 409 | `registry-busy`, `registry-full`, or switch conflict | Inspect the error/refusal; busy locks include `Retry-After: 1`. |
| 410 | `cursor-expired` | Refetch agents/leases without `since`. |
| 411 | `length-required` | Supply `Content-Length`. |
| 413 | `payload-too-large` | Reduce the request body to the route's limit. |
| 415 | `unsupported-media-type` | Send JSON with the accepted content type. |
| 422 | Switch policy refusal (`SwitchResult`) | Inspect `refusal` before planning another switch. |
| 429 | `rate-limited`, with `Retry-After` | Wait for the indicated delay. |
| 500 | `internal-error` | Treat the response as unavailable. |
| 501 | `not-implemented` | Peers, peer state, events and lease claim are deferred. |
| 503 | `config-unavailable`, `usage-unavailable`, `registry-unavailable`, or switcher/adapter refusal | Resolve unavailable state before retrying. |
| 504 | `timeout` | Retry after the shared fetch has had time to finish. |

## Account discovery

`GET /accounts` returns a separate, metadata-only inventory. It includes configured provider token
accounts and saved managed Codex accounts, including disabled providers. It does not enumerate system
auth, profile homes, or external account integrations. `GET /accounts/<id>` returns exactly one list
entry. IDs are stable opaque strings scoped to their source and provider; clients must URL-encode
them and must not parse their format.

```json
{
  "schemaVersion": 1,
  "accounts": [
    {
      "id": "<opaque-id>",
      "provider": "codex",
      "source": "codex-managed",
      "label": "Example Workspace",
      "active": true,
      "identity": { "accountEmail": "user@example.com" }
    }
  ]
}
```

`source` is `codex-managed` or `token-account`. Token accounts omit `identity`; managed Codex accounts
can include `identity.accountEmail`. `active` reflects the configured selection within that provider
and source, not credential validity, provider enablement, or the system Codex account.
An empty inventory returns `accounts: []`; an unknown ID returns `404` with
`{"error":"account not found"}`. Unreadable or unsupported stores return a generic `500` error
without exposing paths or silently returning an incomplete inventory.

These endpoints require the same `read` bearer scope as `/usage` and `/cost` on every bind; authorization runs
before storage is read. All account responses, including errors, carry `Cache-Control: no-store`.
Each request reads current config and managed-account metadata without collecting usage, accessing
managed credential files, migrating storage, or changing selections. Tokens, cookies, private paths,
credential fingerprints, and provider-internal account/workspace identifiers are excluded.

The existing `--identity full|redacted` setting applies. With no flag, `serve` follows the app's
**Hide personal information** setting per request. Redacted discovery replaces all arbitrary labels
with generic account placeholders and email local parts with `redacted`, retaining email domains.
IDs stay the same in both modes. This inventory is separate from dashboard account rows, which may
also include saved usage and adapter errors.

## Serve semantics

Snapshot requests share the serve cache and coordination machinery used by `/usage` and `/cost`:

- Responses are cached for `--refresh-interval` seconds, keyed by the loaded provider config, so toggling providers does not require a restart.
- Usage, cost, and dashboard response keys include the resolved identity mode, so a cached full-identity body
  cannot be replayed after switching to redacted. Dashboard keys also include the usage-bar fill preference.
- Concurrent cache misses coalesce into one fetch; `--request-timeout` bounds each request with `504 Gateway Timeout`.
- Slow builds keep running past the request deadline; the finished result is committed to the response cache and handed to any same-config request already waiting, so a 504 first load self-heals on retry (the built-in web UI retries automatically).
- Authorization and rate limits are checked before the cache, so unauthenticated requests can neither warm nor read it.
- `read` is an API permission, not a promise of side-effect-free collection. Normal usage fetches can refresh
  credentials, write caches, or invoke provider helpers. The metadata-only account routes and snapshot shell avoid
  those provider fetches.

The same identity setting also covers legacy `/usage` and `/cost` responses. Redacted usage removes account labels
and organizations, masks email local parts, removes the OpenAI dashboard email, and scrubs email-shaped text in
diagnostics and errors. Redacted cost removes project/source paths and scrubs email-shaped text in their names;
ordinary project names remain visible. This is not a general secret scrubber for arbitrary provider error text.

`/health` retains the legacy `{"status":"ok","version":"…"}` shape (version when available). The proposed
`{ok, version}` contract in [the draft v1 OpenAPI spec](openapi/agentbar-v1.yaml) belongs to the later API work.

### Snapshot query parameters

- `provider=<id>` returns a snapshot containing only the selected enabled provider row. Unknown providers return
  `400`; a selection containing only disabled providers returns `403` with `{"error":"provider not enabled"}`.
  `all` and `both` intersect their provider sets with enabled providers. This boundary also applies to `/usage` and
  `/cost`; it does not filter the metadata-only `/accounts` inventory. Tokens have no per-provider restrictions.
- `detail=full` is the default and returns the complete snapshot. `detail=shell` returns schema-v1 host metadata plus config-derived provider rows containing only `id`, `name`, `enabled`, and `display`; it performs no provider fetches or cost scans. Other detail values return `400`.
- `detail=shell&provider=<id>` is supported and returns the config-only shell for that provider.

### Stale responses and background refresh

After a fresh usage or cost cache entry expires, `agentbar serve` may answer immediately with its last-good response while rebuilding that same route and configuration in the background. Dashboard snapshots instead wait for a rebuild after the normal refresh interval, including when returning to a previously cached used/remaining mode. Concurrent refresh triggers still coalesce, and a slow rebuild commits even if it outlives the initiating request deadline. Failed rebuilds retain the existing bounded last-good fallback. Clients can use `generatedAt` together with `staleAfterSeconds` to decide how to present freshness. Caching is disabled when `--refresh-interval 0`.

## Payload

The snapshot is a stable display contract, not a raw dump of provider internals. Without `--all-accounts`, identity defaults to full account emails and plan labels. Pass `--identity redacted` to replace email local parts with `redacted` while keeping domains and plan labels. On `agentbar serve` an absent `--identity` follows the app's "Hide personal information" setting instead of the full default.

```json
{
  "schemaVersion": 1,
  "generatedAt": "2026-07-16T12:00:00Z",
  "staleAfterSeconds": 180,
  "host": {
    "codexBarVersion": "0.37.2",
    "refreshIntervalSeconds": 60,
    "usageBarsShowUsed": false
  },
  "providers": [
    {
      "id": "codex",
      "name": "Codex",
      "enabled": true,
      "source": "oauth",
      "status": {
        "level": "ok",
        "label": "Operational",
        "updatedAt": "2026-07-16T11:59:00Z"
      },
      "identity": {
        "accountEmail": "user@example.com",
        "plan": "Pro 20x"
      },
      "windows": [
        {
          "kind": "session",
          "label": "Session",
          "usedPercent": 28,
          "remainingPercent": 72,
          "resetAt": "2026-07-16T17:15:00Z"
        }
      ],
      "credits": {
        "remaining": 112.4,
        "unit": "credits"
      },
      "cost": {
        "todayUSD": 1.04,
        "last30DaysUSD": 18.22
      },
      "display": {
        "accentColor": "#49A3B0",
        "sortKey": 0,
        "priority": "normal"
      },
      "error": null,
      "updatedAt": "2026-07-16T11:59:45Z"
    }
  ]
}
```

### Multi-account providers

When the claude-swap integration is enabled, the Claude provider row additionally includes an `accounts` array. This
is an additive schema-v1 extension: other provider rows and Claude rows without the integration keep their existing
shape. An account's `label` preserves its alias or disambiguated email/organization label, falling back to its slot label. The web dashboard prefers this projected label over the raw identity email; `identity` is present
whenever claude-swap reports an email, independently of whether that account's usage fetch succeeds. Both fields follow
the dashboard identity mode: full by default, or redacted with `--identity redacted`.
When managed Codex accounts exist, the Codex row uses the same array on both `agentbar dashboard` and
`GET /dashboard/v1/snapshot`. Entries follow the managed account store's order and have stable
`codex-managed:<uuid>` IDs, independent of email, workspace labels, and the current selection. `active` identifies
the managed account selected in Agent Bar config; system and profile-home selections leave all managed entries inactive.
The ambient Codex row remains available separately.

Codex account windows, pace, plan, and `updatedAt` come from the app's last saved account usage, matched to the
managed UUID, email, and selected workspace. This projection reads only account metadata and saved usage: it does
not read credentials, refresh accounts, or switch authentication. Missing or mismatched usage leaves the account
visible with empty windows, null pace/update time, and an account-local diagnostic. Saved refresh failures use a
fixed diagnostic instead of exporting raw errors that may contain private paths. Refresh the account in Agent Bar
to update its saved usage. No managed accounts means no `accounts` field. The shared identity mode applies to every
account email and label, including email addresses embedded in workspace labels.

A failure limited to one account stays in that account's `error`; a failure of the whole adapter sets `accountsError`
while leaving the ambient provider row intact.
The web dashboard retains local spend totals and the daily chart once per provider group, with provider diagnostics labeled separately. Account cards keep their own usage and errors; ambient account credits are not presented as shared balances.

```json
{
  "id": "claude",
  "identity": { "accountEmail": "user@example.com", "plan": "Max" },
  "windows": [{ "kind": "session", "label": "Session", "usedPercent": 20, "remainingPercent": 80, "resetAt": "2026-07-16T17:00:00Z" }],
  "accounts": [
    {
      "id": "claude-swap:2",
      "label": "personal@personal.example",
      "active": true,
      "identity": { "accountEmail": "personal@personal.example", "plan": null },
      "windows": [
        { "kind": "session", "label": "Session", "usedPercent": 40, "remainingPercent": 60, "resetAt": "2026-07-16T17:00:00Z" },
        { "kind": "weekly", "label": "Weekly", "usedPercent": 60, "remainingPercent": 40, "resetAt": "2026-07-18T12:00:00Z" },
        { "kind": "claude-weekly-scoped-fable", "label": "Fable only", "usedPercent": 33, "remainingPercent": 67, "resetAt": "2026-07-18T12:00:00Z" }
      ],
      "pace": {
        "primary": { "stage": "ahead", "deltaPercent": 20, "expectedUsedPercent": 20, "willLastToReset": true, "etaSeconds": null, "runOutProbability": null, "summary": "20% in deficit | Expected 20% used | Lasts to reset" },
        "secondary": { "stage": "ahead", "deltaPercent": 31, "expectedUsedPercent": 29, "willLastToReset": false, "etaSeconds": 144000, "runOutProbability": null, "summary": "31% in deficit | Expected 29% used | Runs out in 1d 16h" }
      },
      "error": null,
      "updatedAt": "2026-07-16T12:00:00Z"
    },
    {
      "id": "claude-swap:1",
      "label": "expired@example.com",
      "active": false,
      "identity": { "accountEmail": "expired@example.com", "plan": null },
      "windows": [],
      "pace": null,
      "error": "Token expired. Switch to this account in claude-swap to refresh it.",
      "updatedAt": null
    }
  ]
}
```

A managed Codex entry in redacted mode (other account fields use the same shapes as above):

```json
{
  "id": "codex-managed:9e122a52-b3db-4a7e-a7a7-c3b8fc9d01e9",
  "label": "redacted@example.com — Work",
  "active": true,
  "identity": { "accountEmail": "redacted@example.com", "plan": "Plus" },
  "windows": [{ "kind": "session", "label": "Session", "usedPercent": 40, "remainingPercent": 60, "resetAt": "2026-10-04T17:00:00Z" }],
  "pace": null,
  "error": null,
  "updatedAt": "2026-10-04T12:00:00Z"
}
```

## Fields

- `schemaVersion`: Dashboard API schema version.
- `generatedAt`: Snapshot generation timestamp.
- `staleAfterSeconds`: Client-side staleness hint.
- `host.codexBarVersion`: Agent Bar version when available; the legacy field name is retained.
- `host.refreshIntervalSeconds`: HTTP response cache interval, or `0` for the one-shot command.
- `host.usageBarsShowUsed`: Display hint for usage labels and bar widths (`true`: used; `false`: remaining). Defaults
  to false when the app preference is absent. This is an additive schema-v1 field; raw quota percentages do not change.
- `providers[].id`: Provider identifier.
- `providers[].name`: Provider display name.
- `providers[].enabled`: Whether the provider is enabled in Agent Bar config.
- `providers[].source`: Source used for the provider data.
- `providers[].status`: Provider service status when available (`level`: `ok` | `warning` | `critical` | `unknown`).
- `providers[].identity`: Account email and plan label, or `null`; the email local part is hidden only in redacted mode.
- `providers[].windows`: Session, weekly, tertiary, or provider-specific rate windows. Antigravity drops its
  duplicated representative rows here and emits one row per quota bucket instead.
- `providers[].windows[].idle`: `true` when a display client should skip the row, because the window belongs to a
  model family that reports no usage. The key appears only when it is `true`, so a payload with no idle window keeps
  its previous shape. This is an additive schema-v1 extension. A client that wants every window, such as a script or
  an adapter, ignores the key and keeps the row. The built-in web UI drops these rows so the page matches the app
  menu, which hides an untouched Antigravity model family. Only the producer can set this: a zero `usedPercent` also
  stands for a lane whose usage the provider never reported, and the payload does not carry that distinction.
- `providers[].credits`: Remaining credits or balance when available.
  Grok's purchased wallet is currently exposed by `agentbar usage --provider grok --json` and `/usage` as
  `usage.providerCost.balance` with `currencyCode: "USD"`, not by this dashboard projection. It is separate from
  the included quota: zero is a known balance, absence is unknown, and balance-only `used`/`limit` values of zero
  do not establish spend or a budget. See [Grok](grok.md#purchased-credits-in-cli-json).
- `providers[].cost`: Local cost data when available, otherwise a provider's reported 30-day USD history.
  Reported history preserves its aggregate, including a known zero, and leaves `todayUSD` null because its day
  boundaries may differ from the host's local calendar. OpenRouter Activity covers completed UTC days; it must
  not become local "Today" merely because a daily date string matches. Unsupported currencies or history-window
  lengths remain unavailable in these USD/30-day fields. Existing local cost rows retain precedence.
- `providers[].display`: UI hints for ordering and coloring.
- `providers[].error`: Provider error payload when the latest fetch failed.
- `providers[].updatedAt`: Best-known update timestamp for the provider row.
- `providers[].accounts`: Ordered local multi-account entries when an integration supplies them; an enabled claude-swap source
  with no accounts emits `[]`; Codex omits the field when no managed accounts exist.
  - `id`: Stable source and slot identifier, such as `claude-swap:2` or `codex-managed:<uuid>`.
  - `label`: Projected alias or disambiguated email/organization label, otherwise a slot label such as `Account 2`; follows the dashboard identity mode and is preferred for display over `identity.accountEmail`.
  - `active`: Whether this is the source's active account.
  - `identity`: Account email even when usage is unavailable; otherwise `null`. Claude-swap has a `null` plan;
    Codex includes the saved plan when available. The email local part is hidden only in redacted mode.
  - `windows`: Account-local session, weekly, and scoped windows in the same shape as `providers[].windows`.
  - `pace`: Account-local primary, secondary, and tertiary pace values when computable. Each pace value contains
    `stage`, `deltaPercent`, `expectedUsedPercent`, `willLastToReset`, `etaSeconds`, `runOutProbability`, and `summary`.
  - `error`: Account-local diagnostic, or `null`.
  - `updatedAt`: Account snapshot update timestamp, or `null`.
- `providers[].accountsError`: Whole-adapter diagnostic when account collection fails; `accounts` is then absent and
  the ambient provider data remains available.
- `providers[].warnings`: Optional array of fixed partial-data codes, such as
  `["model-breakdown-unavailable"]`. This additive schema-v1 field is omitted when there is no warning and from shell
  rows. Claude emits this code when its CLI reports an unavailable per-model breakdown: session and all-model weekly
  windows remain usable, and the missing model-specific window must not be read as an account without that limit.
  The code disappears after a successful breakdown. Provider notice text is never included, in any identity mode.
