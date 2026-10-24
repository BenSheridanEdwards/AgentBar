import AgentBarKit
import Foundation
import Testing

struct AgentRegistryLedgerTests {
    private static let id = AgentID(rawValue: "worker")!
    private static let otherID = AgentID(rawValue: "another-worker")!
    private static let foreign = MachineID(rawValue: "studio")!

    @Test(arguments: [0.0, 599.0, 600.0, 1199.0, 1200.0], [false, true])
    func `visibility uses inclusive expiry and prune boundaries`(_ elapsed: Double, _ includeStale: Bool) {
        let record = Self.record()
        let context = Self.context(elapsed: elapsed)
        let visible = AgentRegistryLedger.visible([record], context: context, includeStale: includeStale)
        #expect(visible == (elapsed < 1200 && (includeStale || elapsed < 600) ? [record] : []))
        #expect(record.isStale(at: context.now) == (elapsed >= 600))
        let result = AgentRegistryLedger.prune([record], now: context.now)
        #expect(result.kept == (elapsed < 1200 ? [record] : []))
        #expect(result.pruned == (elapsed >= 1200 ? [Self.id] : []))
    }

    @Test
    func `pruning uses each records stored TTL and sorts the removed IDs`() {
        let short = Self.record(id: Self.id, ttl: 30)
        let long = Self.record(id: Self.otherID, ttl: 600)
        let first = AgentRegistryLedger.prune([short, long], now: Fixtures.now.addingTimeInterval(60))
        #expect(first.kept == [long])
        #expect(first.pruned == [short.id])
        let later = AgentRegistryLedger.prune([short, long], now: Fixtures.now.addingTimeInterval(1200))
        #expect(later.kept.isEmpty)
        #expect(later.pruned == [long.id, short.id])
    }

    @Test
    func `capacity counts only local records and registration prunes before the capacity check`() throws {
        let foreign = Self.record(machine: Self.foreign)
        let context = Self.context(maxAgents: 1)
        let added = try AgentRegistryLedger.register(
            Self.registration(), in: [foreign], context: context, newID: { Self.otherID })
        #expect(added.records == [foreign, added.record])
        #expect(added.record.machine == Fixtures.mini)
        #expect(throws: RegistryError.registryFull(max: 1)) {
            try AgentRegistryLedger.register(
                Self.registration(id: Self.otherID), in: added.records, context: context, newID: { Self.otherID })
        }
        let renewed = try AgentRegistryLedger.register(
            Self.registration(id: Self.otherID),
            in: added.records,
            context: Self.context(elapsed: 1200, maxAgents: 1),
            newID: { Self.otherID })
        #expect(renewed.records == [renewed.record])
    }

    @Test
    func `foreign records are hidden retained unchanged and eventually time pruned`() {
        let foreign = Self.record(machine: Self.foreign)
        #expect(AgentRegistryLedger.visible([foreign], context: Self.context(), includeStale: true).isEmpty)
        #expect(AgentRegistryLedger.prune([foreign], now: Fixtures.now.addingTimeInterval(1199)).kept == [foreign])
        #expect(AgentRegistryLedger.prune([foreign], now: Fixtures.now.addingTimeInterval(1200)).pruned == [foreign.id])
    }

    @Test
    func `explicit IDs heartbeat and unregister are isolated by machine`() throws {
        let foreign = Self.record(machine: Self.foreign)
        #expect(throws: RegistryError.unknownAgent(Self.id)) {
            try AgentRegistryLedger.heartbeat(AgentHeartbeat(agentID: Self.id), in: [foreign], context: Self.context())
        }
        let missing = AgentRegistryLedger.unregister(Self.id, in: [foreign], machine: Fixtures.mini)
        #expect(missing.records == [foreign])
        #expect(missing.removed == nil)
        let added = try AgentRegistryLedger.register(
            Self.registration(), in: [foreign], context: Self.context(elapsed: 100), newID: { Self.otherID })
        #expect(added.record.registeredAt == Fixtures.now.addingTimeInterval(100))
        let renewed = try AgentRegistryLedger.heartbeat(
            AgentHeartbeat(agentID: Self.id, currentTask: .some("Updated")),
            in: added.records,
            context: Self.context(elapsed: 200))
        #expect(renewed.records.first == foreign)
        #expect(renewed.record.currentTask == "Updated")
        let removed = AgentRegistryLedger.unregister(Self.id, in: renewed.records, machine: Fixtures.mini)
        #expect(removed.records == [foreign])
        #expect(removed.removed == renewed.record)
    }

    @Test(arguments: [599.0, 600.0, 1199.0, 1200.0])
    func `reregistration preserves original registration time until pruning`(_ elapsed: Double) throws {
        let old = Self.record()
        let context = Self.context(elapsed: elapsed)
        let result = try AgentRegistryLedger.register(
            Self.registration(), in: [old], context: context, newID: { Self.otherID })
        #expect(result.record.registeredAt == (elapsed < 1200 ? old.registeredAt : context.now))
        #expect(result.record.lastHeartbeat == context.now)
        #expect(result.record.expiresAt == context.now.addingTimeInterval(600))
        #expect(result.records == [result.record])
    }

    @Test(arguments: [599.0, 600.0, 1199.0])
    func `heartbeats revive records before their prune deadline`(_ elapsed: Double) throws {
        let old = Self.record()
        let context = Self.context(elapsed: elapsed)
        let result = try AgentRegistryLedger.heartbeat(
            AgentHeartbeat(agentID: Self.id), in: [old], context: context)
        #expect(result.record.registeredAt == old.registeredAt)
        #expect(result.record.lastHeartbeat == context.now)
        #expect(result.record.expiresAt == context.now.addingTimeInterval(600))
        #expect(result.records == [result.record])
    }

    @Test
    func `heartbeats refuse agents at the inclusive prune deadline`() {
        #expect(throws: RegistryError.unknownAgent(Self.id)) {
            try AgentRegistryLedger.heartbeat(
                AgentHeartbeat(agentID: Self.id), in: [Self.record()], context: Self.context(elapsed: 1200))
        }
    }

    @Test
    func `generated IDs retry at most the record count plus one and never replace records`() throws {
        let records = [Self.record(), Self.record(id: Self.otherID, machine: Self.foreign)]
        var attempts = 0
        #expect(throws: RegistryError.registryFull(max: 64)) {
            try AgentRegistryLedger.register(Self.registration(id: nil), in: records, context: Self.context()) {
                attempts += 1
                return Self.otherID
            }
        }
        #expect(attempts == records.count + 1)
        let unique = try #require(AgentID(rawValue: "unique"))
        attempts = 0
        let result = try AgentRegistryLedger.register(
            Self.registration(id: nil), in: records, context: Self.context())
        {
            attempts += 1
            return attempts == 1 ? Self.id : unique
        }
        #expect(attempts == 2)
        #expect(result.record.id == unique)
        #expect(Array(result.records.prefix(2)) == records)
    }

    @Test(arguments: [65536, 65537])
    func `encoded record limits include all fields and use an inclusive byte cap`(_ bytes: Int) throws {
        // Direct validated-model construction supplies padding that wire validation would reject.
        let avatar = "data:image/png;base64," +
            (Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0, count: 32760))
            .base64EncodedString()
        let base = Self.registration(name: "", avatar: avatar)
        let baseSize = AgentRegistryLedger.encodedSize(Self.record(registration: base))
        let registration = Self.registration(name: String(repeating: "a", count: bytes - baseSize), avatar: avatar)
        #expect(AgentRegistryLedger.encodedSize(Self.record(registration: registration)) == bytes)
        if bytes <= AgentRegistryLimits.maxRecordBytes {
            let result = try AgentRegistryLedger.register(
                registration, in: [], context: Self.context(), newID: { Self.id })
            #expect(AgentRegistryLedger.encodedSize(result.record) == bytes)
        } else {
            #expect(throws: RegistryError.recordTooLarge(maxBytes: 65536)) {
                try AgentRegistryLedger.register(registration, in: [], context: Self.context(), newID: { Self.id })
            }
        }
    }

    @Test
    func `heartbeats reject oversized updates without changing their input records`() {
        let old = Self.record()
        #expect(throws: RegistryError.recordTooLarge(maxBytes: 65536)) {
            try AgentRegistryLedger.heartbeat(
                AgentHeartbeat(agentID: Self.id, currentTask: .some(String(repeating: "a", count: 65537))),
                in: [old],
                context: Self.context(elapsed: 100))
        }
        #expect(old.currentTask == nil)
        #expect(old.lastHeartbeat == Fixtures.now)
    }

    @Test(arguments: [false, true, nil] as [Bool?])
    func `liveness changes visibility without moving expiration or pruning`(_ running: Bool?) throws {
        let stored = Self.record()
        let context = Self.context(liveness: FixedPIDLiveness(running: running))
        let marked = try #require(AgentRegistryLedger.visible([stored], context: context, includeStale: true).first)
        #expect(marked.processExited == (running == false))
        #expect(marked.isStale(at: Fixtures.now) == (running == false))
        #expect(marked.expiresAt == stored.expiresAt)
        #expect(marked.lastHeartbeat == stored.lastHeartbeat)
        #expect(!stored.processExited)
        let visible = AgentRegistryLedger.visible([stored], context: context, includeStale: false)
        #expect(visible.isEmpty == (running == false))
        #expect(AgentRegistryLedger.prune([marked], now: Fixtures.now).kept == [marked])
        let decoded = try AgentBarJSON.decoder().decode(AgentRecord.self, from: AgentBarJSON.encoder().encode(marked))
        #expect(decoded == stored)
    }

    @Test
    func `visibility sorts IDs and never probes foreign or absent PIDs`() {
        let liveness = RejectUnexpectedPIDLiveness()
        let local = Self.record(id: Self.otherID, registration: Self.registration(id: Self.otherID, pid: nil))
        let foreign = Self.record(machine: Self.foreign)
        let visible = AgentRegistryLedger.visible(
            [foreign, local], context: Self.context(liveness: liveness), includeStale: true)
        #expect(visible == [local])
        let sorted = AgentRegistryLedger.visible([Self.record(), local], context: Self.context(), includeStale: true)
        #expect(sorted.map(\.id) == [Self.otherID, Self.id])
    }

    @Test
    func `account uses include current and account bound slots only`() {
        var record = Self.record()
        record.current = CurrentAccount(provider: .grok)
        record.planner = ModelSlot(model: "test-planner", provider: .claude, accountKey: key("claude-1"))
        record.executor = ModelSlot(model: "test-executor", provider: .codex)
        #expect(record.accountUses.map(\.provider) == [.grok, .claude])
        #expect(record.accountUses.map(\.accountKey) == [nil, key("claude-1")])
        record.executor = ModelSlot(model: "test-executor", provider: .codex, accountKey: key("codex-1"))
        #expect(record.accountUses.map(\.accountKey) == [nil, key("claude-1"), key("codex-1")])
    }

    private static func context(
        elapsed: Double = 0,
        maxAgents: Int = 64,
        liveness: (any PIDLiveness)? = nil) -> AgentRegistryLedger.Context
    {
        AgentRegistryLedger.Context(
            machine: Fixtures.mini,
            policy: AgentsPolicy(maxAgents: maxAgents),
            now: Fixtures.now.addingTimeInterval(elapsed),
            liveness: liveness)
    }

    private static func registration(
        id: AgentID? = Self.id,
        name: String = "Worker",
        avatar: String? = nil,
        pid: Int32? = 42) -> AgentRegistration
    {
        AgentRegistration(name: name, origin: "Test", role: .executor, id: id, avatar: avatar, pid: pid)
    }

    private static func record(
        id: AgentID = Self.id,
        machine: MachineID = Fixtures.mini,
        ttl: Int = 600,
        registration: AgentRegistration = Self.registration()) -> AgentRecord
    {
        AgentRecord(id: id, registration: registration, machine: machine, now: Fixtures.now, ttlSeconds: ttl)
    }
}

private struct FixedPIDLiveness: PIDLiveness {
    let running: Bool?

    func isRunning(_ pid: Int32) -> Bool? {
        #expect(pid == 42)
        return self.running
    }
}

private struct RejectUnexpectedPIDLiveness: PIDLiveness {
    func isRunning(_: Int32) -> Bool? {
        Issue.record("Foreign records and records without a PID must not trigger liveness checks")
        return false
    }
}
