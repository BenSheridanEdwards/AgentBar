import CodexBarCore
import Foundation

/// A blocked opaque list command cannot verify the current login. Keep each retained slot separate.
enum CLIClaudeUsageBackoff {
    static func retryDescription(_ retryAt: Date?, hasUsage: Bool, native: Bool = false) -> String {
        let status = hasUsage ? "Stale" : native ? "Usage unavailable" : "Rate limited"
        guard let retryAt else { return status }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm 'UTC'"
        return "\(status) · retrying at \(formatter.string(from: retryAt))"
    }

    static func retainedAccounts(
        _ accounts: [ProviderAccountUsageSnapshot],
        retryAt: Date?) -> [ProviderAccountUsageSnapshot]
    {
        accounts.filter { $0.provider == .claude }.map { account in
            ProviderAccountUsageSnapshot(
                id: account.id,
                provider: account.provider,
                displayLabel: account.displayLabel,
                accountEmail: account.accountEmail,
                historyAccountKey: account.historyAccountKey,
                isActive: false,
                canActivate: account.canActivate,
                usesLastKnownUsage: account.snapshot != nil,
                usageRetryAt: [account.usageRetryAt, retryAt].compactMap(\.self).max(),
                usageIsTemporarilyUnavailable: true,
                snapshot: account.snapshot,
                error: account.usageIsTemporarilyUnavailable ? nil : account.error,
                sourceLabel: account.sourceLabel,
                localLoginState: account.localLoginState)
        }
    }
}
