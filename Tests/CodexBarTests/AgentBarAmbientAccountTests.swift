import AgentBarBridge
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct AgentBarAmbientAccountTests {
    @Test(arguments: [UsageProvider.grok, .opencodego])
    func `ambient live mapping waits neutrally before its first result`(provider: UsageProvider) {
        AgentBarReviewFixesTests().withStore { store in
            store.settings.agentBarAccountLabels = .init(accounts: [
                AgentBarReviewFixesTests().mapping(
                    provider == .grok ? .grok : .opencodego,
                    provider == .grok ? .grokSystem : .opencodegoAmbient,
                    provider == .grok ? "live" : "default",
                    "Ambient"),
            ])
            let pending = store.mappedAccountMenuRows(for: provider).first?.model
            #expect(pending?.subtitleStyle == .info)
            #expect(pending?.subtitleText == L("No usage fetched yet"))
            store.errors[provider.instanceID] = "Fixture fetch failed"
            let failed = store.mappedAccountMenuRows(for: provider).first?.model
            #expect(failed?.subtitleStyle == .error)
            #expect(failed?.subtitleText == "Fixture fetch failed")
        }
    }

    @Test(arguments: [UsageProvider.grok, .opencodego], [false, true])
    func `mapped ambient and saved accounts refresh independently with their own usage`(
        provider: UsageProvider,
        ambientFails: Bool) async throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = AgentBarAccountMenuTests().makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        settings.usageBarsShowUsed = true
        settings.statusChecksEnabled = false
        settings.costUsageEnabled = false
        settings.addTokenAccount(provider: provider, label: "Saved", token: "fixture-saved")
        if provider == .opencodego, ambientFails { settings.opencodegoCookieSource = .off }
        let token = try #require(settings.selectedTokenAccount(for: provider))
        settings.agentBarAccountLabels = .init(accounts: [
            AgentBarReviewFixesTests().mapping(
                provider == .grok ? .grok : .opencodego,
                provider == .grok ? .grokSystem : .opencodegoAmbient,
                provider == .grok ? "live" : "default",
                "Ambient"),
        ])
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: ["GROK_HOME": root.appendingPathComponent("grok").path])
        let base = try #require(store.providerSpecs[provider])
        let strategy = AgentBarAmbientFixtureStrategy(
            provider: provider, savedID: token.id, ambientFails: ambientFails)
        store.providerSpecs[provider] = ProviderSpec(
            style: base.style,
            isEnabled: { true },
            descriptor: ProviderDescriptor(
                id: provider,
                metadata: base.descriptor.metadata,
                branding: base.descriptor.branding,
                tokenCost: base.descriptor.tokenCost,
                fetchPlan: ProviderFetchPlan(
                    sourceModes: [.auto, .oauth, .web],
                    pipeline: ProviderFetchPipeline { _ in [strategy] }),
                cli: base.descriptor.cli),
            makeFetchContext: base.makeFetchContext)
        let pending = store.mappedAccountMenuRows(for: provider).first?.model
        #expect(pending?.metrics.isEmpty == true)
        #expect(pending?.subtitleStyle == .info)
        #expect(pending?.subtitleText == L("No usage fetched yet"))
        await store.refreshProvider(provider, allowDisabled: true)
        await store.mappedAmbientAccountRefreshTasks[provider]?.value
        let rows = store.mappedAccountMenuRows(for: provider)
        #expect(rows.map { $0.model?.email } == ["Ambient", "Saved"])
        if ambientFails {
            #expect(rows.first?.model?.subtitleStyle == .error)
            #expect(rows.first?.model?.subtitleText == CocoaError(.fileReadNoPermission).localizedDescription)
            #expect(rows.first?.model?.metrics.isEmpty == true)
        } else {
            #expect(rows.map { $0.model?.metrics.map(\.percent) } == [[23, 33], [81, 91]])
            #expect(store.mergedOverviewRows(for: [provider.instanceID]).first?.model?.metrics.first?.percent == 23)
        }
        #expect(store.snapshots[provider.instanceID]?.primary?.usedPercent == 81)
        #expect(settings.selectedTokenAccount(for: provider)?.id == token.id)
        settings.updateProviderConfig(provider: provider) { $0.apiKey = "fixture-changed" }
        let invalidated = store.mappedAccountMenuRows(for: provider).first?.model
        #expect(invalidated?.metrics.isEmpty == true)
        #expect(invalidated?.subtitleStyle == .info)
        #expect(invalidated?.subtitleText == L("No usage fetched yet"))
        store.clearProviderRuntimeState(provider)
        #expect(store.mappedAmbientAccountSnapshots[provider] == nil)
    }
}

private struct AgentBarAmbientFixtureStrategy: ProviderFetchStrategy {
    let provider: UsageProvider
    let savedID: UUID
    let ambientFails: Bool
    let id = "ambient-fixture"
    var kind: ProviderFetchKind {
        .web
    }

    func isAvailable(_: ProviderFetchContext) async -> Bool { true }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let ambient = context.selectedTokenAccountID == nil
        if ambient {
            if self.provider == .grok {
                #expect(context.sourceMode == .oauth)
                #expect(context.settings?.grok?.cookieSource == .off)
                #expect(context.settings?.grok?.manualCookieHeader == nil)
            } else {
                #expect(context.settings?.opencodego?.cookieSource == (self.ambientFails ? .off : .auto))
                #expect(context.settings?.opencodego?.manualCookieHeader == nil)
            }
        } else {
            #expect(context.selectedTokenAccountID == self.savedID)
        }
        if ambient, self.ambientFails { throw CocoaError(.fileReadNoPermission) }
        let percent = ambient ? 23.0 : 81.0
        return self.makeResult(
            usage: UsageSnapshot(
                primary: .init(usedPercent: percent, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: .init(usedPercent: percent + 10, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
                updatedAt: Date()),
            sourceLabel: "fixture")
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool { false }
}
