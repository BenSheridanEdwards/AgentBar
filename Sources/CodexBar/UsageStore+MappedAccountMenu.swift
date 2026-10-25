import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

extension UsageStore {
    /// Config order and identity own these cards. Missing source rows never inherit the ambient account.
    func mappedAccountMenuRows(for provider: UsageProvider) -> [MergedOverviewRow] {
        guard provider != .claude else { return [] }
        let entries = self.settings.agentBarAccountLabels.entries
            .filter { $0.ref.provider.rawValue == provider.rawValue }
        return entries.map { entry in
            let context = self.mappedAccountCardContext(entry, provider: provider)
            return MergedOverviewRow(
                provider: provider.instanceID,
                accountID: entry.ref.accountId,
                model: self.menuCardModel(for: provider, context: .account(context)))
        }
    }

    private func mappedAccountCardContext(
        _ entry: AgentBarAccountLabels.Entry,
        provider: UsageProvider) -> UsageMenuCardContext.Account
    {
        var context = UsageMenuCardContext.Account(
            snapshot: nil, error: nil, info: AccountInfo(email: entry.label, plan: nil))
        switch entry.ref.source {
        case .tokenAccount:
            let accounts = self.settings.tokenAccounts(for: provider)
            if let account = accounts.first(where: { $0.id.uuidString.lowercased() == entry.ref.opaqueID }) {
                let record = self.validTokenAccountSnapshots(provider: provider, accounts: accounts)
                    .first { $0.id == account.id }
                context.snapshot = record?.snapshot
                context.error = record?.error
                context.sourceLabel = record?.sourceLabel
                context.tokenAccountID = account.id
                context.historySelection = self.planUtilizationHistorySelection(for: provider, account: account)
            }
        case .codexManaged, .codexSystem:
            if let projection = self.settings.codexVisibleAccountProjectionForMenuDisplay,
               let account = projection.visibleAccounts.first(where: { account in
                   if entry.ref.source == .codexManaged {
                       return account.storedAccountID?.uuidString.lowercased() == entry.ref.opaqueID
                   }
                   return account.isLive && account.storedAccountID == nil
               })
            {
                let record = self.codexAccountSnapshots.first {
                    $0.id == account.id && Self.codexPriorSnapshotAccountMatches($0.account, account: account)
                }
                context.snapshot = record?.snapshot
                context.error = CodexAccountHealth.status(for: account, error: record?.error).label
                context.credits = record?.credits
                context.sourceLabel = record?.sourceLabel
                context.historySelection = self.codexPlanUtilizationHistorySelection(forVisibleAccount: account)
            }
        case .grokManaged:
            if let record = self.grokManagedAccountSnapshots[entry.ref.opaqueID] {
                context.snapshot = record.snapshot
                context.error = record.error
                context.sourceLabel = record.sourceLabel
            }
        case .claudeSwap, .grokSystem, .opencodegoAmbient:
            break
        }
        return context
    }
}
