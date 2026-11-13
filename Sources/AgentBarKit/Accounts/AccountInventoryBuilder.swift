import Foundation

public enum AccountInventoryBuilder: Sendable {
    public static func build(
        mappings: [AccountMapping],
        observations: [AccountUsageObservation]) -> [AccountUsageView]
    {
        let byRef = Dictionary(observations.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
        let mappedRefs = Set(mappings.map(\.ref))
        var ordinals: [AccountProvider: Int] = [:]
        var result = mappings.map { mapping in
            ordinals[mapping.provider, default: 0] += 1
            return Self.view(
                ref: mapping.ref,
                accountKey: mapping.accountKey,
                label: mapping.label,
                observation: byRef[mapping.ref],
                status: mapping.status,
                expiresAt: mapping.expiresAt,
                note: mapping.note)
        }
        let unmapped = byRef.values.filter { !mappedRefs.contains($0.ref) }.sorted {
            if $0.ref.provider != $1.ref.provider {
                return $0.ref.provider.rawValue < $1.ref.provider.rawValue
            }
            return $0.ref.accountId < $1.ref.accountId
        }
        for observation in unmapped {
            let provider = observation.ref.provider
            ordinals[provider, default: 0] += 1
            result.append(Self.view(
                ref: observation.ref,
                accountKey: nil,
                label: observation.displayLabel ?? "\(provider.displayName) \(ordinals[provider, default: 0])",
                observation: observation))
        }
        return result
    }

    private static func view(
        ref: AccountRef,
        accountKey: AccountKey?,
        label: String,
        observation: AccountUsageObservation?,
        status: AccountStatus? = nil,
        expiresAt: AccountExpiry? = nil,
        note: String? = nil) -> AccountUsageView
    {
        AccountUsageView(
            ref: ref,
            accountKey: accountKey,
            label: label,
            isActive: observation?.isActive ?? false,
            isDisplaySelected: observation?.isDisplaySelected ?? false,
            canSwitchTo: observation?.canSwitchTo ?? false,
            credentialState: observation?.credentialState ?? .unknown,
            windows: observation?.windows.map(AccountWindowView.init(sample:)) ?? [],
            dataConfidence: observation?.dataConfidence,
            measuredAt: observation?.measuredAt,
            measuredBy: observation?.measuredBy,
            error: observation.map(\.error) ?? "usage-unavailable",
            usageRetryAt: observation?.usageRetryAt,
            status: status,
            expiresAt: expiresAt,
            note: note,
            // Provider-specific by design: Missing native Claude login observations mean unavailable login state.
            localLoginState: observation?
                .localLoginState ?? (observation == nil && ref.provider == .claude ? .unavailable : nil),
            creditBalance: observation?.creditBalance)
    }
}
