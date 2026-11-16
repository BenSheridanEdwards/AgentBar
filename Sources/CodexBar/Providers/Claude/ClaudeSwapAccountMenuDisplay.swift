import CodexBarCore
import Foundation

struct ClaudeSwapAccountMenuDisplay {
    let accounts: [ProviderAccountUsageSnapshot]
    let layout: MultiAccountMenuLayout
    let switchingAccountID: ProviderAccountIdentity?
    let errorAccountID: ProviderAccountIdentity?
    var inspectedAccountID: ProviderAccountIdentity?
    var now: Date = .init()

    var showsSwitcher: Bool {
        self.layout == .segmented && self.accounts.count > 1
    }

    var showsNoActiveAccount: Bool {
        !self.accounts.contains { ClaudeSwapAccountSource(identitySource: $0.id.source) == .tcr } &&
            !self.accounts.contains(where: \.isActive)
    }

    var displayedAccount: ProviderAccountUsageSnapshot? {
        // Keep pending/failed activation details attached to the requested stable slot.
        for id in [self.switchingAccountID, self.inspectedAccountID, self.errorAccountID].compactMap(\.self) {
            if let account = self.accounts.first(where: { $0.id == id }) {
                return account
            }
        }
        return self.accounts.first(where: \.isActive)
            ?? self.accounts.first { $0.usageRetryAt.map { $0 > self.now } == true }
            ?? self.accounts.first { $0.localLoginState != nil }
    }

    static func label(for account: ProviderAccountUsageSnapshot, hidePersonalInfo: Bool) -> String {
        PersonalInfoRedactor.redactAccountLabel(
            account.displayLabel,
            isEnabled: hidePersonalInfo,
            ordinal: self.privacyOrdinal(for: account))
    }

    static func activatesAccount(_ account: ProviderAccountUsageSnapshot) -> Bool {
        !account.isActive && account.canActivate
    }

    static func chipHelp(for account: ProviderAccountUsageSnapshot, hidePersonalInfo: Bool) -> String {
        let label = self.label(for: account, hidePersonalInfo: hidePersonalInfo)
        if account.localLoginState != nil, !account.isActive { return L("Log in with claude /login in Terminal") }
        return self.activatesAccount(account) ? L("Switch Claude Code to %@", label) : L("Details for %@", label)
    }

    static func privacyOrdinal(for account: ProviderAccountUsageSnapshot) -> PersonalInfoRedactor.AccountOrdinal? {
        guard account.provider == .claude,
              ClaudeSwapAccountSource(identitySource: account.id.source) != nil,
              let number = Int(account.id.opaqueID)
        else { return nil }
        return PersonalInfoRedactor.AccountOrdinal(number)
    }

    static func cardContext(
        for account: ProviderAccountUsageSnapshot,
        planLabel: String?,
        adapterError: String?,
        switchError: String?,
        historySelection: PlanUtilizationHistorySelection? = nil,
        now: Date = Date(),
        includesStoredTokenCosts: Bool = false) -> UsageMenuCardContext
    {
        let suppressLegacyError = account.localLoginState == nil && account.usesLastKnownUsage &&
            account.usageIsTemporarilyUnavailable
        let message = ClaudeNativePresentation.neutralDiagnostic(suppressLegacyError ? nil : account.error)
            ?? account.localLoginState.map { ClaudeNativePresentation.message(state: $0) }
        var subtitle = message.map { L($0) }
        if account.sourceLabel == "Saved token", !account.isActive, account.usesLastKnownUsage,
           let capturedAt = account.snapshot?.updatedAt
        {
            subtitle = L("Usage from saved token · as of %dm ago", max(0, Int(now.timeIntervalSince(capturedAt) / 60)))
        }
        return .account(.init(
            snapshot: account.snapshot,
            error: nil,
            quotaRefreshFailed: account.usesLastKnownUsage || adapterError != nil,
            info: AccountInfo(email: account.displayLabel, plan: nil),
            privacyOrdinal: self.privacyOrdinal(for: account),
            displayLabel: account.displayLabel,
            historySelection: historySelection,
            plan: account.localLoginState == nil ? .label(planLabel) : .automatic,
            planEmphasis: account.isActive ? .active : .none,
            lastKnownUsageCapturedAt: account.usesLastKnownUsage ? account.snapshot?.updatedAt : nil,
            usageRetryAt: account.usageRetryAt,
            subtitle: subtitle,
            sourceLabel: account.sourceLabel == "Saved token" ? L("Saved token") : "Claude Code",
            includesStoredTokenCosts: includesStoredTokenCosts))
    }

    static func actionLabel(
        for account: ProviderAccountUsageSnapshot,
        switchingAccountID: ProviderAccountIdentity?,
        switchInFlight: Bool,
        switchPhase: ClaudeSwapSwitchPhase?) -> String?
    {
        if account.localLoginState != nil { return nil }
        if switchingAccountID == account.id, let switchPhase {
            return switch switchPhase {
            case .activating: L("Switching account…")
            case .reconciling: L("Refreshing account status…")
            }
        }
        if account.isActive, !account.canActivate { return L("Active") }
        guard !switchInFlight, account.canActivate else { return nil }
        return account.isActive ? L("Re-authenticate") : L("Switch Account...")
    }
}
