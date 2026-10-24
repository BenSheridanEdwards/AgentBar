import AgentBarKit
import Foundation

/// Task identity makes the trace distinguish nesting from unrelated concurrent operations.
enum AgentLockTraceContext {
    @TaskLocal static var operation = "main"
}

final class AgentLockTrace: @unchecked Sendable {
    struct Event: Sendable {
        let operation: String
        let name: String
    }

    private let lock = NSLock()
    private var stored: [Event] = []

    var events: [Event] {
        self.lock.withLock { self.stored }
    }

    func record(_ name: String) {
        let event = Event(operation: AgentLockTraceContext.operation, name: name)
        self.lock.withLock { self.stored.append(event) }
    }

    func clear() { self.lock.withLock { self.stored.removeAll() } }
}

struct RecordingSwitchLock: SwitchLocking {
    let trace: AgentLockTrace
    let busy: Bool
    private let lock = InMemorySwitchLock()

    init(trace: AgentLockTrace, busy: Bool = false) {
        self.trace = trace
        self.busy = busy
    }

    func withSwitchLock<T: Sendable>(
        timeout: Duration,
        _ body: @Sendable () async throws(SwitchRefusal) -> T) async throws(SwitchRefusal) -> T
    {
        self.trace.record("switch.acquire")
        if self.busy { throw SwitchRefusal(code: .lockBusy, detail: "Fixture switch lock is held") }
        return try await self.lock.withSwitchLock(timeout: timeout) { () throws(SwitchRefusal) -> T in
            self.trace.record("switch.enter")
            defer { self.trace.record("switch.exit") }
            return try await body()
        }
    }
}

actor RecordingLeaseStore: LeaseStoring {
    let trace: AgentLockTrace
    private(set) var values: [Lease]

    init(trace: AgentLockTrace, values: [Lease] = []) {
        self.trace = trace
        self.values = values
    }

    func leases(now: Date) -> [Lease] {
        self.trace.record("lease.read.enter")
        defer { self.trace.record("lease.read.exit") }
        return LeaseLedger.live(self.values, now: now)
    }

    func mutate<T: Sendable>(
        _ body: @Sendable ([Lease]) throws(SwitchRefusal) -> ([Lease], T)) throws(SwitchRefusal) -> T
    {
        self.trace.record("lease.mutate.enter")
        defer { self.trace.record("lease.mutate.exit") }
        let (updated, result) = try body(self.values)
        self.values = updated
        return result
    }
}

struct RecordingRegistry: AgentRegistryStoring {
    let trace: AgentLockTrace
    private let store: InMemoryAgentRegistryStore

    init(trace: AgentLockTrace, clock: ManualClock, policy: AgentsPolicy = .init()) {
        self.trace = trace
        self.store = InMemoryAgentRegistryStore(machine: Fixtures.mini, policy: policy, clock: clock)
    }

    func register(_ registration: AgentRegistration) async throws(RegistryError) -> AgentRecord {
        self.trace.record("registry.register.enter")
        defer { self.trace.record("registry.register.exit") }
        return try await self.store.register(registration)
    }

    func heartbeat(_ heartbeat: AgentHeartbeat) async throws(RegistryError) -> AgentRecord {
        self.trace.record("registry.heartbeat.enter")
        defer { self.trace.record("registry.heartbeat.exit") }
        return try await self.store.heartbeat(heartbeat)
    }

    func unregister(_ id: AgentID) async -> Bool {
        self.trace.record("registry.unregister.enter")
        defer { self.trace.record("registry.unregister.exit") }
        return await self.store.unregister(id)
    }

    func agent(_ id: AgentID) async -> AgentRecord? {
        self.trace.record("registry.agent.enter")
        defer { self.trace.record("registry.agent.exit") }
        return await self.store.agent(id)
    }

    func list(includeStale: Bool) async -> [AgentRecord] {
        self.trace.record("registry.list.enter")
        defer { self.trace.record("registry.list.exit") }
        return await self.store.list(includeStale: includeStale)
    }

    func prune() async -> [AgentID] {
        self.trace.record("registry.prune.enter")
        defer { self.trace.record("registry.prune.exit") }
        return await self.store.prune()
    }
}

struct AgentLifecycleFixture: Sendable {
    static let first = AgentID(rawValue: "worker-a")!
    static let second = AgentID(rawValue: "worker-b")!
    let trace: AgentLockTrace
    let clock: ManualClock
    let registry: RecordingRegistry
    let leases: RecordingLeaseStore
    let audit: InMemorySwitchAuditLog
    let usage: StubUsageSource
    let service: AgentBarService

    init(leases: [Lease] = [], busy: Bool = false, config: AgentBarConfig = Fixtures.standardConfig) {
        self.trace = AgentLockTrace()
        self.clock = ManualClock()
        self.registry = RecordingRegistry(trace: self.trace, clock: self.clock, policy: config.accountPolicy.agents)
        self.leases = RecordingLeaseStore(trace: self.trace, values: leases)
        self.audit = InMemorySwitchAuditLog()
        self.usage = StubUsageSource()
        self.service = AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: self.usage,
                registry: self.registry,
                claims: NoClaims(),
                switcher: RecordingSwitcher(),
                clock: self.clock,
                locks: RecordingSwitchLock(trace: self.trace, busy: busy),
                leases: self.leases,
                audit: self.audit))
    }

    static func request(_ id: AgentID = Self.first) -> RegisterAgentRequest {
        var request = ServiceFixture.request()
        request.id = id.rawValue
        return request
    }

    static func lease(
        _ suffix: String = "000001",
        account: String = "codex-1",
        agent: AgentID = Self.first,
        machine: MachineID = Fixtures.mini,
        ttl: TimeInterval = 3600) -> Lease
    {
        Lease(
            leaseId: LeaseID(rawValue: "lse_" + suffix)!,
            accountKey: key(account),
            machine: machine,
            agentId: agent,
            scope: .agent,
            claimedAt: Fixtures.now,
            expiresAt: Fixtures.now.addingTimeInterval(ttl))
    }
}
