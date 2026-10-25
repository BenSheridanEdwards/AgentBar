import AgentBarBridge
import CodexBarCore
import Foundation

extension UsageStore {
    func refreshMappedGrokAccounts(generation: UInt64?) async {
        let labels = self.settings.agentBarAccountLabels
        let entries = labels.entries.filter { $0.ref.provider == .grok && $0.ref.source == .grokManaged }
        guard !entries.isEmpty else {
            self.grokManagedAccountSnapshots = [:]
            return
        }
        let accounts: [ManagedGrokAccount]
        do {
            accounts = try self.grokManagedAccountsLoader()
        } catch {
            for entry in entries {
                self.grokManagedAccountSnapshots[entry.ref.opaqueID] = .init(
                    id: .init(source: "grok-managed", opaqueID: entry.ref.opaqueID),
                    provider: .grok,
                    displayLabel: entry.label,
                    isActive: false,
                    snapshot: nil,
                    error: "Managed Grok account metadata is unavailable.",
                    sourceLabel: "grok-managed")
            }
            return
        }
        var records: [String: ProviderAccountUsageSnapshot] = [:]
        for entry in entries {
            guard !Task.isCancelled, self.isCurrentProviderRefreshGeneration(.grok, generation: generation),
                  self.settings.agentBarAccountLabels == labels else { return }
            guard let account = accounts.first(where: { $0.id.uuidString.lowercased() == entry.ref.opaqueID })
            else { continue }
            let outcome = await self.grokManagedAccountFetcher(account, self.environmentBase)
            guard !Task.isCancelled, self.isCurrentProviderRefreshGeneration(.grok, generation: generation),
                  self.settings.agentBarAccountLabels == labels else { return }
            let snapshot: UsageSnapshot?
            let error: String?
            switch outcome.result {
            case let .success(result):
                snapshot = result.usage.scoped(to: .grok)
                error = nil
            case let .failure(failure):
                snapshot = nil
                error = failure.localizedDescription
            }
            records[entry.ref.opaqueID] = .init(
                id: .init(source: "grok-managed", opaqueID: entry.ref.opaqueID),
                provider: .grok,
                displayLabel: entry.label,
                isActive: false,
                snapshot: snapshot,
                error: error,
                sourceLabel: "grok-managed")
        }
        self.grokManagedAccountSnapshots = records
    }
}

enum GrokManagedAccountUsageFetcher {
    static func fetch(account: ManagedGrokAccount, environment: [String: String]) async -> ProviderFetchOutcome {
        await AgentBarGrokAccountUsage.fetch(account: account, environment: environment) { environment in
            let browser = BrowserDetection()
            let context = ProviderFetchContext(
                runtime: .app,
                sourceMode: .oauth,
                includeCredits: false,
                includeAccountIdentity: true,
                webTimeout: 30,
                webDebugDumpHTML: false,
                verbose: false,
                env: environment,
                settings: .make(grok: .init(cookieSource: .off, manualCookieHeader: nil)),
                fetcher: CodexBarCore.UsageFetcher(environment: environment),
                claudeFetcher: ClaudeUsageFetcher(browserDetection: browser, environment: environment),
                browserDetection: browser)
            return await GrokProviderDescriptor.descriptor.fetchOutcome(context: context)
        }
    }
}
