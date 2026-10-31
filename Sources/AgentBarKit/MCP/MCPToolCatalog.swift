import Foundation

/// Static schemas describe the shared API DTOs without embedding config or account identities.
enum MCPToolCatalog {
    static func tools(version: MCPProtocolVersion, grants: MCPGrant) -> [ConfigJSON] {
        self.definitions.map { $0.json(version: version, grants: grants) }
    }

    private enum Access {
        case read, agentsWrite, switchAccount

        func description(grants: MCPGrant) -> String {
            switch self {
            case .read:
                "The read grant is enabled in this session."
            case .agentsWrite:
                grants.scopes.contains(.agentsWrite)
                    ? "The agents:write grant is enabled in this session."
                    : "Requires the agents:write grant; disabled in this session."
            case .switchAccount:
                grants.scopes.contains(.accountsSwitch)
                    ? "apply:true is enabled in this session by the accounts:switch grant."
                    : "apply:true is disabled in this session; " +
                    "Agent Bar must be started with --allow-switch or mcp.allowSwitch"
            }
        }
    }

    private struct Definition {
        let name: String
        let title: String
        let description: String
        let access: Access
        let input: ConfigJSON
        let output: ConfigJSON
        let annotations: [String: Bool]

        func json(version: MCPProtocolVersion, grants: MCPGrant) -> ConfigJSON {
            var fields: [String: ConfigJSON] = [
                "name": .string(self.name),
                "description": .string(self.description + " " + self.access.description(grants: grants)),
                "inputSchema": self.input,
            ]
            if version.hasToolAnnotations {
                fields["annotations"] = .object(self.annotations.mapValues(ConfigJSON.bool))
            }
            if version.hasStructuredContent {
                fields["title"] = .string(self.title)
                fields["outputSchema"] = self.output
            }
            return .object(fields)
        }
    }

    /// Provider-specific by design: describe Ben's approved Proton Grok fallback and configurable opt-out.
    private static let workPolicyDescription =
        "Work selection excludes policy.excludedProviders (default []; set [\"grok\"] to opt out of Grok). "
            + "Builders use Codex 1, Codex 2, then Grok (Proton) once both Codex accounts are below the floor, "
            + "then OpenCode Go; plan, review and verify use Claude, then OpenCode Go; experiment uses OpenCode Go. "
            + "Excluded accounts retain usage but cannot be recommended or switched to, even with a floor override."

    private static var definitions: [Definition] {
        [
            Definition(
                name: "get_usage",
                title: "Account usage",
                description: "Read account usage, quota windows, floors, ranks, manual status, expiry, "
                    + "identity-redacted notes and optional agent state.",
                access: .read,
                input: self.object([
                    "role": self.role, "agentId": self.agentID, "provider": self.provider,
                    "include": .object([
                        "type": .string("array"), "maxItems": .integer(UsageInclude.allCases.count),
                        "uniqueItems": .bool(true),
                        "items": self.enumeration(UsageInclude.allCases.map(\.rawValue)),
                    ]),
                ]),
                output: self.usageOutput,
                annotations: ["readOnlyHint": true, "openWorldHint": false]),
            Definition(
                name: "list_accounts",
                title: "List accounts",
                description: "List configured accounts, credential state, manual status, expiry and "
                    + "identity-redacted notes, optionally filtered by provider.",
                access: .read,
                input: self.object(["provider": self.provider]),
                output: self.output(required: ["schemaVersion", "machine", "accounts"], properties: [
                    "schemaVersion": self.type("integer"), "machine": self.type("string"),
                    "revision": self.type("integer"), "accounts": self.type("array"),
                ]),
                annotations: ["readOnlyHint": true, "openWorldHint": false]),
            Definition(
                name: "recommend_account",
                title: "Recommend account",
                description: "Choose the next account for a role; may refresh the agent's heartbeat. "
                    + self.workPolicyDescription,
                access: .read,
                input: self.object(["role": self.role, "agentId": self.agentID, "current": self.accountKey]),
                output: self.output(
                    required: ["schemaVersion", "machine", "role", "recommendedNext", "exhausted"],
                    properties: [
                        "schemaVersion": self.type("integer"), "machine": self.type("string"),
                        "role": self.type("string"), "roleDefaulted": self.type("boolean"),
                        "recommendedNext": self.type("object"), "fallbackChain": self.type("array"),
                        "modelHint": self.enumeration(ModelHint.allCases.map(\.rawValue)),
                        "exhausted": self.type("boolean"),
                        "exhaustedReason": self.enumeration(ExhaustedReason.allCases.map(\.rawValue)),
                        "warnings": self.type("array"),
                    ]),
                annotations: ["readOnlyHint": false, "idempotentHint": true, "openWorldHint": false]),
            Definition(
                name: "guard",
                title: "Pre-run guard",
                description: "Check whether an agent can begin its next unit of work; may refresh its heartbeat. "
                    + self.workPolicyDescription,
                access: .read,
                input: self.object(
                    ["agentId": self.agentID, "role": self.role, "current": self.accountKey],
                    required: ["agentId"]),
                output: self.guardOutput,
                annotations: ["readOnlyHint": false, "idempotentHint": true, "openWorldHint": false]),
            Definition(
                name: "switch_account",
                title: "Switch account",
                description: "Plan or apply an account switch. Omitting apply always means a dry run. "
                    + self.workPolicyDescription,
                access: .switchAccount,
                input: self.switchInput,
                output: self.switchOutput,
                annotations: ["destructiveHint": true, "idempotentHint": false, "openWorldHint": false]),
            Definition(
                name: "register_agent",
                title: "Register agent",
                description: "Register an agent and its model slots, task and current account.",
                access: .agentsWrite,
                input: self.registerInput,
                output: self.agentOutput,
                annotations: ["destructiveHint": false, "openWorldHint": false]),
            Definition(
                name: "heartbeat",
                title: "Agent heartbeat",
                description: "Renew an agent's lifetime and update its task, model slots or current account.",
                access: .agentsWrite,
                input: self.object([
                    "agentId": self.agentID, "currentTask": self.currentTask, "current": self.currentAccount,
                    "planner": self.modelSlot, "executor": self.modelSlot,
                ], required: ["agentId"]),
                output: self.output(required: ["schemaVersion", "ok", "expiresAt"], properties: [
                    "schemaVersion": self.type("integer"), "ok": self.type("boolean"),
                    "expiresAt": self.type("string"), "tier": self.type("string"),
                    "preferenceRank": self.type("integer", nullable: true), "shouldSwitch": self.type("boolean"),
                    "leaseConflict": self.type("boolean"), "warnings": self.type("array"),
                ]),
                annotations: ["idempotentHint": true, "openWorldHint": false]),
            Definition(
                name: "unregister_agent",
                title: "Unregister agent",
                description: "Remove an agent and release its local leases.",
                access: .agentsWrite,
                input: self.object(["agentId": self.agentID], required: ["agentId"]),
                output: self.output(
                    required: ["schemaVersion", "ok", "agentId", "registered", "releasedLeases"],
                    properties: [
                        "schemaVersion": self.type("integer"), "ok": self.type("boolean"),
                        "agentId": self.type("string"), "registered": self.type("boolean"),
                        "releasedLeases": self.type("array"),
                    ]),
                annotations: ["destructiveHint": false, "idempotentHint": true, "openWorldHint": false]),
        ]
    }

    private static var provider: ConfigJSON {
        self.enumeration(AccountProvider.allCases.map(\.rawValue))
    }

    private static var role: ConfigJSON {
        self.enumeration(AgentRole.acceptedNames)
    }

    private static var agentID: ConfigJSON {
        self.string(min: 1, max: 48, pattern: "^[a-z0-9][a-z0-9._-]{0,47}$")
    }

    private static var accountKey: ConfigJSON {
        self.string(min: 1, max: 32, pattern: "^[a-z0-9][a-z0-9-]{0,31}$")
    }

    private static var nullableAccountKey: ConfigJSON {
        .object(["oneOf": .array([self.accountKey, self.type("null")])])
    }

    private static var currentTask: ConfigJSON {
        self.string(max: AgentRegistryLimits.rawTaskBytes, nullable: true)
    }

    private static var modelSlot: ConfigJSON {
        self.object(
            [
                "model": self.string(min: 1, max: 64), "provider": self.provider, "accountKey": self.nullableAccountKey,
            ],
            required: ["model", "provider"],
            nullable: true)
    }

    private static var currentAccount: ConfigJSON {
        self.object(
            [
                "provider": self.provider, "accountKey": self.nullableAccountKey,
                "accountId": self.string(
                    min: 1,
                    max: AgentRegistryLimits.accountIdMaxScalars,
                    pattern: "^[!-~]+$",
                    nullable: true),
            ],
            required: ["provider"],
            nullable: true)
    }

    private static var registerInput: ConfigJSON {
        self.object([
            "id": self.agentID, "avatar": self.avatar,
            "name": self.string(min: 1, max: 64), "origin": self.string(min: 1, max: 32),
            "role": self.role, "currentTask": self.currentTask,
            "planner": self.modelSlot, "executor": self.modelSlot, "current": self.currentAccount,
            "pid": .object([
                "type": .string("integer"), "minimum": .integer(Int(AgentRegistryLimits.pidRange.lowerBound)),
                "maximum": .integer(Int(AgentRegistryLimits.pidRange.upperBound)),
            ]),
            "handoffFrom": self.type("string"),
        ], required: ["name", "origin", "role", "executor"])
    }

    private static var avatar: ConfigJSON {
        .object([
            "type": .array([.string("string"), .string("null")]),
            "maxLength": .integer(AgentRegistryLimits.rawAvatarBytes),
            "anyOf": .array([
                self.type("null"),
                self.string(max: 2048, pattern: #"^https://[^\s@/]+(/[^\s]*)?$"#),
                self.string(pattern: #"^data:image/(png|jpeg|webp);base64,[A-Za-z0-9+/]+={0,2}$"#),
                self.string(min: 1, max: AgentRegistryLimits.emojiMaxScalars),
            ]),
        ])
    }

    private static var switchInput: ConfigJSON {
        self.object([
            "agentId": self.agentID, "target": self.accountKey,
            "provider": self.provider, "role": self.role,
            "scope": self.enumeration(SwitchScope.allCases.map(\.rawValue)),
            "apply": .object(["type": .string("boolean"), "default": .bool(false)]),
            "overrideFloor": .object(["type": .string("boolean"), "default": .bool(false)]),
            "reason": self.string(max: 200),
            "allowInUse": .object(["type": .string("boolean"), "default": .bool(false)]),
        ], required: ["agentId"])
    }

    private static var usageOutput: ConfigJSON {
        self.output(required: ["schemaVersion", "generatedAt", "machine", "role", "accounts"], properties: [
            "schemaVersion": self.type("integer"), "generatedAt": self.type("string"),
            "machine": self.type("string"), "revision": self.type("integer"), "role": self.type("string"),
            "roleDefaulted": self.type("boolean"), "policy": self.type("object"), "policyHash": self.type("string"),
            "accounts": self.type("array"), "agents": self.type("array"), "fallbackChains": self.type("object"),
            "peers": self.type("array"), "leases": self.type("array"), "warnings": self.type("array"),
        ])
    }

    private static var guardOutput: ConfigJSON {
        self.output(required: ["schemaVersion", "ok", "action"], properties: [
            "schemaVersion": self.type("integer"), "ok": self.type("boolean"), "action": self.type("string"),
            "urgency": self.type("string"), "reason": self.type("string"), "detail": self.type("string"),
            "current": self.type("object", nullable: true), "target": self.type("object", nullable: true),
            "leaseConflict": self.type("boolean"), "waitUntil": self.type("string", nullable: true),
            "warnings": self.type("array"),
        ])
    }

    private static var switchOutput: ConfigJSON {
        self.output(required: ["schemaVersion", "applied", "scope"], properties: [
            "schemaVersion": self.type("integer"), "applied": self.type("boolean"), "scope": self.type("string"),
            "scopeSource": self.type("string"), "provider": self.type("string"),
            "from": self.type("string", nullable: true), "to": self.type("string", nullable: true),
            "env": self.type("object", nullable: true), "lease": self.type("object", nullable: true),
            "policy": self.type("object"), "handoffRequired": self.type("boolean"), "warnings": self.type("array"),
            "refusal": self.type("object", nullable: true),
        ])
    }

    private static var agentOutput: ConfigJSON {
        self.output(
            required: ["id", "name", "origin", "machine", "role", "executor", "lastHeartbeat", "expiresAt"],
            properties: [
                "id": self.type("string"), "avatar": self.type("string", nullable: true),
                "name": self.type("string"), "origin": self.type("string"), "machine": self.type("string"),
                "role": self.type("string"), "currentTask": self.type("string", nullable: true),
                "planner": self.type("object", nullable: true), "executor": self.type("object", nullable: true),
                "current": self.type("object", nullable: true), "tier": self.type("string"),
                "plannerTier": self.type("string", nullable: true),
                "preferenceRank": self.type("integer", nullable: true), "registeredAt": self.type("string"),
                "lastHeartbeat": self.type("string"), "expiresAt": self.type("string"), "stale": self.type("boolean"),
                "handoffFrom": self.type("string", nullable: true),
            ])
    }

    private static func type(_ name: String, nullable: Bool = false) -> ConfigJSON {
        .object(["type": nullable ? .array([.string(name), .string("null")]) : .string(name)])
    }

    private static func enumeration(_ values: [String]) -> ConfigJSON {
        .object(["type": .string("string"), "enum": .array(values.map(ConfigJSON.string))])
    }

    private static func string(
        min: Int? = nil,
        max: Int? = nil,
        pattern: String? = nil,
        nullable: Bool = false) -> ConfigJSON
    {
        var fields: [String: ConfigJSON] = [
            "type": nullable ? .array([.string("string"), .string("null")]) : .string("string"),
        ]
        if let min { fields["minLength"] = .integer(min) }
        if let max { fields["maxLength"] = .integer(max) }
        if let pattern { fields["pattern"] = .string(pattern) }
        return .object(fields)
    }

    private static func object(
        _ properties: [String: ConfigJSON],
        required: [String] = [],
        nullable: Bool = false) -> ConfigJSON
    {
        .object([
            "type": nullable ? .array([.string("object"), .string("null")]) : .string("object"),
            "additionalProperties": .bool(false), "properties": .object(properties),
            "required": .array(required.map(ConfigJSON.string)),
        ])
    }

    private static func output(required: [String], properties: [String: ConfigJSON]) -> ConfigJSON {
        .object([
            "type": .string("object"), "additionalProperties": .bool(true),
            "required": .array(required.map(ConfigJSON.string)), "properties": .object(properties),
        ])
    }
}
