import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeNativeBackoffTests {
    @Test(arguments: [429, 503])
    func `usage Retry After survives service and store recreation`(_ status: Int) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ClaudeNativeUsageServiceTests.now
        let base = ClaudeNativeUsageServiceTests.transport()
        let transport = ProviderHTTPTransportHandler { request in
            if request.url!.path == "/api/oauth/profile" { return try await base.data(for: request) }
            return (Data(), HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Retry-After": "180"])!)
        }
        let result = await ClaudeNativeUsageService().refresh(
            environment: ["HOME": "/fixture"],
            reader: ClaudeNativeUsageServiceTests.reader,
            credentialReader: {
                ClaudeNativeUsageServiceTests.credential()
            },
            transport: transport,
            backoffStore: .init(root: root),
            now: { now })
        #expect(result.retryAt == now.addingTimeInterval(180))
        #expect(try ClaudeUsageBackoffStore(root: root).retryAt(accountID: "email:fixture@gmail.com", now: now)
            == result.retryAt)
    }

    @Test func `backoff gates attestation while still detecting login`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ClaudeNativeUsageServiceTests.now
        let store = ClaudeUsageBackoffStore(root: root)
        let deadline = now.addingTimeInterval(300)
        try store.record(accountID: "email:fixture@gmail.com", retryAt: deadline, now: now)
        for _ in 0..<2 {
            let result = await ClaudeNativeUsageService().refresh(
                environment: ["HOME": "/fixture"],
                reader: ClaudeNativeUsageServiceTests.reader,
                credentialReader: {
                    ClaudeNativeUsageServiceTests
                        .credential(token: "rotated-fixture")
                },
                transport: ProviderHTTPTransportHandler { _ in
                    Issue
                        .record(
                            "Neither profile nor usage may bypass backoff")
                    throw URLError(.badServerResponse)
                },
                backoffStore: store,
                now: { now })
            #expect(result.identity?.email == "fixture@gmail.com")
            #expect(result.retryAt == deadline)
        }
    }

    @Test func `profile throttling persists HTTP date without unverified aliases`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ClaudeNativeUsageServiceTests.now
        let deadline = now.addingTimeInterval(180)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let header = formatter.string(from: deadline)
        let store = ClaudeUsageBackoffStore(root: root)
        let result = await ClaudeNativeUsageService().refresh(
            environment: ["HOME": "/fixture"],
            reader: ClaudeNativeUsageServiceTests.reader,
            credentialReader: {
                ClaudeNativeUsageServiceTests.credential()
            },
            transport: ProviderHTTPTransportHandler { request in
                #expect(request.url?.path == "/api/oauth/profile")
                return (
                    Data(),
                    HTTPURLResponse(
                        url: request.url!,
                        statusCode: 429,
                        httpVersion: nil,
                        headerFields: ["Retry-After": header])!)
            },
            backoffStore: store,
            now: { now })
        #expect(result.retryAt == deadline)
        #expect(try ClaudeUsageBackoffStore(root: root).latestRetryAt(now: now) == deadline)
    }

    @Test func `verified different email does not inherit an account specific deadline`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ClaudeNativeUsageServiceTests.now
        let store = ClaudeUsageBackoffStore(root: root)
        try store.record(accountID: "email:other@example.com", retryAt: now.addingTimeInterval(300), now: now)
        try store.register(accountID: "email:fixture@gmail.com", accessToken: "fixture-access", now: now)
        let result = await ClaudeNativeUsageService().refresh(
            environment: ["HOME": "/fixture"],
            reader: ClaudeNativeUsageServiceTests.reader,
            credentialReader: {
                ClaudeNativeUsageServiceTests.credential()
            },
            transport: ClaudeNativeUsageServiceTests.transport(),
            backoffStore: store,
            now: { now })
        #expect(result.usage?.primary?.usedPercent == 25)
        #expect(result.retryAt == nil)
    }
}
