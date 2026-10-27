import Foundation

public struct StepRunSelection: Sendable {
    public let account: AccountMapping?
    public let remaining: Double?
    public let diagnostic: String
}

extension AgentBarService {
    /// Selection and claim share the switch lock and the exact recommend engine used by accounts recommend.
    /// No switch adapter is invoked: run never changes machine credentials.
    public func beginStep(
        agent: AgentID,
        role: AgentRole,
        task: String,
        provider: AccountProvider?,
        marginPercent: Double = 3) async throws -> StepRunSelection
    {
        try await self.dependencies.locks.withSwitchLock(
            timeout: .milliseconds(self.config.accountPolicy.switching.lockTimeoutMilliseconds))
        { () async throws(SwitchRefusal) -> StepRunSelection in
            do {
                return try await self.beginStepLocked(
                    agent: agent,
                    role: role,
                    task: task,
                    provider: provider,
                    marginPercent: marginPercent)
            } catch let error as SwitchRefusal { throw error } catch {
                throw SwitchRefusal(
                    code: .adapterFailed,
                    detail: "Run account state is unavailable")
            }
        }
    }

    private func beginStepLocked(
        agent: AgentID,
        role: AgentRole,
        task: String,
        provider: AccountProvider?,
        marginPercent: Double) async throws -> StepRunSelection
    {
        let snapshot = try await self.refresh(caller: agent)
        let candidates = snapshot.accounts.filter {
            [.codex, .claude].contains($0.provider) && (provider == nil || $0.provider == provider)
        }
        let evaluation = snapshot.engine.evaluate(PolicyInput(
            role: role, accounts: candidates, claims: snapshot.claims, latches: snapshot.latches, now: snapshot.now))
        let accounts = evaluation.accounts.filter {
            guard let remaining = $0.remainingPercentBinding else { return false }
            let floor = max(15, snapshot.config.accountPolicy.floorPercent(for: $0.provider) ?? 15)
            return remaining > floor + marginPercent
        }.map(\.view)
        let outcome = snapshot.engine.recommend(PolicyInput(
            role: role,
            accounts: accounts,
            claims: snapshot.claims,
            latches: snapshot.latches,
            now: snapshot.now))
        let resets = evaluation.accounts.map { evaluation in
            let reset = evaluation.eligibleAt ?? evaluation.bindingWindow.flatMap {
                evaluation.view.window($0)?.resetsAt
            }
            return "\(evaluation.accountKey?.rawValue ?? evaluation.view.ref.accountId): resets "
                + (reset.map { ISO8601DateFormatter().string(from: $0) } ?? "unknown")
        }.joined(separator: "\n")
        guard outcome.recommendation.action != .wait, let key = outcome.recommendation.accountKey,
              let mapping = snapshot.config.accounts.first(where: { $0.accountKey == key })
        else { return StepRunSelection(
            account: nil,
            remaining: nil,
            diagnostic: resets) }
        let selected = outcome.evaluation.evaluation(for: key)
        let live = selected?.view.isActive == true
        // Claude is allowed only on the verified live slot. There is currently no managed Claude process home.
        if mapping.provider == .claude {
            let liveAccounts = await self.dependencies.liveAccounts.liveAccounts(mappings: [mapping])
            guard liveAccounts[.claude] == key else {
                throw SwitchRefusal(
                    code: .handoffTargetNotLive,
                    detail: "Claude target is not the verified live account")
            }
        }
        let config = snapshot.config
        let claim = LeaseClaim(
            accountKey: key,
            machine: config.machine.id,
            agentId: agent,
            scope: live || mapping.provider == .claude ? .machine : .agent)
        let now = self.dependencies.clock.now()
        let newID = self.dependencies.idGenerator.next()
        try await self.dependencies.leases.mutate { leases throws(SwitchRefusal) in
            let result = try LeaseLedger.claim(
                claim,
                in: leases,
                policy: config.accountPolicy,
                provider: mapping.provider,
                now: now,
                newID: newID).get()
            return (result.leases, ())
        }
        do {
            _ = try await self.register(RegisterAgentRequest(
                name: agent.rawValue,
                origin: "agentbar run",
                role: role,
                executor: nil,
                id: agent.rawValue,
                currentTask: task,
                current: CurrentAccountRequest(
                    provider: mapping.provider,
                    accountKey: key.rawValue),
                pid: ProcessInfo.processInfo.processIdentifier))
        } catch {
            try await self.dependencies.leases.mutate { leases throws(SwitchRefusal) in
                (leases.filter { $0.machine != config.machine.id || $0.agentId != agent }, ())
            }
            throw error
        }
        return StepRunSelection(
            account: mapping,
            remaining: selected?.remainingPercentBinding,
            diagnostic: resets)
    }

    /// Preserve quota handoffs until reset, even if the final reading or a cached snapshot has headroom.
    @discardableResult
    public func recordStepFloor(
        account: AccountKey,
        reading: StepUsageReading,
        handoffReason: String? = nil) async -> Bool
    {
        guard let mapping = self.config.accounts.first(where: { $0.accountKey == account }) else { return true }
        let floor = max(15, self.config.accountPolicy.floorPercent(for: mapping.provider) ?? 15)
        let reachedFloor = reading.remaining.map { $0 <= floor } ?? false
        let quotaHandoff = handoffReason.map { ["projected-floor", "exhausted", "credits"].contains($0) } ?? false
        guard reachedFloor || quotaHandoff else { return true }
        let latchedAt = self.dependencies.clock.now()
        var window = reading.window ?? .session
        let readingFresh = reading.measuredAt.map {
            latchedAt.timeIntervalSince($0) <= Double(self.config.accountPolicy.maxUsageAgeSeconds)
        } ?? true
        var releaseAt = readingFresh ? reading.resetsAt.flatMap { $0 > latchedAt ? $0 : nil } : nil
        var windowMinutes: Int?
        if releaseAt == nil, let snapshot = try? await self.refresh(),
           let view = snapshot.accounts.first(where: { $0.accountKey == account }),
           snapshot.engine.usageFresh(view, now: snapshot.now)
        {
            window = reading.window ?? snapshot.engine.binding(for: view, now: snapshot.now)?.kind ?? .session
            let earliestReset = max(latchedAt, snapshot.now)
            releaseAt = view.window(window)?.resetsAt.flatMap { $0 > earliestReset ? $0 : nil }
                ?? snapshot.engine.eligibleAt(for: view, threshold: floor, now: snapshot.now)
                .flatMap { $0 > earliestReset ? $0 : nil }
            windowMinutes = view.window(window)?.windowMinutes
        }
        return await self.persistLatch(FloorLatch(
            accountKey: account,
            window: window,
            releaseAt: releaseAt,
            latchedAt: latchedAt,
            windowMinutes: windowMinutes,
            requiresReset: true))
    }
}
