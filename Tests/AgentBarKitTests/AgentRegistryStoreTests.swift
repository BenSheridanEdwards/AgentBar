import AgentBarKit
import Foundation
import Testing

struct AgentRegistryStoreTests {
    private static let id = AgentID(rawValue: "exec-auth-refactor")!
    private static let generatedID = AgentID(rawValue: "agt-abcdefghijkl")!

    @Test
    func `registration stores the document fields with the local machine and injected time`() async throws {
        let store = Self.store()
        let registration = Self.registration()
        let record = try await store.register(registration)
        #expect(record.id == Self.id)
        #expect(record.avatar == registration.avatar)
        #expect(record.name == registration.name)
        #expect(record.origin == registration.origin)
        #expect(record.machine == Fixtures.mini)
        #expect(record.role == registration.role)
        #expect(record.currentTask == registration.currentTask)
        #expect(record.planner == registration.planner)
        #expect(record.executor == registration.executor)
        #expect(record.current == registration.current)
        #expect(record.pid == registration.pid)
        #expect(record.handoffFrom == registration.handoffFrom)
        #expect(record.registeredAt == Fixtures.now)
        #expect(record.lastHeartbeat == Fixtures.now)
        #expect(record.expiresAt == Fixtures.now.addingTimeInterval(600))
        #expect(!record.isStale(at: Fixtures.now))
        #expect(await store.agent(Self.id) == record)
        #expect(await store.list(includeStale: false) == [record])
        #expect(try AgentBarJSON.decoder()
            .decode(AgentRecord.self, from: AgentBarJSON.encoder().encode(record)) == record)
    }

    @Test
    func `omitted IDs use the injected generator`() async throws {
        let store: any AgentRegistryStoring = Self.store()
        let record = try await store.register(Self.registration(id: nil))
        #expect(record.id == Self.generatedID)
        #expect(try await store.agent(Self.generatedID) == record)
        #expect(try await store.agent(Self.id) == nil)
    }

    @Test
    func `random IDs use the specified lowercase base32 format`() {
        let generator = RandomAgentIDGenerator()
        for _ in 0..<64 {
            let raw = generator.next().rawValue
            #expect(raw.hasPrefix("agt-"))
            #expect(raw.count == 16)
            #expect(raw.dropFirst(4).allSatisfy { "abcdefghijklmnopqrstuvwxyz234567".contains($0) })
        }
    }

    @Test
    func `generated ID collisions retry without replacing an existing record`() async throws {
        let generator = SequenceAgentIDGenerator([Self.id, Self.generatedID])
        let store = Self.store(idGenerator: generator)
        let first = try await store.register(Self.registration())
        let second = try await store.register(Self.registration(id: nil))
        #expect(second.id == Self.generatedID)
        #expect(await store.agent(Self.id) == first)
        #expect(await store.list(includeStale: false).count == 2)
    }

    @Test
    func `a generator that repeatedly collides terminates without changing records`() async throws {
        let store = Self.store(idGenerator: SequenceAgentIDGenerator([Self.id]))
        let first = try await store.register(Self.registration())
        do {
            _ = try await store.register(Self.registration(id: nil))
            Issue.record("A generated collision must not replace an existing agent")
        } catch {
            #expect(error == .registryFull(max: 64))
        }
        #expect(await store.list(includeStale: true) == [first])
    }

    @Test(arguments: [0.0, 599.0, 600.0, 1199.0, 1200.0, 1800.0], [false, true])
    func `listing uses inclusive expiry and prune boundaries`(_ elapsed: Double, _ includeStale: Bool) async throws {
        let clock = ManualClock()
        let store = Self.store(clock: clock)
        let record = try await store.register(Self.registration())
        clock.advance(by: elapsed)
        let listed = await store.list(includeStale: includeStale)
        let visible = elapsed < 1200 && (includeStale || elapsed < 600)
        #expect(listed == (visible ? [record] : []))
        #expect(record.isStale(at: clock.now()) == (elapsed >= 600))
        #expect(await store.agent(Self.id) == (elapsed < 1200 ? record : nil))
        #expect(await store.prune() == (elapsed >= 1200 ? [Self.id] : []))
        #expect(await store.prune().isEmpty)
    }

    @Test(arguments: [30, 90, 1800])
    func `configured TTL applies to expiration heartbeat and pruning`(_ ttl: Int) async throws {
        let clock = ManualClock()
        let store = Self.store(policy: AgentsPolicy(ttlSeconds: ttl), clock: clock)
        let record = try await store.register(Self.registration())
        #expect(record.expiresAt == Fixtures.now.addingTimeInterval(Double(ttl)))
        clock.advance(by: Double(ttl))
        #expect(await store.list(includeStale: false).isEmpty)
        let revived = try await store.heartbeat(AgentHeartbeat(agentID: Self.id))
        #expect(revived.expiresAt == Fixtures.now.addingTimeInterval(2 * Double(ttl)))
        clock.advance(by: 2 * Double(ttl) - 1)
        #expect(await store.prune().isEmpty)
        clock.advance(by: 1)
        #expect(await store.prune() == [Self.id])
    }

    @Test(arguments: [300.0, 599.0, 600.0, 1199.0])
    func `heartbeat renews live or stale agents before the prune deadline`(_ elapsed: Double) async throws {
        let clock = ManualClock()
        let store = Self.store(clock: clock)
        let initial = try await store.register(Self.registration())
        clock.advance(by: elapsed)
        let renewed = try await store.heartbeat(AgentHeartbeat(agentID: Self.id, currentTask: .some("New task")))
        #expect(renewed.registeredAt == initial.registeredAt)
        #expect(renewed.lastHeartbeat == clock.now())
        #expect(renewed.expiresAt == Fixtures.now.addingTimeInterval(elapsed + 600))
        #expect(renewed.currentTask == "New task")
        #expect(renewed.current == initial.current)
        #expect(renewed.planner == initial.planner)
        #expect(renewed.executor == initial.executor)
        #expect(await store.list(includeStale: false) == [renewed])
        clock.advance(by: 1200)
        #expect(await store.prune() == [Self.id])
    }

    @Test(arguments: UpdateMode.allCases)
    func `heartbeat preserves clears or replaces each optional field`(_ mode: UpdateMode) async throws {
        let clock = ManualClock()
        let store = Self.store(clock: clock)
        let initial = try await store.register(Self.registration())
        clock.advance(by: 300)
        let newCurrent = CurrentAccount(provider: .grok, accountKey: key("grok-1"), accountId: "grok-system:live")
        let newPlanner = ModelSlot(model: "test-planner", provider: .codex)
        let newExecutor = ModelSlot(model: "test-executor", provider: .grok)
        let heartbeat = AgentHeartbeat(
            agentID: Self.id,
            currentTask: mode.patch("Updated task"),
            current: mode.patch(newCurrent),
            planner: mode.patch(newPlanner),
            executor: mode.patch(newExecutor))
        let updated = try await store.heartbeat(heartbeat)
        #expect(updated.currentTask == mode.expected(initial.currentTask, replacement: "Updated task"))
        #expect(updated.current == mode.expected(initial.current, replacement: newCurrent))
        #expect(updated.planner == mode.expected(initial.planner, replacement: newPlanner))
        #expect(updated.executor == mode.expected(initial.executor, replacement: newExecutor))
        #expect(updated.id == initial.id)
        #expect(updated.avatar == initial.avatar)
        #expect(updated.name == initial.name)
        #expect(updated.origin == initial.origin)
        #expect(updated.machine == initial.machine)
        #expect(updated.role == initial.role)
        #expect(updated.pid == initial.pid)
        #expect(updated.handoffFrom == initial.handoffFrom)
        #expect(updated.registeredAt == initial.registeredAt)
        #expect(updated.lastHeartbeat == Fixtures.now.addingTimeInterval(300))
        #expect(updated.expiresAt == Fixtures.now.addingTimeInterval(900))
        #expect(await store.agent(Self.id) == updated)
    }

    @Test
    func `heartbeat applies mixed absent null and value fields independently`() async throws {
        let store = Self.store()
        let initial = try await store.register(Self.registration())
        let updated = try await store.heartbeat(AgentHeartbeat(
            agentID: Self.id,
            currentTask: .some("Updated"),
            current: .some(nil),
            planner: nil,
            executor: .some(nil)))
        #expect(updated.currentTask == "Updated")
        #expect(updated.current == nil)
        #expect(updated.planner == initial.planner)
        #expect(updated.executor == nil)
    }

    @Test(arguments: [false, true])
    func `unknown agents fail heartbeat before and after explicit pruning`(_ explicitlyPruned: Bool) async throws {
        let clock = ManualClock()
        let store = Self.store(clock: clock)
        await Self.expectUnknownHeartbeat(store)
        _ = try await store.register(Self.registration())
        clock.advance(by: 1200)
        if explicitlyPruned { #expect(await store.prune() == [Self.id]) }
        await Self.expectUnknownHeartbeat(store)
        #expect(await store.agent(Self.id) == nil)
        #expect(await store.list(includeStale: true).isEmpty)
    }

    @Test(arguments: [false, true])
    func `reregister replaces every mutable field and retains original registration time`(_ clearOptional: Bool)
        async throws
    {
        let clock = ManualClock()
        let store = Self.store(policy: AgentsPolicy(maxAgents: 1), clock: clock)
        let initial = try await store.register(Self.registration())
        clock.advance(by: 600)
        let replacement = AgentRegistration(
            name: "Replacement",
            origin: "GrokBot",
            role: .subagent,
            id: Self.id,
            avatar: clearOptional ? nil : "https://example.com/avatar.png",
            currentTask: clearOptional ? nil : "Replacement task",
            planner: clearOptional ? nil : ModelSlot(model: "test-planner", provider: .codex),
            executor: clearOptional ? nil : ModelSlot(model: "test-executor", provider: .grok),
            current: clearOptional ? nil : CurrentAccount(provider: .grok, accountKey: key("grok-1")),
            pid: clearOptional ? nil : 7,
            handoffFrom: clearOptional ? nil : "studio/planner-1")
        let updated = try await store.register(replacement)
        let expected = AgentRecord(
            id: Self.id,
            registration: replacement,
            machine: Fixtures.mini,
            now: clock.now(),
            ttlSeconds: 600,
            registeredAt: initial.registeredAt)
        #expect(updated == expected)
        #expect(await store.list(includeStale: false) == [expected])
    }

    @Test
    func `reregister after the prune boundary starts a new registration`() async throws {
        let clock = ManualClock()
        let store = Self.store(clock: clock)
        _ = try await store.register(Self.registration())
        clock.advance(by: 1200)
        let replaced = try await store.register(Self.registration())
        #expect(replaced.registeredAt == clock.now())
        #expect(replaced.lastHeartbeat == clock.now())
        #expect(replaced.expiresAt == clock.now().addingTimeInterval(600))
    }

    @Test(arguments: [0.0, 600.0, 1199.0])
    func `sixty four unpruned agents reject a new registration`(_ elapsed: Double) async throws {
        let clock = ManualClock()
        let store = Self.store(clock: clock)
        for index in 0..<64 {
            _ = try await store.register(Self.registration(id: AgentID(validating: "agent-\(index)")))
        }
        clock.advance(by: elapsed)
        do {
            _ = try await store.register(Self.registration())
            Issue.record("A full registry must refuse a new agent")
        } catch {
            #expect(error == .registryFull(max: 64))
        }
        #expect(await store.list(includeStale: true).count == 64)
        #expect(await store.agent(Self.id) == nil)
    }

    @Test
    func `register prunes before checking capacity`() async throws {
        let clock = ManualClock()
        let store = Self.store(policy: AgentsPolicy(maxAgents: 2), clock: clock)
        _ = try await store.register(Self.registration())
        clock.advance(by: 1)
        let recent = try await store.register(Self.registration(id: Self.generatedID))
        clock.advance(by: 1199)
        let newID = try #require(AgentID(rawValue: "new-agent"))
        let added = try await store.register(Self.registration(id: newID))
        #expect(await store.agent(Self.id) == nil)
        #expect(await store.list(includeStale: true) == [recent, added])
        #expect(await store.prune().isEmpty)
    }

    @Test
    func `lists and pruned IDs are sorted and prune removes only eligible records`() async throws {
        let clock = ManualClock()
        let store = Self.store(clock: clock)
        let orderedIDs = ["alpha", "beta", "zeta"].map { AgentID(rawValue: $0)! }
        for id in orderedIDs.reversed() {
            _ = try await store.register(Self.registration(id: id))
        }
        #expect(await store.list(includeStale: false).map(\.id) == orderedIDs)
        clock.advance(by: 1)
        let live = try await store.register(Self.registration())
        clock.advance(by: 1199)
        #expect(await store.list(includeStale: true) == [live])
        #expect(await store.prune() == orderedIDs)
        #expect(await store.prune().isEmpty)
        #expect(await store.agent(live.id) == live)
    }

    @Test
    func `unregister removes the record and reports absence on later calls`() async throws {
        let store = Self.store()
        #expect(await !(store.unregister(Self.id)))
        _ = try await store.register(Self.registration())
        #expect(await store.unregister(Self.id))
        #expect(await !(store.unregister(Self.id)))
        #expect(await store.agent(Self.id) == nil)
        #expect(await store.list(includeStale: true).isEmpty)
        await Self.expectUnknownHeartbeat(store)
    }

    @Test
    func `concurrent registrations respect capacity atomically`() async {
        let store = Self.store(policy: AgentsPolicy(maxAgents: 8))
        let successes = await withTaskGroup(of: Bool.self) { group in
            for index in 0..<24 {
                group.addTask {
                    let registration = Self.registration(id: AgentID(rawValue: "agent-\(index)")!)
                    do {
                        _ = try await store.register(registration)
                        return true
                    } catch {
                        #expect(error as? RegistryError == .registryFull(max: 8))
                        return false
                    }
                }
            }
            var count = 0
            for await success in group where success {
                count += 1
            }
            return count
        }
        #expect(successes == 8)
        #expect(await store.list(includeStale: false).count == 8)
    }

    @Test(arguments: [false, true, nil] as [Bool?])
    func `injected process liveness marks reads stale without changing stored expiration`(_ running: Bool?)
        async throws
    {
        let clock = ManualClock()
        let store = Self.store(clock: clock, liveness: RegistryPIDLiveness(running: running))
        let registered = try await store.register(Self.registration())
        let record = try #require(await store.agent(Self.id))
        #expect(record.processExited == (running == false))
        #expect(record.isStale(at: clock.now()) == (running == false))
        #expect(record.expiresAt == registered.expiresAt)
        #expect(await store.list(includeStale: false).isEmpty == (running == false))
        #expect(await store.list(includeStale: true) == [record])
        #expect(await store.prune().isEmpty)
        clock.advance(by: 1200)
        #expect(await store.prune() == [Self.id])
    }

    @Test
    func `unregister prunes expired records before attempting removal`() async throws {
        let clock = ManualClock()
        let store = Self.store(clock: clock)
        _ = try await store.register(Self.registration())
        clock.advance(by: 1200)
        #expect(await !store.unregister(Self.id))
        #expect(await store.prune().isEmpty)
    }

    enum UpdateMode: CaseIterable, Sendable {
        case absent, clear, replace

        func patch<T>(_ value: T) -> T?? {
            switch self {
            case .absent: nil
            case .clear: .some(nil)
            case .replace: .some(.some(value))
            }
        }

        func expected<T>(_ initial: T?, replacement: T) -> T? {
            switch self {
            case .absent: initial
            case .clear: nil
            case .replace: replacement
            }
        }
    }

    private static func registration(id: AgentID? = Self.id) -> AgentRegistration {
        AgentRegistration(
            name: "Auth refactor",
            origin: "Claude Code",
            role: .executor,
            id: id,
            avatar: "https://avatars.githubusercontent.com/u/9919?s=64",
            currentTask: "Split CLIServeAuth into scoped token checks",
            planner: ModelSlot(model: "claude-opus", provider: .claude),
            executor: ModelSlot(model: "gpt-5-codex", provider: .codex),
            current: CurrentAccount(
                provider: .codex,
                accountKey: key("codex-2"),
                accountId: "codex-managed:6F0C2A1E-0000-4000-8000-000000000002"),
            pid: 42,
            handoffFrom: "studio/exec-1")
    }

    private static func store(
        policy: AgentsPolicy = AgentsPolicy(),
        clock: ManualClock = ManualClock(),
        idGenerator: any AgentIDGenerator = SequenceAgentIDGenerator([Self.generatedID]),
        liveness: (any PIDLiveness)? = nil) -> InMemoryAgentRegistryStore
    {
        InMemoryAgentRegistryStore(
            machine: Fixtures.mini, policy: policy, clock: clock, idGenerator: idGenerator, liveness: liveness)
    }

    private static func expectUnknownHeartbeat(_ store: InMemoryAgentRegistryStore) async {
        do {
            _ = try await store.heartbeat(AgentHeartbeat(agentID: self.id))
            Issue.record("Missing or prune-eligible agents must reject heartbeats")
        } catch {
            #expect(error == .unknownAgent(self.id))
        }
    }
}

/// The lock protects the sequence cursor; IDs are immutable.
private final class SequenceAgentIDGenerator: AgentIDGenerator, @unchecked Sendable {
    private let lock = NSLock()
    private let ids: [AgentID]
    private var index = 0

    init(_ ids: [AgentID]) {
        precondition(!ids.isEmpty)
        self.ids = ids
    }

    func next() -> AgentID {
        self.lock.withLock {
            let id = self.ids[self.index]
            if self.index < self.ids.count - 1 { self.index += 1 }
            return id
        }
    }
}

private struct RegistryPIDLiveness: PIDLiveness {
    let running: Bool?

    func isRunning(_ pid: Int32) -> Bool? {
        #expect(pid == 42)
        return self.running
    }
}
