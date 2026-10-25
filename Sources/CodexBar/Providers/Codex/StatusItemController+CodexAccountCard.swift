import CodexBarCore

extension UsageStore {
    func codexAccountMenuCardModel(
        for account: CodexVisibleAccount,
        accountSnapshot: CodexAccountUsageSnapshot?) -> UsageMenuCardView.Model?
    {
        let label = CodexAccountSwitcherLabeling.configuredLabel(
            for: account, accountLabels: self.settings.agentBarAccountLabels)
        let error = CodexAccountHealth.status(for: account, error: accountSnapshot?.error).label
            ?? (accountSnapshot != nil && accountSnapshot?.snapshot == nil ? L("Usage unavailable.") : nil)
        let ordinal = self.settings.codexVisibleAccountProjectionForMenuDisplay.flatMap {
            CodexAccountSwitcherLabeling.ordinals(for: $0.visibleAccounts)[account.id]
        }.flatMap { PersonalInfoRedactor.AccountOrdinal($0) }
        return self.menuCardModel(
            for: .codex,
            context: .account(.init(
                snapshot: accountSnapshot?.snapshot,
                error: error,
                info: AccountInfo(
                    email: label ?? account.email,
                    plan: account.workspaceLabel),
                privacyOrdinal: label == nil ? nil : ordinal,
                displayLabel: label,
                historySelection: self.codexPlanUtilizationHistorySelection(forVisibleAccount: account),
                plan: account.isLive ? .label("Live") : .automatic,
                planEmphasis: account.isLive ? .active : .none,
                subtitle: accountSnapshot == nil && error == nil ? L("No usage fetched yet") : nil,
                credits: accountSnapshot?.credits)))
    }
}
