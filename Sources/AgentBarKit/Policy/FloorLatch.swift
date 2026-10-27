import Foundation

public struct FloorLatch: Codable, Hashable, Sendable {
    public let accountKey: AccountKey
    public let window: QuotaWindowKind
    public let releaseAt: Date?
    public let latchedAt: Date
    /// Retained for unknown-reset cooldowns, even if later snapshots omit the window.
    public let windowMinutes: Int?

    public init(
        accountKey: AccountKey,
        window: QuotaWindowKind,
        releaseAt: Date?,
        latchedAt: Date,
        windowMinutes: Int? = nil)
    {
        self.accountKey = accountKey
        self.window = window
        self.releaseAt = releaseAt
        self.latchedAt = latchedAt
        self.windowMinutes = windowMinutes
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
            let binding = self.usageFresh(view, now: now) ? self.binding(for: view, now: now) : nil
            if let latch = previous[key], let retained = self.retainedLatch(latch, view: view, now: now) {
                result[key] = retained
                continue
            }
            if let binding, binding.remaining <= floor {
                result[key] = FloorLatch(
                    accountKey: key,
                    window: binding.kind,
                    releaseAt: self.eligibleAt(for: view, threshold: floor, now: now),
                    latchedAt: now,
                    windowMinutes: view.window(binding.kind)?.windowMinutes)
            }
        }
        return result
    }

    private func retainedLatch(_ latch: FloorLatch, view: AccountUsageView, now: Date) -> FloorLatch? {
        let window = view.window(latch.window)
        let fresh = self.usageFresh(view, now: now)
        let releaseAt = latch.releaseAt ?? (fresh ? window?.resetsAt : nil)
        let minutes = latch.windowMinutes ?? (latch.releaseAt == nil && fresh ? window?.windowMinutes : nil)
        if let releaseAt {
            if now >= releaseAt || (window?.resetsAt.map { $0 > releaseAt } ?? false) { return nil }
        } else if let minutes, minutes > 0,
                  now >= latch.latchedAt.addingTimeInterval(Double(minutes) * 60)
        {
            return nil
        }
        return FloorLatch(
            accountKey: latch.accountKey,
            window: latch.window,
            releaseAt: releaseAt,
            latchedAt: latch.latchedAt,
            windowMinutes: minutes)
    }
}
