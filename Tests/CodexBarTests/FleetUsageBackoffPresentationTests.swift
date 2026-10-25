import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct FleetUsageBackoffPresentationTests {
    private let now = Date(timeIntervalSince1970: 1_792_842_000)

    @Test
    func `freshest remote usage carries longest matching principal deadline across devices`() throws {
        let newest = self.snapshot(device: "peer-new", fetchedAt: self.now, retryAt: nil)
        let older = self.snapshot(
            device: "peer-old", fetchedAt: self.now.addingTimeInterval(-60), retryAt: self.now.addingTimeInterval(2975))
        let local = self.snapshot(
            device: "local", fetchedAt: self.now.addingTimeInterval(-120), retryAt: self.now.addingTimeInterval(3600))
        let other = self.snapshot(
            device: "other",
            fetchedAt: self.now.addingTimeInterval(-120),
            retryAt: self.now.addingTimeInterval(9000),
            email: "other@example.test")
        let projection = FleetAccountMenuPlanner.projection(
            provider: .claude,
            snapshots: [newest, older, local, other],
            currentDeviceID: "local",
            localAccountKeys: [],
            hasLocalUsage: false)
        let selected = try #require(projection.fallback)
        #expect(selected.deviceID == "peer-new")
        #expect(selected.fetchedAt == self.now)
        #expect(selected.usageRetryAt == self.now.addingTimeInterval(3600))
    }

    private func snapshot(
        device: String,
        fetchedAt: Date,
        retryAt: Date?,
        email: String = "fixture@example.test") -> AccountSnapshotSyncPayload
    {
        AccountSnapshotSyncPayload(
            provider: .claude,
            deviceID: device,
            accountKey: "fixture-account",
            fetchedAt: fetchedAt,
            displayLabel: "Fixture",
            usage: UsageSnapshot(
                primary: RateWindow(usedPercent: 25, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: fetchedAt,
                identity: ProviderIdentitySnapshot(
                    providerID: .claude,
                    accountEmail: email,
                    accountOrganization: nil,
                    loginMethod: "oauth")),
            usageRetryAt: retryAt)
    }
}
