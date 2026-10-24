public enum MCPProtocolVersion: String, CaseIterable, Sendable, Comparable {
    case v2024_11_05 = "2024-11-05"
    case v2025_03_26 = "2025-03-26"
    case v2025_06_18 = "2025-06-18"
    case v2025_11_25 = "2025-11-25"

    public static let latest = Self.v2025_11_25

    var hasToolAnnotations: Bool {
        self >= .v2025_03_26
    }

    var hasStructuredContent: Bool {
        self >= .v2025_06_18
    }

    private var ordinal: Int {
        switch self {
        case .v2024_11_05: 0
        case .v2025_03_26: 1
        case .v2025_06_18: 2
        case .v2025_11_25: 3
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.ordinal < rhs.ordinal }
}
