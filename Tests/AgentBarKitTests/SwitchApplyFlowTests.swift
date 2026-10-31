import AgentBarKit
import Foundation
import Testing

struct SwitchApplyFlowTests {
    enum LiveLeaseSituation: CaseIterable, Sendable {
        case local, expired, remote, caller, otherProvider
    }

    @Test(arguments: [false, true])
    func `dry runs and no ops do not lock claim audit or perform`(_ noOp: Bool) async throws {
        let fixture = SwitchFlowFixture()
        let result = try await fixture.service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", apply: noOp),
            current: key(noOp ? "codex-2" : "codex-1"))
        #expect(!result.applied)
        #expect(result.refusal == nil)
        #expect(fixture.trace.values == ["refresh"])
        #expect(await fixture.leases.readCount == 0)
        #expect(await fixture.leases.values.isEmpty)
        #expect(await fixture.audit.records.isEmpty)
    }

    @Test
    func `apply refreshes under the lock before checking use claiming performing and auditing`() async throws {
        let fixture = SwitchFlowFixture()
        let events = await fixture.service.switchEvents()
        let result = try await fixture.apply()
        #expect(result.applied)
        #expect(fixture.trace.values == ["refresh", "lock", "refresh", "in-use", "lease", "perform", "audit"])
        #expect(await fixture.lock.timeouts == [.milliseconds(500)])
        let lease = try #require(await fixture.leases.values.first)
        #expect(result.lease?.leaseId == lease.leaseId.rawValue)
        #expect(lease.agentId == ServiceFixture.id)
        #expect(lease.accountKey == key("codex-2"))
        #expect(lease.expiresAt == Fixtures.now.addingTimeInterval(600))
        let audit = try #require(await fixture.audit.records.first)
        #expect(audit.applied)
        #expect(audit.from == key("codex-1"))
        #expect(audit.to == key("codex-2"))
        var iterator = events.makeAsyncIterator()
        let applying = try #require(await iterator.next())
        let applied = try #require(await iterator.next())
        #expect(applying.phase == .applying)
        #expect(applied.phase == .applied)
        #expect(applied.result == result)
        var state = AccountSwitchState()
        state.apply(applying)
        state.apply(applied)
        #expect(state.last == applied)
    }

    @Test
    func `a busy lock refuses before a second refresh or adapter call`() async throws {
        let fixture = SwitchFlowFixture(lockBusy: true)
        let result = try await fixture.apply()
        #expect(result.refusal?.code == .lockBusy)
        #expect(!result.applied)
        #expect(!fixture.trace.values.contains("perform"))
        #expect(!fixture.trace.values.contains("lease"))
        #expect(await fixture.usage.calls == 1)
    }

    @Test
    func `usage falling to the floor inside the lock refuses without claiming`() async throws {
        let fixture = SwitchFlowFixture(snapshots: [Fixtures.observations, Self.targetObservations(remaining: 25)])
        let result = try await fixture.apply()
        #expect(result.refusal?.code == .atFloor)
        #expect(!result.applied)
        #expect(result.policy?.targetRemainingBinding == 25)
        #expect(await fixture.usage.calls == 2)
        #expect(!fixture.trace.values.contains("lease"))
        #expect(!fixture.trace.values.contains("perform"))
    }

    @Test
    func `recommended switches choose a fresh fallback when usage falls inside the lock`() async throws {
        let fixture = SwitchFlowFixture(snapshots: [Fixtures.observations, Self.targetObservations(remaining: 0)])
        let result = try await fixture.service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, apply: true), current: key("codex-1"))
        #expect(result.applied)
        #expect(result.to == key("grok-1"))
        #expect(result.handoffRequired)
        #expect(await fixture.switcher.plans.first?.to == key("grok-1"))
    }

    @Test
    func `adapter failure restores the prior lease and records an unsuccessful audit`() async throws {
        let original = Self.lease(account: "codex-1", agent: ServiceFixture.id, suffix: "000001")
        let other = try Self.lease(
            account: "grok-1",
            agent: #require(AgentID(rawValue: "another-agent")),
            suffix: "000002")
        let fixture = SwitchFlowFixture(
            initialLeases: [original, other],
            refusal: SwitchRefusal(code: .adapterFailed, detail: "Fixture adapter failure"))
        let result = try await fixture.apply()
        #expect(result.refusal?.code == .adapterFailed)
        #expect(!result.applied)
        #expect(result.lease == nil)
        #expect(await Set(fixture.leases.values) == Set([original, other]))
        let records = await fixture.audit.records
        #expect(records.count == 1)
        #expect(records.first?.applied == false)
        #expect(records.first?.result == .refused(.adapterFailed))
        #expect(fixture.trace.values.suffix(3) == ["perform", "lease", "audit"])
    }

    @Test
    func `in use refusals happen before leases or provider execution`() async throws {
        let fixture = SwitchFlowFixture(unclaimedProcesses: [.codex: 1])
        let result = try await fixture.apply(scope: .machine)
        #expect(result.refusal?.code == .liveAccountInUse)
        #expect(!fixture.trace.values.contains("lease"))
        #expect(!fixture.trace.values.contains("perform"))
        #expect(await fixture.audit.records.last?.inUse.blocking == true)
    }

    @Test(arguments: LiveLeaseSituation.allCases, [false, true])
    func `machine switches protect local live leases without registry or process activity`(
        _ situation: LiveLeaseSituation,
        liveKnown: Bool) async throws
    {
        let lease = try Lease(
            leaseId: #require(LeaseID(rawValue: "lse_000001")),
            accountKey: key(situation == .otherProvider ? "grok-1" : "codex-1"),
            machine: situation == .remote ? #require(MachineID(rawValue: "remote")) : Fixtures.mini,
            agentId: situation == .caller ? ServiceFixture.id : #require(AgentID(rawValue: "another-agent")),
            scope: .machine,
            claimedAt: Fixtures.now.addingTimeInterval(-600),
            expiresAt: Fixtures.now.addingTimeInterval(situation == .expired ? 0 : 600))
        for allowInUse in [false, true] {
            let fixture = SwitchFlowFixture(
                initialLeases: [lease],
                live: liveKnown ? [.codex: key("codex-1")] : [:])
            #expect(await fixture.registry.list(includeStale: false).isEmpty)
            let result = try await fixture.service.switchAccount(
                SwitchRequest(
                    agentId: ServiceFixture.id.rawValue,
                    target: "codex-2",
                    scope: .machine,
                    apply: true,
                    allowInUse: allowInUse),
                current: key("codex-1"))
            let blocking = situation == .local && !allowInUse
            #expect(result.applied == !blocking)
            #expect(result.refusal?.code == (blocking ? .liveAccountInUse : nil))
            #expect(fixture.trace.values.prefix(4) == ["refresh", "lock", "refresh", "in-use"])
            #expect(fixture.trace.values.contains("lease") == !blocking)
            #expect(fixture.trace.values.contains("perform") == !blocking)
            #expect(await fixture.audit.records.last?.inUse.blocking == blocking)
            if blocking {
                #expect(result.refusal?.code.exitCode == 75)
                #expect(await fixture.leases.values == [lease])
                #expect(await fixture.audit.records.last?.result == .refused(.liveAccountInUse))
            }
        }
    }

    @Test
    func `the atomic lease claim enforces capacity even when advisory claims are empty`() async throws {
        let first = try Self.lease(
            account: "codex-2",
            agent: #require(AgentID(rawValue: "first-agent")),
            suffix: "000001")
        let second = try Self.lease(
            account: "codex-2",
            agent: #require(AgentID(rawValue: "second-agent")),
            suffix: "000002")
        var config = Fixtures.standardConfig
        config.accountPolicy.leases.maxClaimsPerAccount = 2
        let fixture = SwitchFlowFixture(config: config, initialLeases: [first, second])
        let result = try await fixture.apply()
        #expect(result.refusal?.code == .leaseCap)
        #expect(!result.applied)
        #expect(!fixture.trace.values.contains("perform"))
        #expect(await Set(fixture.leases.values) == Set([first, second]))
    }

    @Test
    func `an agent scope claim for the live account records machine scope`() async throws {
        let fixture = SwitchFlowFixture(live: [.codex: key("codex-2")])
        let result = try await fixture.apply()
        #expect(result.applied)
        #expect(result.scope == .agent)
        #expect(await fixture.leases.values.first?.scope == .machine)
    }

    @Test(arguments: ["codex-1", "codex-2", "codex-3"])
    func `due machine post checks distinguish reversion success and divergence`(_ observed: String) async throws {
        let fixture = SwitchFlowFixture()
        let result = try await fixture.apply(scope: .machine)
        #expect(result.applied)
        let pending = try #require(await fixture.postChecks.load().first)
        #expect(pending.expected == key("codex-2"))
        #expect(pending.previous == key("codex-1"))
        #expect(pending.dueAt == Fixtures.now.addingTimeInterval(600))
        #expect(pending.expiresAt == Fixtures.now.addingTimeInterval(3600))
        await fixture.live.replace([.codex: key(observed)])
        fixture.clock.advance(by: 600)
        let guardResult = try await fixture.service.guardCheck(agentID: ServiceFixture.id, current: key("codex-2"))
        let expectedWarning: String? = observed == "codex-2" ? nil :
            (observed == "codex-1" ? "switch-reverted" : "switch-diverged")
        if let expectedWarning {
            #expect(guardResult.warnings.contains(PolicyWarning(expectedWarning)))
            #expect(await fixture.audit.records.last?.result.rawValue == expectedWarning)
            let repeated = try await fixture.service.guardCheck(
                agentID: ServiceFixture.id, current: key("codex-2"))
            #expect(repeated.warnings.contains(PolicyWarning(expectedWarning)))
            #expect(await fixture.audit.records.count == 2)
        } else {
            #expect(guardResult.warnings.isEmpty)
            #expect(await fixture.postChecks.load().isEmpty)
            #expect(await fixture.audit.records.count == 1)
        }
    }

    @Test
    func `post check warnings survive a new service and reach heartbeat and the next switch`() async throws {
        let fixture = SwitchFlowFixture()
        _ = try await fixture.apply(scope: .machine)
        fixture.clock.advance(by: 600)
        _ = try await fixture.service.guardCheck(agentID: ServiceFixture.id, current: key("codex-2"))
        let restarted = fixture.makeService()
        _ = try await fixture.registry.register(AgentRegistrationValidator.validate(
            ServiceFixture.request(current: "codex-2")))
        let heartbeat = try await restarted.heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
        #expect(heartbeat.warnings?.contains(PolicyWarning("switch-reverted")) == true)
        let usage = try await restarted.usage()
        #expect(usage.warnings?.contains(PolicyWarning("switch-reverted")) == true)
        let next = try await restarted.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2"), current: key("codex-1"))
        #expect(next.warnings.contains("switch-reverted"))
        #expect(await fixture.audit.records.count == 2)
    }

    @Test
    func `missing live identity leaves post checks pending without inventing divergence`() async throws {
        let fixture = SwitchFlowFixture()
        _ = try await fixture.apply(scope: .machine)
        fixture.clock.advance(by: 600)
        await fixture.live.replace([:])
        let unknown = try await fixture.service.usage()
        #expect(unknown.warnings == nil)
        #expect(await fixture.postChecks.load().count == 1)
        #expect(await fixture.audit.records.count == 1)
        await fixture.live.replace([.codex: key("codex-1")])
        _ = try await fixture.service.usage()
        await fixture.live.replace([:])
        let retained = try await fixture.makeService().usage()
        #expect(retained.warnings?.contains(PolicyWarning("switch-reverted")) == true)
        #expect(await fixture.audit.records.count == 2)
    }

    @Test
    func `expired post checks are discarded without reporting reversion`() async throws {
        let fixture = SwitchFlowFixture()
        _ = try await fixture.apply(scope: .machine)
        fixture.clock.advance(by: 3600)
        let result = try await fixture.service.guardCheck(agentID: ServiceFixture.id, current: key("codex-2"))
        #expect(!result.warnings.contains(PolicyWarning("switch-reverted")))
        #expect(await fixture.postChecks.load().isEmpty)
        #expect(await fixture.audit.records.count == 1)
    }

    @Test
    func `floor hysteresis survives a new service sharing the latch store`() async throws {
        let fixture = SwitchFlowFixture()
        _ = try await fixture.service.usage()
        await fixture.usage.replace([Fixtures.observations.map { observation in
            observation.ref == Fixtures.standardConfig.accounts[0].ref
                ? Fixtures.observation("codex-1", windows: [Fixtures.sample(.session, 28)]) : observation
        }])
        let restarted = fixture.makeService()
        let result = try await restarted.usage()
        let recovering = try #require(result.accounts.first { $0.accountKey == key("codex-1") })
        #expect(recovering.reason == .hysteresis)
        #expect(!recovering.allowedNow)
        #expect(recovering.remainingPercentBinding == 28)
    }

    @Test(arguments: [false, true])
    func `audit policy controls optional dry run records`(_ enabled: Bool) async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy.audit.enabled = enabled
        config.accountPolicy.audit.logDryRuns = true
        let fixture = SwitchFlowFixture(config: config)
        let result = try await fixture.service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2"), current: key("codex-1"))
        #expect(!result.applied)
        #expect(await fixture.audit.records.count == (enabled ? 1 : 0))
        #expect(await fixture.audit.records.allSatisfy { !$0.applied })
        #expect(!fixture.trace.values.contains("lock"))
        #expect(!fixture.trace.values.contains("lease"))
    }

    @Test(arguments: [false, true])
    func `guard and heartbeat report the caller losing a merged lease race`(_ losing: Bool) async throws {
        let caller = Self.lease(
            account: "codex-2", agent: ServiceFixture.id, suffix: "000003", claimedOffset: losing ? 2 : -1)
        let first = try Self.lease(
            account: "codex-2",
            agent: #require(AgentID(rawValue: "first-agent")),
            suffix: "000001")
        let second = try Self.lease(
            account: "codex-2",
            agent: #require(AgentID(rawValue: "second-agent")),
            suffix: "000002")
        var config = Fixtures.standardConfig
        config.accountPolicy.leases.maxClaimsPerAccount = 2
        let fixture = SwitchFlowFixture(config: config, initialLeases: [caller, first, second])
        _ = try await fixture.registry.register(AgentRegistrationValidator.validate(
            ServiceFixture.request(current: "codex-2")))
        let guardResult = try await fixture.service.guardCheck(agentID: ServiceFixture.id)
        #expect(guardResult.leaseConflict == losing)
        fixture.clock.advance(by: 30)
        let heartbeat = try await fixture.service.heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
        #expect(heartbeat.leaseConflict == losing)
        let updated = try #require(await fixture.leases.values.first { $0.agentId == ServiceFixture.id })
        #expect(updated.leaseId == caller.leaseId)
        #expect(updated.claimedAt == caller.claimedAt)
        #expect(updated.expiresAt == fixture.clock.now().addingTimeInterval(600))
        #expect(await fixture.leases.values.first { $0.agentId == first.agentId }?.expiresAt == first.expiresAt)
    }

    @Test
    func `the in memory switch lock excludes overlapping suspended transactions`() async throws {
        let lock = InMemorySwitchLock()
        let gate = SwitchFlowGate()
        let first = Task {
            try await lock.withSwitchLock(timeout: .seconds(1)) { () async throws(SwitchRefusal) -> Int in
                await gate.suspend()
                return 1
            }
        }
        await gate.waitUntilSuspended()
        do {
            _ = try await lock.withSwitchLock(timeout: .zero) { () async throws(SwitchRefusal) -> Int in 2 }
            Issue.record("A held switch lock must refuse overlapping work")
        } catch {
            #expect(error.code == .lockBusy)
        }
        await gate.release()
        #expect(try await first.value == 1)
        let later = try await lock.withSwitchLock(timeout: .zero) { () async throws(SwitchRefusal) -> Int in 3 }
        #expect(later == 3)
    }

    @Test
    func `the in memory switch lock is released after a refusal`() async throws {
        let lock = InMemorySwitchLock()
        do {
            try await lock.withSwitchLock(timeout: .zero) { () async throws(SwitchRefusal) in
                throw SwitchRefusal(code: .adapterFailed, detail: "Fixture failure")
            }
            Issue.record("The body must propagate its refusal")
        } catch {
            #expect(error.code == .adapterFailed)
        }
        let later = try await lock.withSwitchLock(timeout: .zero) { () async throws(SwitchRefusal) -> Bool in true }
        #expect(later)
    }

    private static func targetObservations(remaining: Double) -> [AccountUsageObservation] {
        Fixtures.observations.map { observation in
            observation.ref == Fixtures.standardConfig.accounts[1].ref
                ? Fixtures.observation("codex-2", windows: [Fixtures.sample(.weekly, remaining)]) : observation
        }
    }

    private static func lease(
        account: String,
        agent: AgentID,
        suffix: String,
        claimedOffset: TimeInterval = 0) -> Lease
    {
        Lease(
            leaseId: LeaseID(rawValue: "lse_\(suffix)")!,
            accountKey: key(account),
            machine: Fixtures.mini,
            agentId: agent,
            scope: .agent,
            claimedAt: Fixtures.now.addingTimeInterval(claimedOffset),
            expiresAt: Fixtures.now.addingTimeInterval(600))
    }
}

/// A small synchronous trace lets async adapters and the lease mutation closure share one ordered log.
private final class SwitchFlowTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    var values: [String] {
        self.lock.withLock { self.entries }
    }

    func record(_ operation: String) {
        self.lock.withLock { self.entries.append(operation) }
    }
}

private struct SwitchFlowFixture: Sendable {
    let config: AgentBarConfig
    let trace: SwitchFlowTrace
    let clock: ManualClock
    let usage: SwitchFlowUsage
    let registry: InMemoryAgentRegistryStore
    let lock: SwitchFlowLock
    let leases: SwitchFlowLeases
    let switcher: SwitchFlowSwitcher
    let audit: SwitchFlowAudit
    let latchStore: InMemoryFloorLatchStore
    let postChecks: InMemoryPostCheckStore
    let live: SwitchFlowLive
    let inUse: SwitchFlowInUse

    var service: AgentBarService {
        self.storedService
    }

    private let storedService: AgentBarService

    init(
        config: AgentBarConfig = Fixtures.standardConfig,
        snapshots: [[AccountUsageObservation]] = [Fixtures.observations],
        initialLeases: [Lease] = [],
        refusal: SwitchRefusal? = nil,
        lockBusy: Bool = false,
        live: [AccountProvider: AccountKey] = [.codex: key("codex-1")],
        unclaimedProcesses: [AccountProvider: Int] = [:])
    {
        self.config = config
        self.trace = SwitchFlowTrace()
        self.clock = ManualClock()
        self.usage = SwitchFlowUsage(trace: self.trace, snapshots: snapshots)
        self.registry = InMemoryAgentRegistryStore(machine: Fixtures.mini, policy: .init(), clock: self.clock)
        self.lock = SwitchFlowLock(trace: self.trace, busy: lockBusy)
        self.leases = SwitchFlowLeases(trace: self.trace, values: initialLeases)
        self.switcher = SwitchFlowSwitcher(trace: self.trace, refusal: refusal)
        self.audit = SwitchFlowAudit(trace: self.trace)
        self.latchStore = InMemoryFloorLatchStore()
        self.postChecks = InMemoryPostCheckStore()
        self.live = SwitchFlowLive(values: live)
        self.inUse = SwitchFlowInUse(trace: self.trace, processes: unclaimedProcesses)
        self.storedService = AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: self.usage,
                registry: self.registry,
                claims: NoClaims(),
                switcher: self.switcher,
                clock: self.clock,
                locks: self.lock,
                leases: self.leases,
                audit: self.audit,
                latchStore: self.latchStore,
                postChecks: self.postChecks,
                liveAccounts: self.live,
                inUse: self.inUse))
    }

    func makeService() -> AgentBarService {
        AgentBarService(
            config: self.config,
            dependencies: AgentBarServiceDependencies(
                usage: self.usage,
                registry: self.registry,
                claims: NoClaims(),
                switcher: self.switcher,
                clock: self.clock,
                locks: self.lock,
                leases: self.leases,
                audit: self.audit,
                latchStore: self.latchStore,
                postChecks: self.postChecks,
                liveAccounts: self.live,
                inUse: self.inUse))
    }

    func apply(scope: SwitchScope = .agent) async throws -> SwitchResult {
        try await self.service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: scope, apply: true),
            current: key("codex-1"))
    }
}

private actor SwitchFlowUsage: UsageSource {
    let trace: SwitchFlowTrace
    private var snapshots: [[AccountUsageObservation]]
    private(set) var calls = 0

    init(trace: SwitchFlowTrace, snapshots: [[AccountUsageObservation]]) {
        self.trace = trace
        self.snapshots = snapshots
    }

    func observations() async throws -> [AccountUsageObservation] {
        self.trace.record("refresh")
        self.calls += 1
        if self.snapshots.count > 1 { return self.snapshots.removeFirst() }
        return self.snapshots.first ?? []
    }

    func replace(_ snapshots: [[AccountUsageObservation]]) { self.snapshots = snapshots }
}

private actor SwitchFlowLock: SwitchLocking {
    let trace: SwitchFlowTrace
    let busy: Bool
    private(set) var timeouts: [Duration] = []

    init(trace: SwitchFlowTrace, busy: Bool) {
        self.trace = trace
        self.busy = busy
    }

    func withSwitchLock<T: Sendable>(
        timeout: Duration,
        _ body: @Sendable () async throws(SwitchRefusal) -> T) async throws(SwitchRefusal) -> T
    {
        self.trace.record("lock")
        self.timeouts.append(timeout)
        if self.busy { throw SwitchRefusal(code: .lockBusy, detail: "Fixture lock is busy") }
        return try await body()
    }
}

private actor SwitchFlowLeases: LeaseStoring {
    let trace: SwitchFlowTrace
    private(set) var values: [Lease]
    private(set) var readCount = 0

    init(trace: SwitchFlowTrace, values: [Lease]) {
        self.trace = trace
        self.values = values
    }

    func leases(now: Date) async throws -> [Lease] {
        self.readCount += 1
        return LeaseLedger.live(self.values, now: now)
    }

    func mutate<T: Sendable>(
        _ body: @Sendable ([Lease]) throws(SwitchRefusal) -> ([Lease], T)) async throws(SwitchRefusal) -> T
    {
        self.trace.record("lease")
        let (updated, result) = try body(self.values)
        self.values = updated
        return result
    }
}

private actor SwitchFlowSwitcher: AccountSwitcher {
    let trace: SwitchFlowTrace
    let refusal: SwitchRefusal?
    private(set) var plans: [SwitchPlan] = []

    init(trace: SwitchFlowTrace, refusal: SwitchRefusal?) {
        self.trace = trace
        self.refusal = refusal
    }

    func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        self.trace.record("perform")
        self.plans.append(plan)
        if let refusal { throw refusal }
        return SwitchOutcome()
    }
}

private actor SwitchFlowAudit: SwitchAuditing {
    let trace: SwitchFlowTrace
    private(set) var records: [SwitchAuditRecord] = []

    init(trace: SwitchFlowTrace) { self.trace = trace }

    func append(_ record: SwitchAuditRecord) async {
        self.trace.record("audit")
        self.records.append(record)
    }
}

private actor SwitchFlowLive: LiveAccountSource {
    private var values: [AccountProvider: AccountKey]

    init(values: [AccountProvider: AccountKey]) { self.values = values }

    func liveAccounts(mappings _: [AccountMapping]) async -> [AccountProvider: AccountKey] { self.values }

    func replace(_ values: [AccountProvider: AccountKey]) { self.values = values }
}

private struct SwitchFlowInUse: InUseSource {
    let trace: SwitchFlowTrace
    let processes: [AccountProvider: Int]

    func unclaimedProcesses() async -> [AccountProvider: Int] {
        self.trace.record("in-use")
        return self.processes
    }
}

private actor SwitchFlowGate {
    private var suspended: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func suspend() async {
        await withCheckedContinuation { continuation in
            self.suspended = continuation
            self.observer?.resume()
            self.observer = nil
        }
    }

    func waitUntilSuspended() async {
        guard self.suspended == nil else { return }
        await withCheckedContinuation { self.observer = $0 }
    }

    func release() {
        self.suspended?.resume()
        self.suspended = nil
    }
}
