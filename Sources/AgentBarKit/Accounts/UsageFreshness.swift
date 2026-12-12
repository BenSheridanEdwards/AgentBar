import Foundation

/// Shared measurement-age rule for routing and usage presentation.
public enum UsageFreshness: String, Encodable, Sendable {
    case fresh, stale, unknown

    public static func classify(
        measuredAt: Date?,
        now: Date,
        maxAgeSeconds: Int = AccountPolicy.default.maxUsageAgeSeconds) -> Self
    {
        guard let measuredAt else { return .unknown }
        return now.timeIntervalSince(measuredAt) <= Double(maxAgeSeconds) ? .fresh : .stale
    }
}
