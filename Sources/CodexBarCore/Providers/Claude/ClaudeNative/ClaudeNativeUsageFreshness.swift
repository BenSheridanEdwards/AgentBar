import Foundation

public enum ClaudeNativeUsageFreshness {
    public static func isFresh(_ usage: UsageSnapshot, now: Date) -> Bool {
        let age = now.timeIntervalSince(usage.updatedAt)
        guard age >= -300, age < 600 else { return false }
        let windows = [usage.primary, usage.secondary].compactMap(\.self)
        guard windows.contains(where: { !$0.isSyntheticPlaceholder && $0.usedPercent.isFinite }) else { return false }
        return !self.hasElapsedReset(usage, now: now)
    }

    static func hasElapsedReset(_ usage: UsageSnapshot, now: Date) -> Bool {
        [usage.primary, usage.secondary].compactMap(\.self).contains { window in
            guard let reset = window.resetsAt else { return false }
            return usage.updatedAt < reset && reset <= now
        }
    }
}
