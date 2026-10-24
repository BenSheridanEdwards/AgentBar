import Foundation

/// One transport-neutral service. Reads refresh policy observations but never heartbeat an agent implicitly.
public actor AgentBarService {
    var config: AgentBarConfig
    public private(set) var configIssues: [PolicyIssue]
    let dependencies: AgentBarServiceDependencies
    private var latches: [AccountKey: FloorLatch] = [:]
    private var refreshSequence = 0
    private var latestLatchRefresh = 0
    private var latchLoad: Task<[AccountKey: FloorLatch], Never>?
    private var latchesLoaded = false
    private var latchSave: Task<Void, Never>?
    var eventContinuations: [UUID: AsyncStream<SwitchEvent>.Continuation] = [:]

    public init(
        config: AgentBarConfig,
        issues: [PolicyIssue] = [],
        dependencies: AgentBarServiceDependencies)
    {
        self.config = config
        self.configIssues = issues
        self.dependencies = dependencies
    }

    deinit {
        for continuation in self.eventContinuations.values {
            continuation.finish()
        }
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
        let agent = try await self.registeredAgent(agentID)
        let records: [AgentRecord]?
        do {
            records = try await self.dependencies.registry.list(includeStale: false)
        } catch {
            records = nil
        }
        let snapshot = try await self.refresh(caller: agentID)
        let liveRecords = snapshot.visibleRecords(records ?? [], includeStale: false)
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
            agents: include.contains(.agents) && records != nil ? liveRecords.map { snapshot.agentDTO($0) } : nil,
            fallbackChains: include.contains(.chains) ? snapshot.chains : nil,
            warnings: snapshot.warnings + (records == nil ? [PolicyWarning("registry-unavailable")] : []))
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
        let agent = try await self.registeredAgent(agentID)
        let snapshot = try await self.refresh(caller: agentID)
        let outcome = snapshot.recommend(role: role ?? agent?.role, current: current ?? agent?.current?.accountKey)
        return RecommendationDocument(machine: snapshot.config.machine.id, outcome: outcome)
    }

    public func guardCheck(
        agentID: AgentID,
        role: AgentRole? = nil,
        current: AccountKey? = nil) async throws(AgentBarServiceError) -> GuardResult
    {
        let agent = try await self.registeredAgent(agentID)
        guard agent != nil || current != nil else { throw .unknownAgent(agentID) }
        let snapshot = try await self.refresh(caller: agentID)
        let conflict = try await self.leaseConflict(caller: agentID, snapshot: snapshot)
        return GuardResult(
            outcome: snapshot.recommend(role: role ?? agent?.role, current: current ?? agent?.current?.accountKey),
            leaseConflict: conflict,
            warnings: snapshot.warnings)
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
        guard try await self.registeredAgent(heartbeat.agentID) != nil else {
            throw .unknownAgent(heartbeat.agentID)
        }
        let snapshot = try await self.refresh(caller: heartbeat.agentID)
        let conflict = try await self.leaseConflict(caller: heartbeat.agentID, snapshot: snapshot)
        try await self.renewLease(caller: heartbeat.agentID, snapshot: snapshot)
        do {
            let record = try await self.dependencies.registry.heartbeat(heartbeat)
            let outcome = snapshot.recommend(role: record.role, current: record.current?.accountKey)
            return HeartbeatResult(
                agent: snapshot.agentDTO(record),
                shouldSwitch: conflict || outcome.recommendation.action != .stay,
                leaseConflict: conflict,
                warnings: snapshot.warnings)
        } catch {
            throw AgentBarServiceError(error)
        }
    }

    public func agents(includeStale: Bool = false) async throws(AgentBarServiceError) -> AgentsDocument {
        let records: [AgentRecord]
        do {
            records = try await self.dependencies.registry.list(includeStale: includeStale)
        } catch {
            throw AgentBarServiceError(error)
        }
        let snapshot = try await self.refresh()
        let visible = snapshot.visibleRecords(records, includeStale: includeStale)
        return AgentsDocument(machine: snapshot.config.machine.id, agents: visible.map { snapshot.agentDTO($0) })
    }

    public func policy() -> PolicyDTO { PolicyDTO(policy: self.config.accountPolicy) }

    func registeredAgent(_ id: AgentID?) async throws(AgentBarServiceError) -> AgentRecord? {
        guard let id else { return nil }
        do {
            return try await self.dependencies.registry.agent(id)
        } catch {
            throw AgentBarServiceError(error)
        }
    }

    func refresh(caller: AgentID? = nil) async throws(AgentBarServiceError) -> Snapshot {
        self.refreshSequence += 1
        let sequence = self.refreshSequence
        if !self.latchesLoaded {
            if self.latchLoad == nil {
                let store = self.dependencies.latchStore
                self.latchLoad = Task { await store.load() }
            }
            let loaded = await self.latchLoad!.value
            if !self.latchesLoaded {
                self.latches = loaded
                self.latchesLoaded = true
            }
        }
        let observations: [AccountUsageObservation]
        do {
            observations = try await self.dependencies.usage.observations()
        } catch {
            // Adapter errors may contain private paths or credentials; wire errors remain generic.
            throw .usageUnavailable(detail: "Usage observations are unavailable")
        }
        let now = self.dependencies.clock.now()
        let claims = await self.dependencies.claims.claims(now: now, caller: caller)
        let accounts = AccountInventoryBuilder.build(mappings: self.config.accounts, observations: observations)
        let engine = AccountPolicyEngine(policy: self.config.accountPolicy, options: self.dependencies.engineOptions)
        let updatedLatches = engine.updatedLatches(previous: self.latches, accounts: accounts, now: now)
        // A slow earlier request may return its own snapshot, but cannot overwrite newer latch observations.
        if sequence > self.latestLatchRefresh {
            self.latches = updatedLatches
            self.latestLatchRefresh = sequence
        }
        // Capture config and latches before persistence awaits, so a response cannot mix policy revisions.
        let snapshot = Snapshot(
            config: self.config,
            accounts: accounts,
            claims: claims,
            latches: updatedLatches,
            now: now,
            engine: engine)
        if sequence == self.latestLatchRefresh {
            let previousSave = self.latchSave
            let store = self.dependencies.latchStore
            let save = Task {
                await previousSave?.value
                await store.save(updatedLatches)
            }
            self.latchSave = save
            await save.value
        }
        let warnings = await self.refreshPostChecks(config: snapshot.config, now: now)
        return snapshot.withWarnings(warnings)
    }

    static func agentID(_ raw: String) throws(AgentBarServiceError) -> AgentID {
        guard let id = AgentID(rawValue: AgentRegistrationValidator.sanitize(raw)) else {
            throw .invalidRequest(field: "agentId", code: "pattern")
        }
        return id
    }

    static func switchTarget(_ raw: String?) throws(AgentBarServiceError) -> SwitchTarget {
        guard let raw else { return .recommended }
        let sanitized = AgentRegistrationValidator.sanitize(raw)
        if sanitized == "recommended" { return .recommended }
        guard let key = AccountKey(rawValue: sanitized) else {
            throw .invalidRequest(field: "target", code: "pattern")
        }
        return .account(key)
    }

    static func validateProvider(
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

    struct Snapshot: Sendable {
        let config: AgentBarConfig
        let accounts: [AccountUsageView]
        let claims: ClaimSnapshot
        let latches: [AccountKey: FloorLatch]
        let now: Date
        let engine: AccountPolicyEngine
        var warnings: [PolicyWarning] = []

        func withWarnings(_ warnings: [PolicyWarning]) -> Self {
            var snapshot = self
            snapshot.warnings = warnings
            return snapshot
        }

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

        func localInUseRecords(_ records: [AgentRecord]) -> [AgentRecord] {
            self.visibleRecords(records, includeStale: false).filter { $0.machine == self.config.machine.id }.map {
                var record = $0
                if let current = record.current, current.accountKey == nil, let id = current.accountId,
                   let mapping = self.config.accounts.first(where: {
                       $0.provider == current.provider && $0.ref.accountId == id
                   })
                {
                    record.current = CurrentAccount(
                        provider: current.provider, accountKey: mapping.accountKey, accountId: id)
                }
                return record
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
