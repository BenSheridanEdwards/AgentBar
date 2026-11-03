import Foundation

public struct AccountSummaryDTO: Codable, Hashable, Sendable {
    public let accountKey: AccountKey?
    public let accountId: String
    public let provider: AccountProvider
    public let label: String
    public let isActive: Bool
    public let credentialState: CredentialState
    public let canSwitchTo: Bool
    public let measuredAt: Date?
    public let windows: [QuotaWindowKind: WindowDTO]?
    public let localLoginState: AccountLocalLoginState?
    public let creditBalance: Double?
    public let usageRetryAt: Date?
    /// Manual restriction. Nil means none; it is not the live `isActive` selection.
    public let status: AccountStatus?
    public let expiresAt: AccountExpiry?
    /// Local note. Shared JSON scrubs it with the same identity redaction as every other string.
    public let note: String?

    public init(view: AccountUsageView) {
        self.accountKey = view.accountKey
        self.accountId = view.ref.accountId
        self.provider = view.provider
        self.label = view.label
        self.isActive = view.isActive
        self.credentialState = view.credentialState
        self.canSwitchTo = view.canSwitchTo
        self.measuredAt = view.localLoginState == nil ? nil : view.measuredAt
        self.windows = view.localLoginState == nil ? nil : Dictionary(
            view.windows.map { ($0.kind, WindowDTO(view: $0)) }, uniquingKeysWith: { first, _ in first })
        self.localLoginState = view.localLoginState
        self.creditBalance = view.creditBalance
        self.usageRetryAt = view.usageRetryAt
        self.status = view.status
        self.expiresAt = view.expiresAt
        self.note = view.note
    }

    private enum CodingKeys: String, CodingKey {
        case creditBalance, accountKey, accountId, provider, label, isActive, credentialState, canSwitchTo,
             usageRetryAt,
             localLoginState
        case status, expiresAt, note, measuredAt, windows
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeNullable(self.accountKey, forKey: .accountKey)
        try container.encodeNullable(self.creditBalance, forKey: .creditBalance)
        try container.encode(self.accountId, forKey: .accountId)
        try container.encodeIfPresent(self.measuredAt, forKey: .measuredAt)
        try container.encodeIfPresent(self.windows, forKey: .windows)
        try container.encode(self.provider, forKey: .provider)
        try container.encode(self.label, forKey: .label)
        try container.encode(self.isActive, forKey: .isActive)
        try container.encode(self.credentialState, forKey: .credentialState)
        try container.encode(self.canSwitchTo, forKey: .canSwitchTo)
        try container.encodeNullable(self.usageRetryAt, forKey: .usageRetryAt)
        try container.encodeIfPresent(self.localLoginState, forKey: .localLoginState)
        try container.encodeNullable(self.status, forKey: .status)
        try container.encodeNullable(self.expiresAt, forKey: .expiresAt)
        try container.encodeNullable(self.note, forKey: .note)
    }
}

public struct AccountsDocument: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let machine: MachineID
    public let accounts: [AccountSummaryDTO]

    public init(machine: MachineID, accounts: [AccountSummaryDTO]) {
        self.schemaVersion = AgentBarKit.schemaVersion
        self.machine = machine
        self.accounts = accounts
    }
}

public struct WindowDTO: Codable, Hashable, Sendable {
    public let remainingPercent: Double?
    public let resetsAt: Date?
    public let windowMinutes: Int?

    public init(remainingPercent: Double?, resetsAt: Date? = nil, windowMinutes: Int? = nil) {
        self.remainingPercent = remainingPercent
        self.resetsAt = resetsAt
        self.windowMinutes = windowMinutes
    }

    public init(view: AccountWindowView) {
        self.init(
            remainingPercent: view.remainingPercent,
            resetsAt: view.resetsAt,
            windowMinutes: view.windowMinutes)
    }

    private enum CodingKeys: String, CodingKey {
        case remainingPercent, resetsAt, windowMinutes
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeNullable(self.remainingPercent, forKey: .remainingPercent)
        try container.encodeNullable(self.resetsAt, forKey: .resetsAt)
        try container.encodeNullable(self.windowMinutes, forKey: .windowMinutes)
    }
}

public struct AccountUsageDTO: Codable, Hashable, Sendable {
    public let accountKey: AccountKey?
    public let accountId: String
    public let provider: AccountProvider
    public let label: String
    public let isActive: Bool
    public let credentialState: CredentialState
    public let canSwitchTo: Bool
    public let localLoginState: AccountLocalLoginState?
    public let creditBalance: Double?
    public let usageRetryAt: Date?
    public let tier: Tier
    public let windows: [QuotaWindowKind: WindowDTO]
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
    public let inUseBy: [String]
    public let dataConfidence: UsageConfidence?
    public let measuredAt: Date?
    public let measuredBy: MachineID?
    public let usageFresh: Bool
    public let error: String?
    public let status: AccountStatus?
    public let expiresAt: AccountExpiry?
    public let note: String?

    public let warnings: [PolicyWarning]?

    public init(evaluation: AccountEvaluation, inUseBy: [String] = []) {
        let view = evaluation.view
        self.accountKey = view.accountKey
        self.accountId = view.ref.accountId
        self.provider = view.provider
        self.label = view.label
        self.isActive = view.isActive
        self.credentialState = view.credentialState
        self.canSwitchTo = view.canSwitchTo
        self.localLoginState = view.localLoginState
        self.creditBalance = view.creditBalance
        self.usageRetryAt = view.usageRetryAt
        self.tier = evaluation.tier
        self.windows = view.windows.reduce(into: [:]) { windows, window in
            // Match AccountUsageView.window: the first observation of a kind wins.
            if windows[window.kind] == nil {
                windows[window.kind] = WindowDTO(view: window)
            }
        }
        self.bindingWindow = evaluation.bindingWindow
        self.remainingPercentBinding = evaluation.remainingPercentBinding
        self.floorPercent = evaluation.floorPercent
        self.atOrBelowFloor = evaluation.atOrBelowFloor
        self.exhausted = evaluation.exhausted
        self.eligibleAt = evaluation.eligibleAt
        self.preferenceRank = evaluation.preferenceRank
        self.allowedNow = evaluation.allowedNow
        self.reason = evaluation.reason
        self.warnings = evaluation.warnings.isEmpty ? nil : evaluation.warnings
        self.unrestricted = evaluation.unrestricted
        self.requiresApproval = evaluation.requiresApproval
        self.claims = evaluation.claims
        self.inUseBy = inUseBy
        self.dataConfidence = view.dataConfidence
        self.measuredAt = view.measuredAt
        self.measuredBy = view.measuredBy
        self.usageFresh = evaluation.usageFresh
        self.error = view.error
        self.status = view.status
        self.expiresAt = view.expiresAt
        self.note = view.note
    }

    private enum CodingKeys: String, CodingKey {
        case creditBalance, accountKey, accountId, provider, label, isActive, credentialState, canSwitchTo,
             usageRetryAt,
             localLoginState
        case tier, windows, bindingWindow, remainingPercentBinding, floorPercent, atOrBelowFloor, exhausted
        case warnings
        case eligibleAt, preferenceRank, allowedNow, reason, unrestricted, requiresApproval, claims, inUseBy
        case dataConfidence, measuredAt, measuredBy, usageFresh, error
        case status, expiresAt, note
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(self.warnings, forKey: .warnings)
        try container.encodeNullable(self.accountKey, forKey: .accountKey)
        try container.encodeNullable(self.creditBalance, forKey: .creditBalance)
        try container.encode(self.accountId, forKey: .accountId)
        try container.encode(self.provider, forKey: .provider)
        try container.encode(self.label, forKey: .label)
        try container.encode(self.isActive, forKey: .isActive)
        try container.encode(self.credentialState, forKey: .credentialState)
        try container.encode(self.canSwitchTo, forKey: .canSwitchTo)
        try container.encodeNullable(self.usageRetryAt, forKey: .usageRetryAt)
        try container.encodeIfPresent(self.localLoginState, forKey: .localLoginState)
        try container.encode(self.tier, forKey: .tier)
        try container.encode(self.windows, forKey: .windows)
        try container.encodeNullable(self.bindingWindow, forKey: .bindingWindow)
        try container.encodeNullable(self.remainingPercentBinding, forKey: .remainingPercentBinding)
        try container.encodeNullable(self.floorPercent, forKey: .floorPercent)
        try container.encode(self.atOrBelowFloor, forKey: .atOrBelowFloor)
        try container.encode(self.exhausted, forKey: .exhausted)
        try container.encodeNullable(self.eligibleAt, forKey: .eligibleAt)
        try container.encodeNullable(self.preferenceRank, forKey: .preferenceRank)
        try container.encode(self.allowedNow, forKey: .allowedNow)
        try container.encodeNullable(self.reason, forKey: .reason)
        try container.encode(self.unrestricted, forKey: .unrestricted)
        try container.encode(self.requiresApproval, forKey: .requiresApproval)
        try container.encode(self.claims, forKey: .claims)
        try container.encode(self.inUseBy, forKey: .inUseBy)
        try container.encodeNullable(self.dataConfidence, forKey: .dataConfidence)
        try container.encodeNullable(self.measuredAt, forKey: .measuredAt)
        try container.encodeNullable(self.measuredBy, forKey: .measuredBy)
        try container.encode(self.usageFresh, forKey: .usageFresh)
        try container.encodeNullable(self.error, forKey: .error)
        try container.encodeNullable(self.status, forKey: .status)
        try container.encodeNullable(self.expiresAt, forKey: .expiresAt)
        try container.encodeNullable(self.note, forKey: .note)
    }
}

public enum UsageInclude: String, Codable, CaseIterable, Sendable {
    case agents, chains, peers, leases
}

public struct UsageDocument: Codable, Sendable {
    public let schemaVersion: Int
    public let generatedAt: Date
    public let machine: MachineID
    public let role: AgentRole
    public let roleDefaulted: Bool
    public let policy: PolicyDTO
    public let accounts: [AccountUsageDTO]
    public let agents: [AgentDTO]?
    public let fallbackChains: [AgentRole: [ChainEntry]]?
    public let warnings: [PolicyWarning]?

    public init(
        generatedAt: Date,
        machine: MachineID,
        evaluation: PolicyEvaluation,
        policy: AccountPolicy,
        accounts: [AccountUsageDTO],
        agents: [AgentDTO]? = nil,
        fallbackChains: [AgentRole: [ChainEntry]]? = nil,
        warnings: [PolicyWarning] = [])
    {
        self.schemaVersion = AgentBarKit.schemaVersion
        self.generatedAt = generatedAt
        self.machine = machine
        self.role = evaluation.role
        self.roleDefaulted = evaluation.roleDefaulted
        self.policy = PolicyDTO(policy: policy)
        self.accounts = accounts
        self.agents = agents
        self.fallbackChains = fallbackChains
        self.warnings = warnings.isEmpty ? nil : warnings
    }
}
