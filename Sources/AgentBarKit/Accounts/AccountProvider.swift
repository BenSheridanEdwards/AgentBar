import Foundation

public enum AccountProvider: String, Codable, CaseIterable, CodingKeyRepresentable, Sendable {
    case claude, codex, grok, opencodego

    public var displayName: String {
        // Provider-specific by design: AgentBarKit's Foundation-only four-provider vocabulary names each subscription;
        // it has no descriptor registry.
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .grok: "Grok"
        case .opencodego: "OpenCode Go"
        }
    }
}

public enum AgentRole: String, Codable, CaseIterable, CodingKeyRepresentable, Sendable {
    case planner, reviewer, executor, subagent
}

public enum Tier: String, Codable, CaseIterable, Sendable {
    case codex, grok, opencodego, claude
    case offChain = "off-chain"

    public init(provider: AccountProvider) {
        // Provider-specific by design: each subscription maps to its own fallback tier.
        switch provider {
        case .claude: self = .claude
        case .codex: self = .codex
        case .grok: self = .grok
        case .opencodego: self = .opencodego
        }
    }
}

public enum QuotaWindowKind: String, Codable, CaseIterable, CodingKeyRepresentable, Sendable {
    case session, weekly, monthly, credits
}

public enum CredentialState: String, Codable, CaseIterable, Sendable {
    case ok, expired, needsReauth, unknown
}

public enum UsageConfidence: String, Codable, CaseIterable, Sendable {
    case exact, estimated, percentOnly, unknown
}
