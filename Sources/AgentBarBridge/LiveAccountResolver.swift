import AgentBarKit
import CodexBarCore
import Foundation

/// Resolves only mapped providers using injected homes and stores, without refreshing credentials.
@MainActor
public struct LiveAccountResolver: LiveAccountSource {
    private let codexStore: FileManagedCodexAccountStore
    private let grokStore: any ManagedGrokAccountStoring
    private let claudeConfig: ProviderConfig?
    private let homes: AgentBarHomes

    public init(
        codexStore: FileManagedCodexAccountStore,
        grokStore: any ManagedGrokAccountStoring,
        claudeConfig: ProviderConfig? = nil,
        homes: AgentBarHomes)
    {
        self.codexStore = codexStore
        self.grokStore = grokStore
        self.claudeConfig = claudeConfig
        self.homes = homes
    }

    public func liveAccounts(mappings: [AccountMapping]) async -> [AccountProvider: AccountKey] {
        var result: [AccountProvider: AccountKey] = [:]
        for provider in Set(mappings.map(\.provider)) {
            guard let ref = await self.liveReference(for: provider),
                  let mapping = mappings.first(where: { $0.ref == ref })
            else { continue }
            result[provider] = mapping.accountKey
        }
        return result
    }

    private func liveReference(for provider: AccountProvider) async -> AccountRef? {
        do {
            // Provider-specific by design: live identity comes from each provider's own home or slot list.
            switch provider {
            case .codex:
                let home = try CodexLiveAccountMatcher.liveHomeURL(homes: self.homes)
                let accounts = try self.codexStore.loadAccountMetadata().accounts
                return try CodexLiveAccountMatcher(liveHomeURL: home).liveAccount(in: accounts)
            case .claude:
                guard self.homes.baseEnvironment["SSH_CONNECTION"] == nil,
                      self.homes.baseEnvironment["SSH_TTY"] == nil,
                      let config = self.claudeConfig,
                      ClaudeSwapSwitcher(config: config, homes: self.homes).isAvailable,
                      let path = config.sanitizedClaudeSwapExecutablePath
                else { return nil }
                var environment = self.homes.baseEnvironment
                environment["HOME"] = self.homes.userHome.path
                let list = try await ClaudeSwapAccountReader.readAccountList(
                    executablePath: path, environment: environment)
                return list.activeAccountNumber.map {
                    AccountRef(provider: .claude, source: .claudeSwap, opaqueID: String($0))
                }
            case .grok:
                let accounts = try self.grokStore.loadAccounts().accounts
                return try GrokLiveAccountMatcher(homes: self.homes).liveAccount(in: accounts)
            case .opencodego:
                return nil
            }
        } catch {
            // Unavailable evidence must never be replaced with another provider's identity.
            return nil
        }
    }
}
