import Foundation

public struct WindowSample: Codable, Hashable, Sendable {
    public let kind: QuotaWindowKind
    public let usedPercent: Double?
    public let resetsAt: Date?
    public let windowMinutes: Int?
    public let isSyntheticPlaceholder: Bool

    public init(
        kind: QuotaWindowKind,
        usedPercent: Double?,
        resetsAt: Date?,
        windowMinutes: Int?,
        isSyntheticPlaceholder: Bool = false)
    {
        self.kind = kind
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.windowMinutes = windowMinutes
        self.isSyntheticPlaceholder = isSyntheticPlaceholder
    }
}

public struct AccountWindowView: Codable, Hashable, Sendable {
    public let kind: QuotaWindowKind
    public let remainingPercent: Double?
    public let resetsAt: Date?
    public let windowMinutes: Int?

    public init(sample: WindowSample) {
        let remaining: Double? = if !sample.isSyntheticPlaceholder, let used = sample.usedPercent, used.isFinite {
            min(100, max(0, 100 - used))
        } else {
            nil
        }
        self.init(
            kind: sample.kind,
            remainingPercent: remaining,
            resetsAt: sample.resetsAt,
            windowMinutes: sample.windowMinutes)
    }

    public init(kind: QuotaWindowKind, remainingPercent: Double?, resetsAt: Date?, windowMinutes: Int?) {
        self.kind = kind
        self.remainingPercent = remainingPercent
        self.resetsAt = resetsAt
        self.windowMinutes = windowMinutes
    }
}

/// Account-local paid credits, independent of the plan quota percentages.
public struct AccountCredits: Codable, Sendable {
    public let balance: Double?
    public let planLimitReached: Bool?
    public let measuredAt: Date?

    public init(balance: Double?, planLimitReached: Bool? = nil, measuredAt: Date? = nil) {
        self.balance = balance
        self.planLimitReached = planLimitReached
        self.measuredAt = measuredAt
    }
}

public struct AccountUsageObservation: Codable, Sendable {
    public let ref: AccountRef
    public let isActive: Bool
    public let isDisplaySelected: Bool
    public let canSwitchTo: Bool
    public let credentialState: CredentialState
    public let windows: [WindowSample]
    public let credits: AccountCredits?
    public let dataConfidence: UsageConfidence?
    public let measuredAt: Date?
    public let measuredBy: MachineID?
    public let error: String?

    public init(
        ref: AccountRef,
        isActive: Bool = false,
        isDisplaySelected: Bool = false,
        canSwitchTo: Bool = false,
        credentialState: CredentialState = .unknown,
        windows: [WindowSample] = [],
        credits: AccountCredits? = nil,
        dataConfidence: UsageConfidence? = nil,
        measuredAt: Date? = nil,
        measuredBy: MachineID? = nil,
        error: String? = nil)
    {
        self.ref = ref
        self.isActive = isActive
        self.isDisplaySelected = isDisplaySelected
        self.canSwitchTo = canSwitchTo
        self.credentialState = credentialState
        self.windows = windows
        self.credits = credits
        self.dataConfidence = dataConfidence
        self.measuredAt = measuredAt
        self.measuredBy = measuredBy
        self.error = error
    }
}

public struct AccountUsageView: Codable, Sendable {
    public let ref: AccountRef
    public let accountKey: AccountKey?
    public let label: String
    public let isActive: Bool
    public let isDisplaySelected: Bool
    public let canSwitchTo: Bool
    public let credentialState: CredentialState
    public let windows: [AccountWindowView]
    public let credits: AccountCredits?
    public let dataConfidence: UsageConfidence?
    public let measuredAt: Date?
    public let measuredBy: MachineID?
    public let error: String?
    /// Manual restriction. Nil means no annotation status; it is unrelated to `isActive`.
    public let status: AccountStatus?
    public let expiresAt: AccountExpiry?
    public let note: String?

    public init(
        ref: AccountRef,
        accountKey: AccountKey?,
        label: String,
        isActive: Bool = false,
        isDisplaySelected: Bool = false,
        canSwitchTo: Bool = false,
        credentialState: CredentialState = .unknown,
        windows: [AccountWindowView] = [],
        credits: AccountCredits? = nil,
        dataConfidence: UsageConfidence? = nil,
        measuredAt: Date? = nil,
        measuredBy: MachineID? = nil,
        error: String? = nil,
        status: AccountStatus? = nil,
        expiresAt: AccountExpiry? = nil,
        note: String? = nil)
    {
        self.ref = ref
        self.accountKey = accountKey
        self.label = label
        self.isActive = isActive
        self.isDisplaySelected = isDisplaySelected
        self.canSwitchTo = canSwitchTo
        self.credentialState = credentialState
        self.windows = windows
        self.credits = credits
        self.dataConfidence = dataConfidence
        self.measuredAt = measuredAt
        self.measuredBy = measuredBy
        self.error = error
        self.status = status
        self.expiresAt = expiresAt
        self.note = note
    }

    public var provider: AccountProvider {
        self.ref.provider
    }

    public func window(_ kind: QuotaWindowKind) -> AccountWindowView? {
        self.windows.first { $0.kind == kind }
    }
}
