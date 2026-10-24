import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCLI
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct FileAPITokenStoreTests {
    @Test
    func `first create persists only a digest in private files without staging debris`() async throws {
        let fixture = TokenStoreFixture()
        defer { fixture.remove() }
        let created = try await fixture.store.create(name: "fleet", scopes: [.read], now: fixture.now)
        #expect(created.rawToken.hasPrefix("abt_"))
        #expect(created.rawToken.count == 47)
        #expect(created.record.digest == SwiftCryptoTokenHasher().digest(of: created.rawToken))
        #expect(created.record.scopes == [.read])
        #expect(created.record.createdAt == fixture.now)
        #expect(created.record.expiresAt == nil)
        #expect(try fixture.mode(fixture.paths.apiTokensDirectory) == 0o700)
        #expect(try fixture.mode(fixture.paths.apiTokens) == 0o600)
        #expect(try fixture.mode(fixture.paths.apiTokensLock) == 0o600)
        let data = try Data(contentsOf: fixture.paths.apiTokens)
        #expect(data.range(of: Data(created.rawToken.utf8)) == nil)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("sha256:"))
        #expect(try fixture.store.loadRecords() == [created.record])
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: fixture.paths.apiTokensDirectory.path)) == [
            "tokens.json", "tokens.json.lock",
        ])
    }

    @Test
    func `separate store instances preserve concurrent creates`() async throws {
        let fixture = TokenStoreFixture()
        defer { fixture.remove() }
        let second = FileAPITokenStore(paths: fixture.paths, hasher: SwiftCryptoTokenHasher())
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                _ = try await fixture.store.create(name: "fleet", scopes: [.read], now: fixture.now)
            }
            group.addTask {
                _ = try await second.create(name: "operator", scopes: [.read, .accountsSwitch], now: fixture.now)
            }
            try await group.waitForAll()
        }
        #expect(try Set(fixture.store.loadRecords().map(\.name)) == ["fleet", "operator"])
    }

    @Test
    func `duplicate names preserve the existing token and revoke reports absence`() async throws {
        let fixture = TokenStoreFixture()
        defer { fixture.remove() }
        let created = try await fixture.store.create(name: "fleet", scopes: [.read], now: fixture.now)
        await #expect(throws: FileAPITokenStoreError.tokenExists) {
            try await fixture.store.create(name: "fleet", scopes: [.accountsSwitch], now: fixture.now)
        }
        #expect(try fixture.store.loadRecords() == [created.record])
        #expect(try await fixture.store.revoke(name: "fleet"))
        #expect(try fixture.store.loadRecords().isEmpty)
        #expect(try await !fixture.store.revoke(name: "fleet"))
    }

    @Test
    func `sixty fifth token is refused without losing any existing token`() async throws {
        let fixture = TokenStoreFixture()
        defer { fixture.remove() }
        for index in 0..<64 {
            _ = try await fixture.store.create(name: "token-\(index)", scopes: [.read], now: fixture.now)
        }
        await #expect(throws: FileAPITokenStoreError.full) {
            try await fixture.store.create(name: "too-many", scopes: [.read], now: fixture.now)
        }
        #expect(try fixture.store.loadRecords().count == 64)
        #expect(try !fixture.store.loadRecords().contains { $0.name == "too-many" })
    }

    @Test
    func `a missing token file is an empty store`() throws {
        let fixture = TokenStoreFixture()
        defer { fixture.remove() }
        #expect(try fixture.store.loadRecords().isEmpty)
        #expect(try fixture.store.stamp() == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.apiTokens.path))
    }

    @Test(arguments: ["symlink", "hardlink", "public-mode", "fifo"])
    func `unsafe token files are refused without modifying their targets`(kind: String) async throws {
        let fixture = TokenStoreFixture()
        defer { fixture.remove() }
        try fixture.prepareDirectory()
        let target = fixture.paths.root.appendingPathComponent("sentinel")
        let data = Data("unchanged sentinel".utf8)
        try data.write(to: target)
        try #require(chmod(target.path, 0o600) == 0)
        switch kind {
        case "symlink":
            try FileManager.default.createSymbolicLink(at: fixture.paths.apiTokens, withDestinationURL: target)
        case "hardlink":
            try FileManager.default.linkItem(at: target, to: fixture.paths.apiTokens)
        case "public-mode":
            try data.write(to: fixture.paths.apiTokens)
            try #require(chmod(fixture.paths.apiTokens.path, 0o644) == 0)
        default:
            try #require(mkfifo(fixture.paths.apiTokens.path, 0o600) == 0)
        }
        #expect(throws: FileAPITokenStoreError.unavailable) { try fixture.store.loadRecords() }
        #expect(throws: FileAPITokenStoreError.unavailable) { try fixture.store.stamp() }
        await #expect(throws: FileAPITokenStoreError.unavailable) {
            try await fixture.store.create(name: "fleet", scopes: [.read], now: fixture.now)
        }
        await #expect(throws: FileAPITokenStoreError.unavailable) { try await fixture.store.revoke(name: "fleet") }
        #expect(try Data(contentsOf: target) == data)
        #expect(try fixture.mode(target) == 0o600)
        if kind == "public-mode" {
            #expect(try fixture.mode(fixture.paths.apiTokens) == 0o644)
            #expect(try Data(contentsOf: fixture.paths.apiTokens) == data)
        }
    }

    @Test(arguments: ["symlink", "public-mode"])
    func `unsafe token directories are refused without changing their contents or modes`(kind: String) async throws {
        let fixture = TokenStoreFixture()
        defer { fixture.remove() }
        try fixture.prepareDirectory()
        let target = fixture.paths.root.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.moveItem(at: fixture.paths.apiTokensDirectory, to: target)
        if kind == "symlink" {
            try FileManager.default.createSymbolicLink(at: fixture.paths.apiTokensDirectory, withDestinationURL: target)
        } else {
            try FileManager.default.moveItem(at: target, to: fixture.paths.apiTokensDirectory)
            try #require(chmod(fixture.paths.apiTokensDirectory.path, 0o755) == 0)
        }
        #expect(throws: FileAPITokenStoreError.unavailable) { try fixture.store.loadRecords() }
        #expect(throws: FileAPITokenStoreError.unavailable) { try fixture.store.stamp() }
        await #expect(throws: FileAPITokenStoreError.unavailable) {
            try await fixture.store.create(name: "fleet", scopes: [.read], now: fixture.now)
        }
        let inspected = kind == "symlink" ? target : fixture.paths.apiTokensDirectory
        #expect(try FileManager.default.contentsOfDirectory(atPath: inspected.path).isEmpty)
        #expect(try fixture.mode(inspected) == (kind == "symlink" ? 0o700 : 0o755))
    }

    @Test
    func `a symlinked ancestor is refused without creating a token directory`() async throws {
        let fixture = TokenStoreFixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.paths.root, withIntermediateDirectories: true)
        let target = fixture.paths.root.appendingPathComponent("target", isDirectory: true)
        let alias = fixture.paths.root.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        let store = FileAPITokenStore(paths: AgentBarStatePaths(root: alias), hasher: SwiftCryptoTokenHasher())
        #expect(throws: FileAPITokenStoreError.unavailable) { try store.loadRecords() }
        await #expect(throws: FileAPITokenStoreError.unavailable) {
            try await store.create(name: "fleet", scopes: [.read], now: fixture.now)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }

    @Test
    func `unsafe lock permissions are refused without repairing the lock`() async throws {
        let fixture = TokenStoreFixture()
        defer { fixture.remove() }
        try fixture.prepareDirectory()
        try Data().write(to: fixture.paths.apiTokensLock)
        try #require(chmod(fixture.paths.apiTokensLock.path, 0o644) == 0)
        await #expect(throws: FileAPITokenStoreError.unavailable) {
            try await fixture.store.create(name: "fleet", scopes: [.read], now: fixture.now)
        }
        #expect(try fixture.mode(fixture.paths.apiTokensLock) == 0o644)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.apiTokens.path))
    }

    @Test
    func `a held token lock reports busy without creating a record`() async throws {
        let fixture = TokenStoreFixture(lockTimeout: .milliseconds(40))
        defer { fixture.remove() }
        try fixture.prepareDirectory()
        let descriptor = open(fixture.paths.apiTokensLock.path, O_RDWR | O_CREAT | O_CLOEXEC, mode_t(0o600))
        try #require(descriptor >= 0)
        defer { _ = close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        defer { _ = flock(descriptor, LOCK_UN) }
        await #expect(throws: FileAPITokenStoreError.busy) {
            try await fixture.store.create(name: "fleet", scopes: [.read], now: fixture.now)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.apiTokens.path))
    }
}

private struct TokenStoreFixture: Sendable {
    let paths: AgentBarStatePaths
    let store: FileAPITokenStore
    let now = Date(timeIntervalSince1970: 1_700_000_000)

    init(lockTimeout: Duration = .milliseconds(500)) {
        self.paths = AgentBarStatePaths(root: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true))
        self.store = FileAPITokenStore(paths: self.paths, hasher: SwiftCryptoTokenHasher(), lockTimeout: lockTimeout)
    }

    func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: self.paths.apiTokensDirectory, withIntermediateDirectories: true)
        try #require(chmod(self.paths.apiTokensDirectory.path, 0o700) == 0)
    }

    func mode(_ url: URL) throws -> UInt16 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? NSNumber).uint16Value
    }

    func remove() {
        try? FileManager.default.removeItem(at: self.paths.root)
    }
}
