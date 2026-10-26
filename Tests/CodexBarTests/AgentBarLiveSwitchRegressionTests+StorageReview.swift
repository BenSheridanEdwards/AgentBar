import Foundation
import Testing
@testable import AgentBarBridge
@testable import AgentBarKit
@testable import CodexBar
@testable import CodexBarCore

extension AgentBarLiveSwitchRegressionTests {
    @Test
    func `Codex unordered rotations retain an actionable account refusal`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "review-freshness-message")
        defer { fixture.tearDown() }
        let owner = try fixture.createManagedAccount(persistedEmail: "owner@example.com", authAccountID: "owner")
        let target = try fixture.createManagedAccount(persistedEmail: "target@example.com", authAccountID: "target")
        try fixture.persistAccounts([owner, target])
        let managed = try fixture.managedAuthData(for: owner)
        var root = try #require(JSONSerialization.jsonObject(with: managed) as? [String: Any])
        var tokens = try #require(root["tokens"] as? [String: Any])
        tokens["refreshToken"] = "independent-fixture"
        root["tokens"] = tokens
        let live = try JSONSerialization.data(withJSONObject: root)
        try live.write(to: fixture.liveHomeURL.appendingPathComponent("auth.json"))
        do {
            _ = try await fixture.makeService().promoteManagedAccount(id: target.id)
            Issue.record("Unordered credentials must refuse promotion")
        } catch {
            #expect(error.localizedDescription.contains("Both copies of owner@example.com"))
            #expect(error.localizedDescription.contains("re-authenticate"))
            #expect(AppAccountSwitchAudit.refusal(for: error) == .credential)
        }
        #expect(try fixture.managedAuthData(for: owner) == managed)
        #expect(try fixture.liveAuthData() == live)
    }

    @Test
    func `Grok opaque untimed rotations explain which account needs reauthentication`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let owner = try fixture.grokAccount("owner")
        let target = try fixture.grokAccount("target")
        let store = FileManagedGrokAccountStore(fileURL: fixture.root.appendingPathComponent("accounts.json"))
        try store.storeAccounts(.init(version: 1, accounts: [owner, target]))
        func untimed(_ refresh: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["https://auth.x.ai::fixture": [
                "key": "opaque-fixture", "refresh_token": refresh,
                "user_id": "owner", "email": "owner@example.com",
            ]])
        }
        let live = try untimed("live-fixture")
        let managed = try untimed("managed-fixture")
        let ownerURL = URL(fileURLWithPath: owner.managedHomePath).appendingPathComponent("auth.json")
        try fixture.write(live, to: fixture.liveGrokAuth)
        try fixture.write(managed, to: ownerURL)
        let coordinator = GrokAccountPromotionCoordinator(
            store: store,
            homes: .init(baseEnvironment: [:], userHome: fixture.root),
            audit: .init(log: InMemorySwitchAuditLog()))
        do {
            try await coordinator.promote(managedAccountID: target.id)
            Issue.record("Unordered credentials must refuse promotion")
        } catch {
            #expect(error.localizedDescription.contains("Both copies of owner@example.com"))
            #expect(error.localizedDescription.contains("re-authenticate"))
            #expect(AppAccountSwitchAudit.refusal(for: error) == .credential)
        }
        #expect(try Data(contentsOf: fixture.liveGrokAuth) == live)
        #expect(try Data(contentsOf: ownerURL) == managed)
    }

    @Test
    func `duplicate backups do not consume distinct recovery history`() throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let auth = fixture.root.appendingPathComponent("auth.json")
        for value in ["first", "second", "third", "third", "third"] {
            try CredentialBackups.save(Data(value.utf8), beside: auth)
        }
        let backups = try fixture.backups(in: fixture.root)
        #expect(backups.count == 3)
        #expect(Set(backups) == Set(["first", "second", "third"].map { Data($0.utf8) }))
    }

    @Test
    func `unsafe old backup cannot abort saving a new recovery copy`() throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let auth = fixture.root.appendingPathComponent("auth.json")
        let untouched = fixture.root.appendingPathComponent("unrelated")
        try fixture.write(Data("untouched-fixture".utf8), to: untouched)
        let unsafe = fixture.root.appendingPathComponent("auth.json.agentbar-backup-unsafe")
        try FileManager.default.createSymbolicLink(at: unsafe, withDestinationURL: untouched)
        let saved = Data("saved-fixture".utf8)
        try CredentialBackups.save(saved, beside: auth)
        #expect(try Data(contentsOf: untouched) == Data("untouched-fixture".utf8))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: unsafe.path) == untouched.path)
        #expect(try fixture.backups(in: fixture.root).contains(saved))
    }
}
