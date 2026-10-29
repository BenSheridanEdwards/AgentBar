import AgentBarBridge
import AgentBarKit
import AppKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@Suite(.serialized, CodexCredentialFixtures())
@MainActor
struct AgentBarLiveMenuScopeTests {
    @Test
    func `real Overview menu excludes live switch rows on initial build and tab changes`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "overview-live-switch-scope")
        defer { fixture.tearDown() }
        let controller = try await self.controller(fixture)
        defer { controller.releaseStatusItemsForTesting() }
        let menu = controller.makeMenu()
        fixture.settings.selectedMenuProvider = .opencodego
        fixture.settings.mergedMenuLastSelectedWasOverview = true
        controller.populateMenu(menu, provider: .opencodego)
        self.expectNoLiveSwitches(menu)

        fixture.settings.mergedMenuLastSelectedWasOverview = false
        controller.populateMenu(menu, provider: .opencodego)
        #expect(menu.items.filter { $0.title.hasPrefix("OpenCode Go (") }.count == 2)
        #expect(menu.items.contains { $0.title == "OpenCode Go (CodeWalnut)" })
        #expect(menu.items.contains { $0.title == "OpenCode Go (Gmail)" })

        fixture.settings.selectedMenuProvider = .claude
        controller.populateMenu(menu, provider: .claude)
        self.expectNoLiveSwitches(menu)
        fixture.settings.mergedMenuLastSelectedWasOverview = true
        controller.populateMenu(menu, provider: .opencodego)
        self.expectNoLiveSwitches(menu)

        // A provider-first open warms Overview into a detached cache before it is selected.
        controller.clearMergedSwitcherContentCaches()
        fixture.settings.mergedMenuLastSelectedWasOverview = false
        fixture.settings.selectedMenuProvider = .opencodego
        controller.populateMenu(menu, provider: .opencodego)
        controller.warmMergedSwitcherSiblingContent(in: menu)
        fixture.settings.mergedMenuLastSelectedWasOverview = true
        controller.populateMenu(menu, provider: .opencodego)
        self.expectNoLiveSwitches(menu)
    }

    @Test(arguments: [false, true])
    func `Grok tab remains selectable when its accounts are disabled for work`(nativeAction: Bool) async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "grok-tab-disabled-work")
        defer { fixture.tearDown() }
        let controller = try await self.controller(fixture)
        defer { controller.releaseStatusItemsForTesting() }
        fixture.settings.selectedMenuProvider = .opencodego
        fixture.settings.mergedMenuLastSelectedWasOverview = false
        let menu = controller.makeMenu()
        controller.populateMenu(menu, provider: .opencodego)
        controller.warmMergedSwitcherSiblingContent(in: menu)
        let key = ObjectIdentifier(menu)
        controller.openMenus[key] = menu
        var rebuilds = 0
        controller._test_openMenuRebuildObserver = { _ in rebuilds += 1 }
        defer {
            controller._test_openMenuRebuildObserver = nil
            controller.openMenus.removeValue(forKey: key)
        }
        // AppKit can leave the outgoing provider's native action highlighted when a custom tab is pressed.
        let outgoingAction = try #require(menu.items.first { $0.isEnabled && $0.view == nil })
        controller.highlightedMenuItems[key] = outgoingAction
        let switcher = try #require(menu.items.first?.view as? ProviderSwitcherView)
        let tag = try #require(switcher._test_segmentTitles().firstIndex(of: "Grok"))
        if nativeAction {
            let button = try #require(switcher.subviews.compactMap { $0 as? NSButton }.first { $0.tag == tag })
            #expect(button.isEnabled)
            #expect(button.accessibilityPerformPress())
        } else {
            #expect(switcher._test_simulateRuntimeClick(buttonTag: tag))
        }
        #expect(fixture.settings.selectedMenuProvider == .grok)
        for _ in 0..<100 where rebuilds == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(rebuilds == 1)
        #expect(controller.lastMergedMenuContentSelection == .provider(.grok))
        controller.populateMenu(menu, provider: .grok)
        #expect(controller.lastMergedSwitcherSelection == .provider(.grok))
        #expect(menu.items.contains { $0.title == "Grok (Work disabled)" })
    }

    private func expectNoLiveSwitches(_ menu: NSMenu) {
        #expect(!menu.items.contains { $0.toolTip == "Switch the machine's live account" })
        #expect(!menu.items.contains { $0.title.hasPrefix("OpenCode Go (") })
    }

    private func controller(_ fixture: CodexAccountPromotionTestContainer) async throws -> StatusItemController {
        let accounts = ["CodeWalnut", "Gmail"].map {
            ProviderTokenAccount(id: UUID(), label: $0, token: "go_fixture", addedAt: 0, lastUsed: nil)
        }
        fixture.settings.updateProviderConfig(provider: .opencodego) {
            $0.tokenAccounts = .init(version: 1, accounts: accounts, activeIndex: 0)
        }
        var mappings: [[String: Any]] = []
        for account in accounts {
            let source = ["kind": "token-account", "id": account.id.uuidString]
            let mapping: [String: Any] = [
                "accountKey": account.label.lowercased(),
                "provider": "opencodego",
                "label": "OpenCode Go (\(account.label))",
                "source": source,
            ]
            mappings.append(mapping)
        }
        mappings.append([
            "accountKey": "grok-disabled", "provider": "grok", "label": "Grok (Work disabled)",
            "status": "disabled", "source": ["kind": "grok-system", "id": "live"],
        ])
        let data = try JSONSerialization.data(withJSONObject: mappings)
        fixture.settings.updateConfig(reason: "fixture", affectsBackgroundWork: false) {
            $0.setOpaqueSection("accounts", data: data)
        }
        fixture.settings.agentBarAccountLabels = .load(config: fixture.settings.configSnapshot)
        fixture.settings.mergeIcons = true
        fixture.settings.statusChecksEnabled = false
        enableTestProviders([.codex, .claude, .grok, .opencodego], settings: fixture.settings)
        let controller = StatusItemController(
            store: fixture.usageStore,
            settings: fixture.settings,
            account: .init(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: testStatusBar(),
            menuCardRenderingEnabled: false,
            menuRefreshEnabled: false)
        controller.liveAccountDetection = .init(context: .init(
            paths: .init(root: fixture.rootURL),
            homes: .init(baseEnvironment: [:], userHome: fixture.rootURL),
            audit: .init(log: InMemorySwitchAuditLog())))
        await controller.liveAccountDetection.refresh(goAccounts: accounts)
        return controller
    }
}
