import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct ClaudeNativeFleetTests {
    @Test func `remote usage cannot become the local fallback for a different or undetermined login`() {
        let now = ClaudeNativeUsageServiceTests.now
        let usage = ClaudeNativePresentationTests.usage(email: "remote@example.com", now: now)
        let remote = AccountSnapshotSyncPayload(
            provider: .claude,
            deviceID: "peer",
            accountKey: "legacy-slot-1",
            fetchedAt: now,
            displayLabel: "Remote",
            usage: usage,
            usageRetryAt: now.addingTimeInterval(180))
        for email in [nil, "local@gmail.com"] as [String?] {
            let result = FleetAccountMenuPlanner.projection(
                provider: .claude,
                snapshots: [remote],
                currentDeviceID: "local",
                localAccountKeys: [],
                hasLocalUsage: false,
                localClaudeEmail: email,
                requiresLocalClaudeIdentity: true)
            #expect(result.fallback == nil)
            #expect(result.additionalAccounts.count == 1)
        }
    }

    @Test func `peer deadlines merge by email across local slot numbers`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ClaudeNativeUsageServiceTests.now
        let usage = ClaudeNativePresentationTests.usage(email: "fixture@gmail.com", now: now)
        let peer = AccountSnapshotSyncPayload(
            provider: .claude,
            deviceID: "peer",
            accountKey: "slot-1",
            fetchedAt: now,
            displayLabel: "Peer",
            usage: usage,
            usageRetryAt: now.addingTimeInterval(180))
        let store = ClaudeUsageBackoffStore(root: root)
        try peer.importClaudeUsageBackoff(store: store, now: now)
        #expect(try store.retryAt(accountID: "email:fixture@gmail.com", now: now) == now.addingTimeInterval(180))
        #expect(try store.retryAt(accountID: "email:other@example.com", now: now) == nil)
    }
}
