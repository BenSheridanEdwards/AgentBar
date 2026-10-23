import Foundation

public struct PendingPostCheck: Codable, Hashable, Sendable {
    public let id: String
    public let provider: AccountProvider
    public let expected: AccountKey
    public let previous: AccountKey?
    public let dueAt: Date
    public let expiresAt: Date
    /// Persists delivery state so subsequent processes keep the warning without duplicating its audit entry.
    public var lastWarning: PolicyWarning?

    public init(
        id: String,
        provider: AccountProvider,
        expected: AccountKey,
        previous: AccountKey?,
        dueAt: Date,
        expiresAt: Date,
        lastWarning: PolicyWarning? = nil)
    {
        self.id = id
        self.provider = provider
        self.expected = expected
        self.previous = previous
        self.dueAt = dueAt
        self.expiresAt = expiresAt
        self.lastWarning = lastWarning
    }
}

public protocol PostCheckStoring: Sendable {
    func load() async -> [PendingPostCheck]
    func save(_ checks: [PendingPostCheck]) async
    /// Atomically updates checks so refreshes and applied switches cannot overwrite one another.
    func mutate<T: Sendable>(
        _ body: @Sendable ([PendingPostCheck]) -> ([PendingPostCheck], T)) async -> T
}

public actor InMemoryPostCheckStore: PostCheckStoring {
    private var checks: [PendingPostCheck]

    public init(checks: [PendingPostCheck] = []) { self.checks = checks }

    public func load() -> [PendingPostCheck] { self.checks }

    public func save(_ checks: [PendingPostCheck]) { self.checks = checks }

    public func mutate<T: Sendable>(_ body: @Sendable ([PendingPostCheck]) -> ([PendingPostCheck], T)) -> T {
        let (checks, result) = body(self.checks)
        self.checks = checks
        return result
    }
}

public protocol LiveAccountSource: Sendable {
    func liveAccounts(mappings: [AccountMapping]) async -> [AccountProvider: AccountKey]
}

public struct NoLiveAccounts: LiveAccountSource {
    public init() {}

    public func liveAccounts(mappings _: [AccountMapping]) async -> [AccountProvider: AccountKey] { [:] }
}

public protocol InUseSource: Sendable {
    func unclaimedProcesses() async -> [AccountProvider: Int]
}

public struct NoInUseProcesses: InUseSource {
    public init() {}

    public func unclaimedProcesses() async -> [AccountProvider: Int] { [:] }
}
