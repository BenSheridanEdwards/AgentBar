import CodexBarCore
import Foundation

struct MergedOverviewRow {
    let provider: ProviderInstanceID
    let accountID: String?
    let model: UsageMenuCardView.Model?

    var id: String {
        self.provider.rawValue + (self.accountID.map { "/account/" + $0 } ?? "")
    }

    static func providerID(from rowID: String) -> ProviderInstanceID? {
        ProviderInstanceID(rawValue: rowID.components(separatedBy: "/account/")[0])
    }
}

extension UsageStore {
    /// The snapshot the menu-bar indicator should render for a provider instance.
    /// When the claude-swap adapter owns Claude account presentation, the active
    /// account's snapshot drives the bar so the indicator agrees with the account
    /// cards shown in the menu; the ambient provider snapshot remains the fallback
    /// whenever the adapter is disabled, below its presentation threshold, or the
    /// active account has no usable usage windows.
    func menuBarSnapshot(for instanceID: ProviderInstanceID) -> UsageSnapshot? {
        // Provider-specific by design: claude-swap adapter owns Claude menu-bar presentation; see #2731.
        self.claudeSwapMenuBarSnapshotOverride(for: instanceID) ?? self.snapshot(for: instanceID)
    }

    func tokenAccountMenuCardModel(
        for provider: UsageProvider,
        accountSnapshot: TokenAccountUsageSnapshot) -> UsageMenuCardView.Model?
    {
        let account = self.settings.accountLabel(for: provider, tokenAccount: accountSnapshot.account)
        let label = account.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let mappedLabel = self.settings.configuredTokenAccountLabel(for: provider, id: account.id)
        let isPending = accountSnapshot.cacheKey.isEmpty && accountSnapshot.snapshot == nil
        let pendingError = isPending ? self.errors[provider.instanceID] : nil
        let pendingRetryAt: Date? = if provider == .claude, isPending,
                                       self.settings.effectiveSelectedTokenAccount(for: .claude)?.id == account.id
        {
            self.currentClaudeUsageRetryAt()
        } else {
            nil
        }
        return self.menuCardModel(
            for: provider,
            context: .account(.init(
                snapshot: accountSnapshot.snapshot,
                error: accountSnapshot.error ?? pendingError,
                info: AccountInfo(email: label.isEmpty ? nil : label, plan: nil),
                displayLabel: mappedLabel,
                historySelection: self.planUtilizationHistorySelection(
                    for: provider,
                    account: accountSnapshot.account),
                usageRetryAt: accountSnapshot.usageRetryAt ?? pendingRetryAt,
                tokenAccountID: accountSnapshot.account.id)))
    }

    /// Expand only the already-selected providers; account rows do not consume provider slots.
    func mergedOverviewRows(
        for providers: [ProviderInstanceID],
        claudeSwapInspectedAccountID: ProviderAccountIdentity? = nil) -> [MergedOverviewRow]
    {
        providers.flatMap { instanceID -> [MergedOverviewRow] in
            guard let provider = instanceID.firstPartyProvider else {
                return UserProviderPluginRegistry.plugin(for: instanceID) == nil
                    ? [] : [MergedOverviewRow(provider: instanceID, accountID: nil, model: nil)]
            }
            let accounts = self.mergedOverviewAccountRows(
                for: provider, inspectedAccountID: claudeSwapInspectedAccountID)
            if !accounts.isEmpty { return accounts }
            let model = self.menuCardModel(for: provider)
            return model.isOverviewErrorOnly ? [] : [MergedOverviewRow(
                provider: instanceID, accountID: nil, model: model)]
        }
    }

    private func mergedOverviewAccountRows(
        for provider: UsageProvider,
        inspectedAccountID: ProviderAccountIdentity?) -> [MergedOverviewRow]
    {
        let allAccounts = self.settings.mergedOverviewAllAccounts
        let mapped = self.mappedAccountMenuRows(for: provider)
        if allAccounts, !mapped.isEmpty { return mapped }
        // Provider-specific by design: claude-swap and tcr expose the same Claude account projection.
        let claudeAccounts = provider == .claude ? self.claudeSwapPresentationAccounts : []
        if ClaudeSwapMenuPrecedence.prefersClaudeSwap(
            provider: provider,
            accountCount: claudeAccounts.count,
            showSingleAccount: self.settings.claudeSwapShowSingleAccount)
        {
            let display = ClaudeSwapAccountMenuDisplay(
                accounts: claudeAccounts,
                layout: self.settings.multiAccountMenuLayout,
                switchingAccountID: self.claudeSwapTransientState.switchingAccountID,
                errorAccountID: self.claudeSwapTransientState.lastErrorAccountID,
                inspectedAccountID: inspectedAccountID)
            let accounts = allAccounts ? display.accounts : display.displayedAccount.map { [$0] } ?? []
            return accounts.map { account in
                let model = self.menuCardModel(for: provider, context: ClaudeSwapAccountMenuDisplay.cardContext(
                    for: account,
                    planLabel: nil,
                    adapterError: self.claudeSwapLastError,
                    switchError: self.claudeSwapTransientState.lastErrorAccountID == account.id
                        ? self.claudeSwapTransientState.lastError : nil,
                    historySelection: self.claudeSwapPlanUtilizationHistorySelection(for: account),
                    includesStoredTokenCosts: !allAccounts))
                return MergedOverviewRow(
                    provider: provider.instanceID,
                    accountID: allAccounts ? account.id.source + ":" + account.id.opaqueID : nil,
                    model: model)
            }
        }
        guard allAccounts else { return [] }
        // Provider-specific by design: managed Codex accounts use the cached visible-account inventory.
        if provider == .codex,
           let projection = self.settings.codexVisibleAccountProjectionForMenuDisplay,
           projection.visibleAccounts.count > 1
        {
            let labels = CodexAccountSwitcherLabeling.labels(
                for: projection.visibleAccounts,
                hidePersonalInfo: self.settings.hidePersonalInfo,
                accountLabels: self.settings.agentBarAccountLabels)
            return projection.visibleAccounts.map { account in
                let record = self.codexAccountSnapshots.first {
                    $0.id == account.id && Self.codexPriorSnapshotAccountMatches($0.account, account: account)
                }
                var model = self.codexAccountMenuCardModel(for: account, accountSnapshot: record)
                if let label = labels[account.id] { model?.email = label }
                return MergedOverviewRow(provider: provider.instanceID, accountID: account.id, model: model)
            }
        }
        let accounts = self.settings.tokenAccounts(for: provider)
        guard accounts.count > 1, self.settings.effectiveSelectedTokenAccount(for: provider) != nil else { return [] }
        let cached = self.validTokenAccountSnapshots(provider: provider, accounts: accounts)
        return accounts.map { account in
            let record = cached.first { $0.id == account.id } ?? TokenAccountUsageSnapshot(
                account: account, snapshot: nil, error: nil, sourceLabel: nil, cacheKey: "")
            return MergedOverviewRow(
                provider: provider.instanceID,
                accountID: account.id.uuidString,
                model: self.tokenAccountMenuCardModel(for: provider, accountSnapshot: record))
        }
    }
}
