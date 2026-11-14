import Foundation

public enum RecommendationAction: String, Codable, CaseIterable, Sendable {
    case stay
    case switchAccount = "switch-account"
    case switchProvider = "switch-provider"
    case wait
}

public enum Urgency: String, Codable, CaseIterable, Sendable {
    case none, now, atNextBoundary
}

public struct ReasonCode: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public static let currentPreferred = Self("current-preferred")
    public static let chainPreferred = Self("chain-preferred")
    public static let currentAtFloor = Self("current-at-floor")
    public static let currentExhausted = Self("current-exhausted")
    public static let currentUnavailable = Self("current-unavailable")
    public static let currentProviderExcluded = Self("current-provider-excluded")
    public static let currentAccountDisabled = Self("current-account-disabled")
    public static let currentAccountExpired = Self("current-account-expired")
    public static let currentAccountExhausted = Self("current-account-exhausted")
    public static let allExhausted = Self("all-exhausted")

    public static func wait(_ role: AgentRole) -> Self {
        Self("\(role.rawValue)-wait")
    }

    public static func fallback(_ role: AgentRole) -> Self {
        Self("\(role.rawValue)-fallback")
    }

    public init(from decoder: any Decoder) throws {
        self.rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self.rawValue)
    }
}

public struct Recommendation: Codable, Hashable, Sendable {
    public let action: RecommendationAction
    public let provider: AccountProvider?
    public let accountKey: AccountKey?
    public let preferenceRank: Int?
    public let urgency: Urgency
    public let reason: ReasonCode
    public let detail: String
    public let waitUntil: Date?
    public let handoffRequired: Bool

    public init(
        action: RecommendationAction,
        provider: AccountProvider?,
        accountKey: AccountKey?,
        preferenceRank: Int?,
        urgency: Urgency,
        reason: ReasonCode,
        detail: String,
        waitUntil: Date?,
        handoffRequired: Bool)
    {
        self.action = action
        self.provider = provider
        self.accountKey = accountKey
        self.preferenceRank = preferenceRank
        self.urgency = urgency
        self.reason = reason
        self.detail = detail
        self.waitUntil = waitUntil
        self.handoffRequired = handoffRequired
    }

    private enum CodingKeys: String, CodingKey {
        case action, provider, accountKey, preferenceRank, urgency, reason, detail, waitUntil, handoffRequired
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.action, forKey: .action)
        try container.encodeNullable(self.provider, forKey: .provider)
        try container.encodeNullable(self.accountKey, forKey: .accountKey)
        try container.encodeNullable(self.preferenceRank, forKey: .preferenceRank)
        try container.encode(self.urgency, forKey: .urgency)
        try container.encode(self.reason, forKey: .reason)
        try container.encode(self.detail, forKey: .detail)
        try container.encodeNullable(self.waitUntil, forKey: .waitUntil)
        try container.encode(self.handoffRequired, forKey: .handoffRequired)
    }
}

public struct ChainEntry: Codable, Hashable, Sendable {
    public let rank: Int
    public let accountKey: AccountKey
    public let provider: AccountProvider
    public let tier: Tier
    public let allowedNow: Bool
    public let remainingPercentBinding: Double?
    public let score: Double?
    public let reason: IneligibilityReason?

    public init(
        rank: Int,
        accountKey: AccountKey,
        provider: AccountProvider,
        tier: Tier,
        allowedNow: Bool,
        remainingPercentBinding: Double?,
        reason: IneligibilityReason? = nil,
        score: Double? = nil)
    {
        self.rank = rank
        self.accountKey = accountKey
        self.provider = provider
        self.tier = tier
        self.allowedNow = allowedNow
        self.remainingPercentBinding = remainingPercentBinding
        self.reason = reason
        self.score = score
    }

    private enum CodingKeys: String, CodingKey {
        case rank, accountKey, provider, tier, allowedNow, remainingPercentBinding, reason, score
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.rank = try container.decode(Int.self, forKey: .rank)
        self.accountKey = try container.decode(AccountKey.self, forKey: .accountKey)
        self.provider = try container.decode(AccountProvider.self, forKey: .provider)
        self.tier = try container.decode(Tier.self, forKey: .tier)
        self.allowedNow = try container.decode(Bool.self, forKey: .allowedNow)
        self.remainingPercentBinding = try container.decodeIfPresent(Double.self, forKey: .remainingPercentBinding)
        self.reason = try container.decodeIfPresent(IneligibilityReason.self, forKey: .reason)
        self.score = try container.decodeIfPresent(Double.self, forKey: .score)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.rank, forKey: .rank)
        try container.encode(self.accountKey, forKey: .accountKey)
        try container.encode(self.provider, forKey: .provider)
        try container.encode(self.tier, forKey: .tier)
        try container.encode(self.allowedNow, forKey: .allowedNow)
        try container.encodeNullable(self.remainingPercentBinding, forKey: .remainingPercentBinding)
        try container.encodeNullable(self.score, forKey: .score)
        try container.encodeNullable(self.reason, forKey: .reason)
    }
}

public struct RecommendationOutcome: Sendable {
    public let evaluation: PolicyEvaluation
    public let recommendation: Recommendation
    public let current: AccountEvaluation?
    public let target: AccountEvaluation?
    public let warnings: [PolicyWarning]

    public init(
        evaluation: PolicyEvaluation,
        recommendation: Recommendation,
        current: AccountEvaluation?,
        target: AccountEvaluation?,
        warnings: [PolicyWarning])
    {
        self.evaluation = evaluation
        self.recommendation = recommendation
        self.current = current
        self.target = target
        self.warnings = warnings
    }
}
