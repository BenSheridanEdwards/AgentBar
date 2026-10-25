import CodexBarCore
import Foundation

enum ClaudeUsageBackoffPresentation {
    static func retryAt(from error: (any Error)?) -> Date? {
        guard let error, case let ClaudeOAuthFetchError.rateLimited(retryAfter) = error else { return nil }
        return retryAfter
    }

    static func message(retryAt: Date?, hasUsage: Bool, now: Date, timeZone: TimeZone = .current) -> String? {
        guard let retryAt, retryAt > now else { return nil }
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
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
