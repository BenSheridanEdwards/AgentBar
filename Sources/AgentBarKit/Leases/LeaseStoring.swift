import Foundation

public protocol LeaseStoring: Sendable {
    func leases(now: Date) async throws -> [Lease]
    /// Advisory planning must not prune, recover, lock, or publish persistent state.
    func readOnlyLeases(now: Date) async throws -> [Lease]
    func mutate<T: Sendable>(
        _ body: @Sendable ([Lease]) throws(SwitchRefusal) -> ([Lease], T)) async throws(SwitchRefusal) -> T
}

extension LeaseStoring {
    public func readOnlyLeases(now: Date) async throws -> [Lease] {
        try await self.leases(now: now)
    }
}

/// An isolated store for embedded services and tests. Mutations are synchronous inside the actor.
public actor InMemoryLeaseStore: LeaseStoring {
    private var stored: [Lease]

    public init(leases: [Lease] = []) {
        self.stored = leases
    }

    public func leases(now: Date) -> [Lease] {
        self.stored = LeaseLedger.live(self.stored, now: now)
        return self.stored
    }

    public func readOnlyLeases(now: Date) -> [Lease] {
        LeaseLedger.live(self.stored, now: now)
    }

    public func mutate<T: Sendable>(
        _ body: @Sendable ([Lease]) throws(SwitchRefusal) -> ([Lease], T)) throws(SwitchRefusal) -> T
    {
        let (leases, result) = try body(self.stored)
        self.stored = leases
        return result
    }
}

/// Advisory reads can fail softly; the apply path reads and mutates the lease store separately and fails closed.
public struct LeaseStoreClaimSource: ClaimSource {
    private let store: any LeaseStoring

    public init(store: any LeaseStoring) {
        self.store = store
    }

    public func readOnlyClaims(now: Date, caller: AgentID?) async -> ClaimSnapshot {
        guard let leases = try? await self.store.readOnlyLeases(now: now) else { return .none }
        return LeaseLedger.claimSnapshot(leases, caller: caller, now: now)
    }

    public func claims(now: Date, caller: AgentID?) async -> ClaimSnapshot {
        guard let leases = try? await self.store.leases(now: now) else { return .none }
        return LeaseLedger.claimSnapshot(leases, caller: caller, now: now)
    }
}
