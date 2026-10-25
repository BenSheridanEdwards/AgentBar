import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

extension UsageStore {
    /// Config order leads; mappings add presentation metadata without hiding the rest of the inventory.
    func mappedAccountMenuRows(for provider: UsageProvider) -> [MergedOverviewRow] {
        // Provider-specific by design: Claude swap owns its rows; missing Codex slots use managed/live auth IDs.
        guard provider != .claude else { return [] }
        let entries = self.settings.agentBarAccountLabels.entries
            .filter { $0.ref.provider.rawValue == provider.rawValue }
        guard !entries.isEmpty else { return [] }
        let mapped = entries.map { self.mappedAccountMenuRow($0, provider: provider) }
        return mapped + self.unmappedAccountMenuRows(for: provider, entries: entries)
    }

    func missingMappedCodexMenuRows() -> [MergedOverviewRow] {
        self.settings.agentBarAccountLabels.entries.filter {
            $0.ref.provider == .codex && self.mappedCodexAccount($0) == nil
        }.map { self.mappedAccountMenuRow($0, provider: .codex) }
    }

    private func mappedCodexAccount(_ entry: AgentBarAccountLabels.Entry) -> CodexVisibleAccount? {
        self.settings.codexVisibleAccountProjectionForMenuDisplay?.visibleAccounts.first { account in
            switch entry.ref.source {
            case .codexManaged: account.storedAccountID?.uuidString.lowercased() == entry.ref.opaqueID
            case .codexSystem: account.isLive && account.storedAccountID == nil
            default: false
            }
        }
    }

    private func mappedAccountMenuRow(
        _ entry: AgentBarAccountLabels.Entry,
        provider: UsageProvider) -> MergedOverviewRow
    {
        MergedOverviewRow(
            provider: provider.instanceID,
            accountID: entry.ref.accountId,
            model: self.menuCardModel(for: provider, context: .account(
                self.mappedAccountCardContext(entry, provider: provider))))
    }

    private func mappedAccountCardContext(
        _ entry: AgentBarAccountLabels.Entry,
        provider: UsageProvider) -> UsageMenuCardContext.Account
    {
        var context = UsageMenuCardContext.Account(
            snapshot: nil, error: nil, info: AccountInfo(email: entry.label, plan: nil), displayLabel: entry.label)
        var found = false
        var awaitingRefresh = false
        switch entry.ref.source {
        case .tokenAccount:
            let accounts = self.settings.tokenAccounts(for: provider)
            if let account = accounts.first(where: { $0.id.uuidString.lowercased() == entry.ref.opaqueID }) {
                found = true
                let record = self.validTokenAccountSnapshots(provider: provider, accounts: accounts)
                    .first { $0.id == account.id }
                awaitingRefresh = record == nil
                context.snapshot = record?.snapshot
                context.error = record?.error
                context.sourceLabel = record?.sourceLabel
                context.tokenAccountID = account.id
                context.historySelection = self.planUtilizationHistorySelection(for: provider, account: account)
            }
        case .codexManaged, .codexSystem:
            let projection = self.settings.codexVisibleAccountProjectionForMenuDisplay
            awaitingRefresh = projection == nil
            if let account = self.mappedCodexAccount(entry) {
                found = true
                let record = self.codexAccountSnapshots.first {
                    $0.id == account.id && Self.codexPriorSnapshotAccountMatches($0.account, account: account)
                }
                awaitingRefresh = record == nil
                context.snapshot = record?.snapshot
                context.error = CodexAccountHealth.status(for: account, error: record?.error).label
                context.privacyOrdinal = projection.flatMap {
                    CodexAccountSwitcherLabeling.ordinals(for: $0.visibleAccounts)[account.id]
                }.flatMap { PersonalInfoRedactor.AccountOrdinal($0) }
                context.credits = record?.credits
                context.sourceLabel = record?.sourceLabel
                context.historySelection = self.codexPlanUtilizationHistorySelection(forVisibleAccount: account)
            }
        case .grokManaged:
            // Discovery publishes a record even for a missing account or a failed load.
            awaitingRefresh = self.grokManagedAccountSnapshots[entry.ref.opaqueID] == nil
            if let record = self.grokManagedAccountSnapshots[entry.ref.opaqueID] {
                found = true
                context.snapshot = record.snapshot
                context.error = record.error
                context.sourceLabel = record.sourceLabel
            }
        case .grokSystem, .opencodegoAmbient:
            // A selected or recently removed token still owns its cached snapshot until ambient refresh starts.
            found = true
            awaitingRefresh = true
            if self.settings.effectiveSelectedTokenAccount(for: provider) == nil,
               !self.tokenAccountLiveStateProviders.contains(provider.instanceID)
            {
                context.snapshot = self.presentationSnapshot(for: provider)
                context.error = self.userFacingError(for: provider)
                context.sourceLabel = self.lastSourceLabels[provider.instanceID]
            } else if let record = self.mappedAmbientAccountSnapshots[provider],
                      record.configRevision == self.settings.providerConfigRevision(for: provider)
            {
                awaitingRefresh = false
                context.snapshot = record.snapshot
                context.error = record.error
                context.sourceLabel = record.sourceLabel
            }
        case .claudeSwap:
            break
        }
        if self.isMappedAccountLive(entry) {
            context.plan = .label("Live")
            context.planEmphasis = .active
        }
        if context.snapshot == nil, context.error == nil {
            if awaitingRefresh {
                context.subtitle = L("No usage fetched yet")
            } else {
                context.error = found ? L("Usage unavailable.") : L("Mapped account was not found.")
            }
        }
        return context
    }

    private func isMappedAccountLive(_ entry: AgentBarAccountLabels.Entry) -> Bool {
        if entry.ref.provider == .codex { return self.mappedCodexAccount(entry)?.isLive == true }
        guard !CodexCredentialFileAccess.isTestContext else { return false }
        switch entry.ref.source {
        case .grokManaged:
            guard let paths = try? AgentBarStatePaths.production() else { return false }
            let coordinator = GrokAccountPromotionCoordinator(
                store: .init(fileURL: paths.managedGrokAccounts),
                homes: .init(baseEnvironment: [:], userHome: FileManager.default.homeDirectoryForCurrentUser),
                audit: .production())
            return (try? coordinator.liveManagedAccountID()?.uuidString.lowercased()) == entry.ref.opaqueID
        case .tokenAccount where entry.ref.provider == .opencodego:
            guard let account = self.settings.tokenAccounts(for: .opencodego)
                .first(where: { $0.id.uuidString.lowercased() == entry.ref.opaqueID }) else { return false }
            let environment = ProcessInfo.processInfo.environment
            let root = environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share")
            let canonicalRoot = root.appendingPathComponent("opencode").resolvingSymlinksInPath()
            let coordinator = OpenCodeGoAccountPromotionCoordinator(
                authURL: canonicalRoot.appendingPathComponent("auth.json"),
                databaseURL: canonicalRoot.appendingPathComponent("opencode.db"),
                audit: .production())
            return (try? coordinator.isLive(account: account)) == true
        case .codexManaged, .codexSystem:
            return self.mappedCodexAccount(entry)?.isLive == true
        default: return false
        }
    }

    private func unmappedAccountMenuRows(
        for provider: UsageProvider,
        entries: [AgentBarAccountLabels.Entry]) -> [MergedOverviewRow]
    {
        var rows: [MergedOverviewRow] = []
        // Provider-specific by design: Codex managed/live auth profiles use the reconciled visible-account inventory.
        if provider == .codex, let projection = self.settings.codexVisibleAccountProjectionForMenuDisplay {
            let mappedIDs = Set(entries.compactMap { self.mappedCodexAccount($0)?.id })
            rows += projection.visibleAccounts.filter { !mappedIDs.contains($0.id) }.map { account in
                let record = self.codexAccountSnapshots.first {
                    $0.id == account.id && Self.codexPriorSnapshotAccountMatches($0.account, account: account)
                }
                return MergedOverviewRow(
                    provider: provider.instanceID,
                    accountID: account.id,
                    model: self.codexAccountMenuCardModel(for: account, accountSnapshot: record))
            }
        }
        let accounts = self.settings.tokenAccounts(for: provider)
        let cached = self.validTokenAccountSnapshots(provider: provider, accounts: accounts)
        let mappedTokens = Set(entries.filter { $0.ref.source == .tokenAccount }.map(\.ref.opaqueID))
        rows += accounts.filter { !mappedTokens.contains($0.id.uuidString.lowercased()) }.map { account in
            let record = cached.first { $0.id == account.id } ?? TokenAccountUsageSnapshot(
                account: account, snapshot: nil, error: nil, sourceLabel: nil, cacheKey: "")
            return MergedOverviewRow(
                provider: provider.instanceID,
                accountID: account.id.uuidString,
                model: self.tokenAccountMenuCardModel(for: provider, accountSnapshot: record))
        }
        // Provider-specific by design: Grok CLI-home and OpenCode Go ambient-cookie rows survive without saved tokens.
        let ambientSource: AccountSourceKind? = switch provider {
        case .grok: .grokSystem
        case .opencodego: .opencodegoAmbient
        default: nil
        }
        if let ambientSource, !entries.contains(where: { $0.ref.source == ambientSource }),
           self.settings.effectiveSelectedTokenAccount(for: provider) == nil,
           !self.tokenAccountLiveStateProviders.contains(provider.instanceID),
           self.presentationSnapshot(for: provider) != nil || self.userFacingError(for: provider) != nil
        {
            rows.append(.init(
                provider: provider.instanceID,
                accountID: ambientSource.rawValue,
                model: self.menuCardModel(for: provider)))
        }
        return rows
    }
}
