import CodexBarCore
import Foundation

enum ClaudeUsageBackoffPresentation {
    static func retryAt(from error: (any Error)?) -> Date? {
        guard let error, case let ClaudeOAuthFetchError.rateLimited(retryAfter) = error else { return nil }
        return retryAfter
    }

    static func message(
        retryAt: Date?,
        hasUsage: Bool,
        now: Date,
        timeZone: TimeZone = .current,
        locale: Locale = .current) -> String?
    {
        guard let retryAt, retryAt > now else { return nil }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        formatter.calendar = calendar
        formatter.timeStyle = .short
        // Preserve the time-only shape for legacy unvalidated metadata. Accepted collection deadlines are
        // bounded to one day, and show their date when that supported interval crosses midnight.
        let isSupportedDeadline = retryAt.timeIntervalSince(now) <= ClaudeUsageBackoffStore.maximumRetryDelay
        formatter.dateStyle = isSupportedDeadline && !calendar.isDate(retryAt, inSameDayAs: now) ? .short : .none
        return L(
            hasUsage ? "Stale · retrying at %@" : "Rate limited · retrying at %@",
            formatter.string(from: retryAt))
    }
}

extension UsageStore {
    func recordClaudeUsageBackoff(provider: UsageProvider, error: any Error, accountID: UUID?) {
        guard provider == .claude else { return }
        self.claudeUsageRetryAt = ClaudeUsageBackoffPresentation.retryAt(from: error)
        self.claudeUsageRetryTokenAccountID = accountID
    }

    func currentClaudeUsageRetryAt() -> Date? {
        let account = self.settings.effectiveSelectedTokenAccount(for: .claude)
        if let account,
           let record = self.validTokenAccountSnapshots(provider: .claude, accounts: [account]).first,
           let retryAt = record.usageRetryAt
        {
            return retryAt
        }
        guard self.claudeUsageRetryTokenAccountID == account?.id else { return nil }
        return self.claudeUsageRetryAt
    }
}
