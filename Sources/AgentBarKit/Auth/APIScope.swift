import Foundation

public enum APIScope: String, Codable, CaseIterable, Sendable, Comparable {
    case read
    case agentsWrite = "agents:write"
    case accountsSwitch = "accounts:switch"
    case peer

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
