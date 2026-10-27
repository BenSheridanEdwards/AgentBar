import AgentBarKit
import CodexBarCore
import Foundation

/// Converts upstream measurements without forwarding display labels, emails or raw provider errors.
/// Live-account matching and readable-auth checks belong to the caller; this mapper performs no I/O.
public enum AccountObservationMapper {
    public static func map(
        _ account: ProviderAccountUsageSnapshot,
        isDisplaySelected: Bool = false,
        measuredBy: MachineID? = nil,
        credentialState: CredentialState? = nil) -> AccountUsageObservation?
    {
        self.map(
            provider: account.provider,
            identity: account.id,
            snapshot: account.snapshot,
            isActive: account.isActive,
            isDisplaySelected: isDisplaySelected,
            canSwitchTo: account.canActivate,
            credentialState: credentialState,
            error: account.error ?? (account.usesLastKnownUsage ? "usage-unavailable" : nil),
            measuredBy: measuredBy)
    }

    public static func map(
        provider: UsageProvider,
        identity: ProviderAccountIdentity? = nil,
        snapshot: UsageSnapshot?,
        isActive: Bool = false,
        isDisplaySelected: Bool = false,
        canSwitchTo: Bool = false,
        credentialState: CredentialState? = nil,
        error: String? = nil,
        measuredBy: MachineID? = nil) -> AccountUsageObservation?
    {
        guard let provider = AccountProvider(rawValue: provider.rawValue),
              let ref = self.reference(provider: provider, identity: identity)
        else { return nil }
        let rules = Rules(provider: provider)
        let credential = credentialState ?? self.credentialState(error: error, hasSnapshot: snapshot != nil)
        let isSystem = ref.source == .codexSystem || ref.source == .grokSystem
        let switchable = rules.alwaysSwitchable || ref.source == .grokManaged || isSystem || canSwitchTo
        var windows: [WindowSample] = []
        if let primary = snapshot?.primary { windows.append(self.sample(primary, kind: rules.primaryKind)) }
        if let secondary = snapshot?.secondary { windows.append(self.sample(secondary, kind: .weekly)) }
        if rules.includesMonthly, let monthly = snapshot?.tertiary {
            windows.append(self.sample(monthly, kind: .monthly))
        }
        return AccountUsageObservation(
            ref: ref,
            isActive: isSystem || isActive,
            isDisplaySelected: isDisplaySelected,
            canSwitchTo: switchable,
            credentialState: credential,
            windows: windows,
            dataConfidence: snapshot.flatMap { UsageConfidence(rawValue: $0.dataConfidence.rawValue) },
            measuredAt: snapshot?.updatedAt,
            measuredBy: measuredBy,
            error: self.safeError(error, credentialState: credential),
            creditBalance: provider == .codex ? CodexExtraUsageCost.alarmBalance(from: snapshot?.providerCost) : nil,
            creditUsed: provider == .codex ? snapshot?.providerCost.flatMap {
                $0.currencyCode == CodexExtraUsageCost.currencyCode ? $0.used : nil
            } : nil,
            creditResetsAt: provider == .codex ? snapshot?.providerCost?.resetsAt : nil,
            spendingCredits: provider == .codex ? snapshot?.providerCost.flatMap { cost in
                guard cost.currencyCode == CodexExtraUsageCost.currencyCode else { return nil }
                return cost.used.isFinite && cost.used > 0
            } : nil,
            creditMeasuredAt: provider == .codex ? snapshot?.providerCost.flatMap { cost in
                guard cost.currencyCode == CodexExtraUsageCost.currencyCode else { return nil }
                return max(cost.updatedAt, cost.balanceUpdatedAt ?? cost.updatedAt)
            } : nil)
    }

    public static func reference(
        provider: AccountProvider,
        identity: ProviderAccountIdentity?) -> AccountRef?
    {
        guard let identity else {
            guard let source = Rules(provider: provider).ambientSource else { return nil }
            return AccountRef(
                provider: provider,
                source: source,
                opaqueID: source == .opencodegoAmbient ? "default" : "live")
        }
        // Provider-specific by design: legacy dashboard identities use Codex and Grok aliases for home sources.
        let source: AccountSourceKind? = switch identity.source {
        case "token": .tokenAccount
        case "codex": .codexSystem
        case "grok-home": identity.opaqueID == "system" ? .grokSystem : .grokManaged
        default: AccountSourceKind(rawValue: identity.source)
        }
        guard let source, source.supports(provider), !identity.opaqueID.isEmpty else { return nil }
        let opaqueID = source == .codexSystem || source == .grokSystem ? "live" : identity.opaqueID
        return AccountRef(provider: provider, source: source, opaqueID: opaqueID)
    }

    private static func sample(_ window: RateWindow, kind: QuotaWindowKind) -> WindowSample {
        WindowSample(
            kind: kind,
            usedPercent: window.usedPercent.isFinite ? window.usedPercent : nil,
            resetsAt: window.resetsAt,
            windowMinutes: window.windowMinutes,
            isSyntheticPlaceholder: window.isSyntheticPlaceholder)
    }

    private static func credentialState(error: String?, hasSnapshot: Bool) -> CredentialState {
        guard let error, !error.isEmpty else { return hasSnapshot ? .ok : .unknown }
        let normalized = error.lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        if normalized.contains("token expired") || normalized.contains("expired token") { return .expired }
        let reauthMarkers = [
            "relogin required", "re login required", "re authenticate", "needs reauth", "no credentials",
            "no stored credentials", "foreign credential", "belongs to a different account", "unauthorized",
            "invalid token", "authentication failed",
        ]
        if reauthMarkers.contains(where: normalized.contains) { return .needsReauth }
        return .unknown
    }

    private static func safeError(_ error: String?, credentialState: CredentialState) -> String? {
        switch credentialState {
        case .expired: "credential-expired"
        case .needsReauth: "credential-needs-reauth"
        case .ok, .unknown: error.flatMap { $0.isEmpty ? nil : "usage-unavailable" }
        }
    }

    private struct Rules {
        let ambientSource: AccountSourceKind?
        let primaryKind: QuotaWindowKind
        let includesMonthly: Bool
        let alwaysSwitchable: Bool

        init(provider: AccountProvider) {
            // Provider-specific by design: upstream identity and quota lanes differ across the four account adapters.
            switch provider {
            case .codex:
                self.ambientSource = .codexSystem
                self.primaryKind = .session
                self.includesMonthly = false
                self.alwaysSwitchable = false
            case .claude:
                self.ambientSource = nil
                self.primaryKind = .session
                self.includesMonthly = false
                self.alwaysSwitchable = false
            case .grok:
                self.ambientSource = .grokSystem
                self.primaryKind = .credits
                self.includesMonthly = false
                self.alwaysSwitchable = false
            case .opencodego:
                self.ambientSource = .opencodegoAmbient
                self.primaryKind = .session
                self.includesMonthly = true
                self.alwaysSwitchable = true
            }
        }
    }
}
