import CodexBarCore
import Foundation

extension UsageStore {
    func reconcileClaudeSelection(for instanceID: ProviderInstanceID) {
        // Provider-specific by design: Claude selection reconciliation restores only matching selected-account quota
        // after cancellation.
        guard instanceID == .claude else { return }
        self.reconcileSelectedTokenAccountSnapshotBeforeRefresh(
            provider: .claude, accounts: self.settings.tokenAccounts(for: .claude))
    }

    func restoreCancelledSelectedClaudeAccount(
        _ provider: UsageProvider,
        error: Error,
        account: ProviderTokenAccount?,
        prior: TokenAccountUsageSnapshot?) -> Bool
    {
        guard provider == .claude, let account,
              self.settings.effectiveSelectedTokenAccount(for: provider)?.id == account.id,
              Self.errorIsCancellation(error) else { return false }
        guard let prior = self.matchingTokenAccountSnapshot(prior, provider: provider, account: account),
              let snapshot = prior.snapshot
        else {
            self.clearClaudeCredentialDerivedStateForCredentialSwap()
            self.errors[provider.instanceID] = nil
            return true
        }
        self.cacheTokenAccountSnapshot(
            provider: provider, account: account, snapshot: snapshot, sourceLabel: prior.sourceLabel)
        self.activateCachedTokenAccountSnapshot(provider: provider, accountID: account.id)
        self.errors[provider.instanceID] = nil
        return true
    }

    func clearSelectedClaudeUsageAfterFailure(_ error: Error) {
        self.clearClaudeCredentialDerivedStateForCredentialSwap()
        // Provider-specific by design: Selected Claude failures clear Claude quota and widget caches and record
        // account-scoped backoff.
        self.lastWidgetSourceSnapshots[.claude] = nil
        self.invalidatedQueuedWidgetProviders.insert(.claude)
        if let account = self.settings.effectiveSelectedTokenAccount(for: .claude) {
            var cached = self.accountSnapshots[.claude] ?? []
            cached.removeAll { $0.account.id == account.id }
            cached.append(TokenAccountUsageSnapshot(
                account: account,
                snapshot: nil,
                error: error.localizedDescription,
                sourceLabel: nil,
                cacheKey: self.tokenAccountSnapshotCacheKey(provider: .claude, account: account),
                fetchError: error))
            self.accountSnapshots[.claude] = cached
        }
        self.snapshots.removeValue(forKey: .claude)
        self.lastKnownResetSnapshots.removeValue(forKey: .claude)
        self.lastSourceLabels.removeValue(forKey: .claude)
        self.clearProviderDerivedTokenSnapshot(for: .claude)
        self.errors[.claude] = error.localizedDescription
        self.failureGates[.claude]?.reset()
    }

    func failSelectedClaudeAccount(
        _ provider: UsageProvider, error: Error, account: ProviderTokenAccount?) -> Bool
    {
        guard provider == .claude, let account,
              self.settings.effectiveSelectedTokenAccount(for: .claude)?.id == account.id else { return false }
        self.clearSelectedClaudeUsageAfterFailure(error)
        self.recordClaudeUsageBackoff(provider: provider, error: error, accountID: account.id)
        self.emitHook(.refreshFailed, provider: provider.instanceID, status: Self.refreshFailureHookStatus(error))
        return true
    }

    func publishSelectedAccountFailure(
        _ error: Error,
        provider: UsageProvider,
        preserving snapshot: UsageSnapshot?,
        sourceLabel: String?,
        hadPriorData: Bool)
    {
        // Provider-specific by design: A selected Claude token account failure clears Claude quota instead of
        // publishing retained usage.
        if provider == .claude, self.settings.effectiveSelectedTokenAccount(for: .claude) != nil {
            self.clearSelectedClaudeUsageAfterFailure(error)
            return
        }
        guard let message = self.tokenAccountErrorMessage(error) else {
            self.errors[provider.instanceID] = nil
            return
        }
        if let snapshot {
            self.snapshots[provider.instanceID] = snapshot
            self.lastKnownResetSnapshots[provider.instanceID] = snapshot
            self.lastSourceLabels[provider.instanceID] = sourceLabel
            self.installProviderDerivedTokenSnapshot(from: snapshot, for: provider)
        }
        let shouldSurface = self.failureGates[provider.instanceID]?
            .shouldSurfaceError(onFailureWithPriorData: hadPriorData) ?? true
        self.errors[provider.instanceID] = shouldSurface ? message : nil
        if shouldSurface, snapshot == nil {
            self.invalidateGenericWidgetUsage(for: provider)
            self.snapshots.removeValue(forKey: provider.instanceID)
            self.clearProviderDerivedTokenSnapshot(for: provider)
        }
    }
}
