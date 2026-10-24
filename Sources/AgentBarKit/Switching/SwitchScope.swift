import Foundation

public enum ScopeSource: String, Codable, CaseIterable, Sendable {
    case request, `default`
}

public struct SwitchCapabilities: Sendable {
    public var supportedScopes: [AccountProvider: Set<SwitchScope>]

    /// Provider-specific by design: the per-provider switch mechanisms that exist today (scopes table).
    public static let current = SwitchCapabilities(supportedScopes: [
        .codex: [.agent, .machine],
        .claude: [.machine],
        .grok: [.agent],
        .opencodego: [],
    ])

    public init(supportedScopes: [AccountProvider: Set<SwitchScope>]) {
        self.supportedScopes = supportedScopes
    }

    public func supports(_ scope: SwitchScope, for provider: AccountProvider) -> Bool {
        self.supportedScopes[provider]?.contains(scope) == true
    }

    public func isHandoffOnly(_ provider: AccountProvider) -> Bool {
        self.supportedScopes[provider, default: []].isEmpty
    }

    public func preferredScope(for provider: AccountProvider) -> SwitchScope {
        self.supports(.agent, for: provider) ? .agent : .machine
    }
}

public enum ScopeDecision: Hashable, Sendable {
    case credentialSwitch(scope: SwitchScope, source: ScopeSource)
    case handoff(source: ScopeSource, warnings: [PolicyWarning])
    case refused(code: SwitchRefusalCode, detail: String)
}

public enum SwitchScopeResolver {
    public static func resolve(
        requested: SwitchScope?,
        from: AccountProvider?,
        to: AccountProvider,
        policy: SwitchingPolicy,
        capabilities: SwitchCapabilities = .current) -> ScopeDecision
    {
        let source: ScopeSource = requested == nil ? .default : .request
        if capabilities.isHandoffOnly(to), !SwitchCapabilities.current.isHandoffOnly(to), from == nil || from == to {
            return .refused(
                code: .switcherUnavailable,
                detail: "No Agent Bar switch adapter is available for this account")
        }
        if capabilities.isHandoffOnly(to) || (from != nil && from != to) {
            let warnings: [PolicyWarning] = requested == .machine ? [PolicyWarning("scope-ignored-for-handoff")] : []
            return .handoff(source: source, warnings: warnings)
        }

        let scope = requested ?? policy.defaultScope[to] ?? capabilities.preferredScope(for: to)
        guard capabilities.supports(scope, for: to) else {
            return .refused(
                code: .scopeUnsupported,
                detail: "\(to.rawValue) does not support scope \(scope.rawValue)")
        }
        return .credentialSwitch(scope: scope, source: source)
    }
}
