import Foundation

extension AgentBarService {
    public func switchAccount(
        _ request: SwitchRequest,
        current: AccountKey? = nil,
        surface: SwitchSurface = .cli,
        actor: SwitchAuditActor? = nil,
        impliedHeartbeat: Bool = false,
        auditsDryRun: Bool = true) async throws(AgentBarServiceError) -> SwitchResult
    {
        let id = try Self.agentID(request.agentId)
        let target = try Self.switchTarget(request.target)
        let reason = try request.validatedReason()
        if let refusal = try await self.nativeClaudeRefusal(
            request,
            id: id,
            target: target,
            reason: reason,
            current: current)
        {
            return refusal
        }
        let deferMaintenance = self.defersClaudeSwitchMaintenance(target)
        let agent = try await self.registeredAgent(id, readOnly: deferMaintenance)
        var snapshot = try await self.refresh(caller: id, suppressSwitchMaintenance: deferMaintenance)
        let intent = SwitchIntent(
            agentID: id,
            target: target,
            role: request.role ?? agent?.role,
            scope: request.scope,
            apply: request.apply,
            overrideFloor: request.overrideFloor,
            reason: reason,
            allowInUse: request.allowInUse,
            from: current ?? agent?.current?.accountKey,
            switching: snapshot.config.accountPolicy.switching)
        let outcome = snapshot.recommend(role: intent.role, current: intent.from)
        try Self.validateProvider(request.provider, target: target, outcome: outcome)
        let context = ApplyContext(
            request: request,
            intent: intent,
            surface: surface,
            actor: actor ?? SwitchAuditActor(kind: .agent, agentId: id, role: intent.role),
            heartbeatAgentID: impliedHeartbeat ? agent?.id : nil,
            auditsDryRun: auditsDryRun)
        let planning = SwitchPlanner.plan(
            intent,
            outcome: outcome,
            policy: snapshot.config.accountPolicy,
            capabilities: self.dependencies.capabilities)
        if case let .failure(refusal) = planning, refusal.code == .manualLoginRequired {
            return self.refused(refusal, context: context, snapshot: snapshot)
        }
        if deferMaintenance {
            snapshot = await snapshot.withWarnings(self.refreshPostChecks(config: snapshot.config, now: snapshot.now))
        }
        switch planning {
        case let .failure(refusal):
            let result = self.refused(refusal, context: context, snapshot: snapshot)
            return await self.finish(result, context: context, snapshot: snapshot, audit: intent.apply)
        case let .success(plan):
            guard intent.apply, !plan.isNoOp else {
                var warnings = snapshot.warnings
                if !intent.apply {
                    warnings += await self.impliedHeartbeat(agentID: context.heartbeatAgentID)
                }
                let result = SwitchResult(plan: plan, applied: false, warnings: warnings)
                return await self.finish(result, context: context, snapshot: snapshot, audit: false)
            }
            let admittedSnapshot = snapshot
            do {
                return try await self.dependencies.locks.withSwitchLock(
                    timeout: .milliseconds(snapshot.config.accountPolicy.switching.lockTimeoutMilliseconds))
                {
                    () async throws(SwitchRefusal) -> SwitchResult in
                    await self.applyLocked(plan, context: context, initial: admittedSnapshot)
                }
            } catch {
                let result = SwitchResult(plan: plan, applied: false, refusal: error, warnings: snapshot.warnings)
                return await self.finish(result, context: context, snapshot: snapshot, audit: true)
            }
        }
    }

    private func defersClaudeSwitchMaintenance(_ target: SwitchTarget) -> Bool {
        // Provider-specific by design: Claude targets are inspected read-only before maintenance because switching
        // requires manual login.
        target == .recommended && self.config.accounts.contains { $0.provider == .claude }
    }

    /// Inspect Claude targets using read-only policy inputs before maintenance, audits, or heartbeats.
    private func nativeClaudeRefusal(
        _ request: SwitchRequest, id: AgentID, target: SwitchTarget, reason: String?, current: AccountKey?)
        async throws(AgentBarServiceError) -> SwitchResult?
    {
        let explicitClaude: Bool = if case let .account(key) = target {
            self.config.accounts.contains { $0.accountKey == key && $0.provider == .claude }
        } else { request.provider == .claude }
        let registered: AgentRecord? = if !explicitClaude, target == .recommended, request.role == nil {
            try await self.registeredAgent(id, readOnly: true)
        } else {
            nil
        }
        let role = request.role ?? registered?.role ?? self.config.accountPolicy.defaultRole
        let current = current ?? registered?.current?.accountKey
        let links = self.config.accountPolicy.resolvedRole(role)
        let mayRecommendClaude = (links.links + links.fallbackLinks).contains { link in
            switch link {
            case let .account(key): self.config.accounts.contains { $0.accountKey == key && $0.provider == .claude }
            case let .allAccounts(provider): provider == .claude
            }
        }
        guard explicitClaude || (target == .recommended && mayRecommendClaude) else { return nil }
        let observations: [AccountUsageObservation]
        if explicitClaude {
            observations = []
        } else {
            do {
                observations = try await self.dependencies.usage.observations()
            } catch { throw .usageUnavailable(detail: "Usage observations are unavailable") }
        }
        let now = self.dependencies.clock.now()
        let accounts = AccountInventoryBuilder.build(mappings: self.config.accounts, observations: observations)
        let engine = AccountPolicyEngine(policy: self.config.accountPolicy, options: self.dependencies.engineOptions)
        let priorLatches = explicitClaude ? [:] : await self.switchPlanningLatches()
        let latches = engine.updatedLatches(previous: priorLatches, accounts: accounts, now: now)
        let claims = explicitClaude ? ClaimSnapshot.none
            : await self.dependencies.claims.readOnlyClaims(now: now, caller: id)
        let outcome = engine.recommend(.init(
            role: role,
            accounts: accounts,
            claims: claims,
            latches: latches,
            current: current,
            now: now))
        // Provider-specific by design: Claude switching is refused with manual-login guidance.
        guard explicitClaude || outcome.target?.provider == .claude else { return nil }
        let intent = SwitchIntent(
            agentID: id,
            target: target,
            role: role,
            scope: request.scope,
            apply: request.apply,
            overrideFloor: request.overrideFloor,
            reason: reason,
            allowInUse: request.allowInUse,
            from: current,
            switching: self.config.accountPolicy.switching)
        return SwitchResult(
            refusal: .claudeManualLoginRequired,
            request: request,
            intent: intent,
            outcome: outcome,
            policy: self.config.accountPolicy,
            capabilities: self.dependencies.capabilities)
    }

    private struct ApplyContext: Sendable {
        let request: SwitchRequest
        let intent: SwitchIntent
        let surface: SwitchSurface
        let actor: SwitchAuditActor
        let heartbeatAgentID: AgentID?
        let auditsDryRun: Bool
    }

    private struct LeaseTransaction: Sendable {
        let previous: [Lease]
        let granted: Lease
    }

    private func applyLocked(
        _ initialPlan: SwitchPlan,
        context: ApplyContext,
        initial: Snapshot) async -> SwitchResult
    {
        let deferMaintenance = self.defersClaudeSwitchMaintenance(context.intent.target)
        var snapshot: Snapshot
        do {
            snapshot = try await self.refresh(
                caller: context.intent.agentID, suppressSwitchMaintenance: deferMaintenance)
        } catch {
            let result = SwitchResult(
                plan: initialPlan,
                applied: false,
                refusal: SwitchRefusal(code: .adapterFailed, detail: "Usage observations are unavailable"),
                warnings: initial.warnings)
            return await self.finish(result, context: context, snapshot: initial, audit: true)
        }
        let outcome = snapshot.recommend(role: context.intent.role, current: context.intent.from)
        let planning = SwitchPlanner.plan(
            context.intent,
            outcome: outcome,
            policy: snapshot.config.accountPolicy,
            capabilities: self.dependencies.capabilities)
        if case let .failure(refusal) = planning, refusal.code == .manualLoginRequired {
            return self.refused(refusal, context: context, snapshot: snapshot)
        }
        if deferMaintenance {
            snapshot = await snapshot.withWarnings(self.refreshPostChecks(config: snapshot.config, now: snapshot.now))
        }
        let plan: SwitchPlan
        switch planning {
        case let .failure(refusal):
            let result = self.refused(refusal, context: context, snapshot: snapshot)
            return await self.finish(result, context: context, snapshot: snapshot, audit: true)
        case let .success(value): plan = value
        }
        if let provider = context.request.provider, provider != plan.provider {
            let result = SwitchResult(
                plan: plan,
                applied: false,
                refusal: SwitchRefusal(
                    code: .unknownTarget,
                    detail: "Recommended provider changed; request a new plan"),
                warnings: snapshot.warnings)
            return await self.finish(result, context: context, snapshot: snapshot, audit: true)
        }
        guard !plan.isNoOp else {
            let result = SwitchResult(plan: plan, applied: false, warnings: snapshot.warnings)
            return await self.finish(result, context: context, snapshot: snapshot, audit: false)
        }
        return await self.perform(plan, context: context, snapshot: snapshot)
    }

    private func perform(_ plan: SwitchPlan, context: ApplyContext, snapshot: Snapshot) async -> SwitchResult {
        var transaction: LeaseTransaction?
        var blocking = false
        var warnings = snapshot.warnings
        let result: SwitchResult
        do {
            let live = await self.dependencies.liveAccounts.liveAccounts(mappings: snapshot.config.accounts)
            let records = try await self.dependencies.registry.list(includeStale: false)
            let processes = await self.dependencies.inUse.unclaimedProcesses()
            let leases = try await self.loadLeases(now: self.dependencies.clock.now())
            let inputs = InUseInputs(
                liveAccount: live,
                accountProviders: Dictionary(
                    snapshot.config.accounts.map { ($0.accountKey, $0.provider) },
                    uniquingKeysWith: { first, _ in first }),
                agents: snapshot.localInUseRecords(records),
                leases: leases.filter { $0.machine == snapshot.config.machine.id },
                unclaimedProcesses: processes)
            let verdict = AccountInUseDetector.verdict(plan: plan, caller: plan.agentID, inputs: inputs)
            blocking = verdict.blocking
            guard !blocking else {
                throw SwitchRefusal(code: .liveAccountInUse, detail: "The live account or target home is in use")
            }
            let leaseScope: SwitchScope = plan.scope == .agent && live[plan.provider] == plan.to ? .machine : plan.scope
            let claimed = try await self.claim(plan, scope: leaseScope, snapshot: snapshot)
            transaction = claimed
            self.emit(SwitchEvent(
                at: self.dependencies.clock.now(),
                phase: .applying,
                result: SwitchResult(plan: plan, applied: false, warnings: warnings)))
            let outcome = try await self.dependencies.switcher.perform(plan)
            if plan.scope == .machine {
                await self.recordPostCheck(
                    plan: plan,
                    previous: live[plan.provider],
                    lease: claimed.granted,
                    config: snapshot.config)
            }
            if !plan.handoffRequired {
                let current = CurrentAccount(
                    provider: plan.provider,
                    accountKey: plan.to,
                    accountId: snapshot.config.accounts.first { $0.accountKey == plan.to }?.ref.accountId)
                warnings += await self.impliedHeartbeat(
                    agentID: context.heartbeatAgentID,
                    current: current)
            }
            result = SwitchResult(
                plan: plan,
                applied: true,
                outcome: SwitchOutcome(
                    env: outcome.env,
                    leaseID: claimed.granted.leaseId.rawValue,
                    leaseExpiresAt: claimed.granted.expiresAt,
                    warnings: outcome.warnings),
                warnings: warnings)
        } catch {
            if let transaction {
                do {
                    try await self.rollback(transaction)
                } catch {
                    warnings.append(PolicyWarning("lease-rollback-failed"))
                }
            }
            let registryBusy = (error as? RegistryError) == .busy
            let refusal = (error as? SwitchRefusal) ?? SwitchRefusal(
                code: registryBusy ? .lockBusy : .adapterFailed,
                detail: registryBusy ? "Agent registry is busy; retry shortly" :
                    "Account switching state is unavailable")
            result = SwitchResult(plan: plan, applied: false, refusal: refusal, warnings: warnings)
        }
        return await self.finish(result, context: context, snapshot: snapshot, audit: true, blocking: blocking)
    }

    private func claim(_ plan: SwitchPlan, scope: SwitchScope, snapshot: Snapshot) async throws(SwitchRefusal)
        -> LeaseTransaction
    {
        let request = LeaseClaim(
            accountKey: plan.to, machine: snapshot.config.machine.id, agentId: plan.agentID, scope: scope)
        let now = self.dependencies.clock.now()
        let newID = self.dependencies.idGenerator.next()
        return try await self.dependencies.leases.mutate { leases throws(SwitchRefusal) in
            let claimed = try LeaseLedger.claim(
                request,
                in: leases,
                policy: snapshot.config.accountPolicy,
                provider: plan.provider,
                now: now,
                newID: newID).get()
            let previous = LeaseLedger.live(leases, now: now).filter {
                $0.machine == request.machine && $0.agentId == request.agentId
            }
            return (claimed.leases, LeaseTransaction(previous: previous, granted: claimed.granted))
        }
    }

    private func rollback(_ transaction: LeaseTransaction) async throws(SwitchRefusal) {
        let now = self.dependencies.clock.now()
        try await self.dependencies.leases.mutate { leases throws(SwitchRefusal) in
            // A heartbeat can renew this claim while the adapter is suspended; identity excludes its expiry.
            guard let index = leases.firstIndex(where: { lease in
                var granted = transaction.granted
                granted.expiresAt = lease.expiresAt
                return lease == granted
            }) else { return (leases, ()) }
            let current = leases[index]
            let previous = transaction.previous.map { lease in
                guard current.expiresAt != transaction.granted.expiresAt else { return lease }
                var renewed = lease
                renewed.expiresAt = max(lease.expiresAt, current.expiresAt)
                return renewed
            }
            var restored = leases
            restored.remove(at: index)
            restored.append(contentsOf: LeaseLedger.live(previous, now: now))
            return (restored, ())
        }
    }

    private func loadLeases(now: Date) async throws(SwitchRefusal) -> [Lease] {
        do {
            return try await LeaseLedger.live(self.dependencies.leases.leases(now: now), now: now)
        } catch {
            throw SwitchRefusal(code: .adapterFailed, detail: "Account lease state is unavailable")
        }
    }

    private func refused(_ refusal: SwitchRefusal, context: ApplyContext, snapshot: Snapshot) -> SwitchResult {
        SwitchResult(
            refusal: refusal,
            request: context.request,
            intent: context.intent,
            outcome: snapshot.recommend(role: context.intent.role, current: context.intent.from),
            policy: snapshot.config.accountPolicy,
            capabilities: self.dependencies.capabilities,
            additionalWarnings: snapshot.warnings)
    }

    private func finish(
        _ result: SwitchResult,
        context: ApplyContext,
        snapshot: Snapshot,
        audit: Bool,
        blocking: Bool = false) async -> SwitchResult
    {
        var result = result
        let policy = snapshot.config.accountPolicy
        if policy.audit.enabled, audit || (policy.audit.logDryRuns && context.auditsDryRun),
           let provider = result.provider
        {
            let fromBinding = result.from.flatMap {
                snapshot.evaluate(role: context.intent.role).evaluation(for: $0)?.remainingPercentBinding
            }
            let recorded = await self.dependencies.audit.appendReportingFailure(SwitchAuditRecord(
                ts: self.dependencies.clock.now(),
                machine: snapshot.config.machine.id,
                actor: context.actor,
                surface: context.surface,
                action: .switch,
                scope: result.scope,
                scopeSource: result.scopeSource,
                applied: result.applied,
                provider: provider,
                from: result.from,
                to: result.to,
                policy: .init(
                    fromBinding: fromBinding,
                    toBinding: result.policy?.targetRemainingBinding,
                    floor: result.policy?.floorPercent,
                    override: context.intent.overrideFloor),
                lease: result.lease.flatMap { LeaseID(rawValue: $0.leaseId) },
                inUse: .init(blocking: blocking),
                result: result.refusal.map { .refused($0.code) } ?? .ok,
                warnings: result.warnings))
            if !recorded { result = result.appendingWarning(PolicyWarning("audit-unavailable")) }
        }
        let phase: SwitchPhase = result.refusal.map { .refused($0.code) } ?? (result.applied ? .applied : .planned)
        self.emit(SwitchEvent(at: self.dependencies.clock.now(), phase: phase, result: result))
        return result
    }
}
