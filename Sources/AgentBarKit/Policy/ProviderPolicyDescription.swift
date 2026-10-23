import Foundation

public enum ProviderPolicyDescription: Sendable {
    public static func summary(for provider: AccountProvider, policy: AccountPolicy) -> String {
        let settings = policy.providerPolicy(provider)
        // Provider-specific by design: OpenCode Go is described as a paid subscription (P4 wording rule).
        var parts = [provider.displayName + (provider == .opencodego ? ": paid subscription" : "")]
        if settings.unrestricted {
            parts.append("no restrictions")
        }
        if let floor = policy.floorPercent(for: provider) {
            let percent = String(format: "%g", locale: Locale(identifier: "en_US_POSIX"), floor)
            parts.append("recommendation floor \(percent)%")
        }
        if settings.requiresApproval {
            parts.append("approval required")
        }
        return parts.joined(separator: ", ")
    }
}
