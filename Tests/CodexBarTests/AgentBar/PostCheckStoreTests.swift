import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing

struct PostCheckStoreTests {
    @Test
    func `post checks round trip across instances including delivered warnings`() async throws {
        let fixture = try PostCheckStoreFixture()
        defer { fixture.remove() }
        let checks = [Self.check(id: "check-1", warning: PolicyWarning("switch-reverted")), Self.check(id: "check-2")]
        await FilePostCheckStore(fileURL: fixture.url).save(checks)
        #expect(await FilePostCheckStore(fileURL: fixture.url).load() == checks)
        let attributes = try FileManager.default.attributesOfItem(atPath: fixture.url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let directory = try FileManager.default.attributesOfItem(atPath: fixture.root.path)
        #expect((directory[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        let document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.url)) as? [String: Any])
        #expect(document["schemaVersion"] as? Int == 1)
        #expect((document["checks"] as? [Any])?.count == 2)
    }

    @Test
    func `missing and malformed post check snapshots are empty`() async throws {
        let fixture = try PostCheckStoreFixture()
        defer { fixture.remove() }
        let store = FilePostCheckStore(fileURL: fixture.url)
        #expect(await store.load().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.url.path))
        try Data("{invalid".utf8).write(to: fixture.url)
        #expect(await store.load().isEmpty)
    }

    @Test
    func `unknown post check schema versions are ignored`() async throws {
        let fixture = try PostCheckStoreFixture()
        defer { fixture.remove() }
        await FilePostCheckStore(fileURL: fixture.url).save([Self.check(id: "check-1")])
        var document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.url)) as? [String: Any])
        document["schemaVersion"] = 2
        try JSONSerialization.data(withJSONObject: document).write(to: fixture.url)
        #expect(await FilePostCheckStore(fileURL: fixture.url).load().isEmpty)
    }

    @Test
    func `unknown post check fields do not discard known state`() async throws {
        let fixture = try PostCheckStoreFixture()
        defer { fixture.remove() }
        let check = Self.check(id: "check-1")
        let store = FilePostCheckStore(fileURL: fixture.url)
        await store.save([check])
        var document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.url)) as? [String: Any])
        var checks = try #require(document["checks"] as? [[String: Any]])
        checks[0]["futureField"] = true
        document["checks"] = checks
        document["futureField"] = "ignored"
        try JSONSerialization.data(withJSONObject: document).write(to: fixture.url)
        #expect(await store.load() == [check])
    }

    @Test
    func `concurrent post check mutations preserve updates from eight independent stores`() async throws {
        let fixture = try PostCheckStoreFixture()
        defer { fixture.remove() }
        let results = await withTaskGroup(of: Int.self, returning: [Int].self) { group in
            for index in 0..<8 {
                group.addTask {
                    // Eight writers serialize on one lock; a loaded CI host can exceed the production default.
                    await FilePostCheckStore(fileURL: fixture.url, lockTimeout: .seconds(30)).mutate { checks in
                        (checks + [Self.check(id: "check-\(index)")], checks.count + 1)
                    }
                }
            }
            var results: [Int] = []
            for await result in group {
                results.append(result)
            }
            return results
        }
        #expect(results.sorted() == Array(1...8))
        let restored = await FilePostCheckStore(fileURL: fixture.url).load()
        #expect(Set(restored.map(\.id)) == Set((0..<8).map { "check-\($0)" }))
    }

    @Test
    func `post check mutations return results and persist removals`() async throws {
        let fixture = try PostCheckStoreFixture()
        defer { fixture.remove() }
        let store = FilePostCheckStore(fileURL: fixture.url)
        await store.save([Self.check(id: "check-1"), Self.check(id: "check-2")])
        let count = await store.mutate { checks in (checks.filter { $0.id == "check-2" }, checks.count) }
        #expect(count == 2)
        #expect(await store.load().map(\.id) == ["check-2"])
        await store.save([])
        #expect(await store.load().isEmpty)
    }

    @Test
    func `unsafe post check state never follows links and calls mutation body once`() async throws {
        let fixture = try PostCheckStoreFixture()
        defer { fixture.remove() }
        let target = fixture.root.appendingPathComponent("target.json")
        await FilePostCheckStore(fileURL: target).save([Self.check(id: "check-1")])
        let original = try Data(contentsOf: target)
        try FileManager.default.createSymbolicLink(at: fixture.url, withDestinationURL: target)
        let calls = PostCheckTestState(0)
        let diagnostics = PostCheckTestState<[String]>([])
        let store = FilePostCheckStore(fileURL: fixture.url) { code in diagnostics.withLock { $0.append(code) } }
        #expect(await store.load().isEmpty)
        let result = await store.mutate { checks in
            calls.withLock { $0 += 1 }
            return (checks + [Self.check(id: "check-2")], checks.count)
        }
        #expect(result == 0)
        #expect(calls.withLock { $0 } == 1)
        #expect(diagnostics.withLock { $0 } == ["post-check-store-unavailable", "post-check-store-unavailable"])
        #expect(try Data(contentsOf: target) == original)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: fixture.url.path) == target.path)
    }

    @Test
    func `post check write failure preserves previous bytes and returns one mutation result`() async throws {
        let fixture = try PostCheckStoreFixture()
        defer { fixture.remove() }
        let diagnostics = PostCheckTestState<[String]>([])
        let store = FilePostCheckStore(fileURL: fixture.url) { code in diagnostics.withLock { $0.append(code) } }
        await store.save([Self.check(id: "check-1")])
        let original = try Data(contentsOf: fixture.url)
        let calls = PostCheckTestState(0)
        let failPublish: @Sendable () throws -> Void = { throw PostCheckStoreFixtureFailure.write }
        let result = await CredentialFileWriter.$beforeDescriptorPublishForTesting.withValue(failPublish) {
            await store.mutate { checks in
                calls.withLock { $0 += 1 }
                return (checks + [Self.check(id: "check-2")], checks.count)
            }
        }
        #expect(result == 1)
        #expect(calls.withLock { $0 } == 1)
        #expect(diagnostics.withLock { $0 } == ["post-check-store-unavailable"])
        #expect(try Data(contentsOf: fixture.url) == original)
    }

    @Test
    func `a directory swapped for a symlink cannot redirect post check publication`() async throws {
        let fixture = try PostCheckStoreFixture()
        let outside = fixture.root.appendingPathExtension("outside")
        let moved = fixture.root.appendingPathExtension("moved")
        defer {
            fixture.remove()
            try? FileManager.default.removeItem(at: moved)
            try? FileManager.default.removeItem(at: outside)
        }
        try FileManager.default.createDirectory(
            at: outside,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let outsideFile = outside.appendingPathComponent(fixture.url.lastPathComponent)
        let sentinel = Data("outside-must-stay-untouched".utf8)
        try sentinel.write(to: outsideFile)
        let store = FilePostCheckStore(fileURL: fixture.url)
        let original = Self.check(id: "check-1")
        await store.save([original])
        let replaceDirectory: @Sendable () throws -> Void = {
            try FileManager.default.moveItem(at: fixture.root, to: moved)
            try FileManager.default.createSymbolicLink(at: fixture.root, withDestinationURL: outside)
        }
        await CredentialFileWriter.$beforeDescriptorPublishForTesting.withValue(replaceDirectory) {
            await store.save([original, Self.check(id: "check-2")])
        }
        #expect(try Data(contentsOf: outsideFile) == sentinel)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == [fixture.url.lastPathComponent])
        let pinned = FilePostCheckStore(fileURL: moved.appendingPathComponent(fixture.url.lastPathComponent))
        #expect(await pinned.load().map(\.id) == ["check-1", "check-2"])
        #expect(try !(FileManager.default.contentsOfDirectory(atPath: moved.path))
            .contains { $0.hasPrefix(".agentbar-staged-") })
    }

    private static func check(id: String, warning: PolicyWarning? = nil) -> PendingPostCheck {
        PendingPostCheck(
            id: id,
            provider: .codex,
            expected: AccountKey(rawValue: "fixture-next")!,
            previous: AccountKey(rawValue: "fixture-prior")!,
            dueAt: Date(timeIntervalSince1970: 2000),
            expiresAt: Date(timeIntervalSince1970: 3000),
            lastWarning: warning)
    }
}

private struct PostCheckStoreFixture {
    let root: URL
    let url: URL

    init() throws {
        self.root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.url = self.root.appendingPathComponent("switch-postchecks.json")
        try FileManager.default.createDirectory(
            at: self.root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }
}

private enum PostCheckStoreFixtureFailure: Error { case write }

private final class PostCheckTestState<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        self.lock.lock()
        defer { self.lock.unlock() }
        return body(&self.value)
    }
}
