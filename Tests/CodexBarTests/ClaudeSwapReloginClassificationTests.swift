import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct ClaudeSwapReloginClassificationTests {
    private let now = Date(timeIntervalSince1970: 1_793_000_000)

    @Test(arguments: ["http-429", "http-503", "unavailable", "no_credentials", "relogin_required"])
    func `source retry deadline makes stale usage neutral instead of requesting login`(status: String) throws {
        let deadline = self.now.addingTimeInterval(2975)
        let list = try self.list(status: status, retryAt: deadline)
        let account = try #require(ClaudeSwapAccountProjection.accountSnapshots(
            from: list, now: self.now, backoffStore: nil).first)
        #expect(account.usesLastKnownUsage)
        #expect(account.usageIsTemporarilyUnavailable)
        #expect(account.usageRetryAt == deadline)
        #expect(account.error?.contains("Re-login") != true)
        #expect(account.error?.contains("credentials") != true)
        try self.expectNeutralCard(account)
    }

    @Test
    func `same account backoff suppresses a cached re login status`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        let deadline = self.now.addingTimeInterval(2975)
        try store.record(accountID: "email:person@example.test", retryAt: deadline, now: self.now)
        let list = try self.list(status: "relogin_required", retryAt: nil)
        let account = try #require(ClaudeSwapAccountProjection.accountSnapshots(
            from: list, now: self.now, backoffStore: store).first)
        #expect(account.usageRetryAt == deadline)
        #expect(account.usageIsTemporarilyUnavailable)
        #expect(account.error?.contains("Re-login") != true)
        try self.expectNeutralCard(account)
    }

    @Test
    func `shared backoff retains measured windows when the source has no retry timestamp`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        try store.record(
            accountID: "email:person@example.test", retryAt: self.now.addingTimeInterval(2975), now: self.now)
        let row = ClaudeSwapAccountRow(
            number: 2,
            email: "person@example.test",
            isActive: false,
            usageStatus: .ok,
            fiveHour: .init(usedPercent: 45, resetsAt: self.now.addingTimeInterval(3600)),
            sevenDay: nil)
        let account = try #require(ClaudeSwapAccountProjection.accountSnapshots(
            from: .init(activeAccountNumber: nil, accounts: [row]), now: self.now, backoffStore: store).first)
        #expect(account.snapshot?.primary?.usedPercent == 45)
        #expect(account.usesLastKnownUsage)
        #expect(account.usageIsTemporarilyUnavailable)
        try self.expectNeutralCard(account)
    }

    @Test(arguments: [false, true])
    func `legacy re login without rate limit evidence is neutral login guidance`(expiredRetry: Bool) throws {
        let list = try self.list(
            status: "relogin_required", retryAt: expiredRetry ? self.now.addingTimeInterval(-1) : nil)
        let account = try #require(ClaudeSwapAccountProjection.accountSnapshots(
            from: list, now: self.now, backoffStore: nil).first)
        #expect(account.error == ClaudeNativePresentation.message(state: .notSignedInHere))
        #expect(!account.usageIsTemporarilyUnavailable)
        #expect(account.usesLastKnownUsage)
        let model = self.card(account)
        #expect(model.subtitleStyle == .info)
        #expect(model.subtitleText == L(ClaudeNativePresentation.message(state: .notSignedInHere)))
    }

    @Test
    func `another account cooldown does not replace neutral login guidance`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        try store.record(
            accountID: "email:other@example.test", retryAt: self.now.addingTimeInterval(2975), now: self.now)
        let account = try #require(ClaudeSwapAccountProjection.accountSnapshots(
            from: self.list(status: "relogin_required", retryAt: nil), now: self.now, backoffStore: store).first)
        #expect(account.error == ClaudeNativePresentation.message(state: .notSignedInHere))
        #expect(!account.usageIsTemporarilyUnavailable)
    }

    private func expectNeutralCard(_ account: ProviderAccountUsageSnapshot) throws {
        let model = self.card(account)
        #expect(model.subtitleStyle == .info)
        #expect(model.subtitleText == ClaudeUsageBackoffPresentation.message(
            retryAt: account.usageRetryAt, hasUsage: true, now: self.now))
        #expect(!model.metrics.isEmpty)
    }

    private func card(_ account: ProviderAccountUsageSnapshot) -> UsageMenuCardView.Model {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = AgentBarAccountMenuTests().makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let context = ClaudeSwapAccountMenuDisplay.cardContext(
            for: account, planLabel: nil, adapterError: nil, switchError: nil)
        return store.menuCardModel(for: .claude, context: context, now: self.now)
    }

    private func list(status: String, retryAt: Date?) throws -> ClaudeSwapAccountList {
        var row: [String: Any] = [
            "number": 2, "email": "person@example.test", "active": false, "usageStatus": status,
            "lastGoodFetchedAt": "2026-10-25T10:00:00Z", "lastGoodUsage": ["fiveHour": ["pct": 45]],
        ]
        if let retryAt { row["usageRetryAt"] = retryAt.timeIntervalSince1970 }
        return try ClaudeSwapListParser.parse(JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "activeAccountNumber": NSNull(), "accounts": [row],
        ]))
    }
}
