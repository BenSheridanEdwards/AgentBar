import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

/// Defers MainActor adapter construction until use while keeping runtime setup synchronous and free of I/O.
struct AgentBarCLISwitchAdapters: AccountSwitcher, LiveAccountSource {
    let paths: AgentBarStatePaths
    let homes: AgentBarHomes
    let config: CodexBarConfig

    private var codexStore: FileManagedCodexAccountStore {
        FileManagedCodexAccountStore(fileURL: self.paths.root.appendingPathComponent("managed-codex-accounts.json"))
    }

    private var grokStore: FileManagedGrokAccountStore {
        FileManagedGrokAccountStore(fileURL: self.paths.managedGrokAccounts)
    }

    private var claudeSwitcher: ClaudeSwapSwitcher {
        // Provider-specific by design: claude-swap availability comes from its configured adapter.
        ClaudeSwapSwitcher(
            config: self.config.providerConfig(for: .claude) ?? ProviderConfig(id: .claude),
            homes: self.homes)
    }

    var capabilities: SwitchCapabilities {
        var result = SwitchCapabilities.current
        // Provider-specific by design: Claude requires a configured swap tool; other adapters use injected homes.
        if !self.claudeSwitcher.isAvailable { result.supportedScopes[.claude] = [] }
        return result
    }

    @MainActor
    func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        let switcher = CompositeAccountSwitcher(
            codex: CodexAccountSwitcher(
                store: self.codexStore,
                managedHomesRoot: self.paths.root.appendingPathComponent("managed-codex-homes", isDirectory: true),
                homes: self.homes),
            claude: self.claudeSwitcher,
            grok: GrokHomeSwitcher(store: self.grokStore, homes: self.homes))
        return try await switcher.perform(plan)
    }

    @MainActor
    func liveAccounts(mappings: [AccountMapping]) async -> [AccountProvider: AccountKey] {
        // Provider-specific by design: the live resolver needs Claude's configured list executable.
        let resolver = LiveAccountResolver(
            codexStore: self.codexStore,
            grokStore: self.grokStore,
            claudeConfig: self.config.providerConfig(for: .claude),
            homes: self.homes)
        return await resolver.liveAccounts(mappings: mappings)
    }
}
