import AgentBarBridge
import AgentBarKit
import AppKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@Suite(.serialized, CodexCredentialFixtures())
@MainActor
struct AgentBarLiveAccountSwitchTests {
    @Test
    func `menu selection promotes Codex with backup and app audit without changing the other owner`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "app-live-switch")
        defer { fixture.tearDown() }
        let first = try fixture.createManagedAccount(persistedEmail: "a@example.com", authAccountID: "acct-a")
        let second = try fixture.createManagedAccount(persistedEmail: "b@example.com", authAccountID: "acct-b")
        try fixture.persistAccounts([first, second])
        let original = try fixture.managedAuthData(for: first)
        try original.write(to: fixture.liveHomeURL.appendingPathComponent("auth.json"))
        let auditURL = AgentBarStatePaths(root: fixture.rootURL).audit
        let coordinator = CodexAccountPromotionCoordinator(
            service: fixture.makeService(),
            audit: AppAccountSwitchAudit(log: JSONLSwitchAuditLog(fileURL: auditURL)))
        let model = AppLiveAccountMenuModel(options: [
            .init(id: first.id.uuidString, label: "Codex (CodeWalnut)", isLive: true),
            .init(id: second.id.uuidString, label: "Codex (Gmail)", isLive: false),
        ]) { id in
            let result = try await coordinator.promote(managedAccountID: #require(UUID(uuidString: id)))
            if case let .failure(error) = result { throw error }
        }
        // Exercise the real menu builder twice, using only the injected credential fixture.
        enableTestProviders([.codex], settings: fixture.settings)
        _ = fixture.settings.codexVisibleAccountProjection
        let controller = StatusItemController(
            store: fixture.usageStore,
            settings: fixture.settings,
            account: .init(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            codexAccountPromotionCoordinator: coordinator,
            statusBar: testStatusBar(),
            menuCardRenderingEnabled: false,
            menuRefreshEnabled: false)
        defer { controller.releaseStatusItemsForTesting() }
        let menu = controller.makeMenu(for: .codex)
        controller.menuWillOpen(menu)
        #expect(!menu.items.isEmpty)
        controller.menuDidClose(menu)
        controller.menuWillOpen(menu)
        #expect(!menu.items.isEmpty)
        controller.menuDidClose(menu)
        #expect(try fixture.liveAuthData() == original)
        #expect(!FileManager.default.fileExists(atPath: auditURL.path))
        #expect(model.options.first?.title == "Codex (CodeWalnut) · Live")
        try await model.select(id: second.id.uuidString)
        #expect(try fixture.liveAuthData() == fixture.managedAuthData(for: second))
        #expect(try fixture.managedAuthData(for: first) == original)
        let backups = try FileManager.default.contentsOfDirectory(
            at: fixture.liveHomeURL, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains("backup") }
        #expect(try backups.contains { try Data(contentsOf: $0) == original })
        let line = try #require(String(contentsOf: auditURL, encoding: .utf8).split(separator: "\n").last)
        let record = try AgentBarJSON.decoder().decode(SwitchAuditRecord.self, from: Data(line.utf8))
        #expect(record.surface == .app)
        #expect(record.provider == .codex)
        #expect(record.applied)
    }

    @Test
    func `promotion preserves system mapping ownership across switch back`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "app-live-label-ownership")
        defer { fixture.tearDown() }
        let second = try fixture.createManagedAccount(persistedEmail: "b@example.com", authAccountID: "acct-b")
        try fixture.persistAccounts([second])
        _ = try fixture.writeLiveOAuthAuthFile(email: "a@example.com", accountID: "acct-a")
        let accounts = try JSONSerialization.data(withJSONObject: [
            [
                "accountKey": "codex-a",
                "provider": "codex",
                "label": "Codex (CodeWalnut)",
                "source": ["kind": "codex-system", "id": "live"],
            ],
            [
                "accountKey": "codex-b",
                "provider": "codex",
                "label": "Codex (Gmail)",
                "source": ["kind": "codex-managed", "id": second.id.uuidString],
            ],
        ])
        fixture.settings.updateConfig(reason: "fixture", affectsBackgroundWork: false) {
            $0.setOpaqueSection("accounts", data: accounts)
        }
        let coordinator = CodexAccountPromotionCoordinator(service: fixture.makeService())
        guard case .success = await coordinator.promote(managedAccountID: second.id) else {
            Issue.record("Promotion failed"); return
        }
        let mapped = try AgentBarConfigLoader.decode(fixture.settings.configSnapshot.encodedData()).config.accounts
        let firstMapping = try #require(mapped.first { $0.accountKey.rawValue == "codex-a" })
        #expect(firstMapping.source.kind == .codexManaged)
        let firstID = try #require(UUID(uuidString: firstMapping.source.id))
        #expect(firstID != second.id)
        let liveAccount = fixture.settings.codexVisibleAccountProjection.visibleAccounts.first { $0.isLive }
        let live = try #require(liveAccount)
        #expect(CodexAccountSwitcherLabeling.configuredLabel(
            for: live, accountLabels: fixture.settings.agentBarAccountLabels) == "Codex (Gmail)")
        guard case .success = await coordinator.promote(managedAccountID: firstID) else {
            Issue.record("Switch back failed"); return
        }
        let restoredAccount = fixture.settings.codexVisibleAccountProjection.visibleAccounts.first { $0.isLive }
        let restored = try #require(restoredAccount)
        #expect(CodexAccountSwitcherLabeling.configuredLabel(
            for: restored, accountLabels: fixture.settings.agentBarAccountLabels) == "Codex (CodeWalnut)")
    }

    @Test
    func `Claude app boundary audits the existing activation callback without running cswap`() async throws {
        let log = InMemorySwitchAuditLog()
        var activations = 0
        let coordinator = ClaudeAccountPromotionCoordinator(audit: AppAccountSwitchAudit(log: log))
        try await coordinator.promote(accountID: "2") { activations += 1 }
        #expect(activations == 1)
        #expect(await log.records.last?.surface == .app)
        #expect(await log.records.last?.provider == .claude)
        await #expect(throws: CancellationError.self) {
            try await coordinator.promote(accountID: "1") { throw CancellationError() }
        }
        #expect(await log.records.last?.applied == false)
    }

    @Test
    func `unreadable menu target refuses and audits without touching live Codex`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "app-live-failure")
        defer { fixture.tearDown() }
        let target = try fixture.createManagedAccount(persistedEmail: "b@example.com", writeAuthFile: false)
        try fixture.persistAccounts([target])
        let original = try fixture.writeLiveOAuthAuthFile(email: "a@example.com", accountID: "acct-a")
        let log = InMemorySwitchAuditLog()
        let coordinator = CodexAccountPromotionCoordinator(
            service: fixture.makeService(), audit: AppAccountSwitchAudit(log: log))
        let result = await coordinator.promote(managedAccountID: target.id)
        guard case .failure = result else { Issue.record("Expected a visible refusal"); return }
        #expect(try fixture.liveAuthData() == original)
        #expect(await log.records.last?.surface == .app)
        #expect(await log.records.last?.applied == false)
    }
}
