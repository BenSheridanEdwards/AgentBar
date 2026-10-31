import AgentBarKit
import CodexBarCore
import Foundation

public enum ClaudeNativeAccountBindingResolver {
    /// Numeric legacy IDs are local references, never evidence of identity across Macs.
    public static func resolve(
        email: String,
        mappings: [AccountMapping],
        bindings: [String: ClaudeNativeAccountBinding],
        fingerprints: [String: String] = [:],
        attested: Bool) -> AccountMapping?
    {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let accounts = mappings.filter { $0.provider == .claude }
        let explicit = accounts.filter { $0.email?.lowercased() == email }
        if !explicit.isEmpty { return explicit.count == 1 ? explicit.first : nil }
        let candidates = accounts.filter { $0.email == nil }
        let learned = candidates.filter {
            let binding = bindings[$0.accountKey.rawValue]
            return binding?.source == $0.ref.accountId && binding?.email == email
        }
        if !learned.isEmpty { return learned.count == 1 ? learned.first : nil }
        let unbound = candidates.filter {
            guard let binding = bindings[$0.accountKey.rawValue],
                  binding.source == $0.ref.accountId else { return true }
            return binding.email == email
        }
        let fingerprints = unbound.filter {
            guard let fingerprint = fingerprints[$0.accountKey.rawValue] else { return false }
            return fingerprint == ClaudeSwapRetainedUsageStore.fingerprint(email: email, slot: $0.source.id)
        }
        if !fingerprints.isEmpty { return fingerprints.count == 1 ? fingerprints.first : nil }
        guard attested, let domain = email.split(separator: "@").last.map(String.init) else { return nil }
        let matches = unbound.filter {
            guard $0.source.kind == .claudeSwap,
                  $0.label.hasSuffix(")"), let start = $0.label.lastIndex(of: "(") else { return false }
            let suffix = $0.label[$0.label.index(after: start)..<$0.label.index(before: $0.label.endIndex)]
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !suffix.isEmpty && (suffix == email || suffix == domain || suffix == domain.split(separator: ".")
                .first.map(String.init))
        }
        return matches.count == 1 ? matches.first : nil
    }
}
