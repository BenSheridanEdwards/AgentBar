public enum ModelHint: String, Codable, CaseIterable, Sendable {
    case opus, best

    /// Provider-specific by design: Claude work uses Opus (never Haiku); other subscriptions use their best model.
    public init(provider: AccountProvider) {
        self = provider == .claude ? .opus : .best
    }
}

public enum ExhaustedReason: String, Codable, CaseIterable, Sendable {
    case allAtFloor = "all-at-floor"
    case allUnavailable = "all-unavailable"
    case noChainAccounts = "no-chain-accounts"
}
