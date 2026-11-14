import Foundation

public struct RecommendationDocument: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let machine: MachineID
    public let role: AgentRole
    public let selection: AccountSelection
    public let roleDefaulted: Bool
    public let localLoginState: AccountLocalLoginState?
    public let measuredAt: Date?
    public let usageRetryAt: Date?
    public let recommendedNext: Recommendation
    public let modelHint: ModelHint?
    public let exhausted: Bool
    public let exhaustedReason: ExhaustedReason?
    public let fallbackChain: [ChainEntry]
    public let warnings: [PolicyWarning]

    public init(machine: MachineID, outcome: RecommendationOutcome, warnings: [PolicyWarning] = []) {
        self.schemaVersion = AgentBarKit.schemaVersion
        self.machine = machine
        self.role = outcome.evaluation.role
        self.selection = outcome.evaluation.selection
        self.roleDefaulted = outcome.evaluation.roleDefaulted
        self.localLoginState = outcome.target?.view.localLoginState
        self.measuredAt = self.localLoginState == nil ? nil : outcome.target?.view.measuredAt
        self.usageRetryAt = self.localLoginState == nil ? nil : outcome.target?.view.usageRetryAt
        self.recommendedNext = outcome.recommendation
        self.modelHint = outcome.recommendation.action == .wait
            ? nil : outcome.recommendation.provider.map(ModelHint.init)
        let chain = outcome.evaluation.chain.compactMap { outcome.evaluation.evaluation(for: $0.accountKey) }
        self.exhausted = outcome.recommendation.action == .wait && !chain.contains(where: \.isEligible)
        self.exhaustedReason = if !self.exhausted {
            nil
        } else if chain.isEmpty {
            .noChainAccounts
        } else if chain.allSatisfy({
            switch $0.reason {
            case .atFloor, .exhausted, .hysteresis, .accountExhausted: true
            default: false
            }
        }) {
            .allAtFloor
        } else {
            .allUnavailable
        }
        self.fallbackChain = outcome.evaluation.chain
        self.warnings = Array(Set(outcome.warnings + warnings)).sorted { $0.rawValue < $1.rawValue }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, machine, role, roleDefaulted, localLoginState, measuredAt, usageRetryAt
        case selection, recommendedNext, modelHint, exhausted, exhaustedReason, fallbackChain, warnings
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        self.machine = try container.decode(MachineID.self, forKey: .machine)
        self.role = try container.decode(AgentRole.self, forKey: .role)
        self.selection = try container.decodeIfPresent(AccountSelection.self, forKey: .selection) ?? .priority
        self.roleDefaulted = try container.decode(Bool.self, forKey: .roleDefaulted)
        self.localLoginState = try container.decodeIfPresent(AccountLocalLoginState.self, forKey: .localLoginState)
        self.measuredAt = try container.decodeIfPresent(Date.self, forKey: .measuredAt)
        self.usageRetryAt = try container.decodeIfPresent(Date.self, forKey: .usageRetryAt)
        self.recommendedNext = try container.decode(Recommendation.self, forKey: .recommendedNext)
        self.modelHint = try container.decodeIfPresent(ModelHint.self, forKey: .modelHint)
        self.exhausted = try container.decodeIfPresent(Bool.self, forKey: .exhausted) ?? false
        self.exhaustedReason = try container.decodeIfPresent(ExhaustedReason.self, forKey: .exhaustedReason)
        self.fallbackChain = try container.decode([ChainEntry].self, forKey: .fallbackChain)
        self.warnings = try container.decode([PolicyWarning].self, forKey: .warnings)
    }
}

public struct GuardCurrentDTO: Codable, Hashable, Sendable {
    public let accountKey: AccountKey?
    public let remainingBinding: Double?
    public let floorPercent: Double?

    public init(evaluation: AccountEvaluation) {
        self.accountKey = evaluation.accountKey
        self.remainingBinding = evaluation.remainingPercentBinding
        self.floorPercent = evaluation.floorPercent
    }

    private enum CodingKeys: String, CodingKey {
        case accountKey, remainingBinding, floorPercent
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeNullable(self.accountKey, forKey: .accountKey)
        try container.encodeNullable(self.remainingBinding, forKey: .remainingBinding)
        try container.encodeNullable(self.floorPercent, forKey: .floorPercent)
    }
}

public struct GuardTargetDTO: Codable, Hashable, Sendable {
    public let accountKey: AccountKey
    public let provider: AccountProvider
    public let handoffRequired: Bool

    public init(accountKey: AccountKey, provider: AccountProvider, handoffRequired: Bool) {
        self.accountKey = accountKey
        self.provider = provider
        self.handoffRequired = handoffRequired
    }
}

public struct GuardResult: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let ok: Bool
    public let action: RecommendationAction
    public let urgency: Urgency
    public let reason: ReasonCode?
    public let detail: String?
    public let current: GuardCurrentDTO?
    public let target: GuardTargetDTO?
    public let leaseConflict: Bool
    public let waitUntil: Date?
    public let warnings: [PolicyWarning]

    public init(
        outcome: RecommendationOutcome,
        leaseConflict: Bool = false,
        warnings: [PolicyWarning] = [])
    {
        let recommendation = outcome.recommendation
        self.schemaVersion = AgentBarKit.schemaVersion
        self.ok = recommendation.action == .stay && !leaseConflict
        self.action = recommendation.action
        self.urgency = recommendation.urgency
        self.reason = recommendation.reason
        self.detail = recommendation.detail
        self.current = outcome.current.map(GuardCurrentDTO.init)
        if recommendation.action != .stay,
           let accountKey = recommendation.accountKey,
           let provider = recommendation.provider
        {
            self.target = GuardTargetDTO(
                accountKey: accountKey,
                provider: provider,
                handoffRequired: recommendation.handoffRequired)
        } else {
            self.target = nil
        }
        self.leaseConflict = leaseConflict
        self.waitUntil = recommendation.waitUntil
        self.warnings = Array(Set(outcome.warnings + warnings)).sorted { $0.rawValue < $1.rawValue }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, ok, action, urgency, reason, detail, current, target, leaseConflict, waitUntil, warnings
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.schemaVersion, forKey: .schemaVersion)
        try container.encode(self.ok, forKey: .ok)
        try container.encode(self.action, forKey: .action)
        try container.encode(self.urgency, forKey: .urgency)
        try container.encodeIfPresent(self.reason, forKey: .reason)
        try container.encodeIfPresent(self.detail, forKey: .detail)
        try container.encodeNullable(self.current, forKey: .current)
        try container.encodeNullable(self.target, forKey: .target)
        try container.encode(self.leaseConflict, forKey: .leaseConflict)
        try container.encodeNullable(self.waitUntil, forKey: .waitUntil)
        try container.encode(self.warnings, forKey: .warnings)
    }
}
