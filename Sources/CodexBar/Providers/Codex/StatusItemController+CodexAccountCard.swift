import CodexBarCore

extension UsageStore {
    func codexMenuAccountName(for provider: UsageProvider, context: UsageMenuCardContext) -> String? {
        guard provider == .codex, !context.isSettings, context.account == nil,
              !self.settings.hidePersonalInfo, self.settings.codexUsageDataSource != .pat,
              self.lastSourceLabels[.codex] != "pat",
              let account = self.settings.codexVisibleAccountProjectionForMenuDisplay?.visibleAccounts
                  .first(where: { $0.isActive }),
                  account.customName != nil
        else { return nil }
        return account.menuDisplayName
    }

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
        var model = self.menuCardModel(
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
        if account.customName != nil, !self.settings.hidePersonalInfo {
            model.providerName = account.menuDisplayName
        }
        return model
    }
}
