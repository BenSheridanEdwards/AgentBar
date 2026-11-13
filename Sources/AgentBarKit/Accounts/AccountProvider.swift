import Foundation

public enum AccountProvider: String, Codable, CaseIterable, CodingKeyRepresentable, Sendable {
    case claude, codex, grok, opencodego

    /// Whether the account adapter supplies a personal, informational credit balance.
    public var supportsPersonalCreditBalance: Bool {
        // Provider-specific by design: only Codex currently supplies confirmed personal credits separately from quota
        // windows; Grok's credit window is quota, and Claude's extra usage is a spend budget.
        self == .codex
    }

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
    /// Wire values retain the schema-v1 names; plan/review/build are input aliases.
    case planner, reviewer, executor, subagent, verify, experiment

    public init?(rawValue: String) {
        switch rawValue {
        case "planner", "plan": self = .planner
        case "reviewer", "review": self = .reviewer
        case "executor", "build": self = .executor
        case "subagent": self = .subagent
        case "verify": self = .verify
        case "experiment": self = .experiment
        default: return nil
        }
    }

    public static let acceptedNames: [String] = allCases.map(\.rawValue) + ["plan", "review", "build"]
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
