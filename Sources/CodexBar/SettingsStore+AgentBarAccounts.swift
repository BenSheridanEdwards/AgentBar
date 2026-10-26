import AgentBarKit
import CodexBarCore
import Foundation

extension SettingsStore {
    /// A system mapping names an account, not whichever principal happens to occupy the default home later.
    func preserveCodexSystemAccountMapping(managedAccountID: UUID) {
        do {
            let document = try self.configSnapshot.encodedData()
            let loaded = try AgentBarConfigLoader.decode(document)
            guard let mapping = loaded.config.accounts.first(where: { $0.ref.source == .codexSystem }) else { return }
            // Provider-specific by design: Codex system labels must follow the displaced owner into managed storage.
            let existing = loaded.config.accounts.contains {
                $0.ref == AccountRef(provider: .codex, source: .codexManaged, opaqueID: managedAccountID.uuidString)
            }
            let rawAccounts = try AccountConfigEditor.accountsValue(in: document) ?? Data("[]".utf8)
            let accounts = try existing ? AccountConfigEditor.removingAccount(in: rawAccounts, key: mapping.accountKey)
                : AccountConfigEditor.mapAccount(
                    in: rawAccounts,
                    key: mapping.accountKey,
                    provider: .codex,
                    source: .init(kind: .codexManaged, id: managedAccountID.uuidString),
                    label: nil)
            self.updateConfig(reason: "codex-system-owner", affectsBackgroundWork: false) {
                $0.setOpaqueSection("accounts", data: accounts)
            }
            self.agentBarAccountLabels = .load(config: self.configSnapshot)
        } catch {
            CodexBarLog.logger("account-switch").warning("Could not preserve the system account label mapping")
        }
    }

    func selectedAgentBarAccountLabel(for provider: UsageProvider) -> String? {
        guard self.agentBarAccountLabels.entries.contains(where: { $0.ref.provider.rawValue == provider.rawValue })
        else { return nil }
        if let account = self.effectiveSelectedTokenAccount(for: provider),
           let mappedProvider = AccountProvider(rawValue: provider.rawValue),
           let label = self.agentBarAccountLabels.label(
               provider: mappedProvider, source: .tokenAccount, id: account.id.uuidString)
        { return label }
        // Provider-specific by design: Codex labels use managed/live auth projections; Grok CLI homes and
        // OpenCode Go ambient cookies have separate slots when no saved token account is selected.
        if provider == .codex,
           let projection = self.codexVisibleAccountProjectionForMenuDisplay,
           let account = projection.visibleAccounts.first(where: { $0.id == projection.activeVisibleAccountID })
        {
            return CodexAccountSwitcherLabeling.configuredLabel(for: account, accountLabels: self.agentBarAccountLabels)
        }
        if self.effectiveSelectedTokenAccount(for: provider) == nil {
            let source: AccountSourceKind? = switch provider {
            case .grok: .grokSystem
            case .opencodego: .opencodegoAmbient
            default: nil
            }
            if let source {
                return self.agentBarAccountLabels.entries.first {
                    $0.ref.provider.rawValue == provider.rawValue && $0.ref.source == source
                }?.label
            }
        }
        return nil
    }

    func configuredTokenAccountLabel(for provider: UsageProvider, id: UUID) -> String? {
        guard let provider = AccountProvider(rawValue: provider.rawValue) else { return nil }
        return self.agentBarAccountLabels.label(provider: provider, source: .tokenAccount, id: id.uuidString)
    }

    func accountLabel(for provider: UsageProvider, tokenAccount: ProviderTokenAccount) -> ProviderTokenAccount {
        guard let provider = AccountProvider(rawValue: provider.rawValue),
              let label = self.agentBarAccountLabels.label(
                  provider: provider, source: .tokenAccount, id: tokenAccount.id.uuidString)
        else { return tokenAccount }
        return ProviderTokenAccount(
            id: tokenAccount.id,
            label: label,
            token: tokenAccount.token,
            addedAt: tokenAccount.addedAt,
            lastUsed: tokenAccount.lastUsed,
            externalIdentifier: tokenAccount.externalIdentifier,
            usageScope: tokenAccount.usageScope,
            organizationID: tokenAccount.organizationID,
            workspaceID: tokenAccount.workspaceID,
            claudeConfigDirectory: tokenAccount.claudeConfigDirectory,
            seatCreditEntitlement: tokenAccount.seatCreditEntitlement,
            modelRateLimits: tokenAccount.modelRateLimits)
    }
}

extension UsageStore {
    var claudeSwapVisibleAccountSnapshots: [ProviderAccountUsageSnapshot] {
        // Provider-specific by design: The selected Claude token account owns Claude reads; claude-swap rows are hidden
        // while one is selected.
        guard self.settings.effectiveSelectedTokenAccount(for: .claude) == nil else { return [] }
        return self.claudeSwapAccountSnapshots
    }

    /// Presentation can precede discovery. Missing slots are neutral until the first discovery finishes.
    var claudeSwapPresentationAccounts: [ProviderAccountUsageSnapshot] {
        guard self.settings.effectiveSelectedTokenAccount(for: .claude) == nil else { return [] }
        var rows = self.settings.agentBarAccountLabels.claudeSwapAccounts(self.claudeSwapVisibleAccountSnapshots)
        for entry in self.settings.agentBarAccountLabels.entries where entry.ref.provider == .claude {
            let id = ProviderAccountIdentity(source: entry.ref.source.rawValue, opaqueID: entry.ref.opaqueID)
            if !rows.contains(where: { $0.id == id }) {
                rows.append(.init(
                    id: id,
                    provider: .claude,
                    displayLabel: entry.label,
                    isActive: false,
                    snapshot: nil,
                    error: L("Claude Code login could not be determined"),
                    sourceLabel: "Claude Code",
                    localLoginState: .unavailable))
            }
        }
        return rows
    }
}
