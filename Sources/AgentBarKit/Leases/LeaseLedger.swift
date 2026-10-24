import Foundation

/// Pure lease rules. Callers provide time and identities; this type performs no I/O.
public enum LeaseLedger {
    public static func live(_ leases: [Lease], now: Date) -> [Lease] {
        leases.filter { $0.expiresAt > now }
    }

    public static func claim(
        _ request: LeaseClaim,
        in leases: [Lease],
        policy: AccountPolicy = .default,
        provider: AccountProvider,
        now: Date,
        newID: LeaseID) -> Result<(leases: [Lease], granted: Lease), SwitchRefusal>
    {
        let live = Self.live(leases, now: now)
        let previous = live.first {
            $0.agentId == request.agentId && $0.machine == request.machine && $0.accountKey == request.accountKey
        }
        let others = live.filter { $0.agentId != request.agentId || $0.machine != request.machine }
        let claims = others.filter { $0.accountKey == request.accountKey }.count
        guard policy.providerPolicy(provider).unrestricted || claims < policy.leases.maxClaimsPerAccount else {
            return .failure(SwitchRefusal(code: .leaseCap, detail: "Target account has reached its claim limit"))
        }
        let leaseID = previous?.leaseId ?? newID
        guard !others.contains(where: { $0.leaseId == leaseID }) else {
            return .failure(SwitchRefusal(code: .leaseConflict, detail: "Agent Bar lease identity is already in use"))
        }
        let granted = Lease(
            leaseId: leaseID,
            accountKey: request.accountKey,
            machine: request.machine,
            agentId: request.agentId,
            scope: request.scope,
            claimedAt: previous?.claimedAt ?? now,
            expiresAt: now.addingTimeInterval(TimeInterval(policy.leases.ttlSeconds)))
        return .success((others + [granted], granted))
    }

    /// Expired claims cannot be revived by heartbeat renewal.
    public static func renew(agent: AgentID, in leases: [Lease], ttl: TimeInterval, now: Date) -> [Lease] {
        self.live(leases, now: now).map { lease in
            guard lease.agentId == agent else { return lease }
            var renewed = lease
            renewed.expiresAt = now.addingTimeInterval(ttl)
            return renewed
        }
    }

    public static func release(agent: AgentID, accountKey: AccountKey? = nil, in leases: [Lease]) -> [Lease] {
        leases.filter { $0.agentId != agent || (accountKey != nil && $0.accountKey != accountKey) }
    }

    /// Pass live leases only. For each capped account, earliest claim wins, then machine ID, then lease ID.
    public static func conflicts(
        _ leases: [Lease],
        policy: AccountPolicy,
        providerOf: (AccountKey) -> AccountProvider?) -> Set<LeaseID>
    {
        let groups = Dictionary(grouping: leases, by: \.accountKey)
        var conflicts: Set<LeaseID> = []
        for (key, claims) in groups {
            guard let provider = providerOf(key), !policy.providerPolicy(provider).unrestricted else { continue }
            let ordered = claims.sorted { left, right in
                if left.claimedAt != right.claimedAt { return left.claimedAt < right.claimedAt }
                if left.machine != right.machine { return left.machine.rawValue < right.machine.rawValue }
                return left.leaseId.rawValue < right.leaseId.rawValue
            }
            conflicts.formUnion(ordered.dropFirst(max(0, policy.leases.maxClaimsPerAccount)).map(\.leaseId))
        }
        return conflicts
    }

    public static func claimSnapshot(_ leases: [Lease], caller: AgentID?, now: Date) -> ClaimSnapshot {
        var snapshot = ClaimSnapshot()
        for lease in Self.live(leases, now: now) {
            snapshot.counts[lease.accountKey, default: 0] += 1
            if lease.agentId == caller { snapshot.heldByCaller.insert(lease.accountKey) }
        }
        return snapshot
    }
}
