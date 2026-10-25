import Foundation

/// Local text for account annotations. Shared JSON redacts notes separately; this helper does not.
public enum AccountAnnotationText {
    public static func clause(status: AccountStatus?, expiresAt: AccountExpiry?, note: String?) -> String? {
        var parts: [String] = []
        if let status {
            parts.append("status \(status.rawValue)")
        }
        if let expiresAt {
            parts.append("expires \(expiresAt.wireText)")
        }
        if let note {
            parts.append("note \(note)")
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "; ")
    }

    public static func line(status: AccountStatus?, expiresAt: AccountExpiry?, note: String?) -> String? {
        self.clause(status: status, expiresAt: expiresAt, note: note).map { "Account: \($0)" }
    }
}
