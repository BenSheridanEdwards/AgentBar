import AgentBarKit
import Foundation

struct ImpliedHeartbeatFixture: Sendable {
    let clock: ManualClock
    let registry: ImpliedHeartbeatRegistry
    let switcher: RecordingSwitcher
    let leases: InMemoryLeaseStore
    let service: AgentBarService

    init(error: RegistryError? = nil, refusal: SwitchRefusal? = nil) {
        self.clock = ManualClock()
        self.registry = ImpliedHeartbeatRegistry(clock: self.clock, error: error)
        self.switcher = RecordingSwitcher(refusal: refusal)
        self.leases = InMemoryLeaseStore()
        self.service = AgentBarService(
            config: Fixtures.standardConfig,
            dependencies: AgentBarServiceDependencies(
                usage: StubUsageSource(),
                registry: self.registry,
                claims: NoClaims(),
                switcher: self.switcher,
                clock: self.clock,
                leases: self.leases))
    }

    @discardableResult
    func register(_ request: RegisterAgentRequest = ServiceFixture.request()) async throws -> AgentRecord {
        try await self.registry.register(AgentRegistrationValidator.validate(request))
    }
}

/// Reads succeed so a failed implied write is distinguishable from a fail-closed switch preflight.
actor ImpliedHeartbeatRegistry: AgentRegistryStoring {
    private let store: InMemoryAgentRegistryStore
    private let error: RegistryError?
    private(set) var heartbeats: [AgentHeartbeat] = []

    init(clock: ManualClock, error: RegistryError?) {
        self.store = InMemoryAgentRegistryStore(machine: Fixtures.mini, policy: .init(), clock: clock)
        self.error = error
    }

    func register(_ registration: AgentRegistration) async throws(RegistryError) -> AgentRecord {
        try await self.store.register(registration)
    }

    func heartbeat(_ heartbeat: AgentHeartbeat) async throws(RegistryError) -> AgentRecord {
        self.heartbeats.append(heartbeat)
        if let error { throw error }
        return try await self.store.heartbeat(heartbeat)
    }

    func unregister(_ id: AgentID) async -> Bool { await self.store.unregister(id) }
    func agent(_ id: AgentID) async -> AgentRecord? { await self.store.agent(id) }
    func list(includeStale: Bool) async -> [AgentRecord] { await self.store.list(includeStale: includeStale) }
    func prune() async -> [AgentID] { await self.store.prune() }
}
