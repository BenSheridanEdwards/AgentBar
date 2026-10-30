import Foundation

/// The existing encrypted CloudKit usagePayload JSON, with optional refresh metadata beside the usage fields.
/// Flattening preserves compatibility with older clients and requires no new CloudKit record fields.
public struct AccountSnapshotSyncUsage: Codable, Sendable {
    public let usage: UsageSnapshot
    public let usageRetryAt: Date?

    public init(usage: UsageSnapshot, usageRetryAt: Date? = nil) {
        self.usage = usage
        self.usageRetryAt = usageRetryAt
    }

    private enum CodingKeys: String, CodingKey {
        case usageRetryAt
    }

    public init(from decoder: any Decoder) throws {
        self.usage = try UsageSnapshot(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.usageRetryAt = try container.decodeIfPresent(Date.self, forKey: .usageRetryAt)
    }

    public func encode(to encoder: any Encoder) throws {
        try self.usage.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(self.usageRetryAt, forKey: .usageRetryAt)
    }
}

extension AccountSnapshotSyncPayload {
    /// CloudKit authenticates the user's private sync zone. Slot IDs are not cross-machine identities.
    public func importClaudeUsageBackoff(store: ClaudeUsageBackoffStore?, now: Date) throws {
        guard self.provider == .claude,
              self.usage.identity?.providerID == .claude,
              let retryAt = ClaudeUsageBackoffStore.validatedDeadline(self.usageRetryAt, now: now),
              self.fetchedAt.timeIntervalSince1970.isFinite,
              self.fetchedAt <= now.addingTimeInterval(300),
              ClaudeUsageBackoffStore.validatedDeadline(retryAt, now: self.fetchedAt) != nil,
              let email = self.usage.identity?.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
              email.contains("@"), let store
        else { return }
        try store.record(accountID: "email:\(email.lowercased())", retryAt: retryAt, now: now)
    }
}
