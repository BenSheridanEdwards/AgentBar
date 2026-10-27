import Foundation

public struct FloorLatch: Codable, Hashable, Sendable {
    public let accountKey: AccountKey
    public let window: QuotaWindowKind
    public let releaseAt: Date?
    public let latchedAt: Date
    /// Retained for unknown-reset cooldowns, even if later snapshots omit the window.
    public let windowMinutes: Int?
    public let spendingCredits: Bool?
    /// Identity for account-key reuse checks; absent in older snapshots.
    public let ref: AccountRef?

    public init(
        accountKey: AccountKey,
        window: QuotaWindowKind,
        releaseAt: Date?,
        latchedAt: Date,
        windowMinutes: Int? = nil,
        spendingCredits: Bool? = nil,
        ref: AccountRef? = nil)
    {
        self.accountKey = accountKey
        self.window = window
        self.releaseAt = releaseAt
        self.latchedAt = latchedAt
        self.windowMinutes = windowMinutes
        self.spendingCredits = spendingCredits
        self.ref = ref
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
            guard let key = view.accountKey else { continue }
            let floor = self.policy.floorPercent(for: view.provider)
            let binding = self.usageFresh(view, now: now) ? self.binding(for: view, now: now) : nil
            if let latch = previous[key],
               floor != nil || (view.provider == .codex && latch.spendingCredits == true),
               let retained = self.retainedLatch(latch, view: view, now: now)
            {
                result[key] = retained
                continue
            }
            if let binding, let floor, binding.remaining <= floor {
                result[key] = FloorLatch(
                    accountKey: key,
                    window: binding.kind,
                    releaseAt: self.eligibleAt(for: view, threshold: floor, now: now),
                    latchedAt: now,
                    windowMinutes: view.window(binding.kind)?.windowMinutes,
                    ref: view.ref)
            }
        }
        return result
    }

    private func retainedLatch(_ latch: FloorLatch, view: AccountUsageView, now: Date) -> FloorLatch? {
        if let ref = latch.ref, ref != view.ref { return nil }
        let window = view.window(latch.window)
        let fresh = self.usageFresh(view, now: now)
        let minutes = latch.windowMinutes ?? (latch.releaseAt == nil && fresh ? window?.windowMinutes : nil)
        var releaseAt = latch.releaseAt
        if releaseAt == nil {
            let cap = minutes.flatMap { $0 > 0 ? latch.latchedAt.addingTimeInterval(Double($0) * 60) : nil }
            // Check expiry before learning: a later reading may already describe the next window.
            if let cap, now >= cap { return nil }
            if fresh, let reset = window?.resetsAt {
                releaseAt = cap.map { min(reset, $0) } ?? reset
            }
        }
        if let releaseAt {
            let rolledOver = latch.releaseAt != nil && (window?.resetsAt.map { $0 > releaseAt } ?? false)
            if now >= releaseAt || rolledOver { return nil }
        }
        return FloorLatch(
            accountKey: latch.accountKey,
            window: latch.window,
            releaseAt: releaseAt,
            latchedAt: latch.latchedAt,
            windowMinutes: minutes,
            spendingCredits: latch.spendingCredits,
            ref: latch.ref)
    }
}
