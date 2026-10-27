import Foundation

/// Last fresh paid balance and the quota window it belongs to. No credential material is retained.
public struct AccountCreditBalance: Codable, Sendable {
    public let accountKey: AccountKey
    public let ref: AccountRef
    public let balance: Double
    /// Numeric time preserves observation ordering across writes within the same second.
    public let measurementTime: TimeInterval
    public let window: QuotaWindowKind
    public let resetsAt: Date?
    public let windowMinutes: Int?
    public let windowStartedAt: Date
}

public struct AccountPolicyState: Sendable {
    public var latches: [AccountKey: FloorLatch]
    public var creditBalances: [AccountKey: AccountCreditBalance]

    public init(
        latches: [AccountKey: FloorLatch] = [:],
        creditBalances: [AccountKey: AccountCreditBalance] = [:])
    {
        self.latches = latches
        self.creditBalances = creditBalances
    }
}

extension AccountPolicyEngine {
    /// Pure observation fold; persistent stores run this inside their read/merge/write lock.
    public func updatedPolicyState(
        previous: AccountPolicyState,
        accounts: [AccountUsageView],
        now: Date) -> AccountPolicyState
    {
        var state = previous
        for view in accounts {
            guard let key = view.accountKey, let prior = state.creditBalances[key], prior.ref != view.ref else {
                continue
            }
            state.creditBalances.removeValue(forKey: key)
            state.latches.removeValue(forKey: key)
        }
        state.latches = self.updatedLatches(previous: state.latches, accounts: accounts, now: now)
        for view in accounts {
            guard let key = view.accountKey,
                  let measuredAt = self.creditMeasurement(for: view, now: now),
                  let credits = view.credits, let binding = self.binding(for: view, now: now),
                  let window = view.window(binding.kind)
            else { continue }
            let prior = state.creditBalances[key]
            let time = measuredAt.timeIntervalSince1970
            if let prior, time <= prior.measurementTime { continue }
            let rolledOver = prior.map { Self.creditWindowReset($0, view: view, now: now) } ?? true
            let balance = credits.balance.flatMap { $0.isFinite ? $0 : nil }
            let spending = balance.flatMap { balance in prior.map { !rolledOver && balance < $0.balance } } ?? false
            if let balance {
                state.creditBalances[key] = AccountCreditBalance(
                    accountKey: key,
                    ref: view.ref,
                    balance: balance,
                    measurementTime: time,
                    window: binding.kind,
                    resetsAt: window.resetsAt ?? (rolledOver ? nil : prior?.resetsAt),
                    windowMinutes: window.windowMinutes,
                    windowStartedAt: !rolledOver && prior?.window == binding.kind
                        ? (prior?.windowStartedAt ?? measuredAt) : measuredAt)
            }
            if spending || credits.planLimitReached == true {
                let latch = state.latches[key] ?? FloorLatch(
                    accountKey: key,
                    window: binding.kind,
                    releaseAt: window.resetsAt,
                    latchedAt: now,
                    windowMinutes: window.windowMinutes,
                    ref: view.ref)
                state.latches[key] = FloorLatch(
                    accountKey: key,
                    window: latch.window,
                    releaseAt: latch.releaseAt,
                    latchedAt: latch.latchedAt,
                    windowMinutes: latch.windowMinutes,
                    spendingCredits: spending ? true : latch.spendingCredits,
                    ref: view.ref)
            }
        }
        return state
    }

    func creditMeasurement(for view: AccountUsageView, now: Date) -> Date? {
        guard view.provider == .codex, self.usageFresh(view, now: now), view.error == nil,
              view.dataConfidence != .estimated, let credits = view.credits,
              let measuredAt = credits.measuredAt ?? view.measuredAt,
              now.timeIntervalSince(measuredAt) <= Double(self.policy.maxUsageAgeSeconds)
        else { return nil }
        return measuredAt
    }

    private static func creditWindowReset(_ prior: AccountCreditBalance, view: AccountUsageView, now: Date) -> Bool {
        guard let window = view.window(prior.window) else { return true }
        if let reset = prior.resetsAt {
            return now >= reset || (window.resetsAt.map { $0 > reset } ?? false)
        }
        if let minutes = prior.windowMinutes, minutes > 0 {
            return now >= prior.windowStartedAt.addingTimeInterval(Double(minutes) * 60)
        }
        return false
    }
}
