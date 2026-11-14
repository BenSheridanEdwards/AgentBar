import Foundation

public struct FloorLatch: Codable, Hashable, Sendable {
    public let accountKey: AccountKey
    public let window: QuotaWindowKind
    public let releaseAt: Date?
    public let latchedAt: Date

    public init(accountKey: AccountKey, window: QuotaWindowKind, releaseAt: Date?, latchedAt: Date) {
        self.accountKey = accountKey
        self.window = window
        self.releaseAt = releaseAt
        self.latchedAt = latchedAt
    }
}

extension AccountPolicyEngine {
    /// Folds observations into new state without changing the supplied state or consulting a clock.
    public func updatedLatches(
        previous: [AccountKey: FloorLatch],
        accounts: [AccountUsageView],
        now: Date) -> [AccountKey: FloorLatch]
    {
        var result: [AccountKey: FloorLatch] = [:]
        for view in accounts {
            guard let key = view.accountKey, let floor = self.policy.floorPercent(for: view.provider) else { continue }
            let binding = self.quotaMeasurementFresh(view, now: now) ? self.binding(for: view, now: now) : nil
            if let latch = previous[key] {
                let releasedByReset = latch.releaseAt.map { releaseAt in
                    let windows = self.policy.bindingWindows(for: view.provider).compactMap { view.window($0) }
                    // Even stale quota can disprove rollover; it cannot create or extend this latch.
                    let stillLow = windows.contains { window in
                        guard let remaining = Self.remaining(window), remaining <= floor,
                              let reset = window.resetsAt else { return false }
                        return now < reset && reset <= releaseAt
                    }
                    return now >= releaseAt || (!stillLow && windows.contains { window in
                        window.resetsAt.map { $0 > releaseAt } ?? false
                    })
                } ?? false
                let releasedByHeadroom = latch
                    .releaseAt == nil && (binding.map { $0.remaining > floor + self.policy.hysteresisPercent } ?? false)
                let releasedByLength = latch.releaseAt == nil && (view.window(latch.window)?.windowMinutes.map {
                    now >= latch.latchedAt.addingTimeInterval(Double($0) * 60)
                } ?? false)
                if !releasedByReset, !releasedByHeadroom, !releasedByLength {
                    result[key] = latch
                    continue
                }
            }
            if let binding, binding.remaining <= floor {
                result[key] = FloorLatch(
                    accountKey: key,
                    window: binding.kind,
                    releaseAt: self.cooldownEnd(for: view, floor: floor, now: now),
                    latchedAt: now)
            }
        }
        return result
    }
}
