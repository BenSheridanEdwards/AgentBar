import AgentBarKit
import CodexBarCore
import Foundation

/// Resolves only mapped providers using injected homes and stores, without refreshing credentials.
@MainActor
public struct LiveAccountResolver: LiveAccountSource {
    private let codexStore: FileManagedCodexAccountStore
    private let grokStore: any ManagedGrokAccountStoring
    private let claudeConfig: ProviderConfig?
    private let claudeNativeStore: ClaudeNativeUsageStore?
    private let homes: AgentBarHomes

    public init(
        codexStore: FileManagedCodexAccountStore,
        grokStore: any ManagedGrokAccountStoring,
        claudeConfig: ProviderConfig? = nil,
        homes: AgentBarHomes,
        claudeNativeStore: ClaudeNativeUsageStore? = nil)
    {
        self.codexStore = codexStore
        self.grokStore = grokStore
        self.claudeConfig = claudeConfig
        self.claudeNativeStore = claudeNativeStore
        self.homes = homes
    }

    public func liveAccounts(mappings: [AccountMapping]) async -> [AccountProvider: AccountKey] {
        var result: [AccountProvider: AccountKey] = [:]
        for provider in Set(mappings.map(\.provider)) {
            // Provider-specific by design: Claude live-account resolution binds the native Claude Code login email to a
            // configured account.
            if provider == .claude {
                var environment = self.homes.baseEnvironment
                environment["HOME"] = self.homes.userHome.path
                let state = try? self.claudeNativeStore?.load()
                if let identity = try? ClaudeNativeLoginReader().readIdentity(environment: environment),
                   let mapping = ClaudeNativeAccountBindingResolver.resolve(
                       email: identity.email, mappings: mappings, bindings: state?.bindings ?? [:], attested: false)
                {
                    result[.claude] = mapping.accountKey
                }
                continue
            }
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
                let home = CodexLiveAccountMatcher.liveHomeURL(homes: self.homes)
                let accounts = try self.codexStore.loadAccountMetadata().accounts
                return try CodexLiveAccountMatcher(liveHomeURL: home).liveAccount(in: accounts)
            case .claude:
                return nil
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
