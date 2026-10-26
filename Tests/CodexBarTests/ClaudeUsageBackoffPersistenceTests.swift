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
        await #expect(throws: ClaudeSwapAccountReaderError.self) {
            try await ClaudeSwapAccountReader.readAccountList(
                executablePath: "/does-not-exist/must-not-launch",
                environment: [:],
                backoffStore: secondReader,
                now: now)
        }
        #expect(try secondReader.latestRetryAt(now: now) == deadline)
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

    @Test
    func `corrupt state is quarantined and usage recovers without losing a valid response`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("broken fixture".utf8).write(to: store.fileURL)
        let now = self.now
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            return try (Data(#"{"five_hour":{"utilization":25}}"#.utf8), #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        let usage = try await ClaudeOAuthUsageFetcher.fetchUsage(
            accessToken: "fixture-corrupt-recovery",
            detectClaudeVersion: false,
            transport: transport,
            backoffStore: store,
            now: { now })
        #expect(usage.fiveHour?.utilization == 25)
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        #expect(files.contains { $0.lastPathComponent.hasPrefix("claude-usage-backoff.json.corrupt-") })
        #expect(try store.latestRetryAt(now: now) == nil)
    }

    @Test
    func `successful usage survives unavailable deadline storage`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        let now = self.now
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            return try (Data(#"{"five_hour":{"utilization":25}}"#.utf8), #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        let failPublish: @Sendable (URL) throws -> Void = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        let usage = try await CredentialFileWriter.$beforePublishForTesting.withValue(failPublish) {
            try await ClaudeOAuthUsageFetcher.fetchUsage(
                accessToken: "fixture-success-write-failure",
                detectClaudeVersion: false,
                transport: transport,
                backoffStore: store,
                now: { now })
        }
        #expect(usage.fiveHour?.utilization == 25)
        try FileManager.default.removeItem(at: root)
        try Data("not a directory".utf8).write(to: root)
        let recovered = try await ClaudeOAuthUsageFetcher.fetchUsage(
            accessToken: "fixture-unreadable-store",
            detectClaudeVersion: false,
            transport: transport,
            backoffStore: store,
            now: { now })
        #expect(recovered.fiveHour?.utilization == 25)
    }

    @Test
    func `oversized HTTP deadlines become bounded retry states`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        let now = self.now
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            return try (Data("{}".utf8), #require(HTTPURLResponse(
                url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "99999999999"])))
        }
        let error = await #expect(throws: ClaudeOAuthFetchError.self) {
            try await ClaudeOAuthUsageFetcher.fetchUsage(
                accessToken: "fixture-header-overflow",
                detectClaudeVersion: false,
                transport: transport,
                backoffStore: store,
                now: { now })
        }
        let retry = try #require(self.retryAt(error))
        #expect(retry >= now.addingTimeInterval(60))
        #expect(retry <= now.addingTimeInterval(90))
    }

    @Test(arguments: [false, true])
    func `account registration storage failures do not discard successful usage`(unreadable: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        let now = self.now
        if unreadable { try Data("not a directory".utf8).write(to: root) }
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            return try (Data(#"{"five_hour":{"utilization":25}}"#.utf8), #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        let failPublish: @Sendable (URL) throws -> Void = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        let usage = try await CredentialFileWriter.$beforePublishForTesting.withValue(failPublish) {
            try store.register(accountID: "email:fixture@example.test", accessToken: "fixture-registration", now: now)
            return try await ClaudeOAuthUsageFetcher.fetchUsage(
                accessToken: "fixture-registration",
                detectClaudeVersion: false,
                transport: transport,
                backoffStore: store,
                now: { now })
        }
        #expect(usage.fiveHour?.utilization == 25)
    }

    @Test
    func `registration during storage failure preserves a remembered account deadline`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        let deadline = self.now.addingTimeInterval(60)
        try store.record(accountID: "email:fixture@example.test", retryAt: deadline, now: self.now)
        try FileManager.default.removeItem(at: root)
        try Data("not a directory".utf8).write(to: root)
        try store.register(accountID: "email:fixture@example.test", accessToken: "fixture-rotated", now: self.now)
        #expect(try store.requestRetryAt(accessToken: "fixture-rotated", now: self.now) == deadline)
    }

    @Test
    func `implausible process fallback cannot restore an oversized deadline`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        _ = ClaudeUsageBackoffFallback.retain(self.now.addingTimeInterval(99_999_999_999), fileURL: store.fileURL)
        #expect(try store.latestRetryAt(now: self.now) == nil)
        #expect(try store.record(accessToken: "fixture-fallback-bound", retryAt: nil, now: self.now, jitter: 0)
            == self.now.addingTimeInterval(60))
    }

    private func retryAt(_ error: ClaudeOAuthFetchError?) -> Date? {
        guard case let .rateLimited(retryAt) = error else { return nil }
        return retryAt
    }
}
