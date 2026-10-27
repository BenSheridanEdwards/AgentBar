import Foundation

public protocol FloorLatchStoring: Sendable {
    func load() async -> [AccountKey: FloorLatch]
    /// Merge supplied entries; observation updates handle removals for the accounts they refresh.
    func save(_ latches: [AccountKey: FloorLatch]) async
    func update(
        previous: [AccountKey: FloorLatch],
        accounts: [AccountUsageView],
        engine: AccountPolicyEngine,
        now: Date) async -> [AccountKey: FloorLatch]
}

public actor InMemoryFloorLatchStore: FloorLatchStoring {
    private var latches: [AccountKey: FloorLatch]
    private var creditBalances: [AccountKey: AccountCreditBalance] = [:]

    public init(latches: [AccountKey: FloorLatch] = [:]) {
        self.latches = latches
    }

    public func load() -> [AccountKey: FloorLatch] { self.latches }

    public func save(_ latches: [AccountKey: FloorLatch]) {
        self.latches.merge(latches, uniquingKeysWith: { _, latest in latest })
    }

    public func update(
        previous: [AccountKey: FloorLatch],
        accounts: [AccountUsageView],
        engine: AccountPolicyEngine,
        now: Date) -> [AccountKey: FloorLatch]
    {
        var seed = previous
        for (key, latch) in self.latches where latch.spendingCredits == true {
            seed[key] = latch
        }
        let state = engine.updatedPolicyState(
            previous: AccountPolicyState(latches: seed, creditBalances: self.creditBalances),
            accounts: accounts,
            now: now)
        self.latches = state.latches
        self.creditBalances = state.creditBalances
        return state.latches
    }
}
