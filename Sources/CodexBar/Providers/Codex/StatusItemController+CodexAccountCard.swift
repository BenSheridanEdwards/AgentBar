import CodexBarCore

extension UsageStore {
    func codexAccountMenuCardModel(
        for account: CodexVisibleAccount,
        accountSnapshot: CodexAccountUsageSnapshot?) -> UsageMenuCardView.Model?
    {
        let label = CodexAccountSwitcherLabeling.configuredLabel(
            for: account, accountLabels: self.settings.agentBarAccountLabels)
        return self.menuCardModel(
            for: .codex,
            context: .account(.init(
                snapshot: accountSnapshot?.snapshot,
                error: CodexAccountHealth.status(for: account, error: accountSnapshot?.error).label
                    ?? (label != nil && accountSnapshot?.snapshot == nil ? L("Usage unavailable.") : nil),
                info: AccountInfo(
                    email: label ?? account.email,
                    plan: account.workspaceLabel),
                displayLabel: label,
                historySelection: self.codexPlanUtilizationHistorySelection(forVisibleAccount: account),
                credits: accountSnapshot?.credits)))
    }
}
