import CodexBarCore
import SwiftUI

struct ClaudeProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .claude
    let supportsLoginFlow = false

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation { _ in "Claude Code" }
    }

    @MainActor
    func observeSettings(_ settings: SettingsStore) { _ = settings.debugDisableKeychainAccess }

    @MainActor
    func settingsSnapshot(context: ProviderSettingsSnapshotContext) -> ProviderSettingsSnapshotContribution? {
        .claude(context.settings.claudeSettingsSnapshot(tokenOverride: nil))
    }

    @MainActor
    func tokenAccountsVisibility(context _: ProviderSettingsContext, support _: TokenAccountSupport) -> Bool { false }

    func makeRuntime() -> (any ProviderRuntime)? { ClaudeProviderRuntime() }

    @MainActor
    func defaultSourceLabel(context _: ProviderSourceLabelContext) -> String? { "Claude Code" }

    @MainActor
    func sourceMode(context _: ProviderSourceModeContext) -> ProviderSourceMode { .auto }

    @MainActor
    func settingsActions(context _: ProviderSettingsContext) -> [ProviderSettingsActionsDescriptor] {
        [.init(
            id: "claude-native-login",
            title: L("Claude Code login"),
            subtitle: L("Log in with claude /login in Terminal. Agent Bar observes that login automatically."),
            actions: [],
            isVisible: nil)]
    }

    @MainActor
    func runLoginFlow(context _: ProviderLoginContext) async -> Bool { false }

    @MainActor
    func appendUsageMenuEntries(context: ProviderMenuUsageContext, entries: inout [ProviderMenuEntry]) {
        if context.snapshot?.secondary == nil {
            entries.append(.text(L("Weekly usage unavailable for this account."), .secondary))
        }

        if let cost = context.snapshot?.providerCost,
           context.settings.showOptionalCreditsAndExtraUsage,
           cost.currencyCode != "Quota"
        {
            func formatCost(_ value: Double) -> String {
                UsageFormatter.convertedCostString(
                    value,
                    preferredCurrency: context.settings.preferredCurrencyCode,
                    providerCurrency: cost.currencyCode)
            }
            if cost.limit > 0 {
                let used = formatCost(cost.used)
                let limit = formatCost(cost.limit)
                entries.append(.text(String(format: L("extra_usage_format"), used, limit), .primary))
            }
            if let balance = cost.balance {
                let value = formatCost(balance)
                let label = cost.limit > 0 ? L("Balance") : L("Credits")
                entries.append(.text("\(label): \(value)", .primary))
            }
        }
    }

    @MainActor
    func loginMenuAction(context _: ProviderMenuLoginContext)
    -> (label: String, action: MenuDescriptor.MenuAction)? { nil }
}
