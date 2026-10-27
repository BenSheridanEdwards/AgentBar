import Foundation

/// One account's quota evidence. Credit availability alone is never evidence of paid spending.
public struct StepUsageReading: Codable, Sendable {
    public let remaining: Double?
    public let spendingCredits: Bool
    public let creditBalance: Double?
    public var sessionID: String?
    public var resetsAt: Date?
    public var measuredAt: Date?
    public var window: QuotaWindowKind?

    public init(
        remaining: Double?,
        spendingCredits: Bool = false,
        creditBalance: Double? = nil)
    {
        self.remaining = remaining.flatMap { $0.isFinite ? min(100, max(0, $0)) : nil }
        self.spendingCredits = spendingCredits
        self.creditBalance = creditBalance.flatMap { $0.isFinite ? $0 : nil }
    }
}

public struct StepWatchDecision: Sendable {
    public let reason: String?
    /// Percentage points per second, never negative across a quota reset.
    public let burnRate: Double
    public let overridden: Bool
    public init(
        reason: String?,
        burnRate: Double,
        overridden: Bool)
    {
        self.reason = reason
        self.burnRate = burnRate
        self.overridden = overridden
    }

    public var shouldStop: Bool {
        self.reason != nil && !self.overridden
    }
}

/// Pure policy: time, evidence and override are supplied by the caller; balance never affects the decision.
public struct StepWatcher: Sendable {
    private let pollSeconds: Double
    private let marginPercent: Double
    private let floorPercent: Double
    private let overrideFloor: Bool
    private var previous: (
        remaining: Double,
        at: Date)?
    private var previousCreditBalance: Double?
    private var unknownPolls = 0

    public init(
        pollSeconds: Double,
        marginPercent: Double,
        overrideFloor: Bool = false,
        floorPercent: Double = 15)
    {
        self.pollSeconds = pollSeconds
        self.marginPercent = marginPercent
        self.overrideFloor = overrideFloor
        self.floorPercent = max(15, floorPercent)
    }

    public mutating func observe(
        _ reading: StepUsageReading?,
        at: Date) -> StepWatchDecision
    {
        var burnRate = 0.0
        var reason: String?
        if let remaining = reading?.remaining {
            self.unknownPolls = 0
            if let previous = self.previous, at > previous.at {
                burnRate = max(0, (previous.remaining - remaining) / at.timeIntervalSince(previous.at))
            }
            self.previous = (remaining, at)
            if remaining <= 0 {
                reason = "exhausted"
            } else if remaining - burnRate * self.pollSeconds <= self.floorPercent + self.marginPercent {
                reason = "projected-floor"
            }
        } else {
            self.unknownPolls += 1
            if self.unknownPolls >= 3 { reason = "usage-unknown" }
        }
        let balanceFell = reading?.creditBalance.map { balance in
            self.previousCreditBalance.map { balance < $0 } ?? false
        } ?? false
        if reading?.spendingCredits == true || balanceFell { reason = "credits" }
        if let balance = reading?.creditBalance { self.previousCreditBalance = balance }
        return StepWatchDecision(
            reason: reason,
            burnRate: burnRate,
            overridden: reason != nil && self.overrideFloor)
    }
}
