import AgentBarKit
import CodexBarCore
import Foundation

/// CLI projections preserve the original measurement and the fetcher's storage convention.
enum CLIUsagePresentation {
    static func freshness(_ snapshot: UsageSnapshot, now: Date) -> UsageFreshness {
        UsageFreshness.classify(measuredAt: snapshot.updatedAt, now: now)
    }

    static func asOf(_ date: Date) -> String {
        "as of " + ISO8601DateFormatter().string(from: date)
    }

    static func normalized(_ snapshot: UsageSnapshot, provider: UsageProvider) -> UsageSnapshot {
        // Provider-specific by design: project legacy Claude weekly-primary storage into the weekly CLI lane.
        guard provider == .claude, snapshot.primary?.windowMinutes == 10080 else { return snapshot }
        return snapshot.with(primary: nil, secondary: snapshot.secondary ?? snapshot.primary)
    }

    static func resetLine(for window: RateWindow, style: ResetTimeDisplayStyle, now: Date) -> String? {
        if let reset = window.resetsAt, reset <= now { return "Reset time passed" }
        return UsageFormatter.resetLine(for: window, style: style, now: now)
    }
}
