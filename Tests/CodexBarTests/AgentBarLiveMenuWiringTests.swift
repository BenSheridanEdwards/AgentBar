import AgentBarBridge
import AgentBarKit
import AppKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@Suite(.serialized, CodexCredentialFixtures())
@MainActor
struct AgentBarLiveMenuWiringTests {
    @Test
    func `real menu wiring renders read only and resolves Go by stable id after reorder`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "live-menu-wiring")
        defer { fixture.tearDown() }
        let log = InMemorySwitchAuditLog()
        let first = ProviderTokenAccount(id: UUID(), label: "First", token: "go_first", addedAt: 0, lastUsed: nil)
        let second = ProviderTokenAccount(id: UUID(), label: "Second", token: "go_second", addedAt: 0, lastUsed: nil)
        fixture.settings.updateProviderConfig(provider: .opencodego) {
            $0.tokenAccounts = .init(version: 1, accounts: [first, second], activeIndex: 0)
        }
        let mappings: [[String: Any]] = [first, second].map {
            [
                "accountKey": $0.label.lowercased(),
                "provider": "opencodego",
                "label": $0.label,
                "source": ["kind": "token-account", "id": $0.id.uuidString],
            ]
        }
        let mappingData = try JSONSerialization.data(withJSONObject: mappings)
        fixture.settings.updateConfig(reason: "fixture", affectsBackgroundWork: false) {
            $0.setOpaqueSection("accounts", data: mappingData)
        }
        fixture.settings.agentBarAccountLabels = .load(config: fixture.settings.configSnapshot)
        let context = AppLiveAccountContext(
            paths: .init(root: fixture.rootURL),
            homes: .init(baseEnvironment: [:], userHome: fixture.rootURL),
            audit: .init(log: log))
        let auth = context.homes.openCodeDataHome().appendingPathComponent("auth.json")
        try FileManager.default.createDirectory(at: auth.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data(#"{"opencode-go":{"type":"api","key":"go_first"}}"#.utf8)
        try original.write(to: auth)
        let controller = self.controller(fixture)
        defer { controller.releaseStatusItemsForTesting() }
        controller.liveAccountDetection = .init(context: context)
        await controller.liveAccountDetection.refresh(goAccounts: [first, second])
        let menu = NSMenu()
        let rejectRead: @Sendable (URL) throws -> Void = { _ in throw CancellationError() }
        let rejectOpen: @Sendable () throws -> Void = { throw CancellationError() }
        let model = try AppLiveCredentialFile.$beforeReadForTesting.withValue(rejectRead) {
            try OpenCodeGoLiveCredentialDatabase.$beforeOpenForTesting.withValue(rejectOpen) {
                let model = try controller.liveAccountMenuModel(for: .opencodego)
                controller.addLiveAccountSwitcher(to: menu, provider: .opencodego, captureMenu: menu)
                #expect(fixture.usageStore.mappedAccountMenuRows(for: .opencodego).first?.model?.planText == "Live")
                return model
            }
        }
        #expect(model.options.first?.isLive == true)
        #expect(menu.items.contains { $0.title == "First · Live" })
        #expect(try Data(contentsOf: auth) == original)
        #expect(await log.records.isEmpty)
        fixture.settings.updateProviderConfig(provider: .opencodego) {
            $0.tokenAccounts = .init(version: 1, accounts: [second, first], activeIndex: 1)
        }
        try await model.select(id: second.id.uuidString.lowercased())
        #expect(fixture.settings.effectiveSelectedTokenAccount(for: .opencodego)?.id == second.id)
        #expect(try OpenCodeGoAccountPromotionCoordinator(
            authURL: auth,
            databaseURL: context.homes.openCodeDataHome()
                .appendingPathComponent("opencode.db"),
            audit: context.audit).isLive(account: second))
        #expect(await log.records.last?.from != nil)
    }

    @Test
    func `real Grok menu selection changes active source using injected state only`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "live-menu-grok")
        defer { fixture.tearDown() }
        let grok = try LiveProviderFixture()
        defer { grok.remove() }
        let paths = AgentBarStatePaths(root: fixture.rootURL)
        let first = try grok.grokAccount("first")
        let second = try grok.grokAccount("second")
        let store = FileManagedGrokAccountStore(fileURL: paths.managedGrokAccounts)
        try store.storeAccounts(.init(version: 1, accounts: [first, second]))
        try grok.write(grok.grokAuth("first"), to: grok.liveGrokAuth)
        let mappings = [[
            "accountKey": "second",
            "provider": "grok",
            "label": "Second",
            "source": ["kind": "grok-managed", "id": second.id.uuidString],
        ]] as [[String: Any]]
        let data = try JSONSerialization.data(withJSONObject: mappings)
        fixture.settings.updateConfig(reason: "fixture", affectsBackgroundWork: false) {
            $0.setOpaqueSection("accounts", data: data)
        }
        fixture.settings.agentBarAccountLabels = .load(config: fixture.settings.configSnapshot)
        fixture.settings.updateProviderConfig(provider: .grok) { $0.grokActiveSource = .managedAccount(id: first.id) }
        let controller = self.controller(fixture)
        defer { controller.releaseStatusItemsForTesting() }
        controller.liveAccountDetection = .init(context: .init(
            paths: paths,
            homes: .init(baseEnvironment: [:], userHome: grok.root),
            audit: .init(log: InMemorySwitchAuditLog())))
        await controller.liveAccountDetection.refresh(goAccounts: [])
        let model = try controller.liveAccountMenuModel(for: .grok)
        try await model.select(id: second.id.uuidString.lowercased())
        #expect(fixture.settings.configSnapshot.providerConfig(for: .grok)?.grokActiveSource == .liveSystem)
    }

    @Test
    func `Codex system mapping is live and chips only select the displayed account`() throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "live-menu-codex")
        defer { fixture.tearDown() }
        let target = try fixture.createManagedAccount(persistedEmail: "target@example.com", authAccountID: "target")
        try fixture.persistAccounts([target])
        let original = try fixture.writeLiveOAuthAuthFile(email: "live@example.com", accountID: "live")
        let mappings: [[String: Any]] = [
            [
                "accountKey": "system",
                "provider": "codex",
                "label": "System",
                "source": ["kind": "codex-system", "id": "live"],
            ],
            [
                "accountKey": "target",
                "provider": "codex",
                "label": "Target",
                "source": ["kind": "codex-managed", "id": target.id.uuidString],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: mappings)
        fixture.settings.updateConfig(reason: "fixture", affectsBackgroundWork: false) {
            $0.setOpaqueSection("accounts", data: data)
        }
        fixture.settings.agentBarAccountLabels = .load(config: fixture.settings.configSnapshot)
        _ = fixture.settings.codexVisibleAccountProjection
        fixture.settings.multiAccountMenuLayout = .segmented
        let controller = self.controller(fixture)
        defer { controller.releaseStatusItemsForTesting() }
        let model = try controller.liveAccountMenuModel(for: .codex)
        #expect(model.options.first { $0.id == "live" }?.isLive == true)
        let menu = controller.makeMenu(for: .codex)
        controller.menuWillOpen(menu)
        defer { controller.menuDidClose(menu) }
        let chip = try #require(menu.items.compactMap { $0.view as? CodexAccountSwitcherView }.first)
        let account = try #require(fixture.settings.codexVisibleAccountProjection.visibleAccounts.first {
            $0.storedAccountID == target.id
        })
        chip._test_selectAccount(id: account.id)
        #expect(fixture.settings.codexActiveSource == .managedAccount(id: target.id))
        #expect(try fixture.liveAuthData() == original)
        #expect(controller.loginTask == nil)
    }

    private func controller(_ fixture: CodexAccountPromotionTestContainer) -> StatusItemController {
        fixture.settings.refreshFrequency = .manual
        fixture.settings.statusChecksEnabled = false
        fixture.settings.mergeIcons = false
        enableTestProviders([.codex, .grok, .opencodego], settings: fixture.settings)
        _ = fixture.settings.codexVisibleAccountProjection
        return StatusItemController(
            store: fixture.usageStore,
            settings: fixture.settings,
            account: .init(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            codexAccountPromotionCoordinator: .init(
                service: fixture.makeService(),
                audit: .init(log: InMemorySwitchAuditLog())),
            statusBar: testStatusBar(),
            menuCardRenderingEnabled: false,
            menuRefreshEnabled: false)
    }
}

extension AgentBarLiveMenuWiringTests {
    @Test
    func `unmapped Go accounts retain the existing token switcher`() throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "unmapped-go-switcher")
        defer { fixture.tearDown() }
        fixture.settings.addTokenAccount(provider: .opencodego, label: "One", token: "go_one")
        fixture.settings.addTokenAccount(provider: .opencodego, label: "Two", token: "go_two")
        fixture.settings.multiAccountMenuLayout = .segmented
        let controller = self.controller(fixture)
        defer { controller.releaseStatusItemsForTesting() }
        let menu = NSMenu()
        controller.addTokenAccountSwitcherIfNeeded(
            to: menu,
            display: controller.tokenAccountMenuDisplay(for: .opencodego),
            width: 320)
        #expect(menu.items.contains { $0.view is TokenAccountSwitcherView })
    }

    @Test
    func `Codex live switch confirmation can cancel before any credential write`() throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "codex-confirmation")
        defer { fixture.tearDown() }
        let target = try fixture.createManagedAccount(persistedEmail: "target@example.com", authAccountID: "target")
        try fixture.persistAccounts([target])
        let original = try fixture.writeLiveOAuthAuthFile(email: "live@example.com", accountID: "live")
        let account = try #require(fixture.settings.codexVisibleAccountProjection.visibleAccounts
            .first { $0.storedAccountID == target.id })
        let controller = self.controller(fixture)
        defer { controller.releaseStatusItemsForTesting() }
        var confirmations = 0
        controller.liveAccountSwitchConfirmation = { id in
            #expect(id == target.id.uuidString)
            confirmations += 1
            return false
        }
        controller.switchLiveCodexAccount(account, menu: nil)
        #expect(confirmations == 1)
        #expect(controller.loginTask == nil)
        #expect(try fixture.liveAuthData() == original)
    }
}

extension AgentBarLiveMenuWiringTests {
    @Test
    func `unavailable detection is cached without discovering production homes`() async {
        let detection = AppLiveAccountDetection()
        await detection.refresh(goAccounts: [])
        #expect(detection.context == nil)
        #expect(detection.refreshedAt != nil)
        #expect(!detection.isRefreshing)
        #expect(detection.liveGoIDs.isEmpty)
    }
}
