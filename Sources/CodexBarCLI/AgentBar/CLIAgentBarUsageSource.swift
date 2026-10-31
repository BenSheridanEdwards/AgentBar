import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

/// The account command's provider boundary. Collection failures stay local to their provider.
struct CLIAgentBarUsageSource: UsageSource {
    typealias ProviderCollector = @Sendable (UsageProvider) async throws -> [ProviderAccountUsageSnapshot]
    typealias UsageFetcher = @Sendable (UsageProvider, ProviderFetchContext) async -> ProviderFetchOutcome

    let config: CodexBarConfig
    let paths: AgentBarStatePaths
    let homes: AgentBarHomes
    let configURL: URL
    let cached: Bool
    let probeClaudeTokens: Bool
    let claudeTokenTransport: (any ProviderHTTPTransport)?
    let collectLive: ProviderCollector?
    let claudeReader: ClaudeNativeLoginReader
    let nativeClaudeRefresh: ClaudeNativeAccountCollector.Refresh?
    let now: @Sendable () -> Date
    let fetchUsage: UsageFetcher

    init(
        config: CodexBarConfig,
        paths: AgentBarStatePaths,
        homes: AgentBarHomes,
        configURL: URL,
        cached: Bool,
        probeClaudeTokens: Bool = false,
        claudeTokenTransport: (any ProviderHTTPTransport)? = nil,
        collectLive: ProviderCollector? = nil,
        fetchUsage: @escaping UsageFetcher = CodexBarCLI.fetchProviderUsage,
        claudeReader: ClaudeNativeLoginReader = .init(),
        nativeClaudeRefresh: ClaudeNativeAccountCollector.Refresh? = nil,
        now: @escaping @Sendable () -> Date = { Date() })
    {
        self.config = config
        self.paths = paths
        self.homes = homes
        self.configURL = configURL
        self.cached = cached
        self.probeClaudeTokens = probeClaudeTokens
        self.claudeTokenTransport = claudeTokenTransport
        self.collectLive = collectLive
        self.claudeReader = claudeReader
        self.nativeClaudeRefresh = nativeClaudeRefresh
        self.now = now
        self.fetchUsage = fetchUsage
    }

    var managedCodexStoreURL: URL {
        self.paths.root.appendingPathComponent("managed-codex-accounts.json")
    }

    var retainedClaudeURL: URL {
        self.paths.root.appendingPathComponent("claude-swap-retained-usage.json")
    }

    var kitConfig: AgentBarConfig {
        guard let data = try? self.config.encodedData(),
              let loaded = try? AgentBarConfigLoader.decode(data) else { return .default }
        return loaded.config
    }

    func observations() async throws -> [AccountUsageObservation] {
        let providers = self.config.enabledProviders().compactMap(\.firstPartyProvider).filter {
            AccountProvider(rawValue: $0.rawValue) != nil
        }
        return try await withThrowingTaskGroup(of: (Int, [AccountUsageObservation]).self) { group in
            for (index, provider) in providers.enumerated() {
                group.addTask {
                    let observations: [AccountUsageObservation]
                    do {
                        let accounts = try await ProviderInteractionContext.$current.withValue(.background) {
                            if self.cached { return self.cachedAccounts(for: provider) }
                            if let collectLive { return try await collectLive(provider) }
                            return try await self.liveAccounts(for: provider)
                        }
                        observations = accounts.compactMap {
                            AccountObservationMapper.map(
                                $0,
                                isDisplaySelected: self.isDisplaySelected($0),
                                measuredBy: self.kitConfig.machine.id)
                        }
                    } catch let ClaudeOAuthFetchError.rateLimited(retryAfter) {
                        observations = self.backoffObservations(for: provider, retryAt: retryAfter)
                    } catch {
                        observations = self.unavailableObservations(for: provider)
                    }
                    return (index, observations)
                }
            }
            // Drain every child, including after an individual provider fails. No sibling async lets.
            var collected: [(Int, [AccountUsageObservation])] = []
            for try await result in group {
                collected.append(result)
            }
            try Task.checkCancellation()
            return collected.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
    }

    func cachedAccounts(for provider: UsageProvider) -> [ProviderAccountUsageSnapshot] {
        // Provider-specific by design: each provider exposes its persisted account inventory without live fetching.
        switch provider {
        case .codex:
            let saved = DashboardManagedCodexAccounts.collect(
                config: self.config, accountStoreURL: self.managedCodexStoreURL)?.accounts ?? []
            guard !saved.isEmpty else { return self.tokenOrAmbientAccounts(for: provider) }
            return saved.map {
                self.cachedAccount($0, usesLastKnownUsage: $0.error != nil)
            }
        case .claude:
            return self.nativeClaudeCollector.cachedAccounts()
        case .grok:
            if self.config.providerConfig(for: provider.instanceID)?.tokenAccounts?.accounts.isEmpty == false {
                return self.tokenOrAmbientAccounts(for: provider)
            }
            return ((try? self.grokHomes(readCredentials: false)) ?? []).map {
                ProviderAccountUsageSnapshot(
                    id: ProviderAccountIdentity(source: "grok-home", opaqueID: $0.id),
                    provider: provider,
                    displayLabel: "",
                    isActive: false,
                    snapshot: nil,
                    error: "usage-unavailable",
                    sourceLabel: nil)
            }
        default:
            return self.tokenOrAmbientAccounts(for: provider)
        }
    }

    private func cachedAccount(
        _ account: ProviderAccountUsageSnapshot,
        usesLastKnownUsage: Bool? = nil) -> ProviderAccountUsageSnapshot
    {
        ProviderAccountUsageSnapshot(
            id: account.id,
            provider: account.provider,
            displayLabel: "",
            isActive: false,
            usesLastKnownUsage: usesLastKnownUsage ?? account.usesLastKnownUsage,
            usageRetryAt: account.usageRetryAt,
            usageIsTemporarilyUnavailable: account.usageIsTemporarilyUnavailable,
            snapshot: account.snapshot,
            error: account.error,
            sourceLabel: nil)
    }

    private func unavailableObservations(
        for provider: UsageProvider,
        retryAt: Date? = nil) -> [AccountUsageObservation]
    {
        let cached = self.cachedAccounts(for: provider)
        let existing = (cached.isEmpty ? self.tokenOrAmbientAccounts(for: provider) : cached)
            .compactMap { AccountObservationMapper.map($0) }
        let mapped = self.kitConfig.accounts.filter { $0.provider.rawValue == provider.rawValue }.map(\.ref)
        let refs = Set(existing.map(\.ref) + mapped)
        return refs.sorted { $0.accountId < $1.accountId }.map {
            AccountUsageObservation(
                ref: $0, credentialState: .unknown, error: "usage-unavailable", usageRetryAt: retryAt)
        }
    }

    private func backoffObservations(for provider: UsageProvider, retryAt: Date?) -> [AccountUsageObservation] {
        let accounts = CLIClaudeUsageBackoff.retainedAccounts(self.cachedAccounts(for: provider), retryAt: retryAt)
        guard !accounts.isEmpty else { return self.unavailableObservations(for: provider, retryAt: retryAt) }
        let retained = accounts.compactMap {
            AccountObservationMapper.map($0, measuredBy: self.kitConfig.machine.id)
        }
        let retainedRefs = Set(retained.map(\.ref))
        return retained + self.unavailableObservations(for: provider, retryAt: retryAt)
            .filter { !retainedRefs.contains($0.ref) }
    }

    func tokenOrAmbientAccounts(for provider: UsageProvider) -> [ProviderAccountUsageSnapshot] {
        let data = self.config.providerConfig(for: provider.instanceID)?.tokenAccounts
        if let data, !data.accounts.isEmpty {
            return data.accounts.enumerated().map { index, account in
                ProviderAccountUsageSnapshot(
                    id: ProviderAccountIdentity(source: "token", opaqueID: account.id.uuidString.lowercased()),
                    provider: provider,
                    displayLabel: "",
                    isActive: index == data.clampedActiveIndex(),
                    snapshot: nil,
                    error: "usage-unavailable",
                    sourceLabel: nil)
            }
        }
        // Provider-specific by design: these providers have stable ambient identities without a token UUID.
        let identity: ProviderAccountIdentity
        switch provider {
        case .codex: identity = ProviderAccountIdentity(source: "codex", opaqueID: "live")
        case .grok: identity = ProviderAccountIdentity(source: "grok-home", opaqueID: "system")
        case .opencodego: identity = ProviderAccountIdentity(source: "opencodego-ambient", opaqueID: "default")
        default: return []
        }
        return [ProviderAccountUsageSnapshot(
            id: identity,
            provider: provider,
            displayLabel: "",
            isActive: true,
            snapshot: nil,
            error: "usage-unavailable",
            sourceLabel: nil)]
    }

    private func isDisplaySelected(_ account: ProviderAccountUsageSnapshot) -> Bool {
        // Provider-specific by design: Grok's selected display account can differ from its live CLI owner.
        if account.provider == .grok, account.id.source == "grok-home" {
            switch self.config.providerConfig(for: account.provider.instanceID)?.grokActiveSource ?? .liveSystem {
            case .liveSystem: return account.isActive
            case let .managedAccount(id): return account.id.opaqueID
                .caseInsensitiveCompare(id.uuidString) == .orderedSame
            }
        }
        // Provider-specific by design: Codex separates the app's selected account from its live CLI account.
        guard account.provider == .codex else { return account.isActive }
        switch self.config.providerConfig(for: account.provider.instanceID)?.codexActiveSource ?? .liveSystem {
        case .liveSystem: return account.isActive
        case let .managedAccount(id): return account.id.opaqueID.caseInsensitiveCompare(id.uuidString) == .orderedSame
        case .profileHome: return false
        }
    }
}
