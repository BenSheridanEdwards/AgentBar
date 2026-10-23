import Foundation

/// One transport-neutral service. Reads refresh policy observations but never heartbeat an agent implicitly.
public actor AgentBarService {
    private var config: AgentBarConfig
    public private(set) var configIssues: [PolicyIssue]
    private let dependencies: AgentBarServiceDependencies
    private var latches: [AccountKey: FloorLatch] = [:]
    private var refreshSequence = 0
    private var latestLatchRefresh = 0

    public init(
        config: AgentBarConfig,
        issues: [PolicyIssue] = [],
        dependencies: AgentBarServiceDependencies)
    {
        self.config = config
        self.configIssues = issues
        self.dependencies = dependencies
    }

    public func replaceConfig(_ loaded: AgentBarConfigLoader.Loaded) {
        let previous = self.config
        // A role or scope change must not forget that an unchanged account is recovering from its floor.
        self.latches = self.latches.filter { key, _ in
            guard let old = previous.accounts.first(where: { $0.accountKey == key }),
                  let new = loaded.config.accounts.first(where: { $0.accountKey == key }),
                  old.ref == new.ref
            else { return false }
            return previous.accountPolicy.floorPercent(for: old.provider) ==
                loaded.config.accountPolicy.floorPercent(for: new.provider) &&
                previous.accountPolicy.bindingWindows(for: old.provider) ==
                loaded.config.accountPolicy.bindingWindows(for: new.provider)
        }
        self.config = loaded.config
        self.configIssues = loaded.issues
    }

    public func accounts(provider: AccountProvider? = nil) async throws(AgentBarServiceError) -> AccountsDocument {
        let snapshot = try await self.refresh()
        let accounts = snapshot.accounts.filter { provider == nil || $0.provider == provider }
            .map { AccountSummaryDTO(view: $0) }
        return AccountsDocument(machine: snapshot.config.machine.id, accounts: accounts)
    }

    public func usage(
        role: AgentRole? = nil,
        agentID: AgentID? = nil,
        provider: AccountProvider? = nil,
        include: Set<UsageInclude> = []) async throws(AgentBarServiceError) -> UsageDocument
    {
        let agent = await self.registeredAgent(agentID)
        let records = await self.dependencies.registry.list(includeStale: false)
        let snapshot = try await self.refresh()
        let liveRecords = snapshot.visibleRecords(records, includeStale: false)
        let evaluation = snapshot.evaluate(role: role ?? agent?.role)
        let accounts = evaluation.accounts.filter { provider == nil || $0.provider == provider }.map { account in
            AccountUsageDTO(
                evaluation: account,
                inUseBy: snapshot.inUseBy(account, records: liveRecords))
        }
        return UsageDocument(
            generatedAt: snapshot.now,
            machine: snapshot.config.machine.id,
            evaluation: evaluation,
            policy: snapshot.config.accountPolicy,
            accounts: accounts,
            agents: include.contains(.agents) ? liveRecords.map { snapshot.agentDTO($0) } : nil,
            fallbackChains: include.contains(.chains) ? snapshot.chains : nil)
    }

    public func chain(role: AgentRole?) async throws(AgentBarServiceError) -> ChainDocument {
        let snapshot = try await self.refresh()
        if let role {
            return ChainDocument(
                machine: snapshot.config.machine.id,
                role: role,
                fallbackChain: snapshot.evaluate(role: role).chain)
        }
        return ChainDocument(machine: snapshot.config.machine.id, fallbackChains: snapshot.chains)
    }

    public func recommend(
        role: AgentRole? = nil,
        agentID: AgentID? = nil,
        current: AccountKey? = nil) async throws(AgentBarServiceError) -> RecommendationDocument
    {
        let agent = await self.registeredAgent(agentID)
        let snapshot = try await self.refresh()
        let outcome = snapshot.recommend(role: role ?? agent?.role, current: current ?? agent?.current?.accountKey)
        return RecommendationDocument(machine: snapshot.config.machine.id, outcome: outcome)
    }

    public func guardCheck(
        agentID: AgentID,
        role: AgentRole? = nil,
        current: AccountKey? = nil) async throws(AgentBarServiceError) -> GuardResult
    {
        let agent = await self.registeredAgent(agentID)
        guard agent != nil || current != nil else { throw .unknownAgent(agentID) }
        let snapshot = try await self.refresh()
        return GuardResult(outcome: snapshot.recommend(
            role: role ?? agent?.role,
            current: current ?? agent?.current?.accountKey))
    }

    public func switchAccount(_ request: SwitchRequest) async throws(AgentBarServiceError) -> SwitchResult {
        let id = try Self.agentID(request.agentId)
        let target = try Self.switchTarget(request.target)
        let reason = request.reason.map(AgentRegistrationValidator.sanitize)
        if let reason, reason.unicodeScalars.count > 200 {
            throw .invalidRequest(field: "reason", code: "too-long")
        }
        let agent = await self.registeredAgent(id)
        let snapshot = try await self.refresh()
        let role = request.role ?? agent?.role
        let outcome = snapshot.recommend(role: role, current: agent?.current?.accountKey)
        let intent = SwitchIntent(
            agentID: id,
            target: target,
            role: role,
            scope: request.scope,
            apply: request.apply,
            overrideFloor: request.overrideFloor,
            reason: reason,
            allowInUse: request.allowInUse,
            from: agent?.current?.accountKey,
            switching: snapshot.config.accountPolicy.switching)
        try Self.validateProvider(request.provider, target: target, outcome: outcome)
        switch SwitchPlanner.plan(
            intent,
            outcome: outcome,
            policy: snapshot.config.accountPolicy,
            capabilities: self.dependencies.capabilities)
        {
        case let .failure(refusal):
            return SwitchResult(
                refusal: refusal,
                request: request,
                intent: intent,
                outcome: outcome,
                policy: snapshot.config.accountPolicy,
                capabilities: self.dependencies.capabilities)
        case let .success(plan):
            guard intent.apply, !plan.isNoOp else { return SwitchResult(plan: plan, applied: false) }
            do {
                let result = try await self.dependencies.switcher.perform(plan)
                return SwitchResult(plan: plan, applied: true, outcome: result)
            } catch {
                return SwitchResult(plan: plan, applied: false, refusal: error)
            }
        }
    }

    public func register(_ request: RegisterAgentRequest) async throws(AgentBarServiceError) -> AgentDTO {
        let registration: AgentRegistration
        do {
            registration = try AgentRegistrationValidator.validate(request)
        } catch {
            throw AgentBarServiceError(error)
        }
        let snapshot = try await self.refresh()
        do {
            let record = try await self.dependencies.registry.register(registration)
            return snapshot.agentDTO(record)
        } catch {
            throw AgentBarServiceError(error)
        }
    }

    public func heartbeat(_ request: HeartbeatRequest) async throws(AgentBarServiceError) -> HeartbeatResult {
        let heartbeat: AgentHeartbeat
        do {
            heartbeat = try AgentRegistrationValidator.validate(request)
        } catch {
            throw AgentBarServiceError(error)
        }
        guard await self.dependencies.registry.agent(heartbeat.agentID) != nil else {
            throw .unknownAgent(heartbeat.agentID)
        }
        let snapshot = try await self.refresh()
        do {
            let record = try await self.dependencies.registry.heartbeat(heartbeat)
            let outcome = snapshot.recommend(role: record.role, current: record.current?.accountKey)
            return HeartbeatResult(
                agent: snapshot.agentDTO(record),
                shouldSwitch: outcome.recommendation.action != .stay)
        } catch {
            throw AgentBarServiceError(error)
        }
    }

    public func agents(includeStale: Bool = false) async throws(AgentBarServiceError) -> AgentsDocument {
        let records = await self.dependencies.registry.list(includeStale: includeStale)
        let snapshot = try await self.refresh()
        let visible = snapshot.visibleRecords(records, includeStale: includeStale)
        return AgentsDocument(machine: snapshot.config.machine.id, agents: visible.map { snapshot.agentDTO($0) })
    }

    public func policy() -> PolicyDTO { PolicyDTO(policy: self.config.accountPolicy) }

    private func registeredAgent(_ id: AgentID?) async -> AgentRecord? {
        guard let id else { return nil }
        return await self.dependencies.registry.agent(id)
    }

    private func refresh() async throws(AgentBarServiceError) -> Snapshot {
        self.refreshSequence += 1
        let sequence = self.refreshSequence
        let observations: [AccountUsageObservation]
        do {
            observations = try await self.dependencies.usage.observations()
        } catch {
            // Adapter errors may contain private paths or credentials; wire errors remain generic.
            throw .usageUnavailable(detail: "Usage observations are unavailable")
        }
        let now = self.dependencies.clock.now()
        let claims = await self.dependencies.claims.claims(now: now)
        let accounts = AccountInventoryBuilder.build(mappings: self.config.accounts, observations: observations)
        let engine = AccountPolicyEngine(policy: self.config.accountPolicy, options: self.dependencies.engineOptions)
        let updatedLatches = engine.updatedLatches(previous: self.latches, accounts: accounts, now: now)
        // A slow earlier request may return its own snapshot, but cannot overwrite newer latch observations.
        if sequence > self.latestLatchRefresh {
            self.latches = updatedLatches
            self.latestLatchRefresh = sequence
        }
        // Capture one config and latch state after the awaits, so a response cannot mix policy revisions.
        return Snapshot(
            config: self.config,
            accounts: accounts,
            claims: claims,
            latches: updatedLatches,
            now: now,
            engine: engine)
    }

    private static func agentID(_ raw: String) throws(AgentBarServiceError) -> AgentID {
        guard let id = AgentID(rawValue: AgentRegistrationValidator.sanitize(raw)) else {
            throw .invalidRequest(field: "agentId", code: "pattern")
        }
        return id
    }

    private static func switchTarget(_ raw: String?) throws(AgentBarServiceError) -> SwitchTarget {
        guard let raw else { return .recommended }
        let sanitized = AgentRegistrationValidator.sanitize(raw)
        if sanitized == "recommended" { return .recommended }
        guard let key = AccountKey(rawValue: sanitized) else {
            throw .invalidRequest(field: "target", code: "pattern")
        }
        return .account(key)
    }

    private static func validateProvider(
        _ provider: AccountProvider?,
        target: SwitchTarget,
        outcome: RecommendationOutcome) throws(AgentBarServiceError)
    {
        guard let provider else { return }
        let targetProvider: AccountProvider? = switch target {
        case .recommended: outcome.recommendation.provider
        case let .account(key): outcome.evaluation.evaluation(for: key)?.provider
        }
        if let targetProvider, targetProvider != provider {
            throw .invalidRequest(field: "provider", code: "mismatch")
        }
    }

    private struct Snapshot {
        let config: AgentBarConfig
        let accounts: [AccountUsageView]
        let claims: ClaimSnapshot
        let latches: [AccountKey: FloorLatch]
        let now: Date
        let engine: AccountPolicyEngine

        var chains: [AgentRole: [ChainEntry]] {
            Dictionary(uniqueKeysWithValues: AgentRole.allCases.map { ($0, self.evaluate(role: $0).chain) })
        }

        func evaluate(role: AgentRole?) -> PolicyEvaluation {
            self.engine.evaluate(self.input(role: role))
        }

        func recommend(role: AgentRole?, current: AccountKey?) -> RecommendationOutcome {
            self.engine.recommend(self.input(role: role, current: current))
        }

        func agentDTO(_ record: AgentRecord) -> AgentDTO {
            AgentDTO(
                record: record,
                policy: self.config.accountPolicy,
                evaluation: self.evaluate(role: record.role),
                now: self.now)
        }

        func visibleRecords(_ records: [AgentRecord], includeStale: Bool) -> [AgentRecord] {
            records.filter { record in
                // Use the registry's stored TTL; config replacement does not rewrite existing registrations.
                let ttl = record.expiresAt.timeIntervalSince(record.lastHeartbeat)
                let pruneAt = record.expiresAt.addingTimeInterval(ttl)
                return self.now < pruneAt && (includeStale || !record.isStale(at: self.now))
            }
        }

        func inUseBy(_ account: AccountEvaluation, records: [AgentRecord]) -> [String] {
            records.filter { record in
                guard let current = record.current, !record.isStale(at: self.now),
                      current.provider == account.provider
                else { return false }
                if let key = current.accountKey { return key == account.accountKey }
                return current.accountId == account.view.ref.accountId
            }.map { "\($0.machine.rawValue)/\($0.id.rawValue)" }.sorted()
        }

        private func input(role: AgentRole?, current: AccountKey? = nil) -> PolicyInput {
            PolicyInput(
                role: role,
                accounts: self.accounts,
                claims: self.claims,
                latches: self.latches,
                current: current,
                now: self.now)
        }
    }
}
