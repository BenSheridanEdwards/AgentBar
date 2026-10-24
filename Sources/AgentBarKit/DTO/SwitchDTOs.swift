import Foundation

public struct SwitchRequest: Codable, Hashable, Sendable {
    public var agentId: String
    public var target: String?
    public var provider: AccountProvider?
    public var role: AgentRole?
    public var scope: SwitchScope?
    public var apply: Bool?
    public var overrideFloor: Bool
    public var reason: String?
    public var allowInUse: Bool

    public init(
        agentId: String,
        target: String? = nil,
        provider: AccountProvider? = nil,
        role: AgentRole? = nil,
        scope: SwitchScope? = nil,
        apply: Bool? = nil,
        overrideFloor: Bool = false,
        reason: String? = nil,
        allowInUse: Bool = false)
    {
        self.agentId = agentId
        self.target = target
        self.provider = provider
        self.role = role
        self.scope = scope
        self.apply = apply
        self.overrideFloor = overrideFloor
        self.reason = reason
        self.allowInUse = allowInUse
    }

    private enum CodingKeys: String, CodingKey {
        case agentId, target, provider, role, scope, apply, overrideFloor, reason, allowInUse
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.agentId = try container.decode(String.self, forKey: .agentId)
        self.target = try container.decodeNonNullIfPresent(String.self, forKey: .target)
        self.provider = try container.decodeNonNullIfPresent(AccountProvider.self, forKey: .provider)
        self.role = try container.decodeNonNullIfPresent(AgentRole.self, forKey: .role)
        self.scope = try container.decodeNonNullIfPresent(SwitchScope.self, forKey: .scope)
        self.apply = try container.decodeNonNullIfPresent(Bool.self, forKey: .apply)
        self.overrideFloor = try container.decodeNonNullIfPresent(Bool.self, forKey: .overrideFloor) ?? false
        self.reason = try container.decodeNonNullIfPresent(String.self, forKey: .reason)
        self.allowInUse = try container.decodeNonNullIfPresent(Bool.self, forKey: .allowInUse) ?? false
    }
}

extension SwitchRequest: StrictRequest {
    public static var shape: StrictShape {
        StrictShape(objects: ["": [
            "agentId", "target", "provider", "role", "scope", "apply", "overrideFloor", "reason", "allowInUse",
        ]])
    }

    public func validateRequest() throws(AgentBarServiceError) {
        guard AgentID(rawValue: self.agentId) != nil else {
            throw .invalidRequest(field: "agentId", code: "pattern")
        }
        if let target = self.target, target != "recommended", AccountKey(rawValue: target) == nil {
            throw .invalidRequest(field: "target", code: "pattern")
        }
        _ = try self.validatedReason()
    }

    func validatedReason() throws(AgentBarServiceError) -> String? {
        let reason = self.reason.map(AgentRegistrationValidator.sanitize)
        if let reason, reason.unicodeScalars.count > 200 {
            throw .invalidRequest(field: "reason", code: "too-long")
        }
        return reason
    }
}

public struct SwitchEnvDTO: Codable, Hashable, Sendable {
    public let CODEX_HOME: String?
    public let GROK_HOME: String?
    public let unset: [String]

    public init(outcome: SwitchOutcome) {
        self.CODEX_HOME = outcome.env?.codexHome
        self.GROK_HOME = outcome.env?.grokHome
        self.unset = outcome.env?.unset ?? []
    }
}

public struct SwitchLeaseDTO: Codable, Hashable, Sendable {
    public let leaseId: String
    public let expiresAt: Date

    public init(leaseId: String, expiresAt: Date) {
        self.leaseId = leaseId
        self.expiresAt = expiresAt
    }
}

public struct SwitchPolicyDTO: Codable, Hashable, Sendable {
    public let targetRemainingBinding: Double?
    public let floorPercent: Double?
    public let allowed: Bool

    public init(targetRemainingBinding: Double?, floorPercent: Double?, allowed: Bool) {
        self.targetRemainingBinding = targetRemainingBinding
        self.floorPercent = floorPercent
        self.allowed = allowed
    }

    private enum CodingKeys: String, CodingKey {
        case targetRemainingBinding, floorPercent, allowed
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeNullable(self.targetRemainingBinding, forKey: .targetRemainingBinding)
        try container.encodeNullable(self.floorPercent, forKey: .floorPercent)
        try container.encode(self.allowed, forKey: .allowed)
    }
}

public struct SwitchResult: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let applied: Bool
    public let scope: SwitchScope
    public let scopeSource: ScopeSource
    public let provider: AccountProvider?
    public let from: AccountKey?
    public let to: AccountKey?
    public let env: SwitchEnvDTO?
    public let lease: SwitchLeaseDTO?
    public let policy: SwitchPolicyDTO?
    public let handoffRequired: Bool
    public private(set) var warnings: [String]
    public let refusal: SwitchRefusal?

    public init(
        plan: SwitchPlan,
        applied: Bool,
        outcome: SwitchOutcome? = nil,
        refusal: SwitchRefusal? = nil,
        warnings: [PolicyWarning] = [])
    {
        self.schemaVersion = AgentBarKit.schemaVersion
        self.applied = applied
        self.scope = plan.scope
        self.scopeSource = plan.scopeSource
        self.provider = plan.provider
        self.from = plan.from
        self.to = plan.to
        if plan.scope == .agent, let outcome, outcome.env != nil {
            self.env = SwitchEnvDTO(outcome: outcome)
        } else {
            self.env = nil
        }
        if let leaseID = outcome?.leaseID, let expiresAt = outcome?.leaseExpiresAt {
            self.lease = SwitchLeaseDTO(leaseId: leaseID, expiresAt: expiresAt)
        } else {
            self.lease = nil
        }
        self.policy = SwitchPolicyDTO(
            targetRemainingBinding: plan.targetRemainingBinding,
            floorPercent: plan.floorPercent,
            allowed: true)
        self.handoffRequired = plan.handoffRequired
        self.warnings = Self.uniqueWarnings((plan.warnings + warnings).map(\.rawValue) + (outcome?.warnings ?? []))
        self.refusal = refusal
    }

    public init(
        refusal: SwitchRefusal,
        request: SwitchRequest,
        intent: SwitchIntent,
        outcome: RecommendationOutcome,
        policy: AccountPolicy,
        capabilities: SwitchCapabilities = .current,
        additionalWarnings: [PolicyWarning] = [])
    {
        let targetKey: AccountKey? = switch intent.target {
        case let .account(key): key
        case .recommended: outcome.recommendation.accountKey
        }
        let target = targetKey.flatMap(outcome.evaluation.evaluation(for:))
        let provider = target?.provider ?? request.provider
        var scope = intent.scope ?? provider.flatMap(policy.defaultScope(for:)) ?? .agent
        var handoff = false
        var warnings = (outcome.warnings + additionalWarnings).map(\.rawValue)
        if let provider {
            let resolution = SwitchScopeResolver.resolve(
                requested: intent.scope,
                from: outcome.current?.provider,
                to: provider,
                policy: policy.switching,
                capabilities: capabilities)
            switch resolution {
            case let .credentialSwitch(resolvedScope, _): scope = resolvedScope
            case let .handoff(_, scopeWarnings):
                scope = .agent
                handoff = true
                warnings += scopeWarnings.map(\.rawValue)
            case .refused: break
            }
        }
        self.schemaVersion = AgentBarKit.schemaVersion
        self.applied = false
        self.scope = scope
        self.scopeSource = intent.scope == nil ? .default : .request
        self.provider = provider
        self.from = intent.from
        self.to = targetKey
        self.env = nil
        self.lease = nil
        self.policy = target.map {
            SwitchPolicyDTO(
                targetRemainingBinding: $0.remainingPercentBinding,
                floorPercent: $0.floorPercent,
                allowed: false)
        }
        self.handoffRequired = handoff
        self.warnings = Self.uniqueWarnings(warnings)
        self.refusal = refusal
    }

    private static func uniqueWarnings(_ warnings: [String]) -> [String] {
        var seen: Set<String> = []
        return warnings.filter { seen.insert($0).inserted }
    }

    func appendingWarning(_ warning: PolicyWarning) -> Self {
        var result = self
        result.warnings = Self.uniqueWarnings(result.warnings + [warning.rawValue])
        return result
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, applied, scope, scopeSource, provider, from, to, env, lease, policy
        case handoffRequired, warnings, refusal
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.schemaVersion, forKey: .schemaVersion)
        try container.encode(self.applied, forKey: .applied)
        try container.encode(self.scope, forKey: .scope)
        try container.encode(self.scopeSource, forKey: .scopeSource)
        try container.encodeIfPresent(self.provider, forKey: .provider)
        try container.encodeNullable(self.from, forKey: .from)
        try container.encodeNullable(self.to, forKey: .to)
        try container.encodeNullable(self.env, forKey: .env)
        try container.encodeNullable(self.lease, forKey: .lease)
        try container.encodeIfPresent(self.policy, forKey: .policy)
        try container.encode(self.handoffRequired, forKey: .handoffRequired)
        try container.encode(self.warnings, forKey: .warnings)
        try container.encodeNullable(self.refusal, forKey: .refusal)
    }
}
