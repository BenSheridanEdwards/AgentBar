import AgentBarBridge
import CodexBarCore
import Foundation

extension UsageStore {
    func scheduleMappedGrokAccountRefresh(generation: UInt64?) {
        self.grokManagedAccountRefreshTask?.cancel()
        self.grokManagedAccountRefreshTask = Task { @MainActor [weak self] in
            await self?.refreshMappedGrokAccounts(generation: generation)
        }
    }

    func refreshMappedGrokAccounts(generation: UInt64?) async {
        let labels = self.settings.agentBarAccountLabels
        let entries = labels.entries.filter { $0.ref.provider == .grok && $0.ref.source == .grokManaged }
        guard self.canPublishMappedGrokAccounts(labels: labels, generation: generation) else { return }
        guard !entries.isEmpty else {
            self.grokManagedAccountSnapshots = [:]
            return
        }
        let accounts: [ManagedGrokAccount]
        do {
            accounts = try self.grokManagedAccountsLoader()
        } catch is CancellationError {
            return
        } catch {
            guard self.canPublishMappedGrokAccounts(labels: labels, generation: generation) else { return }
            self.grokManagedAccountSnapshots = Dictionary(uniqueKeysWithValues: entries.map { entry in
                (entry.ref.opaqueID, Self.mappedGrokRecord(
                    entry,
                    error: L("Managed Grok account metadata is unavailable.")))
            })
            return
        }
        let fetch = self.grokManagedAccountFetcher
        let environment = self.environmentBase
        let records = await withTaskGroup(of: (String, ProviderAccountUsageSnapshot).self) { group in
            for entry in entries {
                guard let account = accounts.first(where: { $0.id.uuidString.lowercased() == entry.ref.opaqueID })
                else {
                    group.addTask {
                        (entry.ref.opaqueID, Self.mappedGrokRecord(entry, error: L("Mapped account was not found.")))
                    }
                    continue
                }
                group.addTask {
                    let outcome = await fetch(account, environment)
                    switch outcome.result {
                    case let .success(result):
                        return (
                            entry.ref.opaqueID,
                            Self.mappedGrokRecord(entry, snapshot: result.usage.scoped(to: .grok)))
                    case let .failure(error):
                        let message = error is AgentBarGrokAccountUsage.Failure
                            ? L("Grok account ownership changed. Re-authenticate this account.") : error
                            .localizedDescription
                        return (entry.ref.opaqueID, Self.mappedGrokRecord(entry, error: message))
                    }
                }
            }
            var result: [String: ProviderAccountUsageSnapshot] = [:]
            for await (id, record) in group {
                result[id] = record
            }
            return result
        }
        guard self.canPublishMappedGrokAccounts(labels: labels, generation: generation) else { return }
        self.grokManagedAccountSnapshots = records
    }

    private func canPublishMappedGrokAccounts(labels: AgentBarAccountLabels, generation: UInt64?) -> Bool {
        !Task.isCancelled && self.isCurrentProviderRefreshGeneration(.grok, generation: generation)
            && self.settings.agentBarAccountLabels == labels
    }

    private nonisolated static func mappedGrokRecord(
        _ entry: AgentBarAccountLabels.Entry,
        snapshot: UsageSnapshot? = nil,
        error: String? = nil) -> ProviderAccountUsageSnapshot
    {
        .init(
            id: .init(source: "grok-managed", opaqueID: entry.ref.opaqueID),
            provider: .grok,
            displayLabel: entry.label,
            isActive: false,
            snapshot: snapshot,
            error: error,
            sourceLabel: "grok-managed")
    }
}

enum GrokManagedAccountUsageFetcher {
    static func fetch(account: ManagedGrokAccount, environment: [String: String]) async -> ProviderFetchOutcome {
        await AgentBarGrokAccountUsage.fetch(
            account: account, environment: environment, resolveHome: AgentBarGrokAccountUsage.home)
        { environment in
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
