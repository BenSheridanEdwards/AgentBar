import Foundation

public enum SwitchPhase: Sendable, Hashable {
    case planned
    case applying
    case applied
    case refused(SwitchRefusalCode)
    case reverted
    case diverged
}

public struct SwitchEvent: Sendable, Hashable {
    public let at: Date
    public let phase: SwitchPhase
    public let result: SwitchResult?
    /// Post-checks retain an opaque target key without retaining a switch result or its environment.
    public let accountKey: AccountKey?

    public init(at: Date, phase: SwitchPhase, result: SwitchResult? = nil, accountKey: AccountKey? = nil) {
        self.at = at
        self.phase = phase
        self.result = result
        self.accountKey = accountKey ?? result?.to
    }
}

/// A pure reducer; presentation layers may wrap this value in their own observable model.
public struct AccountSwitchState: Sendable, Hashable {
    public private(set) var last: SwitchEvent?
    public private(set) var revertedAccounts: Set<AccountKey> = []

    public init() {}

    public mutating func apply(_ event: SwitchEvent) {
        self.last = event
        guard let account = event.accountKey else { return }
        switch event.phase {
        case .reverted, .diverged:
            self.revertedAccounts.insert(account)
        case .applied:
            self.revertedAccounts.remove(account)
        case .planned, .applying, .refused:
            break
        }
    }
}
