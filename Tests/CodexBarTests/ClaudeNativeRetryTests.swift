import AgentBarBridge
import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeNativeRetryTests {
    enum Failure: CaseIterable, Sendable {
        case unauthorized, expired, missing, denied, keychainTimeout, changing, mismatch
        case network, requestTimeout, server, unavailable, forbidden
        case invalidUsage, wrappedStorage, storage

        var transient: Bool {
            switch self {
            case .network, .requestTimeout, .server, .unavailable: true
            default: false
            }
        }

        func refresh(now: Date) async -> ClaudeNativeLoginSnapshot {
            if self == .unavailable {
                return .init(identity: .init(email: "fixture@gmail.com"), state: .signedIn, issue: .usageUnavailable)
            }
            return await ClaudeNativeUsageService().refresh(
                environment: ["HOME": "/fixture"],
                reader: ClaudeNativeUsageServiceTests.reader,
                credentialReader: {
                    switch self {
                    case .missing: throw ClaudeNativeReadError.missing
                    case .denied: throw ClaudeNativeReadError.denied
                    case .keychainTimeout: throw ClaudeNativeReadError.timedOut
                    case .changing: throw ClaudeNativeReadError.changing
                    default: return ClaudeNativeUsageServiceTests.credential(expires: self == .expired ? 1000
                            : 1_900_003_600_000)
                    }
                },
                transport: ProviderHTTPTransportHandler { request in
                    if self == .invalidUsage, request.url?.path == "/api/oauth/usage" {
                        return (Data("[".utf8), HTTPURLResponse(
                            url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                    }
                    if self == .wrappedStorage {
                        throw ClaudeOAuthFetchError.networkError(CocoaError(.fileWriteNoPermission))
                    }
                    if self == .storage { throw CocoaError(.fileWriteNoPermission) }
                    if self == .network { throw URLError(.notConnectedToInternet) }
                    if self == .requestTimeout { throw URLError(.timedOut) }
                    let status = self == .unauthorized ? 401 : self == .forbidden ? 403 : self == .server ? 500 : 200
                    return try await ClaudeNativeUsageServiceTests.transport(
                        email: self == .mismatch ? "other@example.com" : "fixture@gmail.com",
                        status: status).data(for: request)
                },
                backoffStore: nil,
                now: { now })
        }
    }

    @Test(arguments: Failure.allCases, [119.999, 120, 120.001, 600])
    func `only transient completions shorten the caller retry interval`(failure: Failure, age: TimeInterval) async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let start = ClaudeNativeUsageServiceTests.now
        let clock = ClaudeNativeFixtureBox(start)
        let calls = ClaudeNativeFixtureBox(0)
        func collector() -> ClaudeNativeAccountCollector {
            ClaudeNativeAccountCollector(
                mappings: ClaudeNativeAccountBindingTests.mappings,
                environment: ["HOME": root.path],
                store: .init(root: root),
                reader: ClaudeNativeUsageServiceTests.reader,
                refresh: {
                    calls.update { $0 += 1 }
                    return await failure.refresh(now: clock.read())
                }, now: { clock.read() })
        }
        let first = await collector().refreshWithReservation(probeSavedTokens: false)
        #expect(first.madeReservation)
        #expect(calls.read() == 1)
        if failure == .unauthorized || failure == .expired {
            #expect(first.accounts.first(where: \.isActive)?.localLoginState == .signedInAwaitingRefresh)
        }
        clock.update { $0 = start.addingTimeInterval(age) }
        let retry = await collector().refreshWithReservation(probeSavedTokens: false)
        let eligible = age >= (failure.transient ? 120 : 600)
        #expect(retry.madeReservation == eligible)
        #expect(calls.read() == (eligible ? 2 : 1))
    }

    @Test(arguments: [0.0, 0.0005])
    func `fractional start survives completion persistence and rejects a late completion`(
        rounding: TimeInterval) throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeNativeUsageStore(root: root)
        let start = Date(timeIntervalSinceReferenceDate: 783_123_456.789_012_3)
        #expect(try store.reserveNativeUsage(
            email: "fixture@gmail.com",
            manual: false,
            refreshInterval: 600,
            now: start))
        let finishedAt = start.addingTimeInterval(0.25)
        try store.finishNativeUsage(
            email: "FIXTURE@gmail.com", startedAt: start.addingTimeInterval(rounding), now: finishedAt)
        let data = try Data(contentsOf: store.fileURL)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let completions = try #require(object["nativeAttemptCompletions"] as? [String: [String: Any]])
        let completion = try #require(completions["fixture@gmail.com"])
        let recordedStart = try #require(completion["startedAt"] as? Double)
        #expect(abs(recordedStart - start.timeIntervalSinceReferenceDate) < 0.001)
        #expect(completion["retryable"] as? Bool == false)
        #expect(try store.load().nativeAttemptCompletion(email: "fixture@gmail.com", startedAt: start) != nil)
        #expect(try store.load().nativeAttemptFinished?["fixture@gmail.com"] == finishedAt)
        #expect(try store.reserveNativeUsage(
            email: "fixture@gmail.com", manual: false, refreshInterval: 600, now: start.addingTimeInterval(600)))
        try store.finishNativeUsage(email: "fixture@gmail.com", startedAt: start, now: start.addingTimeInterval(601))
        #expect(try store.load().nativeAttemptFinished?["fixture@gmail.com"] == finishedAt)
        #expect(try store.load().nativeAttemptCompletion(
            email: "fixture@gmail.com", startedAt: start.addingTimeInterval(600)) == nil)
        // The newer reservation stays unfinished and retains its own abandonment floor.
        #expect(try !store.reserveNativeUsage(
            email: "fixture@gmail.com", manual: false, refreshInterval: 600, now: start.addingTimeInterval(719.999)))
    }
}

extension ClaudeNativeRetryTests {
    @Test(arguments: [false, true], [119.999, 120, 120.001, 600])
    func `missing and legacy completion markers retain the unfinished abandonment rule`(
        legacyMarker: Bool, age: TimeInterval) throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeNativeUsageStore(root: root)
        let start = ClaudeNativeUsageServiceTests.now
        #expect(try store.reserveNativeUsage(
            email: "fixture@gmail.com",
            manual: false,
            refreshInterval: 600,
            now: start))
        if legacyMarker {
            var state = try store.load()
            state.nativeAttemptFinished = ["fixture@gmail.com": start.addingTimeInterval(1)]
            try JSONEncoder().encode(state).write(to: store.fileURL)
        }
        #expect(try store.load().nativeAttemptCompletion(email: "fixture@gmail.com", startedAt: start) == nil)
        #expect(try ClaudeNativeUsageStore(root: root).reserveNativeUsage(
            email: "fixture@gmail.com", manual: false, refreshInterval: 600, now: start.addingTimeInterval(age))
            == (age >= 120))
    }
}

extension ClaudeNativeRetryTests {
    @Test func `an undecodable usage 200 is an invalid response rather than a network failure`() async {
        do {
            _ = try await ClaudeOAuthUsageFetcher.fetchUsage(
                accessToken: "fixture-invalid-response",
                detectClaudeVersion: false,
                transport: ProviderHTTPTransportHandler { request in
                    (Data("[".utf8), HTTPURLResponse(
                        url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }, backoffStore: nil)
            Issue.record("Invalid JSON must fail")
        } catch ClaudeOAuthFetchError.invalidResponse {
            // Expected non-transient classification.
        } catch {
            Issue.record("Expected invalidResponse for undecodable usage")
        }
    }

    @Test func `local failures are not relabeled as network errors`() async {
        do {
            _ = try await ClaudeOAuthUsageFetcher.fetchUsage(
                accessToken: "fixture-local-failure",
                detectClaudeVersion: false,
                transport: ProviderHTTPTransportHandler { _ in throw CocoaError(.fileWriteNoPermission) },
                backoffStore: nil)
            Issue.record("Local failure must surface")
        } catch is CocoaError {
            // Only URLError belongs in the network failure class.
        } catch {
            Issue.record("Expected the original local error")
        }
    }
}
