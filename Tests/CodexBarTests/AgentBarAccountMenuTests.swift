import AgentBarBridge
import AgentBarKit
import AppKit
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct AgentBarAccountMenuTests {
    @Test(arguments: [1, 2])
    func `mapped Claude defaults own each account and ignore ambient OAuth errors`(count: Int) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let expected = Array(["Claude (CodeWalnut)", "Claude (Gmail)"].prefix(count))
        let mappings: [[String: Any]] = expected.enumerated().map { index, label in
            [
                "accountKey": "claude-\(index + 1)",
                "provider": "claude",
                "label": label,
                "source": ["kind": "claude-swap", "id": String(index + 1)],
            ]
        }
        let config: [String: Any] = [
            "version": 1,
            "providers": [["id": "claude", "enabled": true]],
            "accounts": mappings,
        ]
        try JSONSerialization.data(withJSONObject: config).write(to: root.appendingPathComponent("config.json"))
        let settings = self.makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        #expect(settings.claudeSwapEnabled)
        #expect(settings.claudeSwapShowSingleAccount)
        #expect(!settings.claudeSwapExecutablePath.isEmpty)
        #expect(settings.multiAccountMenuLayout == .stacked)
        #expect(settings.mergedOverviewAllAccounts)
        let store = UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        store.errors[.claude] = "Claude OAuth token expired, but background repair is suppressed"
        store.claudeSwapAccountSnapshots = ClaudeSwapAccountProjection.accountSnapshots(from: .init(
            activeAccountNumber: 1, accounts: Array(self.list().accounts.prefix(count))))
        #expect(store.menuBarSnapshot(for: .claude)?.primary?.usedPercent == 25)
        #expect(store.menuBarSnapshot(for: .claude)?.secondary?.usedPercent == 60)
        let rows = store.mergedOverviewRows(for: [.claude])
        #expect(rows.count == count)
        #expect(rows.compactMap(\.model?.email) == expected)
        #expect(rows.allSatisfy { $0.model?.subtitleStyle != .error })
        for account in store.claudeSwapPresentationAccounts {
            let model = store.menuCardModel(for: .claude, context: ClaudeSwapAccountMenuDisplay.cardContext(
                for: account, planLabel: nil, adapterError: nil, switchError: nil))
            #expect(model.subtitleStyle != .error)
            #expect(model.metrics.count == 2)
        }
        self.assertClaudeMenuOmitsAmbientErrors(store: store, expectedCardCount: count)
        settings.claudeSwapEnabled = false
        settings.claudeSwapShowSingleAccount = false
        settings.multiAccountMenuLayout = .segmented
        settings.mergedOverviewAllAccounts = false
        #expect(settings.claudeSwapEnabled)
        #expect(settings.claudeSwapShowSingleAccount)
        #expect(store.claudeSwapPresentationAccounts.count == count)
        #expect(settings.multiAccountMenuLayout == .segmented)
        #expect(!settings.mergedOverviewAllAccounts)
        try settings.configStore.save(settings.configSnapshot)
        let reloaded = self.makeSettings(root: root)
        defer { reloaded.configFileWatcher?.stop() }
        #expect(reloaded.claudeSwapEnabled)
        #expect(reloaded.claudeSwapShowSingleAccount)
    }

    private func assertClaudeMenuOmitsAmbientErrors(store: UsageStore, expectedCardCount: Int) {
        let settings = store.settings
        settings.providerDetectionCompleted = true
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = false
        enableTestProviders([.claude], settings: settings)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: AccountInfo(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: testStatusBar(),
            menuCardRenderingEnabled: false,
            menuRefreshEnabled: false)
        defer { controller.releaseStatusItemsForTesting() }
        let menu = controller.makeMenu(for: .claude)
        controller.menuWillOpen(menu)
        let cardIDs = menu.items.compactMap { $0.representedObject as? String }.filter { $0.hasPrefix("menuCard-") }
        #expect(cardIDs.count == expectedCardCount)
        func titles(in menu: NSMenu) -> [String] {
            menu.items.flatMap { [$0.title] + ($0.submenu.map { titles(in: $0) } ?? []) }
        }
        let visibleTitles = titles(in: menu).joined(separator: "\n")
        #expect(!visibleTitles.contains("OAuth token expired"))
        #expect(!visibleTitles.contains("background repair is suppressed"))
        #expect(!visibleTitles.contains("Usage unavailable."))
        controller.menuDidClose(menu)
    }

    @Test(arguments: [ClaudeSwapUsageStatus.unavailable, .init(rawValue: "http-429")])
    func `unavailable slots retain usage only for the same owner`(status: ClaudeSwapUsageStatus) {
        let now = Date(timeIntervalSince1970: 1_782_000_000)
        let previous = ClaudeSwapAccountProjection.accountSnapshots(from: self.list(), now: now)
        let unavailable = ClaudeSwapAccountList(activeAccountNumber: 1, accounts: [
            ClaudeSwapAccountRow(
                number: 1,
                email: "one@example.com",
                isActive: true,
                usageStatus: status,
                fiveHour: nil,
                sevenDay: nil),
            ClaudeSwapAccountRow(
                number: 2,
                email: "replacement@example.com",
                isActive: false,
                usageStatus: status,
                fiveHour: nil,
                sevenDay: nil),
        ])
        let rows = ClaudeSwapAccountProjection.accountSnapshots(from: unavailable, previousAccounts: previous, now: now)
        #expect(rows[0].usesLastKnownUsage)
        #expect(rows[0].snapshot?.primary?.usedPercent == 25)
        #expect(rows[0].snapshot?.secondary?.usedPercent == 60)
        #expect(rows[1].snapshot == nil)
    }

    @Test
    func `token account menu names use config labels without changing credentials`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID()
        try Data("""
        {"version":1,"providers":[{"id":"opencodego","tokenAccounts":{"version":1,"activeIndex":0,"accounts":[
          {"id":"\(id)","label":"legacy@example.com","token":"fixture","addedAt":0}
        ]}}],"accounts":[{"accountKey":"go-1","provider":"opencodego","label":"OpenCode Go (Gmail)",
          "source":{"kind":"token-account","id":"\(id.uuidString.lowercased())"}}]}
        """.utf8).write(to: root.appendingPathComponent("config.json"))
        let settings = self.makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        #expect(settings.tokenAccounts(for: .opencodego).first.map {
            settings.accountLabel(for: .opencodego, tokenAccount: $0).displayName
        } == "OpenCode Go (Gmail)")
        settings.setActiveTokenAccountIndex(0, for: .opencodego)
        #expect(settings.configSnapshot.providerConfig(for: .opencodego)?.tokenAccounts?.accounts.first?.label
            == "legacy@example.com")
    }

    @Test
    func `mapped cards keep every token and managed Grok account with their own usage`() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = self.makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        settings.usageBarsShowUsed = true
        let tokens = (1...8).map { index in
            ProviderTokenAccount(
                id: UUID(),
                label: "legacy-\(index)@example.com",
                token: "fixture-\(index)",
                addedAt: 0,
                lastUsed: nil)
        }
        settings.updateProviderConfig(provider: .opencodego) {
            $0.tokenAccounts = .init(version: 1, accounts: tokens, activeIndex: 0)
        }
        let grokIDs = [UUID(), UUID()]
        let tokenMappings = tokens.enumerated().map { index, account in
            AccountMapping(
                accountKey: AccountKey(rawValue: "go-\(index)")!,
                provider: .opencodego,
                label: "OpenCode Go (\(index))",
                source: .init(kind: .tokenAccount, id: account.id.uuidString))
        }
        let grokMappings = grokIDs.enumerated().map { index, id in
            AccountMapping(
                accountKey: AccountKey(rawValue: "grok-\(index)")!,
                provider: .grok,
                label: index == 0 ? "Grok (Proton)" : "Grok (Gmail)",
                source: .init(kind: .grokManaged, id: id.uuidString))
        }
        settings.agentBarAccountLabels = AgentBarAccountLabels(accounts: tokenMappings + grokMappings)
        let store = UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        for (index, account) in settings.tokenAccounts(for: .opencodego).enumerated() {
            store.cacheTokenAccountSnapshot(
                provider: .opencodego,
                account: account,
                snapshot: self.usage(percent: Double(index + 1)),
                sourceLabel: "fixture")
        }
        for (index, id) in grokIDs.enumerated() {
            store.grokManagedAccountSnapshots[id.uuidString.lowercased()] = .init(
                id: .init(source: "grok-managed", opaqueID: id.uuidString.lowercased()),
                provider: .grok,
                displayLabel: "legacy@example.com",
                isActive: false,
                snapshot: self.usage(percent: Double(20 + index)),
                error: nil,
                sourceLabel: "fixture")
        }
        let tokensRows = store.mappedAccountMenuRows(for: .opencodego)
        #expect(tokensRows.count == 8)
        #expect(tokensRows.compactMap(\.model?.email) == (0...7).map { "OpenCode Go (\($0))" })
        #expect(tokensRows.compactMap { $0.model?.metrics.first?.percent } == (1...8).map(Double.init))
        #expect(store.limitedTokenAccounts(settings.tokenAccounts(for: .opencodego), selected: tokens[0]).count == 8)
        let grokRows = store.mappedAccountMenuRows(for: .grok)
        #expect(grokRows.compactMap(\.model?.email) == ["Grok (Proton)", "Grok (Gmail)"])
        #expect(grokRows.compactMap { $0.model?.metrics.first?.percent } == [20, 21])
        store.grokManagedAccountSnapshots = [:]
        #expect(store.mappedAccountMenuRows(for: .grok).count == 2)
        #expect(store.mappedAccountMenuRows(for: .grok).allSatisfy { $0.model?.metrics.isEmpty == true })
    }

    func usage(percent: Double) -> UsageSnapshot {
        UsageSnapshot(
            primary: .init(usedPercent: percent, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: .init(usedPercent: percent + 10, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            updatedAt: Date())
    }

    private func list() -> ClaudeSwapAccountList {
        ClaudeSwapAccountList(activeAccountNumber: 1, accounts: (1...2).map { slot in
            ClaudeSwapAccountRow(
                number: slot,
                email: slot == 1 ? "one@example.com" : "two@example.com",
                alias: "work",
                isActive: slot == 1,
                usageStatus: .ok,
                fiveHour: .init(usedPercent: 25, resetsAt: nil),
                sevenDay: .init(usedPercent: 60, resetsAt: nil))
        })
    }

    func makeSettings(root: URL) -> SettingsStore {
        SettingsStore(
            userDefaults: InMemoryUserDefaults(),
            configStore: CodexBarConfigStore(fileURL: root.appendingPathComponent("config.json")),
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore(),
            codexCookieStore: InMemoryCookieHeaderStore(),
            claudeCookieStore: InMemoryCookieHeaderStore(),
            cursorCookieStore: InMemoryCookieHeaderStore(),
            opencodeCookieStore: InMemoryCookieHeaderStore(),
            factoryCookieStore: InMemoryCookieHeaderStore(),
            minimaxCookieStore: InMemoryMiniMaxCookieStore(),
            minimaxAPITokenStore: InMemoryMiniMaxAPITokenStore(),
            kimiTokenStore: InMemoryKimiTokenStore(),
            augmentCookieStore: InMemoryCookieHeaderStore(),
            ampCookieStore: InMemoryCookieHeaderStore(),
            copilotTokenStore: InMemoryCopilotTokenStore(),
            tokenAccountStore: InMemoryTokenAccountStore(fileURL: root.appendingPathComponent("accounts.json")),
            antigravityOAuthCredentialsStore: AntigravityOAuthCredentialsStore(
                fileURL: root.appendingPathComponent("antigravity.json")),
            keychainAccessPolicy: SettingsStoreKeychainAccessPolicy(
                setDisabled: { _ in }, isExplicitlyDisabled: { false }),
            performInitialProviderDetection: false)
    }
}
