import Foundation

/// One transport-neutral service. Implied heartbeats require an explicit transport authorization flag.
public actor AgentBarService {
    var config: AgentBarConfig
    public private(set) var configIssues: [PolicyIssue]
    let dependencies: AgentBarServiceDependencies
    private(set) var latches: [AccountKey: FloorLatch] = [:]
    private var refreshSequence = 0
    private var latestLatchRefresh = 0
    private var latchLoad: Task<[AccountKey: FloorLatch], Never>?
    private var latchesLoaded = false
    private var latchSave: Task<FloorLatchMutation, Never>?
    private var latchRevision = 0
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
        let previousLatches = self.latches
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
        let removed = previousLatches.filter { self.latches[$0.key] == nil }
        if !removed.isEmpty {
            // Only remove the exact cooldown this configuration invalidated, not a concurrent handoff.
            _ = self.enqueueLatchUpdate { stored in
                stored.filter { removed[$0.key] != $0.value }
            }
        }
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
        current: AccountKey? = nil,
        impliedHeartbeat: Bool = false) async throws(AgentBarServiceError) -> RecommendationDocument
    {
        let agent = try await self.registeredAgent(agentID)
        let snapshot = try await self.refresh(caller: agentID)
        let outcome = snapshot.recommend(role: role ?? agent?.role, current: current ?? agent?.current?.accountKey)
        let warnings = await self.impliedHeartbeat(agentID: impliedHeartbeat ? agent?.id : nil)
        return RecommendationDocument(
            machine: snapshot.config.machine.id, outcome: outcome, warnings: snapshot.warnings + warnings)
    }

    public func guardCheck(
        agentID: AgentID,
        role: AgentRole? = nil,
        current: AccountKey? = nil,
        impliedHeartbeat: Bool = false) async throws(AgentBarServiceError) -> GuardResult
    {
        let agent = try await self.registeredAgent(agentID)
        guard agent != nil || current != nil else { throw .unknownAgent(agentID) }
        let snapshot = try await self.refresh(caller: agentID)
        let conflict = try await self.leaseConflict(caller: agentID, snapshot: snapshot)
        let warnings = await self.impliedHeartbeat(agentID: impliedHeartbeat ? agent?.id : nil)
        return GuardResult(
            outcome: snapshot.recommend(role: role ?? agent?.role, current: current ?? agent?.current?.accountKey),
            leaseConflict: conflict,
            warnings: snapshot.warnings + warnings)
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

    /// This is a registry-only write: callers must finish lease operations before entering it.
    func impliedHeartbeat(
        agentID: AgentID?,
        current: CurrentAccount? = nil) async -> [PolicyWarning]
    {
        guard let agentID else { return [] }
        do {
            _ = try await self.dependencies.registry.heartbeat(AgentHeartbeat(
                agentID: agentID, current: current.map { .some($0) }))
            return []
        } catch {
            // An optional update must never undo a completed switch or reveal storage paths.
            return [PolicyWarning("registry-update-failed")]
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
        let config = self.config
        let engine = AccountPolicyEngine(policy: config.accountPolicy, options: self.dependencies.engineOptions)
        let updatedLatches: [AccountKey: FloorLatch]
        // A slow earlier request may return its own snapshot, but cannot overwrite newer latch observations.
        if sequence > self.latestLatchRefresh {
            self.latestLatchRefresh = sequence
            let save = self.enqueueLatchUpdate { stored in
                engine.updatedLatches(previous: stored, accounts: accounts, now: now)
            }
            updatedLatches = await save.value.latches
        } else {
            updatedLatches = engine.updatedLatches(previous: self.latches, accounts: accounts, now: now)
        }
        let snapshot = Snapshot(
            config: config,
            accounts: accounts,
            claims: claims,
            latches: updatedLatches,
            now: now,
            engine: engine)
        var alarmWarnings: [PolicyWarning] = []
        do {
            _ = try await self.dependencies.floorAlarm.check(
                snapshots: FloorUsageSnapshot.from(observations: observations, mappings: snapshot.config.accounts),
                config: snapshot.config,
                latches: updatedLatches,
                now: now)
        } catch {
            alarmWarnings = [PolicyWarning("floor-alarm-unavailable")]
        }
        let warnings = await self.refreshPostChecks(config: snapshot.config, now: now)
        return snapshot.withWarnings(alarmWarnings + warnings)
    }

    func persistLatch(_ latch: FloorLatch) async -> Bool {
        await self.enqueueLatchUpdate(retryPersistence: true) { stored in
            var updated = stored
            if let current = stored[latch.accountKey], current.latchedAt > latch.latchedAt { return stored }
            updated[latch.accountKey] = latch
            return updated
        }.value.persisted
    }

    /// All service writes share this queue; the store serializes mutations across processes as well.
    private func enqueueLatchUpdate(
        retryPersistence: Bool = false,
        _ update: @escaping @Sendable ([AccountKey: FloorLatch]) -> [AccountKey: FloorLatch])
        -> Task<FloorLatchMutation, Never>
    {
        let previousSave = self.latchSave
        let store = self.dependencies.latchStore
        self.latchRevision += 1
        let revision = self.latchRevision
        let save = Task {
            _ = await previousSave?.value
            var updated = await store.mutate(update)
            if !updated.persisted, retryPersistence {
                updated = await store.mutate(timeout: .seconds(5), update)
            }
            if updated.persisted, revision == self.latchRevision { self.latches = updated.latches }
            return updated
        }
        self.latchSave = save
        return save
    }

    static func agentID(_ raw: String) throws(AgentBarServiceError) -> AgentID {
        guard raw.utf8.prefix(AgentRegistryLimits.rawShortTextBytes + 1).count <=
            AgentRegistryLimits.rawShortTextBytes
        else { throw .invalidRequest(field: "agentId", code: "too-long") }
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
            }.filter { !$0.accountUses.isEmpty }
        }

        func inUseBy(_ account: AccountEvaluation, records: [AgentRecord]) -> [String] {
            self.localInUseRecords(records).filter { record in
                record.accountUses.contains { use in
                    guard use.provider == account.provider else { return false }
                    if let key = use.accountKey { return key == account.accountKey }
                    return record.current?.accountId == account.view.ref.accountId
                }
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
