import CodexBarCore
import Foundation

extension CodexBarCLI {
    static func grokAccountsHelp(version: String) -> String {
        """
        Agent Bar \(version)

        Usage:
          agentbar grok-accounts list [--json] [--pretty]
          agentbar grok-accounts add [--grok-path <absolute-path>] [--json] [--pretty]
          agentbar grok-accounts remove <exact-uuid-or-email> [--json] [--pretty]

        Description:
          List or manage isolated Grok login homes on this Mac.
          add runs grok login in a new private GROK_HOME and removes GROK_OAUTH_TOKEN from its environment.
          The executable comes from PATH unless --grok-path is supplied. Duplicate user IDs are refused.
          remove deletes only a registered home inside Agent Bar's managed-grok-homes directory.
          These explicit add and remove commands apply immediately. Ambiguous emails require an exact UUID.
          Pasted Grok token accounts take precedence over managed homes for usage reads.
          Use accounts map and accounts switch for per-agent GROK_HOME selection; no machine-wide Grok switch.
          Output also accepts --format text|json. Credentials and home paths are omitted from account rows.
        """
    }

    static func floorCheckHelp(version: String) -> String {
        """
        Agent Bar \(version)

        Usage: agentbar floor-check [--json]

        Compare saved Codex/Claude account measurements with the previous floor-check pass.
        Reports rising usage at/below the floor or on cooldown, falling Codex balances and credit spending.
        Reset windows are ignored. Includes best-effort process/rollout suspects from known and observedHomes.
        Does not fetch providers or read auth files. The first pass establishes a baseline.
        App/serve refreshes publish the saved measurements; no refresh means no new activity can be detected.
        Notifications use the running app and are limited to one per account/window/hour.
        accountPolicy.observedHomes adds external Codex homes with an accountKey; enforceOnBreach defaults false.
        When enabled, enforcement sends TERM only to matching active agentbar run children.
        Exits: 0 clean; 1 breach; 64 invalid arguments; 78 unavailable state.
        """
    }

    static func runHelp(version: String) -> String {
        """
        Agent Bar \(version)

        Usage:
          agentbar run --agent <id> --role executor|planner|reviewer|subagent --task "<text>"
                       [--provider codex|claude] [--poll-seconds 60] [--margin-percent 3]
                       [--override-floor --reason <text>] -- <command...>
          agentbar runs list [--agent <id>] [--limit N] [--json]
          agentbar floor-check [--json]

        Description:
          Launch one step using the configured accounts recommend policy. No balance-driven mid-run rotation.
          Non-interactive steps only: terminal stdin is refused (78); redirect from a file or /dev/null.
          Existing launcher registrations are accepted and released on completion; use distinct concurrent IDs.
          Launch requires known remaining quota strictly above floor + margin, even with an override.
          Skip candidates without launch headroom, then use the configured account/provider fallback order.
          Codex gets the same explicit absolute CODEX_HOME as accounts switch --format sh, even for the default
          account; inherited CODEX_HOME and OPENAI_API_KEY cannot select a different account.
          Claude runs only on the verified live machine slot; run never switches machine credentials.
          Inherited Claude config/token overrides are removed. An unresolved or missing home is refused.
          Heartbeats maintain the account claim until completion. INT/TERM/HUP forward to the child group.
          Every poll checks the freshest account usage, preferring this worktree's new Codex rollout limits.
          The floor is at least 15%, or the configured floor if higher. Stop when remaining minus projected
          burn through the next poll reaches floor + margin, on credits/exhaustion, or after 3 unknown polls.
          Polling cannot guarantee zero overshoot between readings. Choose interval/margin for expected burn.
          Handoff sends INT, then TERM after 30 seconds, then KILL after 10 more seconds if needed.
          Quota handoffs latch cooldown until reset, including projected crossings above the floor.
          --override-floor suppresses only projected-floor stops, never credits, exhaustion or unknown usage.
          --override-floor requires a non-empty --reason; --reason alone is invalid.
          The first suppressed stop is audited with the configured floor;
          run history stores both the user's reason and suppressedReason. Busy claims/locks are refused.
          A handoff writes runs/<run-id>/handoff.json under Agent Bar's state directory and prints its path.
          Unsaved cooldowns warn on stderr and record floor-cooldown-not-persisted in the handoff and audit.
          runs list reads the local runs.jsonl ledger, most recent first (default limit 20).
          History includes task text, duration, account, exit and start/end quota plus delta; treat it as private.
          Exit codes: child's own code; 64 invalid arguments; 75 busy; 76 floor handoff;
          77 no eligible account (reset times printed); 78 refused (terminal stdin/unsafe environment/state);
          127 command not found or not executable. Claim loss stops the group and records claim-lost.
        """
    }

    static func accountsHelp(version: String) -> String {
        """
        Agent Bar \(version)

        Usage:
          agentbar accounts list [--provider <name>] [--cached] [--json] [--pretty]
          agentbar accounts status [--role <role>] [--agent <id>] [--provider <name>] [--cached] [--json]
          agentbar accounts chain [--role <role>] [--cached] [--json]
          agentbar accounts recommend [--role <role>] [--agent <id>] [--current <key>] [--cached] [--json]
          agentbar accounts map --key <key> --account <accountId> [--label <alias>] [--apply] [--json]
          agentbar accounts annotate --key <key> [--status active|exhausted|disabled]
                                    [--expires <date>|--clear-expires]
                                    [--note <text>|--clear-note] [--apply] [--json]
          agentbar accounts switch --agent <id> [--target <key|recommended>] [--current <key>]
                                   [--role <role>] [--provider <name>] [--scope agent|machine]
                                   [--override-floor --reason <text>] [--allow-in-use] [--apply]
                                   [--cached] [--format text|json|sh] [--json] [--pretty]

        Description:
          Inspect local accounts, plan switches and apply the shared account policy.
          Providers: codex, claude, grok, opencodego.
          Roles: planner, reviewer, executor, subagent. Without a role, policy defaults to executor.
          Live reads use background interaction. --cached reads saved usage only; stale usage stays unknown.
          Account IDs are machine-local; keys such as codex-1 identify subscriptions across machines.
          map previews the accounts[] entry by default. --apply saves it while preserving other config keys.
          Preview or apply account status, expiry and a private note.
          Expiry date through the end of that UTC day, or an ISO-8601 timestamp.
          Save annotations; otherwise preview only.
          Private local note. Annotate JSON reports [redacted]; list, status, the HTTP API
          and MCP show the note after identity redaction.
          annotate exits 0 for a preview or a saved edit, 64 for invalid options or a missing or
          ambiguous key, 69 when config cannot be read or written, and 75 when the config lock is busy.
          Set AGENTBAR_CONFIG to use an explicit config file. Output also accepts --format text|json.
          switch is a dry run by default; --apply executes it. Setting switching.dryRunByDefault=false
          also enables apply without the flag. Omit --target or use recommended to follow the role chain.
          A registered --agent supplies its current account; --current explicitly overrides it.
          Default scopes: Codex agent (CODEX_HOME), Claude machine (configured claude-swap), Grok agent
          (GROK_HOME). OpenCode Go is a paid, unrestricted final handoff with no floor or environment change.
          The default floor is 15% of the tighter session/weekly window (Grok uses credits).
          Floor cooldowns last until the blocking window resets, even if reported headroom recovers.
          Unknown resets are learned from fresh readings, capped at one recorded window after cooldown began.
          With no reset or usable window duration, cooldown remains and warns cooldown-reset-unknown.
          The recommend table shows cooldown; JSON keeps the legacy hysteresis reason.
          accountPolicy.selection defaults to balanced: choose the highest score in the first eligible provider tier.
          Score = binding remaining - floor - 2 points per other active claim (OpenCode Go scores with floor 0).
          Keep the current account within an 8-point margin; balance moves are atNextBoundary, never immediate.
          accountPolicy.balance sets stayMarginPercent (8) and leasePenaltyPercent (2); priority keeps chain order.
          recommend JSON adds selection and nullable scores; text shows a candidate table and the decision reason.
          Stale or unknown usage is ineligible. --override-floor requires a non-empty --reason.
          Codex --scope machine promotes credentials; existing app-server processes may need restarting.
          Claude switches require a GUI session and are refused over SSH. Grok has no machine scope.
          A live target uses a machine-scoped lease. Codex always exports its explicit absolute home;
          its system home is <user home>/.codex, independent of inherited CODEX_HOME (also for usage/status).
          --format sh|json always includes target env, including no-ops/stay; diagnostics go to stderr.
          Unresolvable env exits 69. Claude/OpenCode Go have no process env; use text for machine/handoff.
          Provider handoffs require the caller to launch the destination provider with the returned environment.
          Claude handoffs require the target to be the live cswap slot; an unknown live slot is refused too.
          Applied switches use a lock, fresh policy checks, leases and audit. --allow-in-use cannot override
          an agent-scoped lease on the machine-switch target. Use agentbar leases --help to manage claims.
          Exit codes: 0 planned/applied; 1 policy refusal; 64 arguments/target; 69 unavailable/adapter failure;
          75 lock-busy, live-account-in-use, handoff-target-not-live, lease-cap or lease-conflict.

        Examples:
          agentbar accounts list --cached --json
          agentbar accounts recommend --role executor --current codex-1 --json
          agentbar accounts map --key claude-2 --account claude-swap:2 --label "Claude 2" --apply
          agentbar accounts switch --agent worker-1 --current codex-1 --target codex-2 --json
          agentbar accounts switch --agent worker-1 --target codex-2 --scope agent --apply --format sh
          agentbar leases list --agent worker-1 --json
        """
    }

    static func mcpHelp(version: String) -> String {
        """
        Agent Bar \(version)

        Usage:
          agentbar mcp [--allow-switch | --no-allow-switch] [--read-only]
                       [--refresh-interval <seconds>]

        Description:
          Serve Agent Bar tools to local agents over MCP stdio. Stdout contains only JSON-RPC messages;
          diagnostics go to stderr. The server exits when stdin closes.
          The default grant includes read and agents:write. --read-only permits reads and switch dry runs.
          Applying a switch requires --allow-switch or config mcp.allowSwitch=true.
          --no-allow-switch overrides config and disables switch apply. Flags take precedence over config.
          --read-only and --allow-switch cannot be combined. Grants are fixed at startup; restart to reload.
          --refresh-interval sets the usage cache interval in seconds (default 60; 0 disables the cache).
          Applied switches always fetch fresh usage. All tools stay listed; denied calls report the missing scope.
          Exit codes: 0 stdin EOF; 64 bad arguments; 74 stdout closed or write failed.
        """
    }

    static func tokensHelp(version: String) -> String {
        """
        Agent Bar \(version)

        Usage:
          agentbar tokens create --name <name> [--scope read|register|switch] [--expires-in-days <days>] [--json]
          agentbar tokens list [--json]
          agentbar tokens revoke --name <name> [--json]

        Names use 1–48 lowercase letters, digits, dots, underscores or hyphens; start with a letter or digit.
        The names env and token-file are reserved. Every created token includes read.
        register grants agents:write; switch grants accounts:switch. Wire scope names are also accepted.
        Repeat --scope or separate scopes with commas. Peer tokens are not available.
        Tokens have no expiry unless --expires-in-days is supplied (1–36500 days).
        Create prints the token once; save it securely. List never reveals tokens or digests.
        Serve reloads created and revoked tokens on the next request.

        Options: --format text|json, --json, --json-only, --pretty
        Exit codes: 0 success; 1 duplicate or unknown token; 64 bad arguments; 69 store unavailable;
        75 store busy or token limit reached.
        """
    }

    static func agentsHelp(version: String) -> String {
        """
        Agent Bar \(version)

        Usage:
          agentbar agents register --name <text> --origin <text> --role <role> [--id <id>]
                   [--avatar <https-url|data-uri|emoji>] [--task <text>]
                   [--planner-provider <p> --planner-model <m> [--planner-account <key>]]
                   [--executor-provider <p> --executor-model <m> [--executor-account <key>]]
                   [--current <key>] [--pid <n>] [--handoff-from <[machine/]id>] [--live]
          agentbar agents heartbeat --agent <id> [--task <text> | --clear-task]
                   [--current <key> | --clear-current]
                   [--planner-provider <p> --planner-model <m> [--planner-account <key>] | --clear-planner]
                   [--executor-provider <p> --executor-model <m> [--executor-account <key>] | --clear-executor]
                   [--live]
          agentbar agents register --stdin [--live]
          agentbar agents heartbeat --stdin [--live]
          agentbar agents list [--include-stale] [--live]
          agentbar agents unregister --agent <id>

        Description:
          Register an agent, refresh its heartbeat, list local agents, or unregister and release its leases.
          Roles: planner, reviewer, executor, subagent. Providers: codex, claude, grok, opencodego.
          Origin is a display label, for example GrokBot, Claude Code, Codex, Hermes or T3 Code.
          The machine comes from Agent Bar configuration. --current requires a mapped account key.
          A model slot requires both provider and model; its account key is optional.
          Avatars accept an HTTPS URL, a bounded PNG/JPEG/WebP data URI, or one emoji. Paths are rejected.
          --stdin reads a register or heartbeat JSON request up to 96 KiB and excludes all field flags.
          Omitted heartbeat fields remain unchanged; --clear-* explicitly clears a field.
          Saved usage is read by default; --live fetches usage. Stale or missing usage stays unknown.
          Heartbeat every 120 seconds; the default TTL is 600 seconds. List hides stale agents by default.
          Text lists one row per agent and omits avatars. Warnings go to stderr.
          Output: --format text|json, --json, --json-only, --pretty.
          Exit codes: 0 success; 1 unknown agent; 64 bad arguments; 69 registry unavailable;
          75 registry busy or full.

        Examples:
          agentbar agents register --id reviewer-1 --name "Grok reviewer" --origin GrokBot --role reviewer
                   --avatar "🤖" --executor-provider grok --executor-model grok-code --current grok-1 --json
          agentbar agents heartbeat --agent reviewer-1 --task "Review changes" --json
          agentbar agents list --include-stale --json
          agentbar agents unregister --agent reviewer-1 --json
        """
    }

    static func codexAccountsHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar codex-accounts list [--json] [--pretty]
          agentbar codex-accounts add [--label <text>] [--json] [--pretty]
          agentbar codex-accounts promote <exact-uuid-or-email> [--json] [--pretty]
          agentbar codex-accounts remove <exact-uuid-or-email> --confirm [--json] [--pretty]

        Description:
          macOS only. List Agent Bar managed accounts without credential contents.
          Sign in to a new Agent Bar-managed Codex home.
          Optional local alias for the managed account.
          Promote explicitly replaces system Codex authentication after preserving its account.
          Remove a managed Codex account and its private home.
          Confirm removal; required.
          Exact managed account UUID or unambiguous email.
          Ctrl-C cancels the login, stops the Codex process, and removes the uncommitted home.
          Ambiguous emails require an exact UUID. Concurrent account changes fail without overwriting.
          Existing Codex processes may retain their current account; restart them to use the promoted account.
        """
    }

    static func pluginsHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar plugins list
          agentbar plugins fetch <id> [--json] [--pretty]

        Description:
          Discover local .js and .ts provider plugins. Fetch requires a recorded approval binding.
          An interactive terminal can create the approval after showing exact origins, capabilities,
          secret names, and cookie domains. Headless use fails closed. Browser-cookie plugins are
          app-only and fail closed in the CLI.
        """
    }

    static func cardsHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar cards [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>] [-v|--verbose]
                        [--provider \(ProviderHelp.list)]
                        [--account <label>] [--account-index <index>] [--all-accounts]
                        [--no-credits] [--no-color] [--status] [--source <auto|web|cli|oauth|api>]
                        [--web-timeout <seconds>] [--web-debug-dump-html] [--antigravity-plan-debug] [--augment-debug]
                        [--brief]

        Description:
          Print a one-shot usage snapshot as a responsive card grid in the terminal.
          Honors enabled providers from config and reuses the same fetch flags as agentbar usage.
          Failed providers are summarized in a footer instead of error cards.
          Enabled claude-swap lists with 2+ accounts—or one account when `claudeSwapShowSingleAccount`
          is enabled—replace Claude cards unless an account or explicit non-auto `--source` CLI flag is selected.
          Sentinel accounts remain visible without metrics; claude-swap adapter failures use a separate footer entry.
          Use --brief for a compact table layout (Provider / Usage / Reset).
          Stdout is always the rendered card/table text; --json-output only affects stderr logs.

        Global flags:
          -h, --help      Show help
          -V, --version   Show version
          -v, --verbose   Enable verbose logging
          --no-color      Disable ANSI colors in text output
          --log-level <trace|verbose|debug|info|warning|error|critical>
          --json-output   Emit machine-readable logs (JSONL) to stderr

        Examples:
          agentbar cards
          agentbar cards --provider codex
          agentbar cards --provider all --status
          agentbar cards --brief
          agentbar cards --no-color
        """
    }

    static func usageHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar usage [--format text|json|toon]
                       [--json]
                       [--json-only]
                       [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>] [-v|--verbose]
                       [--provider \(ProviderHelp.list)]
                       [--account <label>] [--account-index <index>] [--all-accounts]
                       [--no-credits] [--no-color] [--pretty] [--status] [--source <auto|web|cli|oauth|api>]
                       [--web-timeout <seconds>] [--web-debug-dump-html] [--antigravity-plan-debug] [--augment-debug]

        Description:
          Print usage from enabled providers as text (default), JSON, or TOON. Honors your in-app toggles.
          Output format: use --json (or --format json) for JSON on stdout; use --json-output for JSON logs on stderr.
          --format toon emits the same payload as --format json, rendered as TOON (github.com/toon-format/spec)
          for token-cheaper agent consumption.
          Source behavior is provider-specific:
          - Codex: OpenAI web dashboard (usage limits, credits remaining, code review remaining, usage breakdown).
            Auto falls back to Codex CLI only when cookies are missing.
          - Claude: claude.ai API.
          - Kilo: app.kilo.ai API.
            Auto falls back to Kilo CLI when API credentials are missing or unauthorized.
          Token accounts are loaded from the resolved CodexBar config file.
          Use --account or --account-index to select a specific token account.
          Use --all-accounts to fetch every token account, or every visible Codex account for Codex.
          Account selection requires a single provider.

        Global flags:
          -h, --help      Show help
          -V, --version   Show version
          -v, --verbose   Enable verbose logging
          --no-color      Disable ANSI colors in text output
          --log-level <trace|verbose|debug|info|warning|error|critical>
          --json-output   Emit machine-readable logs (JSONL) to stderr

        Examples:
          agentbar usage
          agentbar usage --provider claude
          agentbar usage --provider gemini
          agentbar usage --format json --provider all --pretty
          agentbar usage --provider all --json
          agentbar usage --status
          agentbar usage --provider codex --source web --format json --pretty
          agentbar usage --format toon --provider claude
        """
    }

    static func costHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar cost [--format text|json]
                       [--json]
                       [--json-only]
                       [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>] [-v|--verbose]
                       [--provider \(ProviderHelp.list)]
                       [--no-color] [--pretty] [--refresh] [--breakdown] [--provider-native-only]
                       [--period month-to-date|all] [--days <days>] [--group-by project|session]
                       [--remote <ssh-host> | --summary-only]
                       [--identified-only [--identified-end <unix-ms>]]

        Description:
          Print local token cost usage from Claude/Codex native logs plus supported pi and OMP sessions.
          Antigravity token history is read locally, with API-price estimates for known models; Muse Code remains
          token-only.
          Local readers need no web or provider CLI access; Cursor uses its authenticated dashboard API.
          Use --refresh to bypass cached scan results.
          Use --breakdown with Claude text output to show daily and model details.
          Experimental: use --provider-native-only to exclude pi and OMP session mirrors.
          Use --provider codex --remote <host> for separate local and SSH-host summaries.
          --summary-only emits versioned Codex JSON totals without account or session details.
          --identified-only requires --provider codex and JSON. It exports strong native request identities
          over one UTC window (30 days by default); legacy and unidentified usage are excluded. Prices are unavailable.
          Add --remote to deduplicate that export with one SSH host using the same millisecond window.
          Both hosts need a CLI supporting --identified-only. Failures retain an explicitly partial local subtotal.
          These modes accept --days 1...365, not --period, --summary-only, grouping or breakdown.

        Examples:
          agentbar cost
          agentbar cost --provider codex --group-by project
          agentbar cost --provider codex --group-by session
          agentbar cost --provider claude --format json --pretty
          agentbar cost --provider antigravity --format json
          agentbar cost --provider muse --format json
          agentbar cost --provider codex --remote build-host --format json
          agentbar cost --provider codex --identified-only --format json --remote build-host
        """
    }

    static func sessionsHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar sessions [--json|--json-v2] [--pretty]
          agentbar sessions focus <id>

        Description:
          List live local Codex, Claude Code, pi, and OMP agent sessions.
          --json emits the legacy v1 array with only Codex and Claude providers.
          --json-v2 emits the complete current array, including Pi-family sessions.
          JSON uses stable AgentSession field names and ISO-8601 dates.
          Focus activates the owning terminal or desktop app on macOS.

        Examples:
          agentbar sessions
          agentbar sessions --json
          agentbar sessions --json-v2
          agentbar sessions focus 019f3497-73bf-7df3-a173-4f67d968914a
        """
    }

    static func dashboardHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar dashboard [--pretty] [--timeout <seconds>] [--output <path>]
                             [--identity <redacted|full>]
                             [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>]
                             [-v|--verbose]

        Description:
          Print one dashboard-v1 snapshot as JSON, then exit. Honors enabled providers
          in stable order and keeps provider failures as row-level errors without
          dropping healthy rows. Account identity defaults to full emails;
          --identity redacted hides email local parts.
          Stdout contains only the JSON document; diagnostics are written to stderr.
          --timeout accepts 0...86400 seconds and defaults to 30; 0 disables the deadline.
          --output atomically writes the snapshot to a file (0644) instead of stdout;
          the parent directory must already exist (it is not created), and nothing is
          printed to stdout on success.

        Global flags:
          -h, --help      Show help
          -V, --version   Show version
          -v, --verbose   Enable verbose logging
          --log-level <trace|verbose|debug|info|warning|error|critical>
          --json-output   Emit machine-readable logs (JSONL) to stderr

        Examples:
          agentbar dashboard
          agentbar dashboard --pretty
          agentbar dashboard --timeout 60
          agentbar dashboard --output /var/www/dashboard/snapshot.json
        """
    }

    static func serveHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar serve [--host <host>] [--port <port>] [--refresh-interval <seconds>]
                         [--request-timeout <seconds>] [--allowed-host <name> ...]
                         [--token-file <path>] [--allow-plain-http]
                         [--identity <redacted|full>] [--all-accounts] [--web-ui]
                         [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>]
                         [-v|--verbose]

        Description:
          Start a foreground HTTP server that exposes existing CLI JSON payloads and a
          dashboard snapshot. Every data route, including /health and loopback requests,
          requires a read token in the "Authorization: Bearer YOUR_TOKEN" header.
          Startup is refused without a token. Set AGENTBAR_SERVE_TOKEN or pass
          --token-file PATH. Raw tokens must contain at least 32 characters and grant
          read access only. A token file may contain a raw token on its first non-empty
          trimmed line, or schema-version-1 JSON with named, scoped SHA-256 digest records.
          The file must be a regular file you own, with mode 0600 or stricter, not a symlink,
          and at most 64 KiB. Environment and file records are merged when both are supplied.
          The built-in web UI and icons are disabled by default. Pass --web-ui to serve
          static HTML at / and assets at /icons/*. Like every route, these assets
          require a bearer token with read scope; anonymous requests get 401.
          A plain browser tab cannot open the dashboard. Browser access from the app's
          Preferences through a session mechanism, never a token in the URL, is planned
          for a later release.
          The default --host tailscale detects exactly one local Tailscale IPv4 address
          in 100.64.0.0/10 on a utun interface (macOS) or tailscale interface (Linux).
          An explicit Tailscale IPv4 must also belong to such an interface. For local-only
          access, pass --host 127.0.0.1 or another 127.0.0.0/8 address; localhost binds 127.0.0.1.
          Wildcard, LAN, other public and IPv6 binds are refused. The default port is 8765.
          Repeat --allowed-host NAME to accept MagicDNS Host headers with a Tailscale bind.
          Names use ASCII letters, digits and hyphens in dot-separated labels, with no leading
          or trailing hyphens. Names are lowercased; --allowed-host is refused with loopback.
          Transport is plain HTTP; Tailscale encrypts the link between tailnet peers.
          The server does not provide TLS. --allow-plain-http is deprecated and has no effect.
          Ordinary snapshots and /accounts discovery follow the app's Hide personal information
          setting unless --identity is set. Redacted discovery hides arbitrary labels and email local parts.
          --all-accounts includes visible Codex profiles and configured token accounts
          in dashboard snapshots only, with neutral labels and no identity by default.
          --identity full explicitly includes account identities, labels and error details;
          --identity redacted keeps email domains but hides labels and error details.
          /usage keeps its existing Codex enumeration.

          Account IDs are stable opaque identifiers; clients must not parse their internal format.
          Account discovery reads metadata only and never returns credentials or refreshes usage.

        Endpoints:
          GET /                    Built-in web dashboard (requires --web-ui)
          GET /icons/<name>.svg     Static provider icons (requires --web-ui)
          GET /health
          GET /accounts             Discover Agent Bar-managed accounts
          GET /accounts/<id>        Fetch one account by opaque ID
          GET /usage
          GET /usage?provider=claude
          GET /usage?provider=all
          GET /cost
          GET /cost?provider=codex
          GET /dashboard/v1/snapshot

        Examples:
          # Set AGENTBAR_SERVE_TOKEN before starting the server or making requests.
          agentbar serve --port 8765 --refresh-interval 60 --request-timeout 30
          AGENTBAR_SERVE_TOKEN=YOUR_TOKEN agentbar serve
          AGENTBAR_SERVE_TOKEN=YOUR_TOKEN agentbar serve --web-ui
          agentbar serve --token-file /path/to/private-tokens.json
          agentbar serve --host tailscale --allowed-host mini.tail1234.ts.net
          # For the following local requests, start with an explicit loopback bind.
          agentbar serve --host 127.0.0.1
          curl -H "Authorization: Bearer $AGENTBAR_SERVE_TOKEN" http://127.0.0.1:8765/usage?provider=all
          curl -H "Authorization: Bearer $AGENTBAR_SERVE_TOKEN" http://127.0.0.1:8765/accounts
          curl -H "Authorization: Bearer $AGENTBAR_SERVE_TOKEN" \\
            http://127.0.0.1:8765/dashboard/v1/snapshot
        """
    }

    static func configHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar config validate [--format text|json]
                                 [--json]
                                 [--json-only]
                                 [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>]
                                 [-v|--verbose]
                                 [--pretty]
          agentbar config dump [--show-secrets] [--format text|json]
                             [--json]
                             [--json-only]
                             [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>]
                             [-v|--verbose]
                             [--pretty]
          agentbar config migrate-secrets [--apply] [--format text|json] [--json] [--pretty]
          agentbar config preferences export [--file <preferences.json>]
          agentbar config preferences import --file <preferences.json> [--json]
          agentbar config login --provider copilot [--json]
          agentbar config providers [--format text|json] [--json] [--json-only] [--pretty]
          agentbar config enable --provider <name> [--format text|json] [--json] [--json-only] [--pretty]
          agentbar config disable --provider <name> [--format text|json] [--json] [--json-only] [--pretty]
          agentbar config set-source --provider <name> --source auto|web|cli|oauth|api
                                   [--format text|json] [--json] [--json-only] [--pretty]
          agentbar config set-api-key --provider <name> (--api-key <key>|--stdin)
                                    [--label <label>] [--usage-scope team]
                                    [--organization-id <org>] [--workspace-id <project>]
                                    [--no-enable]
                                    [--format text|json] [--json] [--json-only] [--pretty]

        Description:
          Validate, print or update the Agent Bar config file (default: validate).
          dump prints normalized config JSON with stored credentials redacted by default
          (use --show-secrets to reveal raw values).
          migrate-secrets previews secret paths only. --apply verifies Keychain writes before replacing
          plaintext with references; any migration failure leaves the config file unchanged.
          secretStorage defaults to file. Keychain migration is opt-in, pending app/helper access validation.
          preferences transfers allowlisted UI settings on macOS; import applies in the running app or next launch.
          Export writes JSON to stdout unless --file is supplied. --defaults-domain selects an alternate app domain.
          providers lists persistent provider enablement.
          enable/disable updates the same provider toggle used by Settings.
          set-source stores a supported data source without changing provider enablement; auto clears the override.
          set-api-key stores a provider API key using the config secret-storage mode
          and enables that provider by default.
          For z.ai team usage, add --usage-scope team with BigModel organization and project IDs; this stores
          the key as a token account instead of a provider-level personal key.

        Examples:
          agentbar config validate --format json --pretty
          agentbar config dump --pretty
          agentbar config migrate-secrets --json
          agentbar config providers
          agentbar config enable --provider grok
          agentbar config disable --provider cursor
          agentbar config set-source --provider claude --source cli
          printf '%s' "$ELEVENLABS_API_KEY" | agentbar config set-api-key --provider elevenlabs --stdin
          printf '%s' "$Z_AI_API_KEY" | agentbar config set-api-key --provider zai --stdin \\
            --label Team --usage-scope team --organization-id org_... --workspace-id proj_...
        """
    }

    static func cacheHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar cache clear <--cookies|--cost|--all>
                              [--provider <name>]
                              [--format text|json]
                              [--json]
                              [--json-only]
                              [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>]
                              [-v|--verbose]
                              [--pretty]

        Description:
          Clear cached data. Use --cookies to clear browser cookie caches (stored in Keychain),
          --cost to clear cost usage scan caches, or --all for both.
          Optionally specify --provider with --cookies to clear cookies for a single provider only.

        Examples:
          agentbar cache clear --cookies
          agentbar cache clear --cookies --provider claude
          agentbar cache clear --cost
          agentbar cache clear --all
          agentbar cache clear --all --format json --pretty
        """
    }

    static func hooksHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar hooks list [--format text|json] [--pretty]
          agentbar hooks enable
          agentbar hooks disable
          agentbar hooks test <event> --provider <name>
          agentbar hooks watch [--interval <seconds>] [--provider <name>]

        Description:
          Run external commands when quota/provider events occur. Rules are stored in the
          shared config file and are disabled by default. Events:
          quota_low, quota_reached, quota_reset, usage_updated, provider_unavailable,
          provider_recovered, refresh_failed.

          Commands run directly (no shell), receive event metadata via CODEXBAR_* environment
          variables and a JSON payload on stdin, and are timed out. Only configure commands you trust.

          `watch` polls the selected providers and fires rules on real transitions, so hooks
          work without the macOS app. Events are edge-triggered against the previous poll, so a
          persisting condition does not re-fire. The first successful poll can emit usage_updated;
          quota-transition baselines are established without firing. Keep one continuous process so transition
          baselines and event rate limits survive between polls. Default interval 300s, minimum 60s.

        Examples:
          agentbar hooks list
          agentbar hooks enable
          agentbar hooks test quota_reached --provider codex
          agentbar hooks test quota_low --provider claude
          agentbar hooks watch --interval 600
          agentbar hooks watch --provider codex
        """
    }

    static func diagnoseHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar diagnose --provider <name|all> --format json
                           [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>]
                           [-v|--verbose]
                           [--redact] [--output <path>]
                           [--pretty]

        Description:
          Run provider diagnostic fetches and print a safe JSON export for issue reporting.
          The export is redacted and omits raw API tokens, cookies, auth headers, emails,
          account IDs, org IDs, raw responses, and billing-history records.

        Examples:
          agentbar diagnose --provider minimax --format json --redact --output diagnostic.json
          agentbar diagnose --provider minimax --format json --pretty
          agentbar diagnose --provider claude --format json --pretty
          agentbar diagnose --provider all --format json
        """
    }

    static func cookieHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar cookie refresh <--provider <name>|--all>
                                 [--allow-keychain-prompt]
                                 [--format text|json]
                                 [--json]
                                 [--json-only]
                                 [--pretty]

        Description:
          Re-import browser cookies using each provider's configured browser order.
          Providers that may decrypt Chromium cookies fail before clearing the cache
          unless --allow-keychain-prompt explicitly acknowledges a possible macOS
          Keychain prompt. A prior denial keeps its six-hour cooldown unless that
          explicit interactive retry flag is supplied. Cookie values are never shown.

        Examples:
          agentbar cookie refresh --provider opencodego --allow-keychain-prompt
          agentbar cookie refresh --all --allow-keychain-prompt
          agentbar cookie refresh --provider opencodego --allow-keychain-prompt --format json --pretty
        """
    }

    static func guardHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar guard --provider \(ProviderHelp.concreteList)
                        [--account <key>] [--min-remaining <percent>] [--window session|weekly]
                        [--timeout <seconds>] [--json] [--pretty] [--fail-open]
                        [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>] [-v|--verbose]

        Description:
          Exit non-zero when a provider or named account lacks quota headroom, for gating scripts.
          --account <key> checks its binding window, floor/latch and manual exhausted/disabled/expired status.
          Credential failures follow the unavailable/fail-open contract.
          Providers with multiple configured accounts require --account; omission exits 64 and lists keys.
          Named-account checks use the binding window regardless of --window. Single-account providers
          without --account retain the provider/window check.
          Stable guard exit codes: 0 = safe (relevant window has at least --min-remaining% remaining),
                                   1 = insufficient quota, 64 = invalid arguments,
                                   69 = quota unavailable or fetch timed out.
          --min-remaining defaults to 10 (percent). --window defaults to session (the primary window);
          weekly checks the secondary window. --timeout accepts 0...86400 and defaults to 60 seconds;
          0 disables the guard-level deadline, but provider-specific timeouts still apply.
          --fail-open exits 0 instead of 69 when quota is unavailable.
          Human output is a single line to stdout; --json emits a machine-readable decision object.

        Global flags:
          -h, --help      Show help
          -V, --version   Show version
          -v, --verbose   Enable verbose logging
          --log-level <trace|verbose|debug|info|warning|error|critical>
          --json-output   Emit machine-readable logs (JSONL) to stderr

        Examples:
          agentbar guard --provider claude
          agentbar guard --provider codex --account codex-1 --min-remaining 20
          agentbar guard --provider claude --window weekly --min-remaining 5
          agentbar guard --provider claude --json
          agentbar guard --provider codex --account codex-1 --fail-open
        """
    }

    static func rootHelp(version: String) -> String {
        """
        \(ProductIdentity.displayName) \(version)

        Usage:
          agentbar [--format text|json|toon]
                  [--json]
                  [--json-only]
                  [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>] [-v|--verbose]
                  [--provider \(ProviderHelp.list)]
                  [--account <label>] [--account-index <index>] [--all-accounts]
                  [--no-credits] [--no-color] [--pretty] [--status] [--source <auto|web|cli|oauth|api>]
                  [--web-timeout <seconds>] [--web-debug-dump-html] [--antigravity-plan-debug] [--augment-debug]
          agentbar cards [--provider \(ProviderHelp.list)] [--brief] [--no-color] [--status]
          agentbar cost [--format text|json]
                       [--json]
                       [--json-only]
                       [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>] [-v|--verbose]
                       [--provider \(ProviderHelp.list)] [--no-color] [--pretty] [--refresh] [--breakdown]
                       [--provider-native-only]
                       [--period month-to-date|all] [--days <days>] [--group-by project|session]
          agentbar sessions [--json|--json-v2] [--pretty]
          agentbar sessions focus <id>
          agentbar codex-accounts <list|add|promote|remove> [--json] [--pretty]
          agentbar grok-accounts <list|add|remove> [--json] [--pretty]
          agentbar run --agent <id> --role <role> --task "<text>" -- <command...>
          agentbar runs list [--agent <id>] [--limit N] [--json]
          agentbar floor-check [--json]
          agentbar accounts <list|status|chain|recommend|map|annotate|switch> [--json]
          agentbar leases <list|renew|release> [--agent <id>] [--account <key>] [--json]
          agentbar agents <register|heartbeat|list|unregister> [--json]
          agentbar tokens <create|list|revoke> [--name <name>] [--json]
          agentbar mcp [--allow-switch | --no-allow-switch] [--read-only] [--refresh-interval <seconds>]
          agentbar dashboard [--pretty] [--timeout <seconds>] [--output <path>]
          agentbar serve [--host <host>] [--port <port>] [--refresh-interval <seconds>]
                       [--request-timeout <seconds>] [--allowed-host <name> ...]
                       [--token-file <path>] [--allow-plain-http] [--web-ui]
                       [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>] [-v|--verbose]
          agentbar config <validate|dump|providers> [--format text|json]
                                        [--json]
                                        [--json-only]
                                        [--json-output] [--log-level <trace|verbose|debug|info|warning|error|critical>]
                                        [-v|--verbose]
                                        [--pretty]
          agentbar config migrate-secrets [--apply] [--json]
          agentbar config enable --provider <name>
          agentbar config disable --provider <name>
          agentbar config set-source --provider <name> --source auto|web|cli|oauth|api
          agentbar config set-api-key --provider <name> (--api-key <key>|--stdin)
          agentbar config set-api-key --provider zai --stdin --usage-scope team
                                   --organization-id <org> --workspace-id <project>
          agentbar hooks <list|enable|disable> [--format text|json] [--pretty]
          agentbar hooks test <event> --provider <name>
          agentbar plugins <list|fetch <id>> [--json] [--pretty]
          agentbar cache clear <--cookies|--cost|--all> [--provider <name>]
          agentbar cookie refresh <--provider <name>|--all> [--allow-keychain-prompt]
          agentbar diagnose --provider <name|all> --format json [--redact] [--output <path>] [--pretty]
          agentbar guard --provider <name> [--account <key>] [--min-remaining <percent>]
                         [--window session|weekly] [--json]

        Global flags:
          -h, --help      Show help
          -V, --version   Show version
          -v, --verbose   Enable verbose logging
          --no-color      Disable ANSI colors in text output
          --log-level <trace|verbose|debug|info|warning|error|critical>
          --json-output   Emit machine-readable logs (JSONL) to stderr

        Examples:
          agentbar
          agentbar --format json --provider all --pretty
          agentbar --format toon --provider claude
          agentbar --provider all --json
          agentbar --provider gemini
          agentbar cards --provider all --status
          agentbar cards --brief
          agentbar cost --provider claude --format json --pretty
          agentbar sessions --json
          agentbar agents list --json
          agentbar dashboard --pretty
          agentbar serve --port 8765
          agentbar config validate --format json --pretty
          agentbar config enable --provider grok
          agentbar config set-api-key --provider elevenlabs --stdin
          agentbar hooks test quota_reached --provider codex
          agentbar plugins list
          agentbar cache clear --cookies
          agentbar cookie refresh --provider opencodego --allow-keychain-prompt
          agentbar diagnose --provider minimax --format json --redact --output diagnostic.json
          agentbar diagnose --provider minimax --format json --pretty
          agentbar diagnose --provider all --format json
          agentbar guard --provider claude --min-remaining 20
        """
    }
}
