import Foundation

/// Metadata returned by a future switching adapter; the core never resolves or writes any environment paths.
public struct SwitchOutcome: Sendable {
    public let env: [String: String]?
    public let unsetEnv: [String]
    public let leaseID: String?
    public let leaseExpiresAt: Date?
    public let warnings: [String]

    public init(
        env: [String: String]? = nil,
        unsetEnv: [String] = [],
        leaseID: String? = nil,
        leaseExpiresAt: Date? = nil,
        warnings: [String] = [])
    {
        self.env = env
        self.unsetEnv = unsetEnv
        self.leaseID = leaseID
        self.leaseExpiresAt = leaseExpiresAt
        self.warnings = warnings
    }
}

public protocol AccountSwitcher: Sendable {
    func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome
}

/// Deliberately refuses every plan, including handoffs and no-ops. Real adapters belong to ws/switching.
public struct UnavailableAccountSwitcher: AccountSwitcher {
    public init() {}

    public func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        throw SwitchRefusal(code: .switcherUnavailable, detail: "No account switching adapter is available")
    }
}
