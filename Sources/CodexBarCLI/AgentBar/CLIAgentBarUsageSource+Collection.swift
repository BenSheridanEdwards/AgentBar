import AgentBarBridge
import CodexBarCore
import Foundation

extension CLIAgentBarUsageSource {
    func liveAccounts(for provider: UsageProvider) async throws -> [ProviderAccountUsageSnapshot] {
        // Provider-specific by design: Claude delegates account ownership to its configured list adapter.
        if provider == .claude, CodexBarCLI.dashboardClaudeSwapIsEligible(config: self.config) {
            return try await self.claudeSwapAccounts()
        }
        let context = try self.tokenContext()
        // Provider-specific by design: Codex's reconciled live row must fetch through the live home.
        if provider == .codex { return await self.codexAccounts(context: context) }
        // Provider-specific by design: Grok homes are OAuth-only and each usage result is owner-checked.
        if provider == .grok,
           self.config.providerConfig(for: provider.instanceID)?.tokenAccounts?.accounts.isEmpty != false
        {
            var accounts: [ProviderAccountUsageSnapshot] = []
            for home in try self.grokHomes() {
                await accounts.append(self.fetchAccount(
                    provider: provider,
                    identity: ProviderAccountIdentity(source: "grok-home", opaqueID: home.id),
                    grokHome: home,
                    isActive: home.active,
                    context: context))
            }
            return accounts
        }
        let hasTokens = self.config.providerConfig(for: provider.instanceID)?.tokenAccounts?.accounts.isEmpty == false
        let tokens = hasTokens ? try context.resolvedAccounts(for: provider) : []
        if tokens.isEmpty {
            guard let ambient = self.tokenOrAmbientAccounts(for: provider).first else { return [] }
            return await [self.fetchAccount(provider: provider, identity: ambient.id, context: context)]
        }
        var accounts: [ProviderAccountUsageSnapshot] = []
        let selected = self.config.providerConfig(for: provider.instanceID)?.tokenAccounts?.clampedActiveIndex()
        for (index, token) in tokens.enumerated() {
            if index > 0,
               let delay = TokenAccountSupportCatalog.support(for: provider)?.minimumDelayBetweenAccountRefreshes
            {
                try await Task.sleep(for: delay)
            }
            await accounts.append(self.fetchAccount(
                provider: provider,
                identity: ProviderAccountIdentity(source: "token", opaqueID: token.id.uuidString.lowercased()),
                token: token,
                isActive: index == selected,
                context: context))
        }
        return accounts
    }

    private func tokenContext() throws -> TokenAccountCLIContext {
        var scopedConfig = self.config
        // Provider-specific by design: fork account IDs cover managed and system homes, not legacy profiles.
        if var provider = scopedConfig.providerConfig(for: .codex) {
            provider.codexProfileHomePaths = []
            scopedConfig.setProviderConfig(provider)
        }
        return try TokenAccountCLIContext(
            selection: TokenAccountCLISelection(label: nil, index: nil, allAccounts: true),
            config: scopedConfig,
            verbose: false,
            baseEnvironment: self.scopedEnvironment(),
            managedCodexAccountStoreURL: self.managedCodexStoreURL,
            managedGrokAccountStoreURL: self.paths.managedGrokAccounts,
            grokUserHome: self.homes.userHome,
            codexSystemObserver: DefaultCodexSystemAccountObserver(workspaceCache: CodexOpenAIWorkspaceIdentityCache(
                fileURL: self.paths.root.appendingPathComponent("codex-openai-workspaces.json"))),
            configStore: CodexBarConfigStore(fileURL: self.configURL))
    }

    private func scopedEnvironment() -> [String: String] {
        var environment = self.homes.baseEnvironment
        environment["HOME"] = self.homes.userHome.path
        environment["CODEX_HOME"] = CodexLiveAccountMatcher.liveHomeURL(homes: self.homes).path
        // Provider-specific by design: explicit homes prevent upstream default-root discovery.
        for (key, directory) in [
            ("GROK_HOME", ".grok"),
            ("CLAUDE_CONFIG_DIR", ".claude"),
        ] {
            let value = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
            if value == nil || value?.isEmpty == true {
                environment[key] = self.homes.userHome.appendingPathComponent(directory, isDirectory: true).path
            } else if value == "~" {
                environment[key] = self.homes.userHome.path
            } else if let value, value.hasPrefix("~/") {
                environment[key] = self.homes.userHome.appendingPathComponent(String(value.dropFirst(2))).path
            }
        }
        return environment
    }

    private func codexAccounts(context: TokenAccountCLIContext) async -> [ProviderAccountUsageSnapshot] {
        let projection = context.visibleCodexAccounts()
        let accounts = projection.visibleAccounts
        // Provider-specific by design: the unmatched live account has a stable fork identity.
        if accounts.isEmpty {
            return await [self.fetchAccount(
                provider: .codex,
                identity: ProviderAccountIdentity(source: "codex", opaqueID: "live"),
                context: context)]
        }
        var result: [ProviderAccountUsageSnapshot] = []
        for account in accounts {
            let identity = account.storedAccountID.map {
                ProviderAccountIdentity(source: "codex-managed", opaqueID: $0.uuidString.lowercased())
            } ?? ProviderAccountIdentity(source: "codex", opaqueID: "live")
            await result.append(self.fetchAccount(
                provider: .codex,
                identity: identity,
                codexAccount: account,
                isActive: account.isLive,
                context: context))
        }
        return result
    }

    private func fetchAccount(
        provider: UsageProvider,
        identity: ProviderAccountIdentity,
        token: ProviderTokenAccount? = nil,
        codexAccount: CodexVisibleAccount? = nil,
        grokHome: GrokHomeCLIAccount? = nil,
        isActive: Bool = true,
        context: TokenAccountCLIContext) async -> ProviderAccountUsageSnapshot
    {
        // Provider-specific by design: a matched managed Codex account uses the live source, never its copied auth.
        let source = codexAccount.map { $0.isLive ? CodexActiveSource.liveSystem : $0.selectionSource }
        let ambientEnvironment = context.environment(
            base: context.baseEnvironment, provider: provider, account: token, codexActiveSourceOverride: source)
        let environment = grokHome.map {
            GrokHomeScope.scopedEnvironment(base: ambientEnvironment, grokHome: $0.homePath)
        } ?? ambientEnvironment
        let browser = BrowserDetection(homeDirectory: self.homes.userHome.path)
        let request = ProviderFetchContext(
            runtime: .cli,
            sourceMode: grokHome != nil ? .oauth : context.effectiveSourceMode(
                base: context.preferredSourceMode(for: provider), provider: provider, account: token),
            includeCredits: true,
            requiresOptionalUsageCompleteness: true,
            webTimeout: 30,
            webDebugDumpHTML: false,
            verbose: false,
            env: environment,
            settings: context.settingsSnapshot(
                for: provider, account: token, codexActiveSourceOverride: source),
            fetcher: CodexBarCore.UsageFetcher(environment: environment),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browser, environment: environment, runtime: .cli),
            browserDetection: browser,
            selectedTokenAccountID: token?.id,
            tokenAccountTokenUpdater: context.tokenUpdater(for: token),
            providerManualTokenUpdater: context.manualTokenUpdater())
        let outcome = await GrokHomeUsageFetcher.fetch(account: grokHome, environment: environment) {
            await self.fetchUsage(provider, request)
        }
        let snapshot: UsageSnapshot?
        let error: String?
        let retryAt: Date?
        switch outcome.result {
        case let .success(result):
            snapshot = result.usage.scoped(to: provider)
            error = nil
            retryAt = nil
        case let .failure(failure):
            snapshot = nil
            error = failure.localizedDescription
            if case let ClaudeOAuthFetchError.rateLimited(deadline) = failure {
                retryAt = deadline
            } else {
                retryAt = nil
            }
        }
        // Provider-specific by design: Codex switches require a readable auth file in the resolved home.
        let canActivate = grokHome != nil || (provider == .codex && environment["CODEX_HOME"].map {
            FileManager.default
                .isReadableFile(atPath: URL(fileURLWithPath: $0).appendingPathComponent("auth.json").path)
        } == true)
        return ProviderAccountUsageSnapshot(
            id: identity,
            provider: provider,
            displayLabel: "",
            isActive: isActive,
            canActivate: canActivate,
            usageRetryAt: retryAt,
            usageIsTemporarilyUnavailable: retryAt != nil,
            snapshot: snapshot,
            error: error,
            sourceLabel: nil)
    }

    func grokHomes(readCredentials: Bool = true) throws -> [GrokHomeCLIAccount] {
        let managed = try FileManagedGrokAccountStore(fileURL: self.paths.managedGrokAccounts).loadAccounts().accounts
        let loader: GrokHomeAccountCLI.CredentialLoader = if readCredentials {
            { try GrokCredentialsStore.load(env: $0) }
        } else {
            { _ in throw GrokCredentialsError.notFound }
        }
        return GrokHomeAccountCLI.inventory(
            managed: managed,
            baseEnvironment: self.scopedEnvironment(),
            userHome: self.homes.userHome,
            loadCredentials: loader)
    }

    private func claudeSwapAccounts() async throws -> [ProviderAccountUsageSnapshot] {
        // Provider-specific by design: only this opt-in adapter can enumerate Claude's machine-wide slots.
        let settings = self.config.providerConfig(for: .claude)
        var executable = settings?.sanitizedClaudeSwapExecutablePath ?? ""
        if executable.hasPrefix("~/") {
            executable = self.homes.userHome.appendingPathComponent(String(executable.dropFirst(2))).path
        }
        let source = settings?.resolvedClaudeSwapSource ?? .claudeSwap
        let list = try await ClaudeSwapAccountReader.readAccountList(
            executablePath: executable, source: source, environment: self.scopedEnvironment())
        let accounts = ClaudeSwapAccountProjection.accountSnapshots(
            from: list,
            source: source,
            previousAccounts: ClaudeSwapRetainedUsageStore.load(fileURL: self.retainedClaudeURL))
        ClaudeSwapRetainedUsageStore.save(accounts, fileURL: self.retainedClaudeURL)
        return accounts
    }
}
