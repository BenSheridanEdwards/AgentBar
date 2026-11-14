import Foundation

extension AgentBarService {
    public func register(_ request: RegisterAgentRequest) async throws(AgentBarServiceError) -> AgentDTO {
        let registration: AgentRegistration
        do {
            registration = try AgentRegistrationValidator.validate(request)
        } catch {
            throw AgentBarServiceError(error)
        }
        try self.validateProviders(
            current: registration.current, planner: registration.planner, executor: registration.executor)
        let snapshot = await self.registrySnapshot()
        _ = try await self.pruneAndRelease()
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
        try self.validateProviders(
            current: heartbeat.current.flatMap(\.self),
            planner: heartbeat.planner.flatMap(\.self),
            executor: heartbeat.executor.flatMap(\.self))
        let snapshot = await self.registrySnapshot(caller: heartbeat.agentID)
        let pruneWarnings = try await self.pruneAndRelease()
        guard try await self.registeredAgent(heartbeat.agentID) != nil else {
            throw .unknownAgent(heartbeat.agentID)
        }
        let conflict = try await self.leaseConflict(caller: heartbeat.agentID, snapshot: snapshot)
        let record: AgentRecord
        do {
            record = try await self.dependencies.registry.heartbeat(heartbeat)
        } catch {
            throw AgentBarServiceError(error)
        }
        // The authoritative write must succeed before a lease is renewed: expiry can cross an await above.
        try await self.renewLease(caller: heartbeat.agentID, snapshot: snapshot)
        let outcome = snapshot.recommend(role: record.role, current: record.current?.accountKey)
        // Stale low readings remain floor evidence, but cannot initiate heartbeat switch advice.
        let unknownUsage = outcome.current.map {
            $0.remainingPercentBinding == nil || !snapshot.engine.quotaMeasurementFresh($0.view, now: snapshot.now)
        } ?? true
        let excluded = outcome.current?.reason == .excludedProvider
        var warnings = snapshot.warnings + pruneWarnings + outcome.warnings
        if unknownUsage { warnings.append(.usageUnknown) }
        var seen: Set<PolicyWarning> = []
        return HeartbeatResult(
            agent: snapshot.agentDTO(record),
            shouldSwitch: conflict || excluded || (outcome.recommendation.action != .stay && !unknownUsage),
            leaseConflict: conflict,
            warnings: warnings.filter { seen.insert($0).inserted })
    }

    public func agents(includeStale: Bool = false) async throws(AgentBarServiceError) -> AgentsDocument {
        let records: [AgentRecord]
        do {
            records = try await self.dependencies.registry.list(includeStale: includeStale)
        } catch {
            throw AgentBarServiceError(error)
        }
        let snapshot = await self.registrySnapshot()
        let visible = snapshot.visibleRecords(records, includeStale: includeStale)
        return AgentsDocument(machine: snapshot.config.machine.id, agents: visible.map { snapshot.agentDTO($0) })
    }

    public func unregister(
        _ request: UnregisterAgentRequest,
        surface: SwitchSurface = .cli) async throws(AgentBarServiceError) -> UnregisterAgentResult
    {
        let id = try Self.agentID(request.agentId)
        let result: Result<UnregisterAgentResult, AgentBarServiceError>
        do {
            result = try await self.dependencies.locks.withSwitchLock(
                timeout: .milliseconds(self.config.accountPolicy.switching.lockTimeoutMilliseconds))
            {
                () async throws(SwitchRefusal) -> Result<UnregisterAgentResult, AgentBarServiceError> in
                await self.unregisterLocked(id, surface: surface)
            }
        } catch {
            throw error.code == .lockBusy ? .registryBusy : .registryUnavailable
        }
        return try result.get()
    }

    private func unregisterLocked(
        _ id: AgentID,
        surface: SwitchSurface) async -> Result<UnregisterAgentResult, AgentBarServiceError>
    {
        let pruned: Set<AgentID>
        let registered: Bool
        do {
            // unregister also prunes on write; collect those IDs before they disappear from the store.
            pruned = try await Set(self.dependencies.registry.prune())
            registered = try await self.dependencies.registry.unregister(id)
        } catch {
            return .failure(AgentBarServiceError(error))
        }
        let released: [LeaseID]
        do {
            _ = try await self.releaseLocalLeases(pruned.subtracting([id]), actor: .init(kind: .cli), surface: surface)
            released = try await self.releaseLocalLeases(
                [id],
                actor: .init(kind: .agent, agentId: id),
                surface: surface)
        } catch {
            return .failure(error.code == .lockBusy ? .registryBusy : .registryUnavailable)
        }
        guard registered || !released.isEmpty else { return .failure(.unknownAgent(id)) }
        return .success(UnregisterAgentResult(agentId: id, registered: registered, releasedLeases: released))
    }

    /// A registry response needs account mappings and ranks even when usage observations fail.
    func registrySnapshot(caller: AgentID? = nil) async -> Snapshot {
        do {
            return try await self.refresh(caller: caller)
        } catch {
            // refresh only throws usageUnavailable; keep the loaded latches without saving new state.
            let now = self.dependencies.clock.now()
            let claims = await self.dependencies.claims.claims(now: now, caller: caller)
            return Snapshot(
                config: self.config,
                accounts: AccountInventoryBuilder.build(mappings: self.config.accounts, observations: []),
                claims: claims,
                latches: self.latches,
                now: now,
                engine: AccountPolicyEngine(
                    policy: self.config.accountPolicy,
                    options: self.dependencies.engineOptions),
                warnings: [PolicyWarning("usage-unavailable")])
        }
    }

    /// Registry and lease operations are leaves: release the registry lock before acquiring L1.
    private func pruneAndRelease() async throws(AgentBarServiceError) -> [PolicyWarning] {
        let pruned: [AgentID]
        do {
            pruned = try await self.dependencies.registry.prune()
        } catch {
            throw AgentBarServiceError(error)
        }
        guard !pruned.isEmpty else { return [] }
        do {
            _ = try await self.dependencies.locks.withSwitchLock(
                timeout: .milliseconds(self.config.accountPolicy.switching.lockTimeoutMilliseconds))
            {
                () async throws(SwitchRefusal) -> [LeaseID] in
                try await self.releaseLocalLeases(Set(pruned), actor: .init(kind: .cli), surface: .cli)
            }
            return []
        } catch {
            // Pruning has succeeded. Unrenewed leases will expire even if cleanup cannot acquire its locks.
            NSLog("Agent Bar warning: lease-release-deferred")
            return [PolicyWarning("lease-release-deferred")]
        }
    }

    private func validateProviders(
        current: CurrentAccount?,
        planner: ModelSlot?,
        executor: ModelSlot?) throws(AgentBarServiceError)
    {
        try self.validateProvider(current?.provider, accountKey: current?.accountKey, field: "current.provider")
        try self.validateProvider(planner?.provider, accountKey: planner?.accountKey, field: "planner.provider")
        try self.validateProvider(executor?.provider, accountKey: executor?.accountKey, field: "executor.provider")
    }

    private func validateProvider(
        _ provider: AccountProvider?,
        accountKey: AccountKey?,
        field: String) throws(AgentBarServiceError)
    {
        guard let accountKey, let mapping = self.config.accounts.first(where: { $0.accountKey == accountKey }) else {
            return
        }
        guard provider == mapping.provider else { throw .invalidRequest(field: field, code: "mismatch") }
    }
}
