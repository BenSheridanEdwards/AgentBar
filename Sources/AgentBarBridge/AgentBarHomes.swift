import CodexBarCore
import Foundation

/// Provider homes and subprocess environment supplied by the caller, never discovered implicitly.
public struct AgentBarHomes: Sendable {
    @ProcessEnvironment public var baseEnvironment: [String: String]
    public let userHome: URL

    public init(baseEnvironment: [String: String], userHome: URL) {
        self.baseEnvironment = baseEnvironment
        self.userHome = userHome
    }
}
