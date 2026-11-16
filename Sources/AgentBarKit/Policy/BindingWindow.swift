import Foundation

extension AccountPolicyEngine {
    /// Directly constructed views receive the same finite, clamped treatment as samples.
    static func remaining(_ window: AccountWindowView) -> Double? {
        guard let remaining = window.remainingPercent, remaining.isFinite else { return nil }
        return min(100, max(0, remaining))
    }

    func usageFresh(_ view: AccountUsageView, now: Date) -> Bool {
        if let retryAt = view.usageRetryAt, retryAt > now { return false }
        return self.quotaMeasurementFresh(view, now: now)
    }

    /// A collection pause does not invalidate quota evidence that is still within the policy's age limit.
    func quotaMeasurementFresh(_ view: AccountUsageView, now: Date) -> Bool {
        UsageFreshness.classify(
            measuredAt: view.measuredAt, now: now, maxAgeSeconds: self.policy.maxUsageAgeSeconds) == .fresh
    }

    func effectiveRemaining(_ window: AccountWindowView, for view: AccountUsageView, now: Date) -> Double? {
        if view.dataConfidence == .unknown { return nil }
        if self.policy.floorPercent(for: view.provider) != nil, view.dataConfidence == .estimated {
            return nil
        }
        // A reset is not evidence of replenishment: a new observation is required.
        if let reset = window.resetsAt, let measuredAt = view.measuredAt, measuredAt < reset, reset <= now {
            return nil
        }
        return Self.remaining(window)
    }

    func binding(for view: AccountUsageView, now: Date) -> (kind: QuotaWindowKind, remaining: Double)? {
        var best: (kind: QuotaWindowKind, remaining: Double)?
        var bestReset: Date?
        for kind in self.policy.bindingWindows(for: view.provider) {
            guard let window = view.window(kind),
                  let remaining = self.effectiveRemaining(window, for: view, now: now)
            else { continue }
            let laterReset = window.resetsAt.map { reset in bestReset.map { reset > $0 } ?? true } ?? false
            if best == nil || remaining < best!.remaining || (remaining == best!.remaining && laterReset) {
                best = (kind, remaining)
                bestReset = window.resetsAt
            }
        }
        return best
    }

    /// Every blocking window must have a known reset; the last of those resets determines recovery.
    func eligibleAt(for view: AccountUsageView, threshold: Double, now: Date) -> Date? {
        var latest: Date?
        for kind in self.policy.bindingWindows(for: view.provider) {
            guard let window = view.window(kind),
                  let remaining = self.effectiveRemaining(window, for: view, now: now), remaining <= threshold
            else { continue }
            guard let reset = window.resetsAt else { return nil }
            if latest == nil || reset > latest! { latest = reset }
        }
        return latest
    }

    func cooldownEnd(for view: AccountUsageView, floor: Double, now: Date) -> Date? {
        for kind in self.policy.bindingWindows(for: view.provider) {
            guard let window = view.window(kind),
                  let remaining = self.effectiveRemaining(window, for: view, now: now), remaining <= floor
            else { continue }
            guard let reset = window.resetsAt, reset > now else { return nil }
        }
        return self.eligibleAt(for: view, threshold: floor, now: now)
    }
}
