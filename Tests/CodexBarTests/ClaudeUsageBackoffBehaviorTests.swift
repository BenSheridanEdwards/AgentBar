import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized, ClaudeOAuthDefaultsFixtures())
struct ClaudeUsageBackoffBehaviorTests {
    @Test
    func `manual refresh obeys the same deadline as background refresh`() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let deadline = now.addingTimeInterval(2975)
        ClaudeOAuthUsageRateLimitGate.recordRateLimit(
            accessToken: "fixture-manual",
            retryAfter: deadline,
            now: now)
        #expect(ClaudeOAuthUsageRateLimitGate.blockedUntil(
            accessToken: "fixture-manual",
            interaction: .userInitiated,
            now: now) == deadline)
    }

    @Test
    func `service unavailable retains retry after and suppresses further HTTP`() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let count = LockIsolated(0)
        let transport = ProviderHTTPTransportHandler { request in
            count.setValue(count.value + 1)
            let url = try #require(request.url)
            return try (Data("{}".utf8), #require(HTTPURLResponse(
                url: url,
                statusCode: 503,
                httpVersion: nil,
                headerFields: ["Retry-After": "2975"])))
        }
        for _ in 0..<2 {
            let error = await #expect(throws: ClaudeOAuthFetchError.self) {
                try await ClaudeOAuthUsageFetcher.fetchUsage(
                    accessToken: "fixture-503",
                    detectClaudeVersion: false,
                    transport: transport,
                    now: { now })
            }
            guard case let .rateLimited(retryAt) = error else {
                Issue.record("Expected a typed retry deadline")
                continue
            }
            #expect(retryAt != nil)
        }
        #expect(count.value == 1)
    }

    @Test
    func `auto rate limits are terminal instead of launching a second collector`() {
        let environment: [String: String] = [:]
        let context = ProviderFetchContext(
            runtime: .app,
            sourceMode: .auto,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: environment,
            settings: nil,
            fetcher: UsageFetcher(environment: environment),
            claudeFetcher: ClaudeUsageFetcher(
                browserDetection: BrowserDetection(cacheTTL: 0),
                environment: environment),
            browserDetection: BrowserDetection(cacheTTL: 0))
        #expect(!ClaudeOAuthFetchStrategy().shouldFallback(
            on: ClaudeOAuthFetchError.rateLimited(retryAfter: Date(timeIntervalSince1970: 1_800_000_000)),
            context: context))
        let cli = ClaudeCLIFetchStrategy(
            useWebExtras: false,
            includePrepaidBalance: false,
            manualCookieHeader: nil,
            browserDetection: BrowserDetection(cacheTTL: 0),
            hasWebFallback: true)
        #expect(!cli.shouldFallback(
            on: ClaudeOAuthFetchError.rateLimited(retryAfter: Date(timeIntervalSince1970: 1_800_000_000)),
            context: context))
    }
}
