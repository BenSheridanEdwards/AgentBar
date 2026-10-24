import Foundation

/// Retains supported switch paths for execution while keeping automatic diagnostics count-only.
public struct SwitchEnvironment: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public let codexHome: String?
    public let grokHome: String?
    public let unset: [String]

    public init(codexHome: String? = nil, grokHome: String? = nil, unset: [String] = []) {
        self.codexHome = codexHome
        self.grokHome = grokHome
        self.unset = unset
    }

    public var description: String {
        "SwitchEnvironment(\(self.entryCount) entries; redacted)"
    }

    public var debugDescription: String {
        self.description
    }

    public var customMirror: Mirror {
        Mirror(self, children: ["entryCount": self.entryCount], displayStyle: .struct)
    }

    private var entryCount: Int {
        (self.codexHome == nil ? 0 : 1) + (self.grokHome == nil ? 0 : 1) + self.unset.count
    }
}

/// Metadata returned by a future switching adapter; the core never resolves or writes any environment paths.
public struct SwitchOutcome: Sendable {
    public let env: SwitchEnvironment?
    public let leaseID: String?
    public let leaseExpiresAt: Date?
    public let warnings: [String]

    public init(
        env: SwitchEnvironment? = nil,
        leaseID: String? = nil,
        leaseExpiresAt: Date? = nil,
        warnings: [String] = [])
    {
        self.env = env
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
