import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized, ClaudeOAuthDefaultsFixtures())
struct ClaudeUsageBackoffPersistenceTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test(arguments: [429, 503])
    func `failed deadline publication preserves the typed cooldown across local readers`(status: Int) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        let now = self.now
        let deadline = now.addingTimeInterval(2975)
        let calls = LockIsolated(0)
        let transport = ProviderHTTPTransportHandler { request in
            calls.setValue(calls.value + 1)
            let url = try #require(request.url)
            return try (Data("{}".utf8), #require(HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Retry-After": "2975"])))
        }
        let failPublish: @Sendable (URL) throws -> Void = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        let error = await #expect(throws: ClaudeOAuthFetchError.self) {
            try await CredentialFileWriter.$beforePublishForTesting.withValue(failPublish) {
                try await ClaudeOAuthUsageFetcher.fetchUsage(
                    accessToken: "fixture-persistence",
                    detectClaudeVersion: false,
                    transport: transport,
                    backoffStore: store,
                    now: { now })
            }
        }
        #expect(self.retryAt(error) == deadline)
        let secondReader = ClaudeUsageBackoffStore(root: root)
        #expect(try secondReader.latestRetryAt(now: now) == deadline)
        #expect(try secondReader.retryAt(accountID: "email:fixture@example.test", now: now) == deadline)
        #expect(try secondReader.requestRetryAt(accessToken: "fixture-persistence", now: now) == deadline)
        // A successful older request cannot erase the failure's cooldown, even after the disk recovers.
        try secondReader.recordSuccess(accessToken: "fixture-persistence", now: now)
        #expect(try secondReader.latestRetryAt(now: now) == deadline)
        let retried = await #expect(throws: ClaudeOAuthFetchError.self) {
            try await ClaudeOAuthUsageFetcher.fetchUsage(
                accessToken: "fixture-persistence",
                detectClaudeVersion: false,
                transport: transport,
                backoffStore: secondReader,
                now: { now })
        }
        #expect(self.retryAt(retried) == deadline)
        #expect(calls.value == 1)
        let adapter = await #expect(throws: ClaudeOAuthFetchError.self) {
            try await ClaudeSwapAccountReader.readAccountList(
                executablePath: "/does-not-exist/must-not-launch",
                environment: [:],
                backoffStore: secondReader,
                now: now)
        }
        #expect(self.retryAt(adapter) == deadline)
        let unrelated = ClaudeUsageBackoffStore(root: root.appendingPathComponent("other-state"))
        #expect(try unrelated.latestRetryAt(now: now) == nil)
        #expect(try secondReader.latestRetryAt(now: deadline) == nil)
    }

    @Test
    func `failed publications retain the longest deadline and merge a later disk deadline`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        let failPublish: @Sendable (URL) throws -> Void = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        for interval in [60.0, 120, 30] {
            let actual = try CredentialFileWriter.$beforePublishForTesting.withValue(failPublish) {
                try store.record(
                    accessToken: "fixture-maximum",
                    retryAt: self.now.addingTimeInterval(interval),
                    now: self.now)
            }
            #expect(actual == self.now.addingTimeInterval(interval == 60 ? 60 : 120))
        }
        // This successful publication represents a longer deadline becoming visible from another reader.
        let longer = self.now.addingTimeInterval(180)
        try ClaudeUsageBackoffStore(root: root).record(
            accessToken: "fixture-maximum", retryAt: longer, now: self.now)
        #expect(try store.retryAt(accessToken: "fixture-maximum", now: self.now) == longer)
        #expect(try store.requestRetryAt(accessToken: "fixture-maximum", now: self.now) == longer)
        #expect(try store.latestRetryAt(now: self.now) == longer)
        #expect(try store.latestRetryAt(now: longer) == nil)
    }

    private func retryAt(_ error: ClaudeOAuthFetchError?) -> Date? {
        guard case let .rateLimited(retryAt) = error else { return nil }
        return retryAt
    }
}
