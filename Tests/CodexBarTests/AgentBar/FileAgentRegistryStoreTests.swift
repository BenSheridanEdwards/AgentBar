import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

struct FileAgentRegistryStoreTests {
    @Test
    func `missing registry loads empty and first write creates private state at revision one`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        let store = Self.store(file)
        #expect(try await store.list(includeStale: false).isEmpty)
        #expect(try await store.agent(Self.id(1)) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let record = try await store.register(Self.registration(1))
        let document = try Self.document(at: file)
        #expect(document.schemaVersion == 1)
        #expect(document.kind == "agentbar.agent-registry")
        #expect(document.revision == 1)
        #expect(document.agents == [record])
        #expect(try Self.mode(at: file) == 0o600)
        #expect(try Self.mode(at: file.appendingPathExtension("lock")) == 0o600)
        #expect(try Self.mode(at: file.deletingLastPathComponent()) == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path).sorted()
            == ["registry.json", "registry.json.lock"])
    }

    @Test
    func `maximum inline avatars with slash heavy base64 survive a separate reader`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        var image = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        image.append(Data(repeating: 0xFF, count: 32768 - image.count))
        let registration = try AgentRegistrationValidator.validate(RegisterAgentRequest(
            name: "Synthetic avatar agent",
            origin: "Fixture",
            role: .executor,
            executor: nil,
            id: Self.id(1).rawValue,
            avatar: "data:image/png;base64," + image.base64EncodedString()))
        let record = try await Self.store(file).register(registration)
        #expect(AgentRegistryLedger.encodedSize(record) <= AgentRegistryLimits.maxRecordBytes)
        let recorder = RegistryRecoveryRecorder()
        #expect(try await Self.store(file, recorder: recorder).list(includeStale: true) == [record])
        #expect(await recorder.recoveries.isEmpty)
        #expect(try Self.quarantines(for: file).isEmpty)
    }

    @Test
    func `two writers preserve sixteen registrations and a third instance reads every record`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        let stores = [Self.store(file), Self.store(file)]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (writer, store) in stores.enumerated() {
                group.addTask {
                    for index in (writer * 8 + 1)...(writer * 8 + 8) {
                        _ = try await store.register(Self.registration(index))
                    }
                }
            }
            try await group.waitForAll()
        }
        let document = try Self.document(at: file)
        #expect(document.revision == 16)
        #expect(document.agents.count == 16)
        #expect(Set(document.agents.map(\.id)) == Set((1...16).map(Self.id)))
        #expect(try await Self.store(file).list(includeStale: false).map(\.id)
            == document.agents.map(\.id).sorted { $0.rawValue < $1.rawValue })
    }

    @Test
    func `registry contention reports busy without changing saved bytes`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        _ = try await Self.store(file).register(Self.registration(1))
        let before = try Data(contentsOf: file)
        let (entered, signal) = AsyncStream.makeStream(of: Bool.self)
        let owner = Task {
            defer { signal.finish() }
            try await FileSwitchLock(fileURL: file.appendingPathExtension("lock"))
                .withLock(timeout: .seconds(1)) {
                    signal.yield(true)
                    try? await Task.sleep(for: .milliseconds(300))
                }
        }
        for await _ in entered {
            break
        }
        let contender = FileAgentRegistryStore(
            fileURL: file,
            machine: Self.machine,
            policy: AgentsPolicy(),
            clock: RegistryStoreClock(),
            liveness: NoPIDLiveness(),
            lockTimeout: .milliseconds(50))
        do {
            _ = try await contender.register(Self.registration(2))
            Issue.record("Expected the held registry lock to reject registration")
        } catch { #expect(error == .busy) }
        try await owner.value
        #expect(try Data(contentsOf: file) == before)
    }

    @Test(arguments: [30, 600])
    func `expiry is inclusive and heartbeat revives until the original prune deadline`(_ ttl: Int) async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        let original = try await Self.store(file, ttl: ttl).register(Self.registration(1))
        #expect(try await Self.store(file, after: ttl - 1, ttl: ttl).list(includeStale: false) == [original])
        let expiredStore = Self.store(file, after: ttl, ttl: ttl)
        #expect(try await expiredStore.list(includeStale: false).isEmpty)
        #expect(try await expiredStore.list(includeStale: true) == [original])
        #expect(try await expiredStore.agent(Self.id(1)) == original)
        let revived = try await Self.store(file, after: 2 * ttl - 1, ttl: ttl)
            .heartbeat(AgentHeartbeat(agentID: Self.id(1)))
        #expect(revived.registeredAt == original.registeredAt)
        #expect(revived.lastHeartbeat == Self.now.addingTimeInterval(TimeInterval(2 * ttl - 1)))
        #expect(revived.expiresAt == Self.now.addingTimeInterval(TimeInterval(3 * ttl - 1)))
        #expect(try await Self.store(file, after: 2 * ttl, ttl: ttl).list(includeStale: false) == [revived])
    }

    @Test(arguments: [30, 600])
    func `prune reports IDs at twice their stored TTL and writes also prune inclusively`(_ ttl: Int) async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        _ = try await Self.store(file, ttl: ttl).register(Self.registration(1))
        #expect(try await Self.store(file, after: 2 * ttl - 1).prune().isEmpty)
        #expect(try await Self.store(file, after: 2 * ttl).prune() == [Self.id(1)])
        #expect(try Self.document(at: file).agents.isEmpty)
        _ = try await Self.store(file, ttl: ttl).register(Self.registration(2))
        let fresh = try await Self.store(file, after: 2 * ttl).register(Self.registration(3))
        #expect(try Self.document(at: file).agents == [fresh])
        do {
            _ = try await Self.store(file, after: 2 * ttl).heartbeat(AgentHeartbeat(agentID: Self.id(2)))
            Issue.record("A pruned agent must register again")
        } catch { #expect(error == .unknownAgent(Self.id(2))) }
    }

    @Test
    func `capacity refusal preserves bytes and expiration makes room`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        _ = try await Self.store(file, ttl: 60, maxAgents: 3).register(Self.registration(1))
        for index in 2...3 {
            _ = try await Self.store(file, after: 1, ttl: 60, maxAgents: 3).register(Self.registration(index))
        }
        let before = try Data(contentsOf: file)
        do {
            _ = try await Self.store(file, after: 1, ttl: 60, maxAgents: 3).register(Self.registration(4))
            Issue.record("Expected the fourth agent to exceed capacity")
        } catch { #expect(error == .registryFull(max: 3)) }
        #expect(try Data(contentsOf: file) == before)
        _ = try await Self.store(file, after: 120, ttl: 60, maxAgents: 3).register(Self.registration(4))
        #expect(try Self.document(at: file).agents.map(\.id) == [Self.id(2), Self.id(3), Self.id(4)])
        #expect(try Self.document(at: file).revision == 4)
    }

    @Test
    func `foreign records survive local writes and duplicate IDs across machines remain distinct`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        let foreignMachine = try #require(MachineID(rawValue: "other-machine"))
        let foreign = AgentRecord(
            id: Self.id(1),
            registration: Self.registration(1),
            machine: foreignMachine,
            now: Self.now,
            ttlSeconds: 30)
        try Self.writeDocument(agents: [foreign], to: file)
        let store = Self.store(file, maxAgents: 1)
        #expect(try await store.list(includeStale: true).isEmpty)
        let local = try await store.register(Self.registration(1))
        #expect(try await store.list(includeStale: false) == [local])
        #expect(try Self.document(at: file).agents == [foreign, local])
        #expect(try await store.unregister(Self.id(1)))
        #expect(try Self.document(at: file).agents == [foreign])
        #expect(try await Self.store(file, after: 60).prune() == [Self.id(1)])
        #expect(try Self.document(at: file).agents.isEmpty)
    }

    @Test
    func `injected process liveness marks reads stale without changing stored expiry`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        var record = Self.record(1)
        record.pid = 2
        try Self.writeDocument(agents: [record], to: file)
        let original = try Data(contentsOf: file)
        for running: Bool? in [false, true, nil] {
            let store = FileAgentRegistryStore(
                fileURL: file,
                machine: Self.machine,
                policy: AgentsPolicy(),
                clock: RegistryStoreClock(),
                liveness: RegistryStoreLiveness(running: running))
            let visible = try #require(await store.list(includeStale: true).first)
            #expect(visible.processExited == (running == false))
            #expect(visible.expiresAt == record.expiresAt)
            #expect(try await store.list(includeStale: false).count == (running == false ? 0 : 1))
        }
        #expect(try Data(contentsOf: file) == original)
        #expect(try Self.object(Self.document(at: file).agents[0])["processExited"] == nil)
    }

    @Test(arguments: [false, true])
    func `invalid JSON and wrong kind are quarantined byte for byte once`(_ wrongKind: Bool) async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        let corrupt = Data((wrongKind
                ? #"{"schemaVersion":1,"kind":"other","revision":7,"agents":[]}"#
                : "{broken synthetic registry").utf8)
        try Self.write(corrupt, to: file)
        let recorder = RegistryRecoveryRecorder()
        let store = Self.store(file, recorder: recorder)
        #expect(try await store.list(includeStale: false).isEmpty)
        #expect(try await store.list(includeStale: false).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let recoveries = await recorder.recoveries
        #expect(recoveries.count == 1)
        #expect(recoveries.first?.at == Self.now)
        #expect(recoveries.first?.wholeFile == true)
        let quarantines = try Self.quarantines(for: file)
        #expect(quarantines.count == 1)
        let quarantine = try #require(quarantines.first)
        #expect(try Data(contentsOf: quarantine) == corrupt)
        #expect(try Self.mode(at: quarantine) == 0o600)
        let fresh = try await store.register(Self.registration(1))
        #expect(try Self.document(at: file).agents == [fresh])
        #expect(try Self.document(at: file).revision == 1)
    }

    @Test
    func `salvage preserves valid neighbors and the original bytes`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        var invalid = try Self.object(Self.record(2))
        invalid["id"] = "Invalid ID"
        let original = try Self.rawDocument(
            agents: [Self.object(Self.record(1)), invalid, Self.object(Self.record(3))], revision: 7)
        try Self.write(original, to: file)
        let recorder = RegistryRecoveryRecorder()
        let store = Self.store(file, recorder: recorder)
        #expect(try await store.list(includeStale: false) == [Self.record(1), Self.record(3)])
        #expect(try Self.document(at: file).agents == [Self.record(1), Self.record(3)])
        #expect(try Self.document(at: file).revision == 8)
        let quarantine = try #require(Self.quarantines(for: file).first)
        #expect(try Data(contentsOf: quarantine) == original)
        #expect(try Self.mode(at: quarantine) == 0o600)
        #expect(try await store.list(includeStale: false).count == 2)
        let recoveries = await recorder.recoveries
        #expect(recoveries.count == 1)
        #expect(recoveries.first?.droppedRecords == 1)
        #expect(recoveries.first?.wholeFile == false)
    }

    @Test(arguments: [false, true])
    func `salvage prunes expired valid records and prune still reports their IDs`(_ prune: Bool) async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        var invalid = try Self.object(Self.record(2))
        invalid["id"] = "Invalid ID"
        let original = try Self.rawDocument(agents: [Self.object(Self.record(1)), invalid], revision: 7)
        try Self.write(original, to: file)
        let recorder = RegistryRecoveryRecorder()
        let store = Self.store(file, after: 1200, recorder: recorder)
        if prune {
            #expect(try await store.prune() == [Self.id(1)])
        } else {
            #expect(try await store.list(includeStale: true).isEmpty)
        }
        #expect(try Self.document(at: file).agents.isEmpty)
        let quarantine = try #require(Self.quarantines(for: file).first)
        #expect(try Data(contentsOf: quarantine) == original)
        let recoveries = await recorder.recoveries
        #expect(recoveries.count == 1)
        #expect(recoveries.first?.droppedRecords == 1)
        #expect(recoveries.first?.wholeFile == false)
    }

    @Test
    func `salvage keeps the first duplicate and drops oversized encoded entries`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        var duplicate = Self.record(1)
        duplicate.name = "Later duplicate"
        var oversized = try Self.object(Self.record(2))
        oversized["padding"] = String(repeating: "x", count: AgentRegistryLimits.maxRecordBytes + 1)
        try Self.write(
            Self.rawDocument(agents: [Self.object(Self.record(1)), Self.object(duplicate), oversized]), to: file)
        let recorder = RegistryRecoveryRecorder()
        #expect(try await Self.store(file, recorder: recorder).list(includeStale: true) == [Self.record(1)])
        #expect(await recorder.recoveries.first?.droppedRecords == 2)
        #expect(try Self.quarantines(for: file).count == 1)
    }

    @Test(arguments: ["name", "origin", "task", "avatar", "model", "accountId", "pid"])
    func `load revalidates persisted record limits`(_ field: String) async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        var invalid = try Self.object(Self.record(2))
        switch field {
        case "name": invalid["name"] = String(repeating: "n", count: 65)
        case "origin": invalid["origin"] = String(repeating: "o", count: 33)
        case "task": invalid["currentTask"] = String(repeating: "t", count: 141)
        case "avatar": invalid["avatar"] = "/synthetic/avatar.png"
        case "model": invalid["executor"] = ["provider": "codex", "model": String(repeating: "m", count: 65)]
        case "accountId": invalid["current"] = ["provider": "codex", "accountId": "has space"]
        default: invalid["pid"] = 1
        }
        try Self.write(Self.rawDocument(agents: [Self.object(Self.record(1)), invalid]), to: file)
        let recorder = RegistryRecoveryRecorder()
        #expect(try await Self.store(file, recorder: recorder).list(includeStale: true) == [Self.record(1)])
        #expect(await recorder.recoveries.first?.droppedRecords == 1)
    }

    @Test
    func `oversized registry is wholly quarantined with its original bytes preserved`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        let original = Data(repeating: 0x78, count: AgentRegistryLimits.maxDocumentBytes + 1)
        try Self.write(original, to: file)
        let recorder = RegistryRecoveryRecorder()
        #expect(try await Self.store(file, recorder: recorder).list(includeStale: true).isEmpty)
        let quarantine = try #require(Self.quarantines(for: file).first)
        #expect(try Data(contentsOf: quarantine) == original)
        #expect(await recorder.recoveries.first?.wholeFile == true)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test(arguments: [0, 2])
    func `unknown schemas are refused without quarantine or overwrite`(_ schema: Int) async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        let original = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": schema, "kind": "agentbar.agent-registry", "revision": 9, "agents": [],
        ])
        try Self.write(original, to: file)
        let recorder = RegistryRecoveryRecorder()
        let store = Self.store(file, recorder: recorder)
        await Self.expectUnavailable(store)
        do {
            _ = try await store.register(Self.registration(1))
            Issue.record("Unknown schemas must refuse writes")
        } catch { #expect(error == .unavailable) }
        #expect(try Data(contentsOf: file) == original)
        #expect(try Self.quarantines(for: file).isEmpty)
        #expect(await recorder.recoveries.isEmpty)
    }

    @Test(arguments: [Int.max - 1, Int.max])
    func `revision overflow refuses mutation without changing the document`(_ revision: Int) async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        try Self.writeDocument(agents: [Self.record(1)], revision: revision, to: file)
        let before = try Data(contentsOf: file)
        do {
            _ = try await Self.store(file).register(Self.registration(2))
            Issue.record("Revision overflow must refuse the mutation")
        } catch { #expect(error == .unavailable) }
        #expect(try Data(contentsOf: file) == before)
    }

    @Test(arguments: ["symlink", "hardlink", "fifo", "directory", "lock"])
    func `unsafe entries are refused without changing their targets`(_ kind: String) async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        let target = root.appendingPathComponent("target.json")
        let sentinel = Data("synthetic sentinel".utf8)
        try Self.write(sentinel, to: target)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        switch kind {
        case "symlink": try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        case "hardlink": try FileManager.default.linkItem(at: target, to: file)
        case "directory": try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        case "lock":
            try FileManager.default.createSymbolicLink(
                at: file.appendingPathExtension("lock"), withDestinationURL: target)
        default: #expect(mkfifo(file.path, mode_t(0o600)) == 0)
        }
        await Self.expectUnavailable(Self.store(file))
        do {
            _ = try await Self.store(file).register(Self.registration(1))
            Issue.record("Unsafe registry entries must refuse writes")
        } catch { #expect(error == .unavailable) }
        #expect(try Data(contentsOf: target) == sentinel)
        #expect(try Self.quarantines(for: file).isEmpty)
    }

    @Test
    func `symlinked agents directory is refused without creating files in its target`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        let target = root.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: file.deletingLastPathComponent(), withDestinationURL: target)
        await Self.expectUnavailable(Self.store(file))
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }

    @Test(arguments: [false, true])
    func `recovery callbacks run after lock release even when the requested mutation fails`(
        _ refuse: Bool) async throws
    {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = Self.file(in: root)
        try Self.write(Data("{broken registry".utf8), to: file)
        let recorder = RegistryRecoveryRecorder()
        let store = FileAgentRegistryStore(
            fileURL: file,
            machine: Self.machine,
            policy: AgentsPolicy(),
            clock: RegistryStoreClock(),
            liveness: NoPIDLiveness(),
            onRecovery: { recovery in
                let entered = await Task.detached {
                    do {
                        _ = try await Self.store(file).register(Self.registration(2))
                        return true
                    } catch { return false }
                }.value
                #expect(entered)
                await recorder.record(recovery)
            })
        do {
            if refuse {
                _ = try await store.heartbeat(AgentHeartbeat(agentID: Self.id(1)))
                Issue.record("An unknown agent heartbeat must fail")
            } else {
                _ = try await store.register(Self.registration(1))
            }
        } catch { #expect(refuse && error == .unknownAgent(Self.id(1))) }
        #expect(await recorder.recoveries.count == 1)
        #expect(try Set(Self.document(at: file).agents.map(\.id))
            == Set(refuse ? [Self.id(2)] : [Self.id(1), Self.id(2)]))
    }

    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let machine = MachineID(rawValue: "fixture")!

    private static func root() -> URL {
        FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("agentbar-registry-\(UUID().uuidString)", isDirectory: true)
    }

    private static func file(in root: URL) -> URL {
        root.appendingPathComponent("agents", isDirectory: true).appendingPathComponent("registry.json")
    }

    private static func id(_ index: Int) -> AgentID { AgentID(rawValue: "agent-\(index)")! }

    private static func registration(_ index: Int) -> AgentRegistration {
        AgentRegistration(
            name: "Synthetic agent \(index)",
            origin: "Fixture",
            role: .executor,
            id: self.id(index),
            avatar: "🤖",
            executor: ModelSlot(model: "test-model", provider: .codex, accountKey: AccountKey(rawValue: "codex-1")!))
    }

    private static func record(_ index: Int) -> AgentRecord {
        AgentRecord(
            id: self.id(index),
            registration: self.registration(index),
            machine: self.machine,
            now: self.now,
            ttlSeconds: 600)
    }

    private static func store(
        _ file: URL,
        after seconds: Int = 0,
        ttl: Int = 600,
        maxAgents: Int = 64,
        recorder: RegistryRecoveryRecorder? = nil) -> FileAgentRegistryStore
    {
        FileAgentRegistryStore(
            fileURL: file,
            machine: self.machine,
            policy: AgentsPolicy(ttlSeconds: ttl, maxAgents: maxAgents),
            clock: RegistryStoreClock(date: self.now.addingTimeInterval(TimeInterval(seconds))),
            liveness: NoPIDLiveness(),
            onRecovery: { recovery in await recorder?.record(recovery) })
    }

    private static func document(at file: URL) throws -> RegistryFileDocument {
        try AgentBarJSON.decoder().decode(RegistryFileDocument.self, from: Data(contentsOf: file))
    }

    private static func writeDocument(agents: [AgentRecord], revision: Int = 1, to file: URL) throws {
        let document = RegistryFileDocument(
            schemaVersion: 1, kind: "agentbar.agent-registry", revision: revision, agents: agents)
        try self.write(AgentBarJSON.encoder().encode(document), to: file)
    }

    private static func object(_ record: AgentRecord) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(record)) as? [String: Any])
    }

    private static func rawDocument(agents: [[String: Any]], revision: Int = 1) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "kind": "agentbar.agent-registry", "revision": revision, "agents": agents,
        ], options: [.sortedKeys])
    }

    private static func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    private static func quarantines(for file: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: file.deletingLastPathComponent(),
            includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("registry.json.corrupt-") }
    }

    private static func mode(at file: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        return try #require((attributes[.posixPermissions] as? NSNumber)?.intValue)
    }

    private static func expectUnavailable(_ store: FileAgentRegistryStore) async {
        do {
            _ = try await store.list(includeStale: true)
            Issue.record("Expected unavailable registry")
        } catch { #expect(error == .unavailable) }
    }
}

private struct RegistryFileDocument: Codable {
    let schemaVersion: Int
    let kind: String
    let revision: Int
    let agents: [AgentRecord]
}

private struct RegistryStoreClock: AgentBarClock {
    var date: Date = FileAgentRegistryStoreTests.now
    func now() -> Date { self.date }
}

private struct RegistryStoreLiveness: PIDLiveness {
    let running: Bool?
    func isRunning(_: Int32) -> Bool? { self.running }
}

private actor RegistryRecoveryRecorder {
    private(set) var recoveries: [RegistryRecovery] = []
    func record(_ recovery: RegistryRecovery) { self.recoveries.append(recovery) }
}
