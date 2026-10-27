import AgentBarBridge
import AgentBarKit
import Foundation
import Testing

struct FloorLatchStoreTests {
    @Test
    func `latches round trip across instances in private versioned snapshots`() async throws {
        let fixture = try LatchStoreFixture()
        defer { fixture.remove() }
        let latch = Self.latch()
        await FileFloorLatchStore(fileURL: fixture.url).save([latch.accountKey: latch])
        let restored = await FileFloorLatchStore(fileURL: fixture.url).load()
        #expect(restored == [latch.accountKey: latch])
        let attributes = try FileManager.default.attributesOfItem(atPath: fixture.url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let directory = try FileManager.default.attributesOfItem(atPath: fixture.root.path)
        #expect((directory[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        let document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.url)) as? [String: Any])
        #expect(document["schemaVersion"] as? Int == 1)
        #expect((document["latches"] as? [Any])?.count == 1)
    }

    @Test
    func `missing and malformed latch snapshots are empty`() async throws {
        let fixture = try LatchStoreFixture()
        defer { fixture.remove() }
        let store = FileFloorLatchStore(fileURL: fixture.url)
        #expect(await store.load().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.url.path))
        try Data("{invalid".utf8).write(to: fixture.url)
        #expect(await store.load().isEmpty)
    }

    @Test
    func `unknown latch schema versions are ignored`() async throws {
        let fixture = try LatchStoreFixture()
        defer { fixture.remove() }
        await FileFloorLatchStore(fileURL: fixture.url).save([Self.latch().accountKey: Self.latch()])
        var document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.url)) as? [String: Any])
        document["schemaVersion"] = 2
        try JSONSerialization.data(withJSONObject: document).write(to: fixture.url)
        #expect(await FileFloorLatchStore(fileURL: fixture.url).load().isEmpty)
    }

    @Test
    func `unknown latch fields are dropped while valid entries survive`() async throws {
        let fixture = try LatchStoreFixture()
        defer { fixture.remove() }
        let latch = Self.latch()
        let store = FileFloorLatchStore(fileURL: fixture.url)
        await store.save([latch.accountKey: latch])
        var document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.url)) as? [String: Any])
        var entries = try #require(document["latches"] as? [[String: Any]])
        entries[0]["futureField"] = "ignored"
        document["latches"] = entries
        document["futureField"] = ["ignored": true]
        try JSONSerialization.data(withJSONObject: document).write(to: fixture.url)
        let restored = await store.load()
        #expect(restored == [latch.accountKey: latch])
        await store.save(restored)
        let saved = try #require(String(data: Data(contentsOf: fixture.url), encoding: .utf8))
        #expect(!saved.contains("futureField"))
    }

    @Test
    func `independent latch saves preserve other accounts entries`() async throws {
        let fixture = try LatchStoreFixture()
        defer { fixture.remove() }
        let latch = Self.latch()
        let other = try FloorLatch(
            accountKey: #require(AccountKey(rawValue: "other-account")),
            window: .session,
            releaseAt: Date(timeIntervalSince1970: 3000),
            latchedAt: Date(timeIntervalSince1970: 1000))
        await FileFloorLatchStore(fileURL: fixture.url).save([latch.accountKey: latch])
        await FileFloorLatchStore(fileURL: fixture.url).save([other.accountKey: other])
        await FileFloorLatchStore(fileURL: fixture.url).save([:])
        #expect(await FileFloorLatchStore(fileURL: fixture.url).load() == [
            latch.accountKey: latch, other.accountKey: other,
        ])
    }

    @Test
    func `symlinked latch snapshots are neither read nor overwritten`() async throws {
        let fixture = try LatchStoreFixture()
        defer { fixture.remove() }
        let target = fixture.root.appendingPathComponent("target.json")
        let latch = Self.latch()
        await FileFloorLatchStore(fileURL: target).save([latch.accountKey: latch])
        let original = try Data(contentsOf: target)
        try FileManager.default.createSymbolicLink(at: fixture.url, withDestinationURL: target)
        let store = FileFloorLatchStore(fileURL: fixture.url)
        #expect(await store.load().isEmpty)
        await store.save([:])
        #expect(try Data(contentsOf: target) == original)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: fixture.url.path) == target.path)
    }

    private static func latch() -> FloorLatch {
        FloorLatch(
            accountKey: AccountKey(rawValue: "fixture-account")!,
            window: .weekly,
            releaseAt: Date(timeIntervalSince1970: 2000),
            latchedAt: Date(timeIntervalSince1970: 1000))
    }
}

private struct LatchStoreFixture {
    let root: URL
    let url: URL

    init() throws {
        self.root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.url = self.root.appendingPathComponent("floor-latches.json")
        try FileManager.default.createDirectory(
            at: self.root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }
}
