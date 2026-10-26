import Foundation

public enum AccountSourceKind: String, Codable, CaseIterable, Sendable {
    case codexManaged = "codex-managed"
    case codexSystem = "codex-system"
    case claudeCode = "claude-code"
    case claudeSwap = "claude-swap"
    case tokenAccount = "token-account"
    case grokManaged = "grok-managed"
    case grokSystem = "grok-system"
    case opencodegoAmbient = "opencodego-ambient"

    public func supports(_ provider: AccountProvider) -> Bool {
        // Provider-specific by design: each upstream account source belongs to exactly one provider.
        switch self {
        case .codexManaged, .codexSystem: provider == .codex
        case .claudeSwap, .claudeCode: provider == .claude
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
        self.opaqueID = switch source {
        case .codexManaged, .grokManaged, .tokenAccount:
            UUID(uuidString: opaqueID)?.uuidString.lowercased() ?? opaqueID
        default:
            opaqueID
        }
    }

    private enum CodingKeys: String, CodingKey { case provider, source, opaqueID }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            provider: values.decode(AccountProvider.self, forKey: .provider),
            source: values.decode(AccountSourceKind.self, forKey: .source),
            opaqueID: values.decode(String.self, forKey: .opaqueID))
    }

    public var accountId: String {
        "\(self.source.rawValue):\(self.opaqueID)"
    }
}
