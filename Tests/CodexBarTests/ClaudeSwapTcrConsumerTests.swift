import CodexBarCore
import CryptoKit
import Foundation
import Testing
@testable import CodexBar

/// tcr accounts reach the same menu, privacy and widget consumers as claude-swap
/// accounts. Display badges use the native name; source identities and widget pins
/// written before native login observation keep their exact bytes.
@MainActor
struct ClaudeSwapTcrConsumerTests {
    private let now = Date(timeIntervalSince1970: 1_767_225_600)

    // MARK: Menu card source

    @Test
    func `legacy tcr cards use the native source name and keep the decorated label`() throws {
        let (settings, store) = self.makeStore()
        let accounts = try self.tcrAccounts()
        let carol = try #require(accounts.first { $0.id.opaqueID == "3" })
        #expect(carol.displayLabel == "carol@example.com (disabled)")

        let context = ClaudeSwapAccountMenuDisplay.cardContext(
            for: carol,
            planLabel: nil,
            adapterError: nil,
            switchError: nil)
        #expect(context.account?.sourceLabel == "Claude Code")

        settings.hidePersonalInfo = false
        let model = store.menuCardModel(for: .claude, context: context, now: self.now)
        #expect(model.email == carol.displayLabel)
    }

    @Test
    func `legacy slot cards use the native display source name`() throws {
        let accounts = try self.tcrAccounts(source: .claudeSwap)
        let context = ClaudeSwapAccountMenuDisplay.cardContext(
            for: accounts[0],
            planLabel: nil,
            adapterError: nil,
            switchError: nil)
        #expect(context.account?.sourceLabel == "Claude Code")
    }

    // MARK: Privacy labels

    @Test
    func `hide personal info gives tcr accounts their slot ordinal`() throws {
        let (settings, store) = self.makeStore()
        let accounts = try self.tcrAccounts()
        settings.hidePersonalInfo = true
        for account in accounts {
            let expected = "Account \(account.id.opaqueID)"
            #expect(ClaudeSwapAccountMenuDisplay.privacyOrdinal(for: account) != nil)
            #expect(ClaudeSwapAccountMenuDisplay.label(for: account, hidePersonalInfo: true) == expected)
            #expect(ClaudeSwapAccountMenuDisplay.label(for: account, hidePersonalInfo: false) == account.displayLabel)
            let context = ClaudeSwapAccountMenuDisplay.cardContext(
                for: account,
                planLabel: nil,
                adapterError: nil,
                switchError: nil)
            let model = store.menuCardModel(for: .claude, context: context, now: self.now)
            #expect(model.email == expected)
            #expect(!model.email.contains("@"))
        }
    }

    @Test
    func `an unknown source with a numeric slot still gets no ordinal`() {
        let account = ProviderAccountUsageSnapshot(
            id: ProviderAccountIdentity(source: "some-future-tool", opaqueID: "2"),
            provider: .claude,
            displayLabel: "private@example.com",
            isActive: false,
            snapshot: nil,
            error: nil,
            sourceLabel: "some-future-tool")
        #expect(ClaudeSwapAccountMenuDisplay.privacyOrdinal(for: account) == nil)
        #expect(ClaudeSwapAccountMenuDisplay.label(for: account, hidePersonalInfo: true).isEmpty)
    }

    // MARK: Widget pin identity

    @Test
    func `the same slot and email under claude-swap and tcr get different widget pins`() async throws {
        let swapPins = try await self.widgetPins(source: "claude-swap")
        let tcrPins = try await self.widgetPins(source: "tcr")
        #expect(swapPins.count == 1)
        #expect(tcrPins.count == 1)
        #expect(swapPins != tcrPins)
        #expect(tcrPins.allSatisfy { !$0.hasPrefix("claude/swap:") })
    }

    @Test
    func `claude-swap widget pins keep the exact bytes main writes`() async throws {
        // main builds `claude/swap:<slot>:<sha256(slot NUL lowercased email)>`; saved pins depend on it.
        let digest = SHA256.hash(data: Data("1\u{0}account1@example.invalid".utf8))
        let fingerprint = digest.map { String(format: "%02x", $0) }.joined()
        let swapPins = try await self.widgetPins(source: "claude-swap")
        #expect(swapPins == ["claude/swap:1:\(fingerprint)"])

        // The provider entry's quota owner uses the same key, so it splits by source the same way.
        let swap = self.account(source: "claude-swap", slot: "1", active: true)
        let tcr = self.account(source: "tcr", slot: "1", active: true)
        #expect(UsageStore.claudeSwapWidgetOwnerKey(for: swap) == "claude/swap:1:\(fingerprint)")
        #expect(UsageStore.claudeSwapWidgetOwnerKey(for: tcr) == "claude/tcr:1:\(fingerprint)")
        let unknown = self.account(source: "some-future-tool", slot: "1", active: true)
        #expect(UsageStore.claudeSwapWidgetOwnerKey(for: unknown) == nil)
    }

    // MARK: Helpers

    private func tcrAccounts(source: ClaudeSwapAccountSource = .tcr) throws -> [ProviderAccountUsageSnapshot] {
        let url = try #require(Bundle.module.url(
            forResource: "tcr-list-v1",
            withExtension: "json",
            subdirectory: "Fixtures/Providers/Claude"))
        let list = try ClaudeSwapListParser.parse(Data(contentsOf: url))
        return ClaudeSwapAccountProjection.accountSnapshots(from: list, source: source, now: self.now)
    }

    private func widgetPins(source: String) async throws -> [String] {
        let (settings, store) = self.makeStore()
        settings.accountWidgetsEnabled = true
        store.claudeSwapAccountSnapshots = [self.account(source: source, slot: "1", active: true)]
        var saved: WidgetSnapshot?
        store._test_widgetSnapshotSaveOverride = { saved = $0 }
        defer { store._test_widgetSnapshotSaveOverride = nil }
        store.persistWidgetSnapshot(reason: "tcr-consumer-pins")
        await store.widgetSnapshotPersistTask?.value
        let snapshot = try #require(saved)
        return snapshot.accounts.filter { $0.provider == .claude }.map(\.id)
    }

    @Test func `native login discards responses from the previous identity`() async throws {
        try await ClaudeNativePresentationTests()
            .`older refresh cannot bind or publish the previous login after a newer observation`()
    }

    private func account(source: String, slot: String, active: Bool) -> ProviderAccountUsageSnapshot {
        ProviderAccountUsageSnapshot(
            id: ProviderAccountIdentity(source: source, opaqueID: slot),
            provider: .claude,
            displayLabel: "Account \(slot)",
            accountEmail: "account\(slot)@example.invalid",
            isActive: active,
            snapshot: UsageSnapshot(
                primary: RateWindow(usedPercent: 20, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: self.now),
            error: nil,
            sourceLabel: source)
    }

    private func makeStore() -> (SettingsStore, UsageStore) {
        let settings = testSettingsStore(
            suiteName: "ClaudeSwapTcrConsumerTests",
            userDefaults: InMemoryUserDefaults(),
            config: testConfigWithAllProvidersDisabled())
        enableTestProviders([.claude], settings: settings)
        settings.claudeSwapEnabled = true
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(homeDirectory: "/synthetic", fileExists: { _ in false }),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        return (settings, store)
    }
}
