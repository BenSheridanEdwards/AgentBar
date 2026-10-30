import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized, ClaudeOAuthDefaultsFixtures())
struct ClaudeUsageBackoffStoreTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test
    func `separate process stores preserve longest account deadline through token rotation`() throws {
        try self.withStore { store, root in
            let expiry = self.now.addingTimeInterval(2975)
            try store.register(
                accountID: "email:fixture@example.test",
                accessToken: "fixture-old")
            try store.record(
                accessToken: "fixture-old",
                retryAt: expiry,
                now: self.now)
            let otherProcess = ClaudeUsageBackoffStore(root: root)
            try otherProcess.register(
                accountID: "email:fixture@example.test",
                accessToken: "fixture-new")
            #expect(try otherProcess.retryAt(
                accessToken: "fixture-new",
                now: self.now) == expiry)
            try otherProcess.record(
                accountID: "email:fixture@example.test",
                retryAt: self.now.addingTimeInterval(10),
                now: self.now)
            #expect(try store.retryAt(
                accessToken: "fixture-old",
                now: self.now) == expiry)
            #expect(try store.retryAt(
                accountID: "email:other@example.test",
                now: self.now) == nil)
            #expect(try store.retryAt(
                accessToken: "fixture-new",
                now: expiry) == nil)
            let persisted = try String(contentsOf: store.fileURL, encoding: .utf8)
            #expect(!persisted.contains("fixture"))
            #expect(!persisted.contains("example.test"))
        }
    }

    @Test
    func `missing retry after exponentially backs off with bounded deterministic jitter`() throws {
        try self.withStore { store, _ in
            var clock = self.now
            var durations: [TimeInterval] = []
            for _ in 0..<12 {
                let retry = try store.record(
                    accessToken: "fixture",
                    retryAt: nil,
                    now: clock,
                    jitter: 0)
                durations.append(retry.timeIntervalSince(clock))
                clock = retry
            }
            #expect(durations[0] == 60)
            #expect(durations[1] == 120)
            #expect(durations.allSatisfy { $0 <= 3600 })
            #expect(durations.last == 3600)
            try store.recordSuccess(
                accessToken: "fixture",
                now: clock)
            let reset = try store.record(
                accessToken: "fixture",
                retryAt: nil,
                now: clock,
                jitter: 1)
            #expect(reset.timeIntervalSince(clock) == 90)
        }
    }

    @Test(arguments: [429, 503])
    func `manual and background HTTP requests honor persisted retry after`(status: Int) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        let requests = LockIsolated(0)
        let transport = ProviderHTTPTransportHandler { request in
            requests.setValue(requests.value + 1)
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Retry-After": "2975"]))
            return (Data("{}".utf8), response)
        }
        let now = self.now
        for interaction in [ProviderInteraction.background, .userInitiated, .background] {
            await #expect(throws: ClaudeOAuthFetchError.self) {
                try await ProviderInteractionContext.$current.withValue(interaction) {
                    try await ClaudeOAuthUsageFetcher.fetchUsage(
                        accessToken: "fixture-http",
                        detectClaudeVersion: false,
                        transport: transport,
                        backoffStore: ClaudeUsageBackoffStore(root: root),
                        now: { now })
                }
            }
        }
        #expect(requests.value == 1)
        #expect(try store.retryAt(
            accessToken: "fixture-http",
            now: now) == now.addingTimeInterval(2975))
    }

    @Test
    func `HTTP date and invalid retry after parsing use the supplied clock`() throws {
        let url = try #require(URL(string: "https://fixture.invalid/usage"))
        for (raw, expected): (String, Date?) in [
            ("Wed, 21 Oct 2037 07:28:00 GMT", Date(timeIntervalSince1970: 2_139_722_880)),
            ("-1", nil), ("nan", nil), ("inf", nil), ("garbage", nil),
        ] {
            let response = try #require(HTTPURLResponse(
                url: url,
                statusCode: 503,
                httpVersion: nil,
                headerFields: ["Retry-After": raw]))
            #expect(ClaudeOAuthUsageFetcher._retryAfterDateForTesting(
                from: response,
                now: self.now) == expected)
        }
    }

    @Test
    func `unknown credential and CLI cannot evade imported account deadlines`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        let now = self.now
        let expiry = now.addingTimeInterval(2975)
        try store.record(
            accountID: "email:fixture@example.test",
            retryAt: expiry,
            now: now)
        #expect(try store.requestRetryAt(
            accessToken: "fixture-unknown",
            now: now) == expiry)
        let fetcher = ClaudeUsageFetcher(
            browserDetection: BrowserDetection(cacheTTL: 0),
            environment: ["HOME": root.path, "PATH": ""],
            dataSource: .cli)
        let clock: @Sendable () -> Date = { now }
        let error = await #expect(throws: ClaudeOAuthFetchError.self) {
            try await ClaudeUsageBackoffStore.$overrideForTesting.withValue(store) {
                try await ClaudeUsageBackoffIdentity.$clockOverrideForTesting.withValue(clock) {
                    try await fetcher.loadLatestUsage()
                }
            }
        }
        guard case let .rateLimited(retryAt) = error else {
            Issue.record("CLI was not blocked before launch")
            return
        }
        #expect(retryAt == expiry)
    }

    @Test
    func `profile returned for the actual token associates its account aliases`() throws {
        try self.withStore { store, _ in
            let deadline = self.now.addingTimeInterval(2975)
            try store.record(
                accountID: "email:fixture@example.test",
                retryAt: deadline,
                now: self.now)
            try ClaudeUsageBackoffIdentity.register(
                profile: .init(
                    emailAddress: "Fixture@Example.Test", organizationUuid: "fixture-org", accountUuid: "fixture-uuid"),
                accessToken: "fixture-rotated",
                store: store)
            #expect(try store.retryAt(
                accessToken: "fixture-rotated",
                now: self.now) == deadline)
            #expect(try store.retryAt(
                accountID: "uuid:fixture-uuid",
                now: self.now) == deadline)
            try store.recordSuccess(
                accessToken: "fixture-rotated",
                now: self.now)
            #expect(try store.retryAt(
                accessToken: "fixture-rotated",
                now: self.now) == deadline)
        }
    }

    @Test
    func `concurrent independent writers preserve every account and the longest deadline`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = self.now
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 1...20 {
                group.addTask {
                    try ClaudeUsageBackoffStore(root: root).record(
                        accountID: "email:fixture-\(index % 2)@example.test",
                        retryAt: now.addingTimeInterval(Double(index * 60)),
                        now: now)
                }
            }
            try await group.waitForAll()
        }
        let store = ClaudeUsageBackoffStore(root: root)
        for index in [19, 20] {
            #expect(try store.retryAt(
                accountID: "email:fixture-\(index % 2)@example.test",
                now: now)
                == now.addingTimeInterval(Double(index * 60)))
        }
    }

    @Test
    func `known different account remains available while corrupt state fails closed`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        try store.record(
            accountID: "email:limited@example.test",
            retryAt: self.now.addingTimeInterval(60),
            now: self.now)
        try store.register(
            accountID: "email:other@example.test",
            accessToken: "fixture-other")
        #expect(try store.requestRetryAt(
            accessToken: "fixture-other",
            now: self.now) == nil)
        try store.record(
            accountID: "unidentified:claude",
            retryAt: self.now.addingTimeInterval(90),
            now: self.now)
        #expect(try store.requestRetryAt(
            accessToken: "fixture-other",
            now: self.now) == self.now
            .addingTimeInterval(90))
        try Data("not valid state".utf8).write(to: store.fileURL)
        let calls = LockIsolated(0)
        let transport = ProviderHTTPTransportHandler { _ in
            calls.setValue(calls.value + 1)
            throw URLError(.badServerResponse)
        }
        let now = self.now
        await #expect(throws: (any Error).self) {
            try await ClaudeOAuthUsageFetcher.fetchUsage(
                accessToken: "fixture-other",
                detectClaudeVersion: false,
                transport: transport,
                backoffStore: store,
                now: { now })
        }
        #expect(calls.value == 0)
    }

    @Test
    func `inventory fallback observes a deadline another reader just published`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeUsageBackoffStore(root: root)
        let calls = LockIsolated(0)
        let now = self.now
        let expiry = now.addingTimeInterval(2975)
        let transport = ProviderHTTPTransportHandler { request in
            calls.setValue(calls.value + 1)
            try ClaudeUsageBackoffStore(root: root).record(
                accessToken: "fixture-fallback",
                retryAt: expiry,
                now: now)
            let url = try #require(request.url)
            return try (Data("{}".utf8), #require(HTTPURLResponse(
                url: url,
                statusCode: 400,
                httpVersion: nil,
                headerFields: nil)))
        }
        let error = await #expect(throws: ClaudeOAuthFetchError.self) {
            try await ClaudeOAuthUsageFetcher.fetchUsage(
                accessToken: "fixture-fallback",
                detectClaudeVersion: false,
                transport: transport,
                backoffStore: store,
                now: { now })
        }
        guard case let .rateLimited(retryAt) = error else {
            Issue.record("Fallback discarded the shared deadline")
            return
        }
        #expect(retryAt == expiry)
        #expect(calls.value == 1)
    }

    @Test
    func `known CLI identity and rotated tokens honor a prior unattributed token deadline`() throws {
        try self.withStore { store, root in
            let now = self.now
            let deadline = now.addingTimeInterval(2975)
            try store.record(accessToken: "fixture-before-profile", retryAt: deadline, now: now)
            try store.register(accountID: "uuid:fixture-uuid", accessToken: "fixture-after-rotation")
            #expect(try store.requestRetryAt(accessToken: "fixture-after-rotation", now: now) == deadline)
            try Data(#"{"oauthAccount":{"accountUuid":"fixture-uuid"}}"#.utf8)
                .write(to: root.appendingPathComponent(".claude.json"))
            let clock: @Sendable () -> Date = { now }
            let error = #expect(throws: ClaudeOAuthFetchError.self) {
                try ClaudeUsageBackoffStore.$overrideForTesting.withValue(store) {
                    try ClaudeUsageBackoffIdentity.$clockOverrideForTesting.withValue(clock) {
                        try ClaudeUsageBackoffIdentity.checkCLI(environment: ["HOME": root.path])
                    }
                }
            }
            guard case let .rateLimited(retryAt) = error else {
                Issue.record("Plaintext identity evaded an unattributed deadline")
                return
            }
            #expect(retryAt == deadline)
        }
    }

    @Test
    func `unreasonable direct and persisted deadlines cannot freeze usage`() throws {
        try self.withStore { store, _ in
            let deadline = try store.record(
                accessToken: "fixture-oversized",
                retryAt: self.now.addingTimeInterval(99_999_999_999),
                now: self.now,
                jitter: 0)
            #expect(deadline == self.now.addingTimeInterval(60))
            var state = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL))
                as? [String: Any])
            var entries = try #require(state["entries"] as? [[String: Any]])
            entries[0]["retryAt"] = self.now.addingTimeInterval(99_999_999_999).timeIntervalSinceReferenceDate
            state["entries"] = entries
            try JSONSerialization.data(withJSONObject: state).write(to: store.fileURL)
            #expect(try store.latestRetryAt(now: self.now) == nil)
        }
    }

    @Test
    func `successful old token entries are pruned while active failures survive`() throws {
        try self.withStore { store, _ in
            try store.recordSuccess(accessToken: "fixture-old-success", now: self.now)
            let later = self.now.addingTimeInterval(86401)
            try store.record(
                accessToken: "fixture-active-failure", retryAt: later.addingTimeInterval(60), now: later)
            let state = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL))
                as? [String: Any])
            let entries = try #require(state["entries"] as? [[String: Any]])
            #expect(entries.count == 1)
            #expect(try store.retryAt(accessToken: "fixture-active-failure", now: later) == later
                .addingTimeInterval(60))
        }
    }

    @Test
    func `retry after accepts obsolete HTTP dates but rejects nondecimal delays`() throws {
        let url = try #require(URL(string: "https://fixture.invalid/usage"))
        for (raw, expected): (String, Date?) in [
            ("1e3", nil), ("0x1p4", nil), ("1.5", nil), ("+10", nil),
            ("Sunday, 06-Nov-94 08:49:37 GMT", Date(timeIntervalSince1970: 784_111_777)),
            ("Sun Nov  6 08:49:37 1994", Date(timeIntervalSince1970: 784_111_777)),
        ] {
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": raw]))
            #expect(ClaudeOAuthUsageFetcher._retryAfterDateForTesting(from: response, now: self.now) == expected)
        }
    }

    @Test
    func `unreasonable legacy gate deadlines use a bounded cooldown`() {
        ClaudeOAuthUsageRateLimitGate.recordRateLimit(
            accessToken: "fixture-oversized-legacy",
            retryAfter: self.now.addingTimeInterval(99_999_999_999),
            now: self.now)
        #expect(ClaudeOAuthUsageRateLimitGate.currentBlockedUntil(
            accessToken: "fixture-oversized-legacy", now: self.now) == self.now.addingTimeInterval(300))
    }

    private func withStore(_ operation: (ClaudeUsageBackoffStore, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try operation(ClaudeUsageBackoffStore(root: root), root)
    }
}
