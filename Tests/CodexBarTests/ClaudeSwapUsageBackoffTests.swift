import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeSwapUsageBackoffTests {
    private let now = Date(timeIntervalSince1970: 1_793_000_000)

    @Test(arguments: ["2026-10-25T00:00:00Z", "60"])
    func `rate limited rows with past or relative timestamps still defer another request`(retryAt: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        _ = try ClaudeSwapAccountReader.parseAndRecordAccountList(
            self.payload(retryAt: retryAt), backoffStore: store, now: self.now, jitter: 0)
        #expect(try store.retryAt(accountID: "email:person@example.test", now: self.now) ==
            self.now.addingTimeInterval(60))
    }

    @Test(arguments: ["2061-10-26T12:00:00Z", "1793016000000000"])
    func `oversized adapter deadlines cannot pin imported or projected usage`(retryAt: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        let list = try ClaudeSwapAccountReader.parseAndRecordAccountList(
            self.payload(retryAt: retryAt), backoffStore: store, now: self.now, jitter: 0)
        let maximum = self.now.addingTimeInterval(24 * 60 * 60)
        let imported = try #require(try store.retryAt(accountID: "email:person@example.test", now: self.now))
        #expect(imported <= maximum)
        let projected = try #require(ClaudeSwapAccountProjection.accountSnapshots(
            from: list, now: self.now, backoffStore: store).first)
        #expect(try #require(projected.usageRetryAt) <= maximum)
    }

    @Test
    func `list response imports deadline before another process can read usage`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        _ = try ClaudeSwapAccountReader.parseAndRecordAccountList(
            self.payload(retryAt: "2026-10-26T12:00:00Z"), backoffStore: store, now: self.now)
        let otherReader = ClaudeUsageBackoffStore(root: root)
        #expect(try otherReader.retryAt(accountID: "email:person@example.test", now: self.now) ==
            ISO8601DateParser.parse("2026-10-26T12:00:00Z"))
    }

    @Test
    func `manual adapter refresh never launches external reader during backoff`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        let deadline = self.now.addingTimeInterval(2975)
        try store.record(accountID: "email:person@example.test", retryAt: deadline, now: self.now)
        do {
            _ = try await ProviderInteractionContext.$current.withValue(.userInitiated) {
                try await ClaudeSwapAccountReader.readAccountList(
                    executablePath: "/does-not-exist/must-not-launch",
                    environment: [:],
                    backoffStore: store,
                    now: self.now)
            }
            Issue.record("Expected the stored deadline to prevent subprocess launch")
        } catch let ClaudeOAuthFetchError.rateLimited(retryAfter) {
            #expect(retryAfter == deadline)
        }
    }

    @Test(arguments: ["1793016000", "1793016000000", "\"1793016000\""])
    func `numeric retry timestamps accept seconds and milliseconds`(encoded: String) throws {
        let text = try #require(String(data: self.payload(retryAt: "replace"), encoding: .utf8))
            .replacingOccurrences(of: "\"replace\"", with: encoded)
        let row = try #require(ClaudeSwapListParser.parse(Data(text.utf8)).accounts.first)
        #expect(row.usageRetryAt == Date(timeIntervalSince1970: 1_793_016_000))
    }

    @Test
    func `rate limit without a timestamp creates a bounded fallback deadline`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        _ = try ClaudeSwapAccountReader.parseAndRecordAccountList(
            self.payload(retryAt: "invalid"), backoffStore: store, now: self.now, jitter: 0)
        #expect(try store.retryAt(accountID: "email:person@example.test", now: self.now) ==
            self.now.addingTimeInterval(60))
    }

    @Test
    func `a rate limited row with measured usage preserves nonexhausted windows as stale`() throws {
        let row = ClaudeSwapAccountRow(
            number: 1,
            email: "person@example.test",
            isActive: true,
            usageStatus: .unavailable,
            fiveHour: .init(usedPercent: 45, resetsAt: self.now.addingTimeInterval(3600)),
            sevenDay: nil,
            usageFetchedAt: self.now.addingTimeInterval(-300),
            usageRetryAt: self.now.addingTimeInterval(2975))
        let account = try #require(ClaudeSwapAccountProjection.accountSnapshots(
            from: .init(activeAccountNumber: 1, accounts: [row]), now: self.now).first)
        #expect(account.snapshot?.primary?.usedPercent == 45)
        #expect(account.usesLastKnownUsage)
    }

    @Test
    func `cswap retry deadline survives parsing and account projection`() throws {
        let list = try self.list(retryAt: "2026-10-26T12:00:00Z")
        let row = try #require(list.accounts.first)
        let expected = try #require(ISO8601DateParser.parse("2026-10-26T12:00:00Z"))
        #expect(row.usageRetryAt == expected)
        let account = try #require(ClaudeSwapAccountProjection.accountSnapshots(from: list, now: self.now).first)
        #expect(account.usageRetryAt == expected)
        #expect(account.snapshot?.primary?.usedPercent == 45)
        #expect(account.usesLastKnownUsage)
    }

    @Test
    func `retry deadline survives retained usage without retaining display identity`() throws {
        let list = try self.list(retryAt: "2026-10-26T12:00:00Z")
        let projected = ClaudeSwapAccountProjection.accountSnapshots(from: list, now: self.now)
        let data = try #require(ClaudeSwapRetainedUsageStore.encode(projected))
        let retained = try #require(ClaudeSwapRetainedUsageStore.decode(data).first)
        #expect(retained.usageRetryAt == ISO8601DateParser.parse("2026-10-26T12:00:00Z"))
        #expect(try #require(String(data: data, encoding: .utf8)).contains("person@example.test") == false)
    }

    @Test
    func `malformed additive retry deadline preserves valid usage`() throws {
        let list = try self.list(retryAt: "not-a-date")
        let row = try #require(list.accounts.first)
        #expect(row.usageRetryAt == nil)
        let account = try #require(ClaudeSwapAccountProjection.accountSnapshots(from: list, now: self.now).first)
        #expect(account.snapshot?.primary?.usedPercent == 45)
    }

    private func list(retryAt: String) throws -> ClaudeSwapAccountList {
        try ClaudeSwapListParser.parse(self.payload(retryAt: retryAt))
    }

    private func payload(retryAt: String) -> Data {
        Data("""
        {"schemaVersion":1,"activeAccountNumber":1,"accounts":[{
          "number":1,"email":"person@example.test","active":true,"usageStatus":"http-429",
          "usageRetryAt":"\(retryAt)","lastGoodFetchedAt":"2026-10-25T10:00:00Z",
          "lastGoodUsage":{"fiveHour":{"pct":45,"resetsAt":"2026-10-26T14:00:00Z"}}
        }]}
        """.utf8)
    }
}
