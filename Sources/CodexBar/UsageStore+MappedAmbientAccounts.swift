import AgentBarBridge
import CodexBarCore
import Foundation

extension UsageStore {
    struct MappedAmbientAccountSnapshot {
        let snapshot: UsageSnapshot?
        let error: String?
        let sourceLabel: String?
        let configRevision: UInt64
    }

    /// The primary snapshot belongs to the selected saved account. Fetch the mapped ambient source separately.
    func scheduleMappedAmbientAccountRefresh(provider: UsageProvider, generation: UInt64?) {
        // Provider-specific by design: Grok CLI homes and OpenCode Go ambient cookies coexist with saved-token usage.
        guard provider == .grok || provider == .opencodego else { return }
        self.mappedAmbientAccountRefreshTasks.removeValue(forKey: provider)?.cancel()
        let hasMapping = self.settings.agentBarAccountLabels.entries.contains {
            $0.ref.provider.rawValue == provider.rawValue &&
                ($0.ref.source == .grokSystem || $0.ref.source == .opencodegoAmbient)
        }
        guard hasMapping, self.settings.effectiveSelectedTokenAccount(for: provider) != nil else {
            self.mappedAmbientAccountSnapshots.removeValue(forKey: provider)
            return
        }
        self.mappedAmbientAccountRefreshTasks[provider] = Task { @MainActor [weak self] in
            await self?.refreshMappedAmbientAccount(provider: provider, generation: generation)
        }
    }

    func refreshMappedAmbientAccount(provider: UsageProvider, generation: UInt64?) async {
        guard let context = self.mappedAmbientFetchContext(for: provider),
              self.isCurrentProviderRefreshGeneration(provider, generation: generation), !Task.isCancelled
        else { return }
        let labels = self.settings.agentBarAccountLabels
        let configRevision = self.settings.providerConfigRevision(for: provider)
        let publicationRevision = self.providerPublicationRevision(for: provider)
        let descriptor = self.providerSpecs[provider]?.descriptor
            ?? ProviderDescriptorRegistry.descriptor(for: provider)
        let outcome = await descriptor.fetchOutcome(context: context)
        guard !Task.isCancelled,
              self.isCurrentProviderRefreshGeneration(provider, generation: generation),
              self.settings.agentBarAccountLabels == labels,
              self.settings.providerConfigRevision(for: provider) == configRevision,
              self.providerPublicationRevisionIsCurrent(publicationRevision, for: provider)
        else { return }
        switch outcome.result {
        case let .success(result):
            self.mappedAmbientAccountSnapshots[provider] = .init(
                snapshot: result.usage.scoped(to: provider),
                error: nil,
                sourceLabel: result.sourceLabel,
                configRevision: configRevision)
        case let .failure(error):
            guard !(error is CancellationError) else { return }
            self.mappedAmbientAccountSnapshots[provider] = .init(
                snapshot: nil,
                error: error.localizedDescription,
                sourceLabel: nil,
                configRevision: configRevision)
        }
    }

    private func mappedAmbientFetchContext(for provider: UsageProvider) -> ProviderFetchContext? {
        let snapshot: ProviderSettingsSnapshot
        let source: ProviderSourceMode
        @ProcessEnvironment var environment: [String: String] = [:]
        // Provider-specific by design: Grok ambient auth is CLI-home OAuth; OpenCode Go uses cookies/workspace
        // settings without the selected saved-token override.
        switch provider {
        case .grok:
            // System Grok means its CLI home, never a selected bearer token or browser session.
            snapshot = .make(grok: .init(cookieSource: .off, manualCookieHeader: nil))
            source = .oauth
            environment = GrokHomeScope.scopedEnvironment(
                base: self.environmentBase, grokHome: self.environmentBase["GROK_HOME"])
        case .opencodego:
            let configuredSource = self.settings.opencodegoCookieSource
            let header = self.settings.opencodegoCookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
            // Saved cookie selection sets Manual without supplying a provider-wide ambient header.
            let cookieSource: ProviderCookieSource = configuredSource == .manual && header.isEmpty
                ? .auto : configuredSource
            snapshot = .make(opencodego: .init(
                cookieSource: cookieSource,
                manualCookieHeader: header.isEmpty ? nil : header,
                workspaceID: self.settings.providerConfig(for: provider)?.sanitizedWorkspaceID))
            source = self.settings.providerConfig(for: provider)?.source ?? .auto
            environment = ProviderEnvironmentResolver.resolve(
                base: self.environmentBase,
                provider: provider,
                config: self.settings.providerConfig(for: provider),
                selectedAccount: nil)
        default:
            return nil
        }
        return ProviderFetchContext(
            runtime: .app,
            sourceMode: source,
            includeCredits: false,
            includeAccountIdentity: true,
            webTimeout: 30,
            webDebugDumpHTML: false,
            verbose: self.settings.isVerboseLoggingEnabled,
            env: environment,
            settings: snapshot,
            fetcher: self.codexFetcher,
            claudeFetcher: self.claudeFetcher,
            browserDetection: self.browserDetection)
    }
}
