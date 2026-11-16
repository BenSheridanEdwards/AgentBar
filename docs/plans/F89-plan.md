# F89: Claude session semantics and stale readings

Preserve ClaudeUsageFetcher’s weekly fallback in primary: menu bar, widgets and pace depend on that storage convention. The bug is treating a storage slot as a semantic session. CLI text and rateWindowLabels currently use the default Session label, and AccountObservationMapper assigns rules.primaryKind (.session) without checking the actual duration.

Add a shared semantic resolver for Claude: primary is a session only for the five-hour duration; a weekly fallback remains weekly. Text explicitly reports Session: not reported; JSON labels primary Weekly. Bridge maps that primary to weekly and avoids duplicate weekly samples when secondary represents the same window. Keep identity and fetcher selection unchanged.

Reuse AgentBarKit AccountPolicy.maxUsageAgeSeconds (default 600) and BindingWindow.usageFresh semantics. Inject now at rendering/payload boundaries. Add additive freshness metadata rather than expanding the shared confidence enum without auditing exhaustive switches; stale CLI payload usage must not retain exact confidence (use existing unknown). Preserve original measurement timestamp and numeric values for diagnostics. Document the new field in CLI docs and OpenAPI. Consumers must check freshness before using percentages.

Saved-reading text uses a date-qualified as-of timestamp directly, avoiding wrapping UsageFormatter.updatedString (which already says Updated). Past reset timestamps render reset time passed, never Resets now. Use the injected clock for all comparisons.

Policy invariant: stale and unknown samples cannot create floor blocks or floor latches. A latch established by a fresh floor breach stays blocking until its window resets, even if usage later becomes stale. Without such a latch, recommend keeps readable credentials eligible with a stale/unknown warning. Audit BindingWindow, AccountPolicyEngine and FloorBreach together; fresh known weekly exhaustion still applies normally even with session unknown.

Test-first commit: injected-clock cases for weekly-only CLI text/JSON, stale saved readings and past resets, bridge weekly classification, stale/unknown floor and recommend eligibility, plus existing ClaudeWeeklyOnlyPlanTests menu behavior. No account files, Keychain, sleeps or live providers. Run ClaudeUsage*, ClaudeWeeklyOnlyPlanTests, CLIUsage*, AgentBarKitTests, NeverReachZeroPropertyTests, then make check with Homebrew Python first. Check uptime before every build/test and wait until five-minute load is below 24; one builder at a time.

Read-only consumer search found usedPercent consumers in the GojiBots pipeline security-review T3 Fleet checkout (contracts/providerUsageLimits and mobile subscriptionUsageSnapshot); the initial bounded search is not an exhaustive bot audit. Complete searches for dataConfidence and usedPercent across active bot scripts before finalizing schema compatibility.

#90 and #91 are open upstream sync PRs; S3 also touches ClaudeUsageFetcher. Minimize conflicts by leaving fetcher fallback untouched. Preferred merge order: #90, #91, S3, then rebase F89 and rerun focused tests. If F89 lands first, upstream integrators must retain the semantic resolver and regression tests. No upstream changes belong in this PR.

## Implementation findings

The selected origin/main base (ff187cac5) already keeps missing OAuth sessions nil and has weekly-only menu coverage. F89 therefore leaves the fetcher untouched and projects legacy weekly-primary snapshots only at CLI/bridge boundaries. CLI text/cards normalize the legacy lane locally; JSON retains its original slots with corrected labels. A shared AgentBarKit UsageFreshness helper extracts the existing age rule. Stale JSON uses existing unknown confidence (omitted by the existing encoder), plus an explicit additive usageFreshness field. Explicit unknown confidence cannot bind or trigger floor alarms; historical nil confidence behavior is retained for compatibility. Retained cooldown state from a fresh floor breach remains blocking until the window resets, even when the current measurement is stale or unknown.

Read-only searches of active GojiBots pipeline kit/jobs/t3-tots and GigiBots scripts found no dataConfidence or usedPercent consumers. Repository script matches are fixture-based dashboard/RPC tests; archived Fleet security-review code has usedPercent consumers. No bot files were changed. Consumers should inspect freshness and duration rather than slot names.

Collection retry deadlines remain visible as scheduling metadata; they do not block otherwise usable accounts with unknown usage. Explicit native login restrictions still apply.
