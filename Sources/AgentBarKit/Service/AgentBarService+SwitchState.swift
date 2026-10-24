import Foundation

extension AgentBarService {
    public func switchEvents() -> AsyncStream<SwitchEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: SwitchEvent.self, bufferingPolicy: .bufferingNewest(16))
        self.eventContinuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeEventSubscriber(id) }
        }
        return stream
    }

    private func removeEventSubscriber(_ id: UUID) {
        self.eventContinuations.removeValue(forKey: id)
    }

    func emit(_ event: SwitchEvent) {
        for continuation in self.eventContinuations.values {
            continuation.yield(event)
        }
    }

    func leaseConflict(caller: AgentID, snapshot: Snapshot) async throws(AgentBarServiceError) -> Bool {
        let leases: [Lease]
        do {
            leases = try await self.dependencies.leases.leases(now: snapshot.now)
        } catch {
            throw .usageUnavailable(detail: "Account lease state is unavailable")
        }
        let conflicts = LeaseLedger.conflicts(leases, policy: snapshot.config.accountPolicy) { key in
            snapshot.config.accounts.first { $0.accountKey == key }?.provider
        }
        return leases.contains {
            $0.agentId == caller && $0.machine == snapshot.config.machine.id && conflicts.contains($0.leaseId)
        }
    }

    func renewLease(caller: AgentID, snapshot: Snapshot) async throws(AgentBarServiceError) {
        do {
            try await self.dependencies.leases.mutate { leases throws(SwitchRefusal) in
                let local = leases.filter { $0.machine == snapshot.config.machine.id }
                let other = leases.filter { $0.machine != snapshot.config.machine.id }
                return (other + LeaseLedger.renew(
                    agent: caller,
                    in: local,
                    ttl: TimeInterval(snapshot.config.accountPolicy.leases.ttlSeconds),
                    now: snapshot.now), ())
            }
        } catch { throw .usageUnavailable(detail: "Account lease state is unavailable") }
    }

    /// Caller holds L1. Lease mutation finishes before audit callbacks run; no leaf locks are nested.
    func releaseLocalLeases(
        _ ids: Set<AgentID>,
        actor: SwitchAuditActor,
        surface: SwitchSurface) async throws(SwitchRefusal) -> [LeaseID]
    {
        guard !ids.isEmpty else { return [] }
        let config = self.config
        let now = self.dependencies.clock.now()
        let released = try await self.dependencies.leases.mutate { leases throws(SwitchRefusal) in
            let released = leases.filter { $0.machine == config.machine.id && ids.contains($0.agentId) }
            let remaining = leases.filter { $0.machine != config.machine.id || !ids.contains($0.agentId) }
            return (remaining, released)
        }
        if config.accountPolicy.audit.enabled {
            for lease in released {
                guard let provider = config.accounts.first(where: { $0.accountKey == lease.accountKey })?.provider
                else {
                    continue
                }
                await self.dependencies.audit.append(SwitchAuditRecord(
                    ts: now,
                    machine: config.machine.id,
                    actor: actor,
                    surface: surface,
                    action: .leaseRelease,
                    scope: lease.scope,
                    scopeSource: .request,
                    applied: true,
                    provider: provider,
                    from: lease.accountKey,
                    lease: lease.leaseId,
                    result: .ok))
            }
        }
        return released.map(\.leaseId).sorted { $0.rawValue < $1.rawValue }
    }

    func recordPostCheck(plan: SwitchPlan, previous: AccountKey?, lease: Lease, config: AgentBarConfig) async {
        let now = self.dependencies.clock.now()
        let interval = TimeInterval(config.accountPolicy.switching.postCheckSeconds)
        let check = PendingPostCheck(
            id: lease.leaseId.rawValue,
            provider: plan.provider,
            expected: plan.to,
            previous: previous,
            dueAt: now.addingTimeInterval(interval),
            expiresAt: now.addingTimeInterval(interval * 6))
        await self.dependencies.postChecks.mutate { checks in
            // A deliberate later switch supersedes the earlier expectation for this provider.
            let kept = checks.filter { $0.provider != plan.provider && $0.expiresAt > now }
            return (kept + [check], ())
        }
    }

    func refreshPostChecks(config: AgentBarConfig, now: Date) async -> [PolicyWarning] {
        let stored = await self.dependencies.postChecks.load()
        guard !stored.isEmpty else { return [] }
        let due = stored.contains { $0.dueAt <= now && $0.expiresAt > now }
        let live = due ? await self.dependencies.liveAccounts.liveAccounts(mappings: config.accounts) : [:]
        let updates = await self.dependencies.postChecks.mutate { checks in
            Self.evaluatePostChecks(checks, observed: stored, live: live, now: now)
        }
        var warnings = Set(updates.warnings)
        for check in updates.changed {
            let reverted = check.lastWarning == PolicyWarning("switch-reverted")
            if config.accountPolicy.audit.enabled {
                let recorded = await self.dependencies.audit.appendReportingFailure(SwitchAuditRecord(
                    ts: now,
                    machine: config.machine.id,
                    actor: .init(kind: .cli),
                    surface: .cli,
                    action: .postCheck,
                    scope: .machine,
                    scopeSource: .default,
                    applied: false,
                    provider: check.provider,
                    from: check.previous,
                    to: check.expected,
                    result: reverted ? .reverted : .diverged,
                    warnings: [check.lastWarning!.rawValue]))
                if !recorded { warnings.insert(PolicyWarning("audit-unavailable")) }
            }
            self.emit(SwitchEvent(at: now, phase: reverted ? .reverted : .diverged, accountKey: check.expected))
        }
        for key in updates.recovered {
            // The previously applied switch is observed again; clear the reducer's reversion alert.
            self.emit(SwitchEvent(at: now, phase: .applied, accountKey: key))
        }
        return warnings.sorted { $0.rawValue < $1.rawValue }
    }

    private struct PostCheckUpdates: Sendable {
        let changed: [PendingPostCheck]
        let recovered: [AccountKey]
        let warnings: [PolicyWarning]
    }

    private static func evaluatePostChecks(
        _ checks: [PendingPostCheck], observed: [PendingPostCheck], live: [AccountProvider: AccountKey], now: Date)
        -> ([PendingPostCheck], PostCheckUpdates)
    {
        var kept: [PendingPostCheck] = []
        var changed: [PendingPostCheck] = []
        var recovered: [AccountKey] = []
        var warnings: Set<PolicyWarning> = []
        for var check in checks where check.expiresAt > now {
            // A concurrent switch may have replaced this check since live identity was read.
            if check.dueAt <= now, observed.contains(check), let account = live[check.provider] {
                if account == check.expected {
                    if check.lastWarning != nil { recovered.append(check.expected) }
                    continue
                }
                let warning = PolicyWarning(account == check.previous ? "switch-reverted" : "switch-diverged")
                if check.lastWarning != warning {
                    check.lastWarning = warning
                    changed.append(check)
                }
            }
            // Missing live identity is not evidence of a revert or divergence; retry on the next refresh.
            if let warning = check.lastWarning { warnings.insert(warning) }
            kept.append(check)
        }
        return (kept, PostCheckUpdates(
            changed: changed,
            recovered: recovered,
            warnings: warnings.sorted { $0.rawValue < $1.rawValue }))
    }
}
