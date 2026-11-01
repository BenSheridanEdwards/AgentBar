import Foundation

enum DTOExamples {
    static let exhaustedRecommendation = #"""
    { "schemaVersion": 1, "machine": "mini", "role": "executor", "roleDefaulted": false,
      "exhausted": true, "exhaustedReason": "all-at-floor", "warnings": [],
      "fallbackChain": [{ "rank": 1, "accountKey": "codex-1", "provider": "codex", "tier": "codex",
        "allowedNow": false, "remainingPercentBinding": 25, "reason": "at-floor" }],
      "recommendedNext": { "action": "wait", "provider": "codex", "accountKey": "codex-1",
        "preferenceRank": 1, "urgency": "now", "reason": "all-exhausted",
        "detail": "Wait until 16:40 (Codex 1 session resets)",
        "waitUntil": "2026-10-23T16:40:00Z", "handoffRequired": false } }
    """#

    static let agent = #"""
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
      "current": {
        "provider": "codex", "accountKey": "codex-2",
        "accountId": "codex-managed:6F0C2A1E-0000-4000-8000-000000000002"
      },
      "tier": "codex",
      "plannerTier": "claude",
      "preferenceRank": 2,
      "registeredAt": "2026-10-23T13:40:02Z",
      "lastHeartbeat": "2026-10-23T14:01:55Z",
      "expiresAt": "2026-10-23T14:11:55Z",
      "stale": false,
      "handoffFrom": null
    }
    """#

    static let guards = [
        #"""
        { "schemaVersion": 1, "ok": false, "action": "switch-account", "urgency": "now",
          "current": { "accountKey": "codex-1", "remainingBinding": 22, "floorPercent": 25 },
          "target": { "accountKey": "codex-2", "provider": "codex", "handoffRequired": false },
          "leaseConflict": false, "waitUntil": null, "warnings": [] }
        """#,
        #"""
        { "schemaVersion": 1, "ok": false, "action": "wait", "urgency": "now", "reason": "planner-wait",
          "current": { "accountKey": "claude-2", "remainingBinding": 12, "floorPercent": 25 },
          "target": { "accountKey": "claude-1", "provider": "claude", "handoffRequired": false },
          "waitUntil": "2026-10-23T16:40:00Z", "detail": "Wait until 16:40 (Claude 1 session resets)",
          "leaseConflict": false, "warnings": [] }
        """#,
        #"""
        { "schemaVersion": 1, "ok": false, "action": "switch-provider", "urgency": "now", "reason": "planner-fallback",
          "current": { "accountKey": "claude-2", "remainingBinding": 12, "floorPercent": 25 },
          "target": { "accountKey": "codex-2", "provider": "codex", "handoffRequired": true },
          "waitUntil": "2026-10-23T16:40:00Z", "detail": "Claude is at the floor until 16:40; plan on Codex 2",
          "leaseConflict": false, "warnings": [] }
        """#,
    ]

    static let switched = #"""
    { "schemaVersion": 1, "applied": true, "scope": "agent", "scopeSource": "default", "provider": "codex",
      "from": "codex-1", "to": "codex-2",
      "env": { "CODEX_HOME": "/Users/fixture-user/Library/Application Support/Agent Bar/managed-codex-homes/6F0C...",
               "unset": ["OPENAI_API_KEY"] },
      "lease": { "leaseId": "lse_7Q2M4K", "expiresAt": "2026-10-23T14:12:00Z" },
      "policy": { "targetRemainingBinding": 40, "floorPercent": 25, "allowed": true },
      "handoffRequired": false, "warnings": [], "refusal": null }
    """#
}
