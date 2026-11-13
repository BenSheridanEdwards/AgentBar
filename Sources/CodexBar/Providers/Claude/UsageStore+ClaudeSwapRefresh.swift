import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

enum ClaudeSwapSwitchPhase: Equatable, Sendable {
    case activating
    case reconciling
}

/// External credential transactions must run to completion; configuration changes hide their state but do not
/// cancel the subprocess halfway through a claude-swap transaction.
struct ClaudeSwapTransientState {
    // Test timeout seam; clearing Claude transient state restores the production 30-second default.
    var nativeRefreshTimeoutSeconds: Double = 30
    var lastError: String?
    var lastWarning: String?
    var lastErrorAccountID: ProviderAccountIdentity?
    var switchingAccountID: ProviderAccountIdentity?
    var switchPhase: ClaudeSwapSwitchPhase?
    var task: Task<Void, Never>?
    var configurationGeneration: UInt64 = 0
    var versionProbedPath: String?
    var versionProbeGeneration: UInt64 = 0
}

extension UsageStore {
    var claudeNativeRefreshTimeoutSeconds: Double {
        get { self.claudeSwapTransientState.nativeRefreshTimeoutSeconds }
        set { self.claudeSwapTransientState.nativeRefreshTimeoutSeconds = newValue }
    }

    func shouldFetchClaudeSwapAccounts() -> Bool {
        self.isEnabled(.claude) && self.settings.effectiveSelectedTokenAccount(for: .claude) == nil
    }

    func claudeSwapMenuBarSnapshotOverride(for instanceID: ProviderInstanceID) -> UsageSnapshot? {
        guard self.settings.effectiveSelectedTokenAccount(for: .claude) == nil,
              instanceID == UsageProvider.claude.instanceID,
              let active = self.claudeSwapAccountSnapshots.first(where: \.isActive),
              !active.usesLastKnownUsage, active.localLoginState != .signedInAwaitingRefresh,
              active.usageRetryAt == nil else { return nil }
        return active.snapshot
    }

    func clearClaudeSwapAccountState() {
        self.claudeSwapRefreshTask?.cancel()
        self.claudeSwapRefreshTask = nil
        self.claudeNativeRefreshGeneration &+= 1
        self.claudeSwapAccountSnapshots = []
        self.claudeSwapLastRefreshAt = nil
        self.claudeSwapLastError = nil
        self.claudeSwapDetectedVersion = nil
        self.claudeSwapTransientState = ClaudeSwapTransientState()
        self.claudeSwapRevision &+= 1
    }

    func scheduleClaudeSwapAccountRefresh(generation: UInt64? = nil) {
        guard self.shouldFetchClaudeSwapAccounts() else {
            self.clearClaudeSwapAccountState()
            self.persistWidgetSnapshot(reason: "claude-native-unavailable")
            return
        }
        if self.claudeSwapRefreshTask != nil, let collector = self.makeClaudeNativeCollector() {
            // Identity discovery remains independent of a slow HTTP/probe pass, without cancelling that pass.
            self.publishClaudeNative(collector.cachedAccounts())
        }
        _ = self.beginClaudeNativeRefresh(generation: generation)
    }

    func waitForClaudeSwapAccountRefresh(generation: UInt64) async -> Bool {
        await self.claudeSwapRefreshTask?.value
        return self.isCurrentProviderRefreshGeneration(.claude, generation: generation)
    }

    func refreshClaudeSwapAccounts(generation: UInt64? = nil) async {
        guard self.shouldFetchClaudeSwapAccounts() else {
            if self.settings.effectiveSelectedTokenAccount(for: .claude) != nil { self.publishClaudeNative([]) }
            return
        }
        await self.beginClaudeNativeRefresh(generation: generation).value
    }

    private func beginClaudeNativeRefresh(generation: UInt64?) -> Task<Void, Never> {
        let manual = ProviderInteractionContext.current == .userInitiated
        let previous = self.claudeSwapRefreshTask
        // Discovery joins any pass. Manual callers share one follow-up after a background pass;
        // the original probe finishes without cancellation, and only the current request publishes.
        if let previous, !manual || self.claudeNativeRefreshIsManual { return previous }
        self.claudeNativeRefreshGeneration &+= 1
        let request = self.claudeNativeRefreshGeneration
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if request == self.claudeNativeRefreshGeneration { self.claudeSwapRefreshTask = nil }
            }
            await previous?.value
            guard !Task.isCancelled, request == self.claudeNativeRefreshGeneration,
                  self.isCurrentProviderRefreshGeneration(.claude, generation: generation), self.isEnabled(.claude)
            else { return }
            await self.performClaudeNativeRefresh(
                generation: generation, request: request, manualFollowup: manual && previous != nil)
        }
        self.claudeNativeRefreshIsManual = manual
        self.claudeSwapRefreshTask = task
        return task
    }

    private func makeClaudeNativeCollector() -> ClaudeNativeAccountCollector? {
        if let injected = self.claudeNativeCollectorOverride { return injected }
        guard self._test_providerFetchOutcomeOverride == nil,
              self._test_providerRefreshOverride == nil else { return nil }
        guard !CodexCredentialFileAccess.isTestContext,
              let paths = try? AgentBarStatePaths.production() else { return nil }
        let mappings = (try? AgentBarConfigLoader.decode(self.settings.configSnapshot.encodedData()).config
            .accounts) ?? []
        var environment = self.environmentBase
        if environment["HOME"] == nil { environment["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path }
        return ClaudeNativeAccountCollector(
            mappings: mappings, environment: environment, store: .init(root: paths.root))
    }

    private func performClaudeNativeRefresh(generation: UInt64?, request: UInt64, manualFollowup: Bool) async {
        guard self.shouldFetchClaudeSwapAccounts() else {
            if self.settings.effectiveSelectedTokenAccount(for: .claude) != nil { self.publishClaudeNative([]) }
            return
        }
        guard let collector = self.makeClaudeNativeCollector() else { return }
        // The 30-second pass always discovers identity without credentials or network. The collector's
        // persisted gate permits HTTP only when the configured cadence (including adaptive) is due.
        self.publishClaudeNative(collector.cachedAccounts())
        guard self.claudeNativeCollectorTask == nil else { return }
        let manual = ProviderInteractionContext.current == .userInitiated
        let interval = self.normalRefreshIntervalForHeuristics()
        // Keep ownership until the actual read finishes, even after the bounded waiter returns.
        // Configuration clearing cancels only the waiter; it must not permit overlapping collectors.
        let collection = Task { @MainActor [weak self] in
            let rows = await collector.refresh(
                manual: manual, refreshInterval: interval, manualFollowup: manualFollowup)
            // Only the owning collector task may clear this slot, after the read actually finishes.
            self?.claudeNativeCollectorTask = nil
            return rows
        }
        self.claudeNativeCollectorTask = collection
        let result = await Self.runWithTimeout(
            seconds: self.claudeNativeRefreshTimeoutSeconds, timeoutValue: [ProviderAccountUsageSnapshot]?.none)
        {
            await collection.value
        }
        guard !Task.isCancelled, request == self.claudeNativeRefreshGeneration,
              self.isCurrentProviderRefreshGeneration(.claude, generation: generation),
              self.shouldFetchClaudeSwapAccounts()
        else {
            if self.settings.effectiveSelectedTokenAccount(for: .claude) != nil { self.publishClaudeNative([]) }
            return
        }
        let rows = result ?? collector.cachedAccounts()
        self.publishClaudeNative(rows)
        await self.recordClaudeSwapPlanUtilizationHistory(rows)
    }

    private func publishClaudeNative(_ rows: [ProviderAccountUsageSnapshot]) {
        guard self.settings.effectiveSelectedTokenAccount(for: .claude) == nil else {
            self.claudeSwapAccountSnapshots = []
            self.claudeSwapRevision &+= 1
            self.persistWidgetSnapshot(reason: "claude-selected-account")
            return
        }
        self.claudeSwapAccountSnapshots = rows
        self.accountSnapshots[.claude] = nil
        self.claudeSwapLastRefreshAt = Date()
        self.claudeSwapLastError = nil
        self.lastSourceLabels[.claude] = "Claude Code"
        let live = rows.first(where: \.isActive)
        self.claudeUsageRetryAt = live?.usageRetryAt
        self.claudeUsageRetryTokenAccountID = nil
        if let live, !live.usesLastKnownUsage, live.localLoginState == .signedIn,
           let snapshot = live.snapshot
        {
            self.snapshots[.claude] = snapshot
            self.lastKnownResetSnapshots[.claude] = snapshot
            self.errors[.claude] = nil
            let scopes = self.warningClaudeAccountDiscriminators(
                strategyKind: .cli,
                observation: .stable(identity: live.historyAccountKey))
            self.handleQuotaWarningTransitions(
                provider: .claude,
                snapshot: snapshot,
                accountDiscriminator: scopes.quota,
                hookAccountDiscriminator: scopes.source,
                requiresKnownAccount: true)
        } else {
            self.snapshots[.claude] = nil
            self.lastKnownResetSnapshots[.claude] = nil
            self.errors[.claude] = live?.error ?? ClaudeNativePresentation
                .message(state: live?.localLoginState ?? .unavailable)
        }
        self.claudeSwapRevision &+= 1
        self.persistWidgetSnapshot(reason: "claude-native-login")
    }

    func startClaudeNativeDiscovery() {
        guard !CodexCredentialFileAccess.isTestContext, self.claudeNativeDiscoveryTask == nil,
              self.isEnabled(.claude) else { return }
        self.claudeNativeDiscoveryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                ProviderInteractionContext.$current.withValue(.background) {
                    self.scheduleClaudeSwapAccountRefresh()
                }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    func stopClaudeNativeDiscovery() {
        self.claudeNativeDiscoveryTask?.cancel()
        self.claudeNativeDiscoveryTask = nil
        self.clearClaudeSwapAccountState()
    }

    func retainClaudeSwapUsageDuringBackoff(retryAt: Date, now: Date = Date()) {
        // Compatibility callback: native reads always rediscover identity before attaching retained usage.
        self.scheduleClaudeSwapAccountRefresh()
    }

    func recordClaudeSwapPlanUtilizationHistory(_ accounts: [ProviderAccountUsageSnapshot]) async {
        guard self.settings.effectiveSelectedTokenAccount(for: .claude) == nil,
              self.planUtilizationHistoryLoaded,
              self.shouldRecordPlanUtilizationHistory(for: .claude) else { return }
        let instanceID = UsageProvider.claude.instanceID
        let originalBuckets = self.planUtilizationHistory[instanceID] ?? PlanUtilizationHistoryBuckets()
        var buckets = originalBuckets
        for account in accounts {
            guard account.provider == .claude,
                  account.localLoginState != nil || ClaudeSwapAccountSource(identitySource: account.id.source) != nil,
                  account.localLoginState != nil || account.error == nil, !account.usesLastKnownUsage,
                  let snapshot = account.snapshot, let accountKey = account.historyAccountKey,
                  let histories = Self.updatedPlanUtilizationHistories(
                      existingHistories: buckets.histories(for: accountKey),
                      samples: self.planUtilizationSeriesSamples(
                          provider: .claude, snapshot: snapshot, capturedAt: snapshot.updatedAt))
            else { continue }
            buckets.setHistories(histories, for: accountKey)
        }
        guard buckets != originalBuckets else { return }
        self.planUtilizationHistory[instanceID] = buckets
        self.planUtilizationHistoryRevision &+= 1
        await self.planUtilizationPersistenceCoordinator.enqueue(self.planUtilizationHistory)
    }

    func claudeSwapPlanUtilizationHistorySelection(
        for account: ProviderAccountUsageSnapshot) -> PlanUtilizationHistorySelection
    {
        guard self.planUtilizationHistoryLoaded,
              account.provider == .claude,
              account.localLoginState != nil || ClaudeSwapAccountSource(identitySource: account.id.source) != nil,
              let accountKey = account.historyAccountKey
        else { return .unavailable }
        let buckets = self.planUtilizationHistory[UsageProvider.claude.instanceID] ?? PlanUtilizationHistoryBuckets()
        return buckets.selection(for: accountKey)
    }

    func switchClaudeSwapAccount(
        _ accountID: ProviderAccountIdentity,
        audit: AppAccountSwitchAudit? = nil,
        progressDidChange: (@MainActor () -> Void)? = nil)
    {
        self.claudeSwapTransientState.lastError = L(ClaudeNativePresentation.manualLoginRequired)
        self.claudeSwapTransientState.lastErrorAccountID = accountID
        self.claudeSwapRevision &+= 1
        progressDidChange?()
    }

    func isCurrentClaudeSwapRefresh(
        executablePath: String,
        source: ClaudeSwapAccountSource,
        generation: UInt64?) -> Bool
    {
        !Task.isCancelled && self.isCurrentProviderRefreshGeneration(.claude, generation: generation) && self
            .isEnabled(.claude)
    }

    func isCurrentClaudeSwapConfiguration(
        executablePath: String, source: ClaudeSwapAccountSource, configurationGeneration: UInt64? = nil) -> Bool
    {
        self.isEnabled(.claude) && (configurationGeneration == nil ||
            self.claudeSwapTransientState.configurationGeneration == configurationGeneration)
    }
}
