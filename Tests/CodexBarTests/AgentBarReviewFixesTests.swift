import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct AgentBarReviewFixesTests {
    @Test
    func `mapped live cards expose their own usage while undiscovered sources remain neutral`() {
        self.withStore { store in
            store.settings.usageBarsShowUsed = true
            store.settings.agentBarAccountLabels = .init(accounts: [
                self.mapping(.grok, .grokSystem, "live", "Grok (Proton)"),
                self.mapping(.opencodego, .opencodegoAmbient, "ambient", "OpenCode Go (Gmail)"),
                self.mapping(.grok, .grokManaged, UUID().uuidString, "Grok (Missing)"),
                self.mapping(.opencodego, .tokenAccount, UUID().uuidString, "Go (Missing)"),
            ])
            store.snapshots[.grok] = AgentBarAccountMenuTests().usage(percent: 23)
            store.snapshots[.opencodego] = AgentBarAccountMenuTests().usage(percent: 47)
            for (provider, label, percent) in [
                (UsageProvider.grok, "Grok (Proton)", 23.0),
                (.opencodego, "OpenCode Go (Gmail)", 47.0),
            ] {
                let menu = store.mappedAccountMenuRows(for: provider)
                let overview = store.mergedOverviewRows(for: [provider.instanceID])
                #expect(menu.first?.model?.email == label)
                #expect(menu.first?.model?.metrics.map(\.percent) == [percent, percent + 10])
                #expect(overview.first?.model?.metrics.map(\.percent) == [percent, percent + 10])
                if provider == .grok {
                    #expect(menu.last?.model?.subtitleStyle == .info)
                    #expect(menu.last?.model?.subtitleText == L("No usage fetched yet"))
                } else {
                    #expect(menu.last?.model?.subtitleStyle == .error)
                }
            }
        }
    }

    @Test
    func `unmapped tokens survive mapped rows without borrowing mapped usage`() {
        self.withStore { store in
            store.settings.addTokenAccount(provider: .opencodego, label: "Unmapped", token: "fixture-a")
            store.settings.addTokenAccount(provider: .opencodego, label: "Original", token: "fixture-b")
            let accounts = store.settings.tokenAccounts(for: .opencodego)
            store.settings.agentBarAccountLabels = .init(accounts: [
                self.mapping(.opencodego, .tokenAccount, accounts[1].id.uuidString, "OpenCode Go (Gmail)"),
            ])
            for (index, account) in accounts.enumerated() {
                store.cacheTokenAccountSnapshot(
                    provider: .opencodego,
                    account: account,
                    snapshot: AgentBarAccountMenuTests().usage(percent: Double(index + 1)),
                    sourceLabel: "fixture")
            }
            let rows = store.mergedOverviewRows(for: [.opencodego])
            #expect(rows.count == 2)
            #expect(Set(rows.compactMap(\.model?.email)) == ["Unmapped", "OpenCode Go (Gmail)"])
        }
    }

    @Test
    func `Grok config name overrides payload email in menu overview and selected token pill`() {
        self.withStore { store in
            store.settings.addTokenAccount(provider: .grok, label: "Stored", token: "fixture")
            let account = store.settings.tokenAccounts(for: .grok)[0]
            store.settings.agentBarAccountLabels = .init(accounts: [
                self.mapping(.grok, .tokenAccount, account.id.uuidString, "Grok (Gmail)"),
            ])
            let snapshot = UsageSnapshot(
                primary: .init(
                    usedPercent: 21,
                    windowMinutes: 300,
                    resetsAt: nil,
                    resetDescription: nil),
                secondary: nil,
                updatedAt: Date(),
                identity: .init(
                    providerID: .grok,
                    accountEmail: "owner@example.com",
                    accountOrganization: nil,
                    loginMethod: nil))
            store.cacheTokenAccountSnapshot(
                provider: .grok,
                account: account,
                snapshot: snapshot,
                sourceLabel: "fixture")
            store.snapshots[.grok] = snapshot
            #expect(store.mappedAccountMenuRows(for: .grok).first?.model?.email == "Grok (Gmail)")
            #expect(store.mergedOverviewRows(for: [.grok]).first?.model?.email == "Grok (Gmail)")
            #expect(store.menuCardModel(for: .grok).email == "Grok (Gmail)")
            #expect(store.settings.accountLabel(for: .grok, tokenAccount: account).displayName == "Grok (Gmail)")
        }
    }

    @Test
    func `mapping defaults are scoped and explicit preferences win across mapping changes`() {
        self.withStore { store in
            let settings = store.settings
            #expect(settings.multiAccountMenuLayout == .segmented)
            #expect(!settings.mergedOverviewAllAccounts)
            #expect(!settings.showAllTokenAccountsInMenu)
            settings.agentBarAccountLabels = .init(accounts: [self.mapping(.grok, .grokSystem, "live", "Live")])
            #expect(settings.multiAccountMenuLayout == .stacked)
            #expect(settings.mergedOverviewAllAccounts)
            settings.multiAccountMenuLayout = .segmented
            settings.mergedOverviewAllAccounts = false
            #expect(settings.multiAccountMenuLayout == .segmented)
            #expect(!settings.mergedOverviewAllAccounts)
            settings.agentBarAccountLabels = .init()
            #expect(settings.multiAccountMenuLayout == .segmented)
        }
    }

    @Test
    func `one mapped token adds only its own slot beyond the normal fetch budget`() {
        self.withStore { store in
            for index in 0..<10 {
                store.settings.addTokenAccount(
                    provider: .opencodego,
                    label: "Account \(index)",
                    token: "fixture-\(index)")
            }
            let accounts = store.settings.tokenAccounts(for: .opencodego)
            store.settings.agentBarAccountLabels = .init(accounts: [
                self.mapping(.opencodego, .tokenAccount, accounts[8].id.uuidString, "Mapped"),
            ])
            let limited = store.limitedTokenAccounts(accounts, selected: accounts[9])
            #expect(limited.count == UsageStore.tokenAccountMenuSnapshotLimit + 1)
            #expect(limited.contains { $0.id == accounts[8].id })
            #expect(limited.contains { $0.id == accounts[9].id })
        }
    }

    @Test
    func `missing managed Grok account publishes an error and removes old records`() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = AgentBarAccountMenuTests().makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        let store = UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let id = UUID().uuidString.lowercased()
        settings.agentBarAccountLabels = .init(accounts: [self.mapping(.grok, .grokManaged, id, "Missing")])
        store.grokManagedAccountsLoader = { [] }
        await store.refreshMappedGrokAccounts(generation: nil)
        #expect(store.grokManagedAccountSnapshots[id]?.error != nil)
        #expect(store.mappedAccountMenuRows(for: .grok).first?.model?.subtitleStyle == .error)
        settings.agentBarAccountLabels = .init()
        await store.refreshMappedGrokAccounts(generation: nil)
        #expect(store.grokManagedAccountSnapshots.isEmpty)
    }

    @Test
    func `managed Grok refresh overlaps fetches and discards obsolete generations`() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = AgentBarAccountMenuTests().makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        let store = UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let accounts = (0..<3).map { index in
            ManagedGrokAccount(
                id: UUID(),
                email: "owner\(index)@example.com",
                userID: "owner\(index)",
                managedHomePath: "/fixture/\(index)",
                createdAt: 0,
                updatedAt: 0,
                lastAuthenticatedAt: nil)
        }
        settings.agentBarAccountLabels = .init(accounts: accounts.map {
            self.mapping(.grok, .grokManaged, $0.id.uuidString, $0.email)
        })
        store.grokManagedAccountsLoader = { accounts }
        let probe = AgentBarFetchConcurrencyProbe()
        store.grokManagedAccountFetcher = { _, _ in
            await probe.fetch()
        }
        await store.refreshMappedGrokAccounts(generation: nil)
        #expect(await probe.peak > 1)
        #expect(store.grokManagedAccountSnapshots.count == 3)
        let before = store.grokManagedAccountSnapshots
        store.grokManagedAccountsLoader = { throw CancellationError() }
        await store.refreshMappedGrokAccounts(generation: UInt64.max)
        #expect(store.grokManagedAccountSnapshots.keys.sorted() == before.keys.sorted())
        #expect(store.grokManagedAccountSnapshots.values.allSatisfy { $0.error == before[$0.id.opaqueID]?.error })
        let cancelled = Task { @MainActor in
            await store.refreshMappedGrokAccounts(generation: nil)
        }
        cancelled.cancel()
        await cancelled.value
        #expect(store.grokManagedAccountSnapshots.values.allSatisfy { $0.error == before[$0.id.opaqueID]?.error })
    }

    @Test
    func `Claude retained card ignores retired adapter errors and marks elapsed session as stale`() {
        self.withStore { store in
            store.settings.usageBarsShowUsed = true
            let now = Date()
            let snapshot = UsageSnapshot(
                primary: .init(
                    usedPercent: 31,
                    windowMinutes: 300,
                    resetsAt: now.addingTimeInterval(-60),
                    resetDescription: nil),
                secondary: .init(
                    usedPercent: 57,
                    windowMinutes: 10080,
                    resetsAt: now.addingTimeInterval(3600),
                    resetDescription: nil),
                updatedAt: now.addingTimeInterval(-7200))
            let account = ProviderAccountUsageSnapshot(
                id: .init(source: "claude-swap", opaqueID: "2"),
                provider: .claude,
                displayLabel: "Claude (Gmail)",
                isActive: false,
                usesLastKnownUsage: true,
                usageIsTemporarilyUnavailable: true,
                snapshot: snapshot,
                error: "Usage unavailable.",
                sourceLabel: "claude-swap")
            let model = store.menuCardModel(for: .claude, context: ClaudeSwapAccountMenuDisplay.cardContext(
                for: account, planLabel: nil, adapterError: "Adapter failed", switchError: nil))
            #expect(model.subtitleStyle == .info)
            #expect(!model.subtitleText.contains("Adapter failed"))
            #expect(!model.subtitleText.contains("Usage unavailable."))
            #expect(model.lastKnownUsageText != nil)
            #expect(model.metrics.map(\.percent) == [31, 57])
            #expect(model.metrics.first?.resetText == L("Stale · reset elapsed"))
            #expect(model.metrics.first?.statusText == nil)
        }
    }

    @Test
    func `loader failures replace records without retaining removed mappings`() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = AgentBarAccountMenuTests().makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        let store = UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        let old = UUID().uuidString.lowercased()
        let current = UUID().uuidString.lowercased()
        store.grokManagedAccountSnapshots[old] = .init(
            id: .init(source: "grok-managed", opaqueID: old),
            provider: .grok,
            displayLabel: "Removed",
            isActive: false,
            snapshot: nil,
            error: "Previous",
            sourceLabel: "fixture")
        settings.agentBarAccountLabels = .init(accounts: [self.mapping(.grok, .grokManaged, current, "Current")])
        store.grokManagedAccountsLoader = { throw CocoaError(.fileReadCorruptFile) }
        await store.refreshMappedGrokAccounts(generation: nil)
        #expect(Set(store.grokManagedAccountSnapshots.keys) == [current])
        #expect(store.grokManagedAccountSnapshots[current]?.error != nil)
    }

    @Test
    func `external mapping and provider edits update labels and schedule work`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("config.json")
        try Data("""
        {"version":1,"providers":[],"accounts":[{"accountKey":"grok-1","provider":"grok","label":"First",
        "source":{"kind":"grok-system","id":"live"}}]}
        """.utf8).write(to: url)
        let settings = AgentBarAccountMenuTests().makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        let initial = settings.backgroundWorkSettingsRevision
        try Data("""
        {"version":1,"providers":[],"accounts":[{"accountKey":"grok-1","provider":"grok","label":"Renamed",
        "source":{"kind":"grok-system","id":"live"}}]}
        """.utf8).write(to: url)
        settings.reloadConfig(reason: "fixture")
        #expect(settings.agentBarAccountLabels.label(provider: .grok, source: .grokSystem, id: "live") == "Renamed")
        #expect(settings.backgroundWorkSettingsRevision > initial)
        let renamed = settings.backgroundWorkSettingsRevision
        try Data("""
        {"version":1,"providers":[{"id":"grok","source":"oauth"}],"accounts":[
        {"accountKey":"grok-1","provider":"grok","label":"Renamed","source":{"kind":"grok-system","id":"live"}}]}
        """.utf8).write(to: url)
        settings.reloadConfig(reason: "fixture")
        #expect(settings.backgroundWorkSettingsRevision > renamed)
    }

    @Test
    func `ambient mapping cannot borrow the selected token account usage`() {
        self.withStore { store in
            store.settings.addTokenAccount(provider: .opencodego, label: "Saved", token: "fixture")
            store.settings.agentBarAccountLabels = .init(accounts: [
                self.mapping(.opencodego, .opencodegoAmbient, "default", "Ambient"),
            ])
            store.snapshots[.opencodego] = AgentBarAccountMenuTests().usage(percent: 99)
            let card = store.mappedAccountMenuRows(for: .opencodego).first?.model
            #expect(card?.metrics.isEmpty == true)
            #expect(card?.subtitleStyle == .info)
            #expect(card?.subtitleText == L("No usage fetched yet"))
        }
    }

    @Test
    func `ambient mapping rejects a removed token account cache until ambient refresh`() {
        self.withStore { store in
            store.settings.addTokenAccount(provider: .opencodego, label: "Saved", token: "fixture")
            let account = store.settings.tokenAccounts(for: .opencodego)[0]
            store.cacheTokenAccountSnapshot(
                provider: .opencodego,
                account: account,
                snapshot: AgentBarAccountMenuTests().usage(percent: 99),
                sourceLabel: "fixture")
            store.activateCachedTokenAccountSnapshot(provider: .opencodego, accountID: account.id)
            store.settings.removeTokenAccount(provider: .opencodego, accountID: account.id)
            store.settings.agentBarAccountLabels = .init(accounts: [
                self.mapping(.opencodego, .opencodegoAmbient, "default", "Ambient"),
            ])
            let card = store.mappedAccountMenuRows(for: .opencodego).first?.model
            #expect(card?.metrics.isEmpty == true)
            #expect(card?.subtitleStyle == .info)
            #expect(card?.subtitleText == L("No usage fetched yet"))
        }
    }

    func mapping(
        _ provider: AccountProvider,
        _ source: AccountSourceKind,
        _ id: String,
        _ label: String) -> AccountMapping
    {
        .init(
            accountKey: AccountKey(rawValue: "account-" + String(id.lowercased().prefix(24)))!,
            provider: provider,
            label: label,
            source: .init(kind: source, id: id))
    }

    func withStore(_ body: (UsageStore) throws -> Void) rethrows {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = AgentBarAccountMenuTests().makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        let store = UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        try body(store)
    }
}

private actor AgentBarFetchConcurrencyProbe {
    var active = 0
    var peak = 0

    func fetch() async -> ProviderFetchOutcome {
        self.active += 1
        self.peak = max(self.peak, self.active)
        try? await Task.sleep(for: .milliseconds(30))
        self.active -= 1
        return .init(result: .failure(NSError(domain: "fixture", code: 1)), attempts: [])
    }
}

@MainActor
extension CodexAccountScopedRefreshTests {
    @Test
    func `mapped Codex cards and pills use config names and preserve unmapped accounts`() async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: false, count: 3) { store, _, accounts in
            store.settings.usageBarsShowUsed = true
            store.settings
                .agentBarAccountLabels = .init(accounts: accounts.prefix(2).enumerated().map { index, account in
                    AgentBarReviewFixesTests().mapping(
                        .codex,
                        .codexManaged,
                        account.storedAccountID!.uuidString,
                        index == 0 ? "Codex (CodeWalnut)" : "Codex (Gmail)")
                })
            store.settings.mergedOverviewAllAccounts = true
            let menuRows = store.mappedAccountMenuRows(for: .codex)
            let overview = store.mergedOverviewRows(for: [.codex])
            #expect(menuRows.count == 3)
            #expect(overview.count == 3)
            for (index, expected) in ["Codex (CodeWalnut)", "Codex (Gmail)"].enumerated() {
                let account = accounts[index]
                let record = store.codexAccountSnapshots.first { $0.id == account.id }
                #expect(store.codexAccountMenuCardModel(for: account, accountSnapshot: record)?.email == expected)
                #expect(menuRows[index].model?.email == expected)
                #expect(overview[index].model?.email == expected)
                #expect(CodexAccountSwitcherLabeling.label(
                    for: account,
                    ordinal: index + 1,
                    hidePersonalInfo: false,
                    accountLabels: store.settings.agentBarAccountLabels) == expected)
                #expect(menuRows[index].model?.metrics.first?.percent == record?.snapshot?.primary?.usedPercent)
            }
        }
    }
}
