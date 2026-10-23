import Foundation

public protocol AgentBarClock: Sendable {
    func now() -> Date
}

public struct SystemClock: AgentBarClock {
    public init() {}

    public func now() -> Date { Date() }
}
