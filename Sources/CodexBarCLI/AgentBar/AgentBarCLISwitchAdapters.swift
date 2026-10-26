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

    /// Resolves launch metadata without applying a switch or claiming another lease.
    @MainActor
    func environment(for mapping: AccountMapping, scope: SwitchScope) throws -> SwitchEnvironment? {
        switch mapping.provider {
        // Provider-specific by design: Codex store and live-home matcher pick the CODEX_HOME to export.
        case .codex:
            let live = CodexLiveAccountMatcher.liveHomeURL(homes: self.homes)
            let home: String
            if mapping.ref.source == .codexSystem || scope == .machine {
                home = live.path
            } else {
                guard mapping.ref.source == .codexManaged,
                      let id = UUID(uuidString: mapping.ref.opaqueID),
                      let account = try self.codexStore.loadAccountMetadata().account(id: id)
                else { throw SwitchEnvironmentResolutionError.unavailable }
                home = try CodexLiveAccountMatcher(liveHomeURL: live).isLive(account)
                    ? live.path : account.managedHomePath
            }
            try Self.validateHome(home)
            return SwitchEnvironment(codexHome: home, unset: ["OPENAI_API_KEY"])
        // Provider-specific by design: GROK_HOME override, Grok store and live matcher pick the GROK_HOME.
        case .grok:
            let live: String
            if let raw = self.homes.baseEnvironment["GROK_HOME"], !raw.isEmpty {
                guard let normalized = GrokHomeScope.normalizedHomePath(raw, userHome: self.homes.userHome)
                else { throw SwitchEnvironmentResolutionError.unavailable }
                live = normalized
            } else {
                live = self.homes.userHome.appendingPathComponent(".grok").path
            }
            let matcher = GrokLiveAccountMatcher(homes: self.homes)
            let home: String
            if mapping.ref.source == .grokSystem {
                guard try matcher.liveAccount(in: []) != nil else { throw SwitchEnvironmentResolutionError.unavailable }
                home = live
            } else {
                guard mapping.ref.source == .grokManaged,
                      let id = UUID(uuidString: mapping.ref.opaqueID),
                      let account = try self.grokStore.loadAccounts().account(id: id),
                      let managedHome = GrokHomeScope.normalizedHomePath(
                          account.managedHomePath, userHome: self.homes.userHome)
                else { throw SwitchEnvironmentResolutionError.unavailable }
                home = try matcher.isLive(account) ? live : managedHome
            }
            try Self.validateHome(home)
            return SwitchEnvironment(grokHome: home, unset: ["GROK_OAUTH_TOKEN"])
        // Provider-specific by design: no per-process home to export, so no launch environment.
        case .claude, .opencodego:
            return nil
        }
    }

    private static func validateHome(_ path: String) throws {
        guard (path as NSString).isAbsolutePath, !path.contains("\0"),
              FileManager.default.isReadableFile(atPath: URL(fileURLWithPath: path)
                  .appendingPathComponent("auth.json").path)
        else { throw SwitchEnvironmentResolutionError.unavailable }
    }

    @MainActor
    func liveAccounts(mappings: [AccountMapping]) async -> [AccountProvider: AccountKey] {
        // Provider-specific by design: the live resolver needs Claude's configured list executable.
        let resolver = LiveAccountResolver(
            codexStore: self.codexStore,
            grokStore: self.grokStore,
            claudeConfig: self.config.providerConfig(for: .claude),
            homes: self.homes,
            claudeNativeStore: ClaudeNativeUsageStore(root: self.paths.root))
        return await resolver.liveAccounts(mappings: mappings)
    }
}
