import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct AgentBarMappedAccountRefreshTests {
    @Test func `native Claude refresh retains the exact live account and age while paused`() async throws {
        try await ClaudeNativeRefreshTests()
            .`app manual refresh discovers identity during backoff and retains the measured age`()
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
