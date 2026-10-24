import Foundation
import Testing
@testable import CodexBarCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

struct ManagedGrokAccountStoreTests {
    @Test
    func `missing injected store is empty without creating a directory`() throws {
        let root = self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileManagedGrokAccountStore(fileURL: root.appendingPathComponent("managed-grok-accounts.json"))
        #expect(try store.loadAccounts() == ManagedGrokAccountSet(version: 1, accounts: []))
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test
    func `registry round trips in private files and directory`() throws {
        let root = self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("managed-grok-accounts.json")
        let store = FileManagedGrokAccountStore(fileURL: url)
        let accounts = ManagedGrokAccountSet(version: 1, accounts: [self.account(root: root)])
        try store.storeAccounts(accounts)
        #expect(try store.loadAccounts() == accounts)
        #expect(try self.permissions(url) == 0o600)
        #expect(try self.permissions(root) == 0o700)
        #expect(try self.permissions(#require(store.lockURL)) == 0o600)
    }

    @Test
    func `future registry versions are refused for reads and writes`() throws {
        let root = self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("managed-grok-accounts.json")
        let data = Data(#"{"version":2,"accounts":[]}"#.utf8)
        try data.write(to: url)
        let store = FileManagedGrokAccountStore(fileURL: url)
        #expect(throws: FileManagedGrokAccountStoreError.unsupportedVersion(2)) { try store.loadAccounts() }
        #expect(throws: FileManagedGrokAccountStoreError.unsupportedVersion(2)) {
            try store.storeAccounts(ManagedGrokAccountSet(version: 2, accounts: []))
        }
        #expect(try Data(contentsOf: url) == data)
    }

    @Test
    func `registry rejects symbolic links without reading or replacing their target`() throws {
        let root = self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("target.json")
        let contents = Data(#"{"version":1,"accounts":[]}"#.utf8)
        try contents.write(to: target)
        let url = root.appendingPathComponent("managed-grok-accounts.json")
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        let store = FileManagedGrokAccountStore(fileURL: url)
        #expect(throws: FileManagedGrokAccountStoreError.unavailable) { try store.loadAccounts() }
        #expect(throws: FileManagedGrokAccountStoreError.unavailable) {
            try store.storeAccounts(ManagedGrokAccountSet(version: 1, accounts: []))
        }
        #expect(try Data(contentsOf: target) == contents)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: url.path) == target.path)
    }

    @Test
    func `registry refuses symbolic links in parent directories`() throws {
        let root = self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let linked = root.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: target)
        let store = FileManagedGrokAccountStore(fileURL: linked.appendingPathComponent("managed-grok-accounts.json"))
        #expect(throws: FileManagedGrokAccountStoreError.unavailable) { try store.loadAccounts() }
        #expect(throws: FileManagedGrokAccountStoreError.unavailable) {
            try store.storeAccounts(ManagedGrokAccountSet(version: 1, accounts: []))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }

    @Test
    func `held writer lock refuses mutation and releases cleanly`() throws {
        let root = self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileManagedGrokAccountStore(fileURL: root.appendingPathComponent("managed-grok-accounts.json"))
        let initial = ManagedGrokAccountSet(version: 1, accounts: [])
        try store.storeAccounts(initial)
        let path = try #require(store.lockURL).path
        let descriptor = open(path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        #expect(descriptor >= 0)
        defer { _ = close(descriptor) }
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        #expect(throws: FileManagedGrokAccountStoreError.busy) { try store.storeAccounts(initial) }
        #expect(flock(descriptor, LOCK_UN) == 0)
        try store.storeAccounts(initial)
    }

    @Test
    func `read modify write uses a reentrant provider lock`() throws {
        let root = self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileManagedGrokAccountStore(fileURL: root.appendingPathComponent("managed-grok-accounts.json"))
        let account = self.account(root: root)
        let result = try store.withLock {
            try store.updateAccounts { current in
                (ManagedGrokAccountSet(version: 1, accounts: current.accounts + [account]), account.id)
            }
        }
        #expect(result == account.id)
        #expect(try store.loadAccounts().accounts == [account])
    }

    @Test
    func `owner ID is authoritative and email fallback is normalized`() {
        let account = self.account(root: self.temporaryRoot())
        #expect(account.matchesOwner(userID: "user-synthetic", email: "renamed@example.com"))
        #expect(!account.matchesOwner(userID: "foreign", email: account.email))
        #expect(!account.matchesOwner(userID: nil, email: " GROK2@EXAMPLE.COM "))
        #expect(!account.matchesOwner(userID: nil, email: "foreign@example.com"))
        #expect(!account.matchesOwner(userID: nil, email: nil))
        let legacy = ManagedGrokAccount(
            id: account.id,
            email: account.email,
            managedHomePath: account.managedHomePath,
            createdAt: 100,
            updatedAt: 100,
            lastAuthenticatedAt: 100)
        #expect(legacy.matchesOwner(userID: nil, email: " GROK2@EXAMPLE.COM "))
        #expect(!legacy.matchesOwner(userID: nil, email: nil))
    }

    @Test
    func `home resolution uses only the injected user home and scrubs OAuth overrides`() {
        let root = self.temporaryRoot()
        #expect(GrokHomeScope.ambientHomeURL(env: [:], userHome: root) ==
            root.appendingPathComponent(".grok", isDirectory: true))
        #expect(GrokHomeScope.normalizedHomePath("~/isolated", userHome: root) ==
            root.appendingPathComponent("isolated").path)
        #expect(GrokHomeScope.normalizedHomePath("relative", userHome: root) == nil)
        #expect(GrokHomeScope.normalizedHomePath("~another/home", userHome: root) == nil)
        let scoped = GrokHomeScope.scopedEnvironment(
            base: ["HOME": root.path, "GROK_OAUTH_TOKEN": "synthetic-token"], grokHome: root.path)
        #expect(scoped == ["HOME": root.path, "GROK_HOME": root.path])
        #expect(GrokHomeScope.scopedEnvironment(base: scoped, grokHome: nil) == scoped)
    }

    @Test
    func `active source metadata survives provider config coding`() throws {
        let id = UUID()
        var config = ProviderConfig(id: .grok)
        config.grokActiveSource = .managedAccount(id: id)
        let decoded = try JSONDecoder().decode(ProviderConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded.grokActiveSource == .managedAccount(id: id))
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func account(root: URL) -> ManagedGrokAccount {
        ManagedGrokAccount(
            id: UUID(),
            email: " GROK2@EXAMPLE.COM ",
            userID: "user-synthetic",
            managedHomePath: root.appendingPathComponent("managed-home").path,
            createdAt: 100,
            updatedAt: 100,
            lastAuthenticatedAt: 100)
    }

    private func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? NSNumber).intValue
    }
}
