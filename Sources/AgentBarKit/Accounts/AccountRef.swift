import Foundation

public enum AccountSourceKind: String, Codable, CaseIterable, Sendable {
    case codexManaged = "codex-managed"
    case codexSystem = "codex-system"
    case claudeSwap = "claude-swap"
    case tokenAccount = "token-account"
    case grokManaged = "grok-managed"
    case grokSystem = "grok-system"
    case opencodegoAmbient = "opencodego-ambient"

    public func supports(_ provider: AccountProvider) -> Bool {
        // Provider-specific by design: each upstream account source belongs to exactly one provider.
        switch self {
        case .codexManaged, .codexSystem: provider == .codex
        case .claudeSwap: provider == .claude
        case .tokenAccount: true
        case .grokManaged, .grokSystem: provider == .grok
        case .opencodegoAmbient: provider == .opencodego
        }
    }
}

public struct AccountRef: Hashable, Codable, Sendable {
    public let provider: AccountProvider
    public let source: AccountSourceKind
    public let opaqueID: String

    public init(provider: AccountProvider, source: AccountSourceKind, opaqueID: String) {
        self.provider = provider
        self.source = source
        self.opaqueID = opaqueID
    }

    public var accountId: String {
        "\(self.source.rawValue):\(self.opaqueID)"
    }
}
