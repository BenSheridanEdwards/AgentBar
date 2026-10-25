import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct AgentBarMappedAccountRefreshTests {
    @Test
    func `mapped Claude token Overview rows surface batch failure only for missing records`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = AgentBarAccountMenuTests().makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        let accounts = (1...2).map { index in
            ProviderTokenAccount(
                id: UUID(), label: "Fixture \(index)", token: "sk-ant-oat-fixture-\(index)", addedAt: 0, lastUsed: nil)
        }
        settings.updateProviderConfig(provider: .claude) {
            $0.tokenAccounts = .init(version: 1, accounts: accounts, activeIndex: 0)
        }
        settings.claudeSwapEnabled = false
        settings.mergedOverviewAllAccounts = true
        settings.agentBarAccountLabels = .init(accounts: accounts.map {
            AgentBarReviewFixesTests().mapping(.claude, .tokenAccount, $0.id.uuidString, $0.label)
        })
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        store.errors[.claude] = "Fixture provider failure"
        store.accountSnapshots[.claude] = [.init(
            account: accounts[1],
            snapshot: AgentBarAccountMenuTests().usage(percent: 25),
            error: nil,
            sourceLabel: "oauth",
            cacheKey: store.tokenAccountSnapshotCacheKey(provider: .claude, account: accounts[1]))]

        let rows = store.mergedOverviewRows(for: [.claude])
        #expect(rows.count == 2)
        let missing = try #require(rows.first { $0.accountID == accounts[0].id.uuidString }?.model)
        #expect(missing.subtitleText == "Fixture provider failure")
        #expect(missing.subtitleStyle == .error)
        let succeeded = try #require(rows.first { $0.accountID == accounts[1].id.uuidString }?.model)
        #expect(succeeded.subtitleStyle == .info)
        #expect(!succeeded.subtitleText.contains("Fixture provider failure"))
        #expect(!succeeded.metrics.isEmpty)

        // A provider-level deadline belongs only to the selected credential observed by that refresh.
        store.accountSnapshots[.claude] = []
        let retryAt = Date(timeIntervalSince1970: 2_900_000_000)
        store.recordClaudeUsageBackoff(
            provider: .claude,
            error: ClaudeOAuthFetchError.rateLimited(retryAfter: retryAt),
            accountID: accounts[0].id)
        let blockedRows = store.mergedOverviewRows(for: [.claude])
        let selected = try #require(blockedRows.first { $0.accountID == accounts[0].id.uuidString }?.model)
        #expect(selected.subtitleStyle == .info)
        #expect(selected.subtitleText == ClaudeUsageBackoffPresentation.message(
            retryAt: retryAt, hasUsage: false, now: retryAt.addingTimeInterval(-1)))
        let unselected = try #require(blockedRows.first { $0.accountID == accounts[1].id.uuidString }?.model)
        #expect(unselected.subtitleText == "Fixture provider failure")
        #expect(unselected.subtitleStyle == .error)

        store.claudeUsageRetryTokenAccountID = accounts[1].id
        let mismatchedRows = store.mergedOverviewRows(for: [.claude])
        #expect(mismatchedRows.allSatisfy { $0.model?.subtitleStyle == .error })
        #expect(mismatchedRows.allSatisfy { $0.model?.subtitleText == "Fixture provider failure" })
    }

    @Test(CodexCredentialFixtures())
    func `mapped Codex cards surface a provider failure before any account result exists`() async throws {
        try await CodexAccountScopedRefreshTests().withSelectedAccountRetentionFixture(sameEmail: false)
            { store, _, accounts in
                let account = accounts[0]
                store.settings.agentBarAccountLabels = try .init(accounts: [
                    AgentBarReviewFixesTests().mapping(
                        .codex, .codexManaged, #require(account.storedAccountID).uuidString, "Mapped"),
                ])
                store.codexAccountSnapshots = []
                store.errors[.codex] = "Fixture provider failure"
                let model = try #require(store.mappedAccountMenuRows(for: .codex).first?.model)
                #expect(model.subtitleText == "Fixture provider failure")
                #expect(model.subtitleStyle == .error)
            }
    }

    @Test
    func `mapped token cards surface a provider failure before any account result exists`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = AgentBarAccountMenuTests().makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        let account = ProviderTokenAccount(
            id: UUID(), label: "Fixture", token: "fixture", addedAt: 0, lastUsed: nil)
        settings.updateProviderConfig(provider: .opencodego) {
            $0.tokenAccounts = .init(version: 1, accounts: [account], activeIndex: 0)
        }
        settings.agentBarAccountLabels = .init(accounts: [
            AgentBarReviewFixesTests().mapping(.opencodego, .tokenAccount, account.id.uuidString, "Mapped"),
        ])
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        store.errors[.opencodego] = "Fixture provider failure"
        let model = try #require(store.mappedAccountMenuRows(for: .opencodego).first?.model)
        #expect(model.subtitleText == "Fixture provider failure")
        #expect(model.subtitleStyle == .error)
    }

    @Test
    func `managed Grok distinguishes pending discovery from a confirmed missing account`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = AgentBarAccountMenuTests().makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        settings.agentBarAccountLabels = .init(accounts: [
            AgentBarReviewFixesTests().mapping(.grok, .grokManaged, UUID().uuidString, "Managed"),
        ])
        self.expectPending(store.mappedAccountMenuRows(for: .grok).first?.model)
        store.grokManagedAccountsLoader = { [] }
        await store.refreshMappedGrokAccounts(generation: nil)
        let missing = try #require(store.mappedAccountMenuRows(for: .grok).first?.model)
        #expect(missing.subtitleText == L("Mapped account was not found."))
        #expect(missing.subtitleStyle == .error)

        settings.agentBarAccountLabels = .init(accounts: [
            AgentBarReviewFixesTests().mapping(.grok, .grokManaged, UUID().uuidString, "Replacement"),
        ])
        self.expectPending(store.mappedAccountMenuRows(for: .grok).first?.model)
        store.clearProviderRuntimeState(.grok)
        self.expectPending(store.mappedAccountMenuRows(for: .grok).first?.model)
    }

    @Test(CodexCredentialFixtures())
    func `mapped Codex cards wait for discovery and preserve failures after refresh`() async throws {
        try await CodexAccountScopedRefreshTests().withSelectedAccountRetentionFixture(sameEmail: false)
            { store, _, accounts in
                let account = accounts[0]
                store.settings.agentBarAccountLabels = try .init(accounts: [
                    AgentBarReviewFixesTests().mapping(
                        .codex, .codexManaged, #require(account.storedAccountID).uuidString, "Mapped"),
                    AgentBarReviewFixesTests().mapping(.codex, .codexManaged, UUID().uuidString, "Missing"),
                ])
                store.codexAccountSnapshots = []
                let projection = store.settings.cachedCodexAccountMenuProjection
                store.settings.cachedCodexAccountMenuProjection = nil
                for row in store.mappedAccountMenuRows(for: .codex) {
                    self.expectPending(row.model)
                }
                store.settings.cachedCodexAccountMenuProjection = projection
                let discovered = store.mappedAccountMenuRows(for: .codex)
                self.expectPending(discovered[0].model)
                self.expectPending(store.codexAccountMenuCardModel(for: account, accountSnapshot: nil))
                #expect(discovered[1].model?.subtitleText == L("Mapped account was not found."))
                #expect(discovered[1].model?.subtitleStyle == .error)

                let failure = CodexAccountUsageSnapshot(
                    account: account, snapshot: nil, error: "Fixture fetch failed", sourceLabel: "fixture")
                store.codexAccountSnapshots = [failure]
                #expect(store.mappedAccountMenuRows(for: .codex)[0].model?.subtitleStyle == .error)
                #expect(store.codexAccountMenuCardModel(for: account, accountSnapshot: failure)?
                    .subtitleStyle == .error)
                store.clearProviderRuntimeState(.codex)
                self.expectPending(store.mappedAccountMenuRows(for: .codex)[0].model)
            }
    }

    @Test(CodexCredentialFixtures())
    func `unmapped Codex cards beyond the fetch limit explain their missing usage`() async throws {
        let count = UsageStore.tokenAccountMenuSnapshotLimit + 3
        try await CodexAccountScopedRefreshTests().withSelectedAccountRetentionFixture(
            sameEmail: false, count: count)
        { store, _, accounts in
            let mapped = try #require(accounts.last?.storedAccountID)
            store.settings.agentBarAccountLabels = .init(accounts: [
                AgentBarReviewFixesTests().mapping(.codex, .codexManaged, mapped.uuidString, "Mapped"),
            ])
            store.settings.multiAccountMenuLayout = .stacked
            let included = Set(store.limitedCodexVisibleAccounts(
                accounts, activeVisibleAccountID: accounts[0].id).map(\.id))
            store.codexAccountSnapshots = store.codexAccountSnapshots.filter { included.contains($0.id) }
            let excluded = accounts.filter { !included.contains($0.id) }
            #expect(!excluded.isEmpty)
            let rows = store.mappedAccountMenuRows(for: .codex)
            #expect(rows.count == count)
            for account in excluded {
                self.expectPending(rows.first { $0.accountID == account.id }?.model)
                self.expectPending(store.codexAccountMenuCardModel(for: account, accountSnapshot: nil))
            }
            withStatusItemControllerForTesting(
                store: store,
                settings: store.settings,
                fetcher: UsageFetcher(environment: [:]),
                account: AccountInfo(email: nil, plan: nil))
            { controller in
                #expect(controller.codexAccountMenuDisplay(for: .codex)?.accounts.count == count)
            }
        }
    }

    @Test
    func `late mapped results and errors update open menu readiness without a primary refresh`() {
        AgentBarReviewFixesTests().withStore { store in
            enableTestProviders([.grok, .opencodego], settings: store.settings)
            withStatusItemControllerForTesting(
                store: store,
                settings: store.settings,
                fetcher: UsageFetcher(environment: [:]),
                account: AccountInfo(email: nil, plan: nil))
            { controller in
                let initial = controller.menuAdjunctReadinessSignature()
                #expect(controller.menuAdjunctReadinessSignature() == initial)
                let id = UUID().uuidString
                func managed(error: String?) -> ProviderAccountUsageSnapshot {
                    .init(
                        id: .init(source: "grok-managed", opaqueID: id),
                        provider: .grok,
                        displayLabel: "Mapped",
                        isActive: false,
                        snapshot: nil,
                        error: error,
                        sourceLabel: "fixture")
                }
                store.grokManagedAccountSnapshots[id] = managed(error: "First failure")
                let failed = controller.menuAdjunctReadinessSignature()
                #expect(failed != initial)
                store.grokManagedAccountSnapshots[id] = managed(error: "Changed failure")
                let changed = controller.menuAdjunctReadinessSignature()
                #expect(changed != failed)
                store.mappedAmbientAccountSnapshots[.opencodego] = .init(
                    snapshot: AgentBarAccountMenuTests().usage(percent: 23),
                    error: nil,
                    sourceLabel: "fixture",
                    configRevision: store.settings.providerConfigRevision(for: .opencodego))
                let ambient = controller.menuAdjunctReadinessSignature()
                #expect(ambient != changed)
                #expect(controller.menuAdjunctReadinessSignature() == ambient)
                store.mappedAmbientAccountSnapshots.removeAll()
                let removedAmbient = controller.menuAdjunctReadinessSignature()
                #expect(removedAmbient != ambient)
                store.grokManagedAccountSnapshots.removeAll()
                #expect(controller.menuAdjunctReadinessSignature() != removedAmbient)
            }
        }
    }

    private func expectPending(_ model: UsageMenuCardView.Model?) {
        #expect(model?.metrics.isEmpty == true)
        #expect(model?.subtitleStyle == .info)
        #expect(model?.subtitleText == L("No usage fetched yet"))
    }
}
