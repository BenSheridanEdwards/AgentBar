import CodexBarCore
import Foundation
import Testing

struct FleetUsageSnapshotBackoffTests {
    @Test
    func `fleet snapshots preserve retry metadata across persistence`() throws {
        let usage = UsageSnapshot(
            primary: RateWindow(usedPercent: 25, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            tertiary: nil,
            updatedAt: Date(timeIntervalSince1970: 1_792_842_000))
        let payload = AccountSnapshotSyncPayload(
            provider: .claude,
            deviceID: "mini",
            accountIdentity: "fixture@example.test",
            displayLabel: "Fixture",
            usage: usage)
        let encoder = JSONEncoder()
        var object = try #require(JSONSerialization.jsonObject(with: encoder.encode(payload)) as? [String: Any])
        let deadline = Date(timeIntervalSince1970: 1_792_844_975)
        object["usageRetryAt"] = deadline.timeIntervalSinceReferenceDate
        let decoded = try JSONDecoder().decode(
            AccountSnapshotSyncPayload.self, from: JSONSerialization.data(withJSONObject: object))
        let saved = try #require(JSONSerialization.jsonObject(with: encoder.encode(decoded)) as? [String: Any])
        #expect(saved["usageRetryAt"] as? Double == deadline.timeIntervalSinceReferenceDate)
    }

    @Test
    func `encrypted usage payload remains readable by older snapshot decoders`() throws {
        let now = Date(timeIntervalSince1970: 1_792_842_000)
        let usage = UsageSnapshot(
            primary: RateWindow(usedPercent: 25, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: now)
        let payload = AccountSnapshotSyncUsage(usage: usage, usageRetryAt: now.addingTimeInterval(2975))
        let encoded = try CanonicalSyncJSON.encode(payload)
        let oldReader = try CanonicalSyncJSON.decode(UsageSnapshot.self, from: encoded)
        let newReader = try CanonicalSyncJSON.decode(AccountSnapshotSyncUsage.self, from: encoded)
        #expect(oldReader.primary?.usedPercent == 25)
        #expect(newReader.usageRetryAt == payload.usageRetryAt)
        let legacy = try CanonicalSyncJSON.decode(
            AccountSnapshotSyncUsage.self, from: CanonicalSyncJSON.encode(usage))
        #expect(legacy.usageRetryAt == nil)
    }

    @Test
    func `imported Claude deadline reaches the shared store and never shortens local backoff`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_792_842_000)
        let store = ClaudeUsageBackoffStore(root: root)
        let usage = UsageSnapshot(
            primary: nil,
            secondary: nil,
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .claude,
                accountEmail: " Fixture@Example.test ",
                accountOrganization: nil,
                loginMethod: "oauth"))
        for delay in [2975.0, 60.0] {
            let payload = AccountSnapshotSyncPayload(
                provider: .claude,
                deviceID: "peer",
                accountIdentity: "fixture@example.test",
                displayLabel: "Fixture",
                usage: usage,
                usageRetryAt: now.addingTimeInterval(delay))
            try payload.importClaudeUsageBackoff(store: store, now: now)
        }
        #expect(try store.retryAt(accountID: "email:fixture@example.test", now: now) == now.addingTimeInterval(2975))
        #expect(try store.retryAt(accountID: "email:other@example.test", now: now) == nil)
    }

    @Test
    func `expired missing identity and other provider snapshots cannot manufacture a Claude deadline`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_792_842_000)
        let store = ClaudeUsageBackoffStore(root: root)
        for (provider, email, deadline) in [
            (ProviderInstanceID.claude, "fixture@example.test", now),
            (.claude, "", now.addingTimeInterval(2975)),
            (.codex, "fixture@example.test", now.addingTimeInterval(2975)),
        ] {
            let usage = UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: now,
                identity: ProviderIdentitySnapshot(
                    providerID: provider,
                    accountEmail: email,
                    accountOrganization: nil,
                    loginMethod: "oauth"))
            let payload = AccountSnapshotSyncPayload(
                provider: provider,
                deviceID: "peer",
                accountIdentity: email,
                displayLabel: "Fixture",
                usage: usage,
                usageRetryAt: deadline)
            try payload.importClaudeUsageBackoff(store: store, now: now)
        }
        #expect(try store.latestRetryAt(now: now) == nil)
    }

    @Test
    func `implausible peer clocks and saved deadlines stay rejected across launches`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_792_842_000)
        for (fetchedAt, retryAt) in [
            (now, now.addingTimeInterval(99_999_999_999)),
            (now.addingTimeInterval(-172_800), now.addingTimeInterval(3600)),
            (now.addingTimeInterval(172_800), now.addingTimeInterval(172_860)),
        ] {
            let usage = UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: fetchedAt,
                identity: ProviderIdentitySnapshot(
                    providerID: .claude,
                    accountEmail: "fixture@example.test",
                    accountOrganization: nil,
                    loginMethod: "oauth"))
            let payload = AccountSnapshotSyncPayload(
                provider: .claude,
                deviceID: "peer",
                accountIdentity: "fixture@example.test",
                displayLabel: "Fixture",
                usage: usage,
                usageRetryAt: retryAt)
            let encoded = try JSONEncoder().encode(payload)
            for launch in 0..<2 {
                let saved = try JSONDecoder().decode(AccountSnapshotSyncPayload.self, from: encoded)
                let store = ClaudeUsageBackoffStore(root: root.appendingPathComponent("launch-\(launch)"))
                try saved.importClaudeUsageBackoff(store: store, now: now)
                #expect(try store.latestRetryAt(now: now) == nil)
            }
        }
    }
}
