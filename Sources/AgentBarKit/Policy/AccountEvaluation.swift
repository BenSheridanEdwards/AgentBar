import Foundation

public enum IneligibilityReason: String, Codable, CaseIterable, Sendable {
    case excludedProvider = "excluded-provider"
    case notSignedInHere = "not-signed-in-here"
    case loginStateUnavailable = "login-state-unavailable"
    case atFloor = "at-floor"
    case usageUnknown = "usage-unknown"
    case claimed, credential, exhausted, hysteresis
    case accountDisabled = "account-disabled"
    case accountExpired = "account-expired"
    case accountExhausted = "account-exhausted"
}

public struct PolicyWarning: RawRepresentable, Hashable, Codable, Sendable {
    public static let creditsLow = Self(rawValue: "credits-low")
    public static let usageUnknown = PolicyWarning("usage-unknown")

    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public static func low(_ provider: AccountProvider) -> Self {
        Self("\(provider.rawValue)-low")
    }

    public static func exhausted(_ provider: AccountProvider) -> Self {
        Self("\(provider.rawValue)-exhausted")
    }

    public init(from decoder: any Decoder) throws {
        self.rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self.rawValue)
    }
}

public struct ClaimSnapshot: Sendable {
    public var counts: [AccountKey: Int]
    public var heldByCaller: Set<AccountKey>

    public static let none = ClaimSnapshot()

    public init(counts: [AccountKey: Int] = [:], heldByCaller: Set<AccountKey> = []) {
        self.counts = counts
        self.heldByCaller = heldByCaller
    }
}

public struct AccountEvaluation: Sendable {
    public let view: AccountUsageView
    public let tier: Tier
    public let bindingWindow: QuotaWindowKind?
    public let remainingPercentBinding: Double?
    public let floorPercent: Double?
    public let atOrBelowFloor: Bool
    public let exhausted: Bool
    public let eligibleAt: Date?
    public let preferenceRank: Int?
    public let allowedNow: Bool
    public let reason: IneligibilityReason?
    public let unrestricted: Bool
    public let requiresApproval: Bool
    public let claims: Int
    /// Live claims excluding the caller's own claim, retained for explicit switch policy checks.
    public let claimsOthers: Int
    /// Collection freshness; eligibility separately uses the age of the last quota measurement during a retry pause.
    public let usageFresh: Bool
    public let warnings: [PolicyWarning]

    public var accountKey: AccountKey? {
        self.view.accountKey
    }

    public var provider: AccountProvider {
        self.view.provider
    }

    public var isEligible: Bool {
        self.allowedNow && !self.exhausted
    }

    func ranked(_ rank: Int?) -> Self {
        Self(
            view: self.view,
            tier: self.tier,
            bindingWindow: self.bindingWindow,
            remainingPercentBinding: self.remainingPercentBinding,
            floorPercent: self.floorPercent,
            atOrBelowFloor: self.atOrBelowFloor,
            exhausted: self.exhausted,
            eligibleAt: self.eligibleAt,
            preferenceRank: rank,
            allowedNow: self.allowedNow,
            reason: self.reason,
            unrestricted: self.unrestricted,
            requiresApproval: self.requiresApproval,
            claims: self.claims,
            claimsOthers: self.claimsOthers,
            usageFresh: self.usageFresh,
            warnings: self.warnings)
    }
}

public struct PolicyInput: Sendable {
    public var role: AgentRole?
    public var accounts: [AccountUsageView]
    public var claims: ClaimSnapshot
    public var latches: [AccountKey: FloorLatch]
    public var current: AccountKey?
    public var now: Date

    public init(
        role: AgentRole? = nil,
        accounts: [AccountUsageView],
        claims: ClaimSnapshot = .none,
        latches: [AccountKey: FloorLatch] = [:],
        current: AccountKey? = nil,
        now: Date)
    {
        self.role = role
        self.accounts = accounts
        self.claims = claims
        self.latches = latches
        self.current = current
        self.now = now
    }
}

public struct PolicyEvaluation: Sendable {
    public let selection: AccountSelection
    public let role: AgentRole
    public let roleDefaulted: Bool
    public let accounts: [AccountEvaluation]
    public let chain: [ChainEntry]
    public let primaryCount: Int

    public func evaluation(for key: AccountKey) -> AccountEvaluation? {
        self.accounts.first { $0.accountKey == key }
    }
}
