import AgentBarBridge
import AgentBarKit
import Foundation
import Testing

struct FileLeaseStoreTests {
    @Test
    func `missing lease file loads an empty ledger`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("leases.json")
        let store = FileLeaseStore(fileURL: file, clock: LeaseStoreClock())
        #expect(try await store.leases(now: Self.now).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test
    func `eight concurrent instances preserve every write and increment revision`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("leases.json")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 1...8 {
                group.addTask {
                    // Eight writers serialize on one lock; a loaded CI host can exceed the production default.
                    let store = FileLeaseStore(fileURL: file, clock: LeaseStoreClock(), lockTimeout: .seconds(30))
                    let lease = Self.lease(index)
                    try await store.mutate { ($0 + [lease], ()) }
                }
            }
            try await group.waitForAll()
        }
        let document = try Self.document(at: file)
        #expect(document.schemaVersion == 1)
        #expect(document.revision == 8)
        #expect(Set(document.leases) == Set((1...8).map { Self.lease($0) }))
        let store = FileLeaseStore(fileURL: file, clock: LeaseStoreClock())
        #expect(try await store.leases(now: Self.now).count == 8)
        #expect(try Self.mode(at: file) == 0o600)
        #expect(try Self.mode(at: file.appendingPathExtension("lock")) == 0o600)
        #expect(try Self.mode(at: root) == 0o700)
    }

    @Test
    func `mutations prune expired input and output while reads honor caller time`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("leases.json")
        let expired = Self.lease(1, expiresAt: Self.now)
        let live = Self.lease(2)
        try Self.writeDocument(revision: 7, leases: [expired, live], to: file)
        let store = FileLeaseStore(fileURL: file, clock: LeaseStoreClock())
        #expect(try await store.leases(now: Self.now) == [live])
        #expect(try await store.leases(now: Self.now.addingTimeInterval(600)).isEmpty)
        let observed = try await store.mutate { leases in (leases + [expired], leases) }
        #expect(observed == [live])
        #expect(try Self.document(at: file).leases == [live])
        #expect(try Self.document(at: file).revision == 8)
    }

    @Test
    func `lease cap refusal preserves the entire file and revision`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("leases.json")
        let store = FileLeaseStore(fileURL: file, clock: LeaseStoreClock())
        for index in 1...2 {
            _ = try await Self.claim(index, in: store)
        }
        let before = try Data(contentsOf: file)
        do {
            _ = try await Self.claim(3, in: store)
            Issue.record("Expected the third claim to be refused")
        } catch {
            #expect(error.code == .leaseCap)
        }
        #expect(try Data(contentsOf: file) == before)
        #expect(try Self.document(at: file).revision == 2)
    }

    @Test
    func `expired claims do not consume the cap and new claims use the policy lifetime`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("leases.json")
        try Self.writeDocument(
            revision: 2,
            leases: [Self.lease(1, expiresAt: Self.now), Self.lease(2, expiresAt: Self.now)],
            to: file)
        let store = FileLeaseStore(fileURL: file, clock: LeaseStoreClock())
        let granted = try await Self.claim(3, in: store)
        #expect(granted.expiresAt == Self.now.addingTimeInterval(120))
        #expect(try await store.leases(now: Self.now) == [granted])
        #expect(try Self.document(at: file).revision == 3)
    }

    @Test
    func `corrupt JSON is quarantined byte for byte and recovery is reported once`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("leases.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let corrupt = Data("{broken synthetic ledger".utf8)
        try corrupt.write(to: file)
        let recorder = LeaseRecoveryRecorder()
        let store = FileLeaseStore(fileURL: file, clock: LeaseStoreClock()) { await recorder.record($0) }
        #expect(try await store.leases(now: Self.now).isEmpty)
        #expect(try await store.leases(now: Self.now).isEmpty)
        #expect(await recorder.dates == [Self.now])
        let quarantines = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("leases.json.corrupt-") }
        let quarantine = try #require(quarantines.first)
        #expect(quarantines.count == 1)
        #expect(try Data(contentsOf: quarantine) == corrupt)
        #expect(try Self.mode(at: quarantine) == 0o600)
        let granted = try await Self.claim(1, in: store)
        #expect(try Self.document(at: file).leases == [granted])
        #expect(try Self.document(at: file).revision == 1)
    }

    @Test(arguments: [false, true])
    func `recovery callbacks can reacquire the released lock even after mutation refusal`(_ refuse: Bool) async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("leases.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("{broken ledger".utf8).write(to: file)
        let recorder = LeaseRecoveryRecorder()
        let store = FileLeaseStore(fileURL: file, clock: LeaseStoreClock()) { now in
            // A distinct task must take a real lock; inherited task-local re-entry cannot mask a held descriptor.
            let success = await Task.detached {
                let callbackStore = FileLeaseStore(fileURL: file, clock: LeaseStoreClock(), lockTimeout: .seconds(30))
                do {
                    try await callbackStore.mutate { ($0 + [Self.lease(2)], ()) }
                    return true
                } catch { return false }
            }.value
            #expect(success)
            await recorder.record(now)
        }
        do {
            try await store.mutate { leases throws(SwitchRefusal) in
                if refuse { throw SwitchRefusal(code: .leaseCap, detail: "Synthetic refusal") }
                return (leases + [Self.lease(1)], ())
            }
            #expect(!refuse)
        } catch {
            #expect(refuse)
            #expect(error.code == .leaseCap)
        }
        #expect(await recorder.dates == [Self.now])
        let document = try Self.document(at: file)
        #expect(document.revision == (refuse ? 1 : 2))
        #expect(Set(document.leases) == Set(refuse ? [Self.lease(2)] : [Self.lease(1), Self.lease(2)]))
    }

    @Test
    func `unknown schema is refused without quarantine or overwrite`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("leases.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let original = Data(#"{"schemaVersion":2,"revision":9,"leases":[]}"#.utf8)
        try original.write(to: file)
        let store = FileLeaseStore(fileURL: file, clock: LeaseStoreClock())
        do {
            try await store.mutate { ($0, ()) }
            Issue.record("Expected the unknown schema to be refused")
        } catch {
            #expect(error.code == .adapterFailed)
        }
        #expect(try Data(contentsOf: file) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path)
            .allSatisfy { !$0.contains(".corrupt-") })
    }

    @Test
    func `symlinked lease files are refused without reading or changing their target`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("leases.json")
        let target = root.appendingPathComponent("target.json")
        try Self.writeDocument(revision: 4, leases: [Self.lease(1)], to: target)
        let original = try Data(contentsOf: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        let store = FileLeaseStore(fileURL: file, clock: LeaseStoreClock())
        do {
            try await store.mutate { ($0, ()) }
            Issue.record("Expected the symlinked ledger to be refused")
        } catch {
            #expect(error.code == .adapterFailed)
        }
        #expect(try Data(contentsOf: target) == original)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == target.path)
    }

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func root() -> URL {
        FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private static func lease(_ index: Int, expiresAt: Date = Self.now.addingTimeInterval(600)) -> Lease {
        Lease(
            leaseId: LeaseID(rawValue: "lse_00000\(index)")!,
            accountKey: AccountKey(rawValue: "codex-2")!,
            machine: MachineID(rawValue: "fixture")!,
            agentId: AgentID(rawValue: "agent-\(index)")!,
            scope: .agent,
            claimedAt: self.now,
            expiresAt: expiresAt)
    }

    private static func claim(_ index: Int, in store: FileLeaseStore) async throws(SwitchRefusal) -> Lease {
        let fixture = Self.lease(index)
        return try await store.mutate { leases throws(SwitchRefusal) in
            var policy = AccountPolicy.default
            policy.leases.ttlSeconds = 120
            policy.leases.maxClaimsPerAccount = 2
            let result = try LeaseLedger.claim(
                LeaseClaim(
                    accountKey: fixture.accountKey,
                    machine: fixture.machine,
                    agentId: fixture.agentId,
                    scope: fixture.scope),
                in: leases,
                policy: policy,
                provider: .codex,
                now: Self.now,
                newID: fixture.leaseId).get()
            return (result.leases, result.granted)
        }
    }

    private static func document(at file: URL) throws -> LeaseFileDocument {
        try AgentBarJSON.decoder().decode(LeaseFileDocument.self, from: Data(contentsOf: file))
    }

    private static func writeDocument(revision: Int, leases: [Lease], to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AgentBarJSON.encoder().encode(LeaseFileDocument(schemaVersion: 1, revision: revision, leases: leases))
            .write(to: file)
    }

    private static func mode(at file: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        return try #require((attributes[.posixPermissions] as? NSNumber)?.intValue)
    }
}

private struct LeaseFileDocument: Codable {
    let schemaVersion: Int
    let revision: Int
    let leases: [Lease]
}

private struct LeaseStoreClock: AgentBarClock {
    func now() -> Date { Date(timeIntervalSince1970: 1_800_000_000) }
}

private actor LeaseRecoveryRecorder {
    private(set) var dates: [Date] = []

    func record(_ date: Date) { self.dates.append(date) }
}
