# Claude usage backoff and fleet boundary

Agent Bar treats Anthropic usage throttling as an account deadline. A 429 or 503
`Retry-After` (seconds or an HTTP date) and claude-swap's `usageRetryAt` must be
honored before another OAuth usage request. The local app, CLI and serve process
share `claude-usage-backoff.json` in the Agent Bar state directory, protected by
a process-shared lock and atomic writes. Only hashed account/token identifiers,
deadlines and retry counters are persisted; the manual refresh action does not
override them.
Opaque list commands cannot identify every account before starting, so any
active local Claude deadline conservatively pauses the whole external list
command. Retained rows remain separate and do not assert the current live login.
This cannot prevent requests made by T3 Code, cswap's own collector, another
unmodified Agent Bar installation, or other clients.

The shared `claude-usage-backoff.json` uses private atomic writes and a process
lock. It stores hashed identifiers, deadlines and failure counts, never raw
tokens or email. Only a profile returned for the actual OAuth token establishes
its account aliases; current plaintext CLI login metadata cannot prove the owner
of a cached token. Unattributed credentials conservatively honor all potentially
matching deadlines. The opaque Claude CLI and swap list commands honor every
active deadline because their selected accounts cannot be proven before launch.
This can defer unrelated accounts temporarily. Missing/invalid Retry-After uses
exponential delays starting at 60 seconds, with jitter, capped at one hour.
Incoming deadlines must be finite and no more than 24 hours ahead. Implausible
server or adapter deadlines use the bounded fallback; implausible persisted and
peer deadlines are dropped. Peer deadlines must also fit within 24 hours of the
snapshot's measurement time, so re-importing an old saved snapshot cannot renew
an unreasonable delay. Successful in-flight responses cannot clear a later
deadline recorded by another process.

Checks prevent later guarded requests. Requests or opaque subprocesses already
started before a deadline was published can finish; this is not request
coalescing or a fleet lease. If atomic deadline publication fails, a sticky
in-process deadline protects that process's readers and preserves the typed
cooldown result. That deadline remains process-local unless a later record
successfully publishes it, and is lost on restart if it was never published.
Corrupt JSON is quarantined and the last valid in-process state is retained while
storage recovers. Storage failures do not turn a valid usage response into an
error. Old successful entries are pruned; alias-only registrations remain so
token rotation does not lose a known account association.

## What this change shares

The service account observation and inventory carry an optional `usageRetryAt`
absolute UTC date. Authenticated `GET /api/v1/accounts` includes that metadata;
`GET /api/v1/usage` includes the deadline together with last-known quota windows,
`measuredAt` and `measuredBy`. The API's `usageFresh` collection status remains
false while its account has an active usage deadline. Routing eligibility and
floor latches use measurement age separately: a recent reading remains usable
during backoff, and expires at the existing freshness limit. Older documents
without the optional field remain decodable. Clients must validate deadlines
before merging by maximum rather than overwrite a later local deadline with an
earlier or absent remote deadline.

The existing opt-in CloudKit account snapshots also carry the optional deadline.
They publish and import deadlines by normalized Claude account email when the
snapshot includes a usable identity. Importing a deadline updates the same local
backoff store used by the OAuth fetcher. Snapshot reads do not contact Anthropic.
The current CloudKit payload requires a usage snapshot, so an account that has
never produced usage cannot publish a deadline through that channel; its
versioned API account metadata can still carry the deadline. CloudKit remains an
asynchronous display/snapshot channel, not a distributed lock: delivery delay and missing identity mean it cannot guarantee one poller.

## Why automatic single-poller ownership is deferred

This branch has no HTTP peer client or peer directory implementation. The
versioned `/api/v1/peers` and `/api/v1/peer/state` routes return 501 after their
normal authentication checks; peer config in the architecture document is a
future contract, not an active polling configuration. `FleetAccountMenuProjection`
consumes CloudKit snapshots for display only. The older `CLIServeAccounts`
discovery route is metadata-only, separate from the versioned service API.

The existing server credential mechanisms are `AGENTBAR_SERVE_TOKEN`, a private
regular `--token-file` (raw bearer or schema-versioned records), and the local
API-token digest store. FLEET's outbound `AGENTBAR_FLEET_TOKEN` is documented as
coming from FLEET's secret store. No implemented Agent Bar outbound secrets-file
reference exists to reuse here. This change does not read that secret store,
copy bearer tokens, enable peer traffic, change Tailscale, or alter either Mac's
configuration.

## Follow-up design

1. Add an opt-in peer directory with stable machine IDs, base URLs, explicit
   owner overrides keyed by fleet account key, and a reference to the existing
   private outbound bearer file. Reuse the checked private-file reader and never
   place bearer values in config, logs, errors, argv or snapshots.
2. Verify that each fleet account key names the same principal on both Macs
   before importing usage (the architecture's principal-fingerprint contract).
   Local slot numbers and token-account UUIDs alone are not fleet identities.
3. Elect the configured owner, otherwise the machine with that account's live
   login; break ties by the lexicographically lowest machine ID. Publish the
   election inputs and owner identity in snapshots. Both Macs must use the same
   membership and ownership rules.
4. Make nonowners request authenticated cached account snapshots from the owner.
   A peer GET must not recursively initiate another peer GET or become an extra
   upstream poller. Preserve original measurement time and source. Merge imported
   deadlines into the local store before considering any local request.
5. Persist the first peer-unreachable time. Permit takeover only after a
   configured outage threshold (proposed default five minutes) and after the
   merged deadline. Successful peer contact resets the outage timer. Restarting
   either CLI or app must not reset this threshold. Authentication errors and
   identity mismatches fail closed rather than count as an unreachable owner.
6. Add fake-clock and fake-HTTP tests for competing live owners, deterministic
   tie-breaking, two process readers, restart, stale snapshots, identity mismatch,
   outage threshold, recovery, and rate-limit propagation. Partitioned networks
   still need a lease/fencing design if strict one-poller behavior is required.

Automatic HTTP snapshot consumption, deterministic ownership, outage takeover,
and fleet-wide single-poller enforcement are **not implemented by this change**.

## Reader inventory

- **Direct OAuth transport:** `ClaudeOAuthUsageFetcher.fetchUsage` is the only
  Agent Bar transport for `https://api.anthropic.com/api/oauth/usage` (including
  the optional inventory query and its compatibility retry). It is reached by
  `ClaudeUsageFetcher.OAuthExecutor`, then `ClaudeOAuthFetchStrategy` in the
  shared provider pipeline. The profile, Claude web organization usage, and
  Admin API endpoints are separate endpoints.
- **App:** `UsageStore+Refresh` runs that pipeline for startup, scheduled,
  background/recovery and manual refreshes. Token-account fan-out in
  `UsageStore+TokenAccounts` uses the same pipeline. Claude provider settings
  reconciliation also schedules the optional swap reader. Switching a swap
  account reconciles the ambient provider and swap rows through these paths.
- **Opaque owner CLI:** `ClaudeCLIFetchStrategy` / `ClaudeUsageFetcher` can
  launch Claude's `/usage` probe explicitly or as a fallback. That subprocess
  may make its own usage request; Agent Bar checks shared backoff before
  launching it and records CLI rate-limit failures in the shared store too.
  A typed rate-limit result is terminal, including for manual refresh. The debug
  panel (`UsageStore+ClaudeDebug` → `debugRawProbe`) uses the same guarded PTY
  probe; the noninteractive direct CLI probe is guarded too.
- **Widgets:** timeline providers only read `WidgetSnapshotStore`; they neither
  call Anthropic nor launch the swap reader. The app writes their snapshots.
- **CLI usage:** `CLIUsageCommand.fetchSingleProviderUsageOutput` can read the
  swap list for Auto's active account, otherwise it uses the provider pipeline.
  Explicit OAuth/token-account selections reach the direct transport; explicit
  CLI selection reaches the guarded owner CLI probe.
- **Account CLI / versioned serve API:** `CLIAgentBarUsageSource` collects live
  accounts through swap or the provider pipeline. This serves account status,
  selection/check operations, and the AgentBar service backing `/api/v1/accounts`
  and `/api/v1/usage`. The MCP stdio read/selection tools use that same backend
  and collection boundary. Cached mode reads local retained snapshots.
- **Legacy serve and dashboard:** `/usage` uses `serveUsageOutput` and the same
  CLI usage pipeline. `/dashboard/v1/snapshot` and the dashboard CLI additionally
  call `DashboardSnapshotProducer.collectAccounts`, which reads swap rows.
  The legacy `/accounts` discovery route only reads metadata.
- **Every swap list caller:** `UsageStore+ClaudeSwapRefresh` (app refresh,
  settings startup and post-switch reconciliation), `CLIUsageCommand`,
  `CLIClaudeSwapCards` (cards CLI), `CLIDashboardCommand` (dashboard and serve),
  `CLIAgentBarUsageSource+Collection` (live account/API reads),
  `LiveAccountResolver` (mapped live identity), and `ClaudeSwapSwitcher`
  (switch validation/reconciliation). They all converge on
  `ClaudeSwapAccountReader.readAccountList`; the tcr adapter uses that same
  reader with its own fixed list arguments. Retained usage reads additionally
  occur through `ClaudeSwapRetainedUsageStore` in app/CLI/dashboard/API consumers.
- **Cost/history only:** the Claude cost scanner reads local session logs,
  including known swap profile roots. It does not fetch OAuth quota usage.

The inventory covers code in this repository. It does not claim control over
requests initiated independently by cswap, T3 Code or Claude Code.

## Adapter and presentation limits

A validated successful switch transaction does not become a failed observation
just because its follow-up usage list is backed off. Handoff and live-slot
resolution still require fresh adapter evidence; retained slot metadata cannot
prove which credential is live. The current adapter offers no usage-free status
query, so these operations remain unavailable during backoff. Retained rows do
not claim an active login, and the menu keeps the no-active-account notice visible.

Ambient refresh still waits for the adapter read to import its deadlines before
starting OAuth. This preserves the throttle boundary at the cost of waiting for
a slow adapter's existing timeout. Parallel collection would reopen the race
that this ordering prevents.

App retry text follows the user's short time format and includes a date when
needed. CLI retry text uses a fixed UTC date and time. Fleet device and age
provenance remains visible on the secondary last-known-usage line during backoff.
