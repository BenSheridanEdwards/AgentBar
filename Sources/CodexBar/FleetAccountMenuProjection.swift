import CodexBarCore
import Foundation
import SwiftUI

enum MenuBarUsageSource {
    case local(UsageSnapshot?)
    case fleet(AccountSnapshotSyncPayload)

    var snapshot: UsageSnapshot? {
        switch self {
        case let .local(snapshot): snapshot
        case let .fleet(snapshot): snapshot.usage
        }
    }

    var fleetSnapshot: AccountSnapshotSyncPayload? {
        guard case let .fleet(snapshot) = self else { return nil }
        return snapshot
    }

    var isFleet: Bool {
        self.fleetSnapshot != nil
    }

    static func resolve(
        localSnapshot: UsageSnapshot?,
        fleetFallback: AccountSnapshotSyncPayload?) -> Self
    {
        guard localSnapshot == nil, let fleetFallback else {
            return .local(localSnapshot)
        }
        return .fleet(fleetFallback)
    }
}

struct FleetAccountMenuProjection {
    let fallback: AccountSnapshotSyncPayload?
    let additionalAccounts: [AccountSnapshotSyncPayload]
}

enum FleetAccountMenuPlanner {
    static func cardContext(
        snapshot: AccountSnapshotSyncPayload,
        deviceName: String,
        now: Date = Date()) -> UsageMenuCardContext
    {
        let label = snapshot.displayLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let retryAt = snapshot.provider == .claude
            ? ClaudeUsageBackoffStore.validatedDeadline(snapshot.usageRetryAt, now: now)
            : snapshot.usageRetryAt
        return .account(.init(
            snapshot: snapshot.usage,
            info: AccountInfo(email: label.isEmpty ? nil : label, plan: nil),
            usageRetryAt: retryAt,
            subtitle: self.badge(deviceName: deviceName, fetchedAt: snapshot.fetchedAt, now: now)))
    }

    static func projection(
        provider: UsageProvider,
        snapshots: some Sequence<AccountSnapshotSyncPayload>,
        currentDeviceID: String,
        localAccountKeys: Set<String>,
        hasLocalUsage: Bool,
        localClaudeEmail: String? = nil,
        requiresLocalClaudeIdentity: Bool = false) -> FleetAccountMenuProjection
    {
        let providerSnapshots = snapshots.filter { $0.provider == provider.instanceID }
        let remote = providerSnapshots.filter { $0.deviceID != currentDeviceID }
        let freshestByAccount = Dictionary(grouping: remote, by: \.accountKey)
            .compactMap { _, candidates in candidates.max(by: self.isOlder) }
            .map { self.mergingRetryDeadline($0, candidates: providerSnapshots) }
            .sorted(by: self.isNewer)
        // Provider-specific by design: Claude fleet fallback must match the local Claude login email before supplying
        // quota.
        let fallback: AccountSnapshotSyncPayload? = if provider == .claude, requiresLocalClaudeIdentity {
            hasLocalUsage ? nil : freshestByAccount.first {
                guard let localClaudeEmail else { return false }
                return self.claudeEmail($0) == localClaudeEmail.lowercased()
            }
        } else {
            hasLocalUsage ? nil : freshestByAccount.first
        }
        let additionalAccounts = freshestByAccount.filter { candidate in
            !localAccountKeys.contains(candidate.accountKey) && candidate.accountKey != fallback?.accountKey
        }
        return FleetAccountMenuProjection(fallback: fallback, additionalAccounts: additionalAccounts)
    }

    private static func mergingRetryDeadline(
        _ snapshot: AccountSnapshotSyncPayload,
        candidates: [AccountSnapshotSyncPayload]) -> AccountSnapshotSyncPayload
    {
        // Source-issued slots can differ across Macs; require the same Claude principal before merging deadlines.
        guard snapshot.provider == .claude, let email = self.claudeEmail(snapshot) else { return snapshot }
        // A persisted peer payload must not let an implausible value hide a valid nearer deadline.
        // Validate each source's duration before merging; cardContext also checks against the current clock.
        let retryAt = candidates.filter { self.claudeEmail($0) == email }.compactMap { candidate in
            ClaudeUsageBackoffStore.validatedDeadline(candidate.usageRetryAt, now: candidate.fetchedAt)
        }.max()
        guard retryAt != snapshot.usageRetryAt else { return snapshot }
        return AccountSnapshotSyncPayload(
            provider: snapshot.provider,
            deviceID: snapshot.deviceID,
            accountKey: snapshot.accountKey,
            fetchedAt: snapshot.fetchedAt,
            displayLabel: snapshot.displayLabel,
            usage: snapshot.usage,
            usageRetryAt: retryAt,
            schemaVersion: snapshot.schemaVersion)
    }

    private static func claudeEmail(_ snapshot: AccountSnapshotSyncPayload) -> String? {
        guard snapshot.provider == .claude, snapshot.usage.identity?.providerID == .claude,
              let email = snapshot.usage.identity?.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
              email.contains("@") else { return nil }
        return email.lowercased()
    }

    static func badge(deviceName: String, fetchedAt: Date, now: Date = .now) -> String {
        "via \(deviceName) · \(self.staleness(fetchedAt: fetchedAt, now: now))"
    }

    static func staleness(fetchedAt: Date, now: Date = .now) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(fetchedAt)))
        if seconds < 60 {
            return L("just now")
        }
        if seconds < 3600 {
            return String(format: L("%dm ago"), max(1, seconds / 60))
        }
        if seconds < 86400 {
            return String(format: L("%dh ago"), max(1, seconds / 3600))
        }
        return String(format: L("%dd ago"), max(1, seconds / 86400))
    }

    private static func isOlder(_ lhs: AccountSnapshotSyncPayload, _ rhs: AccountSnapshotSyncPayload) -> Bool {
        if lhs.fetchedAt != rhs.fetchedAt {
            return lhs.fetchedAt < rhs.fetchedAt
        }
        return lhs.deviceID < rhs.deviceID
    }

    private static func isNewer(_ lhs: AccountSnapshotSyncPayload, _ rhs: AccountSnapshotSyncPayload) -> Bool {
        if lhs.fetchedAt != rhs.fetchedAt {
            return lhs.fetchedAt > rhs.fetchedAt
        }
        if lhs.accountKey != rhs.accountKey {
            return lhs.accountKey < rhs.accountKey
        }
        return lhs.deviceID < rhs.deviceID
    }
}

struct FleetAccountMenuCardView: View {
    let model: UsageMenuCardView.Model
    let width: CGFloat

    var body: some View {
        UsageMenuCardView(model: self.model, width: self.width)
            .opacity(0.78)
    }
}
