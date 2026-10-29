import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import SQLite3
import Testing
@testable import CodexBar

@Suite(.serialized, CodexCredentialFixtures())
@MainActor
struct AgentBarLiveProviderPromotionTests {
    @Test
    func `Grok menu promotion preserves rotated live credentials and routes usage to the live owner`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let store = FileManagedGrokAccountStore(fileURL: fixture.root.appendingPathComponent("grok-accounts.json"))
        let first = try fixture.grokAccount("first")
        let second = try fixture.grokAccount("second")
        try store.storeAccounts(.init(version: 1, accounts: [first, second]))
        let rotated = try fixture.grokAuth("first", token: "rotated-fixture")
        try fixture.write(rotated, to: fixture.liveGrokAuth)
        let targetData = try Data(contentsOf: URL(fileURLWithPath: second.managedHomePath)
            .appendingPathComponent("auth.json"))
        let audit = InMemorySwitchAuditLog()
        let coordinator = GrokAccountPromotionCoordinator(
            store: store,
            homes: .init(baseEnvironment: [:], userHome: fixture.root),
            audit: AppAccountSwitchAudit(log: audit))
        let model = AppLiveAccountMenuModel(options: [
            .init(id: second.id.uuidString, label: "Grok (Gmail)", isLive: false),
        ]) { id in try await coordinator.promote(managedAccountID: #require(UUID(uuidString: id))) }
        #expect(try Data(contentsOf: fixture.liveGrokAuth) == rotated)
        try await model.select(id: second.id.uuidString)
        #expect(try Data(contentsOf: fixture.liveGrokAuth) == targetData)
        #expect(try Data(contentsOf: URL(fileURLWithPath: first.managedHomePath)
                .appendingPathComponent("auth.json")) == rotated)
        #expect(try fixture.backups(in: fixture.liveGrokAuth.deletingLastPathComponent()).contains(rotated))
        #expect(await audit.records.last?.surface == .app)
        #expect(try coordinator.liveManagedAccountID() == second.id)
        #expect(try AgentBarGrokAccountUsage.home(
            for: second, homes: .init(baseEnvironment: [:], userHome: fixture.root)) == fixture.root
            .appendingPathComponent(".grok"))
    }

    @Test
    func `Grok promotion supports a relocated default home without following auth file links`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let store = FileManagedGrokAccountStore(fileURL: fixture.root.appendingPathComponent("grok-accounts.json"))
        let first = try fixture.grokAccount("first")
        let second = try fixture.grokAccount("second")
        try store.storeAccounts(.init(version: 1, accounts: [first, second]))
        let relocated = fixture.root.appendingPathComponent("system/grok")
        try fixture.write(fixture.grokAuth("first"), to: relocated.appendingPathComponent("auth.json"))
        try FileManager.default.createSymbolicLink(
            at: fixture.liveGrokAuth.deletingLastPathComponent(), withDestinationURL: relocated)
        let coordinator = GrokAccountPromotionCoordinator(
            store: store,
            homes: .init(baseEnvironment: [:], userHome: fixture.root),
            audit: AppAccountSwitchAudit(log: InMemorySwitchAuditLog()))
        #expect(try coordinator.liveManagedAccountID() == first.id)
        try await coordinator.promote(managedAccountID: second.id)
        #expect(try coordinator.liveManagedAccountID() == second.id)
        let firstAuth = URL(fileURLWithPath: first.managedHomePath).appendingPathComponent("auth.json")
        try FileManager.default.removeItem(at: firstAuth)
        try FileManager.default.createSymbolicLink(at: firstAuth, withDestinationURL: fixture.liveGrokAuth)
        let live = try Data(contentsOf: fixture.liveGrokAuth)
        await #expect(throws: (any Error).self) { try await coordinator.promote(managedAccountID: first.id) }
        #expect(try Data(contentsOf: fixture.liveGrokAuth) == live)
    }

    @Test
    func `Grok unreadable target and foreign ownership leave live credentials unchanged`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let store = FileManagedGrokAccountStore(fileURL: fixture.root.appendingPathComponent("grok-accounts.json"))
        let first = try fixture.grokAccount("first")
        let second = try fixture.grokAccount("second")
        try store.storeAccounts(.init(version: 1, accounts: [first, second]))
        let original = try fixture.grokAuth("first")
        try fixture.write(original, to: fixture.liveGrokAuth)
        let target = URL(fileURLWithPath: second.managedHomePath).appendingPathComponent("auth.json")
        try fixture.write(Data("{}".utf8), to: target)
        let audit = InMemorySwitchAuditLog()
        let coordinator = GrokAccountPromotionCoordinator(
            store: store,
            homes: .init(baseEnvironment: [:], userHome: fixture.root),
            audit: AppAccountSwitchAudit(log: audit))
        await #expect(throws: (any Error).self) { try await coordinator.promote(managedAccountID: second.id) }
        #expect(try Data(contentsOf: fixture.liveGrokAuth) == original)
        #expect(await audit.records.last?.applied == false)
        try fixture.write(fixture.grokAuth("foreign"), to: target)
        await #expect(throws: (any Error).self) { try await coordinator.promote(managedAccountID: second.id) }
        #expect(try Data(contentsOf: fixture.liveGrokAuth) == original)
    }

    @Test
    func `Grok backup failure leaves live and managed credentials untouched`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let store = FileManagedGrokAccountStore(fileURL: fixture.root.appendingPathComponent("grok-accounts.json"))
        let first = try fixture.grokAccount("first")
        let second = try fixture.grokAccount("second")
        try store.storeAccounts(.init(version: 1, accounts: [first, second]))
        let original = try fixture.grokAuth("first")
        try fixture.write(original, to: fixture.liveGrokAuth)
        let firstAuth = URL(fileURLWithPath: first.managedHomePath).appendingPathComponent("auth.json")
        let managed = try Data(contentsOf: firstAuth)
        let coordinator = GrokAccountPromotionCoordinator(
            store: store,
            homes: .init(baseEnvironment: [:], userHome: fixture.root),
            audit: AppAccountSwitchAudit(log: InMemorySwitchAuditLog()))
        let failPublication: @Sendable () throws -> Void = { throw CancellationError() }
        await CredentialFileWriter.$beforeDescriptorPublishForTesting.withValue(failPublication) {
            await #expect(throws: (any Error).self) { try await coordinator.promote(managedAccountID: second.id) }
        }
        #expect(try Data(contentsOf: fixture.liveGrokAuth) == original)
        #expect(try Data(contentsOf: firstAuth) == managed)
    }

    @Test
    func `Go JSON promotion changes only Go and backs up current authentication`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let auth = fixture.root.appendingPathComponent("opencode/auth.json")
        let original = Data(
            #"{"opencode-go":{"type":"api","key":"go_first"},"other":{"type":"api","key":"other-fixture"}}"#
                .utf8)
        try fixture.write(original, to: auth)
        let audit = InMemorySwitchAuditLog()
        let coordinator = OpenCodeGoAccountPromotionCoordinator(
            authURL: auth,
            databaseURL: fixture.root.appendingPathComponent("absent.db"),
            audit: AppAccountSwitchAudit(log: audit))
        let account = ProviderTokenAccount(id: UUID(), label: "Go", token: "go_second", addedAt: 0, lastUsed: nil)
        try await coordinator.promote(account: account)
        let json = try #require(JSONSerialization
            .jsonObject(with: Data(contentsOf: auth)) as? [String: [String: String]])
        #expect(json["other"] == ["type": "api", "key": "other-fixture"])
        #expect(json["opencode-go"]?["key"] == "go_second")
        #expect(try fixture.backups(in: auth.deletingLastPathComponent()).contains(original))
        #expect(try coordinator.isLive(account: account))
        #expect(await audit.records.last?.surface == .app)
    }

    @Test
    func `audit failure reports a warning after a completed Go switch`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let auth = fixture.root.appendingPathComponent("auth.json")
        try fixture.write(Data(#"{"opencode-go":{"type":"api","key":"go_first"}}"#.utf8), to: auth)
        let coordinator = OpenCodeGoAccountPromotionCoordinator(
            authURL: auth,
            databaseURL: fixture.root.appendingPathComponent("absent.db"),
            audit: AppAccountSwitchAudit(log: FailedAppSwitchAudit()))
        let account = ProviderTokenAccount(id: UUID(), label: "Go", token: "go_second", addedAt: 0, lastUsed: nil)
        let warning = try await coordinator.promote(account: account)
        #expect(warning?.contains("switched") == true)
        #expect(try coordinator.isLive(account: account))
    }

    @Test
    func `Go malformed live storage refuses without replacing any entry`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let auth = fixture.root.appendingPathComponent("auth.json")
        let original = Data("invalid-fixture".utf8)
        try fixture.write(original, to: auth)
        let coordinator = OpenCodeGoAccountPromotionCoordinator(
            authURL: auth,
            databaseURL: fixture.root.appendingPathComponent("absent.db"),
            audit: AppAccountSwitchAudit(log: InMemorySwitchAuditLog()))
        let account = ProviderTokenAccount(id: UUID(), label: "Go", token: "go_second", addedAt: 0, lastUsed: nil)
        await #expect(throws: (any Error).self) { try await coordinator.promote(account: account) }
        #expect(try Data(contentsOf: auth) == original)
    }

    @Test
    func `Go cookie accounts are disabled and never overwrite CLI credentials`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let auth = fixture.root.appendingPathComponent("auth.json")
        let original = Data(#"{"opencode-go":{"type":"api","key":"go_first"}}"#.utf8)
        try fixture.write(original, to: auth)
        let coordinator = OpenCodeGoAccountPromotionCoordinator(
            authURL: auth,
            databaseURL: fixture.root.appendingPathComponent("absent.db"),
            audit: AppAccountSwitchAudit(log: InMemorySwitchAuditLog()))
        let account = ProviderTokenAccount(
            id: UUID(), label: "Cookie", token: "session=cookie-fixture", addedAt: 0, lastUsed: nil)
        #expect(OpenCodeGoAccountPromotionCoordinator.disabledReason(account: account) != nil)
        await #expect(throws: (any Error).self) { try await coordinator.promote(account: account) }
        #expect(try Data(contentsOf: auth) == original)
    }

    @Test
    func `Go modern CLI promotion updates only its SQLite credential and saves a backup`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let database = fixture.root.appendingPathComponent("opencode.db")
        var connection: OpaquePointer?
        #expect(sqlite3_open(database.path, &connection) == SQLITE_OK)
        defer { sqlite3_close(connection) }
        let schema = """
        CREATE TABLE credential (id TEXT PRIMARY KEY, integration_id TEXT, label TEXT NOT NULL,
        value TEXT NOT NULL, connector_id TEXT, method_id TEXT, active INTEGER,
        time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL);
        INSERT INTO credential VALUES ('other', 'other', 'Other', '{"type":"key","key":"other-fixture"}',
        NULL, NULL, NULL, 1, 1);
        INSERT INTO credential VALUES ('go', 'opencode-go', 'API key', '{"type":"key","key":"go_first"}',
        NULL, NULL, NULL, 1, 1);
        """
        #expect(sqlite3_exec(connection, schema, nil, nil, nil) == SQLITE_OK)
        let coordinator = OpenCodeGoAccountPromotionCoordinator(
            authURL: fixture.root.appendingPathComponent("auth.json"),
            databaseURL: database,
            audit: AppAccountSwitchAudit(log: InMemorySwitchAuditLog()))
        let account = ProviderTokenAccount(id: UUID(), label: "Go", token: "go_second", addedAt: 0, lastUsed: nil)
        try await coordinator.promote(account: account)
        #expect(try coordinator.isLive(account: account))
        var statement: OpaquePointer?
        #expect(sqlite3_prepare_v2(connection, "SELECT value FROM credential WHERE id='other'", -1, &statement, nil) ==
            SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        #expect(sqlite3_step(statement) == SQLITE_ROW)
        let value = sqlite3_column_text(statement, 0).map { String(cString: $0) }
        #expect(value == #"{"type":"key","key":"other-fixture"}"#)
        #expect(try !fixture.backups(in: fixture.root).isEmpty)
    }
}

struct LiveProviderFixture {
    let root: URL
    var liveGrokAuth: URL {
        self.root.appendingPathComponent(".grok/auth.json")
    }

    init() throws {
        self.root = CodexCredentialFixtures.root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }

    func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func grokAuth(_ owner: String, token: String = "fixture-token", expires: Int = 0) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["https://auth.x.ai::fixture": [
            "key": token, "refresh_token": "refresh-\(owner)-\(expires)", "user_id": owner,
            "email": "\(owner)@example.com",
            "expires_at": String(expires),
        ]], options: [.sortedKeys])
    }

    func grokAccount(_ owner: String) throws -> ManagedGrokAccount {
        let id = UUID()
        let home = self.root.appendingPathComponent("managed/\(id.uuidString)")
        try self.write(self.grokAuth(owner), to: home.appendingPathComponent("auth.json"))
        return .init(
            id: id,
            email: "\(owner)@example.com",
            userID: owner,
            managedHomePath: home.path,
            createdAt: 0,
            updatedAt: 0,
            lastAuthenticatedAt: nil)
    }

    func backups(in directory: URL) throws -> [Data] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("backup") }.map { try Data(contentsOf: $0) }
    }
}

struct FailedAppSwitchAudit: SwitchAuditing {
    func append(_: SwitchAuditRecord) async {}
    func appendReportingFailure(_: SwitchAuditRecord) async -> Bool { false }
}
