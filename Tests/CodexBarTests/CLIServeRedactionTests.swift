import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct CLIServeRedactionTests {
    @Test
    func `redacted usage removes personal identities and scrubs diagnostic emails`() throws {
        let original = Self.usageFixture()
        let redacted = original.redacted(mode: .redacted)
        let json = try Self.encoded(redacted)

        #expect(redacted.account == nil)
        #expect(redacted.usage?.identity?.accountEmail == "redacted@example.com")
        #expect(redacted.usage?.identity?.accountOrganization == nil)
        #expect(redacted.usage?.identity?.loginMethod == "Pro")
        #expect(redacted.usage?.primary?.usedPercent == 23)
        #expect(redacted.usage?.updatedAt == original.usage?.updatedAt)
        #expect(redacted.openaiDashboard?.signedInEmail == nil)
        #expect(redacted.openaiDashboard?.creditsRemaining == 17)
        #expect(redacted.openaiDashboard?.primaryLimit == original.openaiDashboard?.primaryLimit)
        #expect(redacted.openaiDashboard?.accountID == "fixture-account-id")
        #expect(redacted.openaiDashboard?.accountPlan == "Pro")
        #expect(redacted.openaiDashboard?.updatedAt == original.openaiDashboard?.updatedAt)
        #expect(redacted.diagnostic == "Session belongs to redacted@internal and redacted@[127.0.0.1]")
        #expect(redacted.error?.message == "Could not fetch usage for redacted@example.com")
        #expect(redacted.error?.code == original.error?.code)
        #expect(redacted.error?.kind == original.error?.kind)
        for privateText in ["alice", "Acme Private Org", "Personal work label", "signed-in", "o'brien", "jane.doe"] {
            #expect(!json.contains(privateText))
        }
        #expect(json.contains("redacted@example.com"))
        #expect(original.account == "Personal work label")
        #expect(original.usage?.identity?.accountEmail == "alice@example.com")
    }

    @Test
    func `full usage preserves the complete payload`() throws {
        let payload = Self.usageFixture()
        #expect(try Self.encoded(payload.redacted(mode: .full)) == Self.encoded(payload))
    }

    @Test
    func `redacted usage keeps missing identity and error fields absent`() throws {
        let payload = ProviderPayload(
            provider: .claude,
            account: nil,
            version: nil,
            source: "fixture",
            status: nil,
            usage: UsageSnapshot(primary: nil, secondary: nil, updatedAt: Self.now),
            credits: nil,
            antigravityPlanInfo: nil,
            openaiDashboard: nil,
            error: nil,
            now: Self.now)
        #expect(try Self.encoded(payload.redacted(mode: .redacted)) == Self.encoded(payload))
    }

    @Test
    func `redacted cost removes project and source paths while retaining ordinary names and totals`() throws {
        let original = Self.costFixture()
        let redacted = original.redacted(mode: .redacted)
        let project = try #require(redacted.projects.first)
        let source = try #require(project.sources.first)
        let json = try Self.encoded(redacted)

        #expect(project.name == "Workspace for redacted@example.com")
        #expect(project.path == nil)
        #expect(project.totalTokens == 123)
        #expect(project.totalCostUSD == 4.5)
        #expect(source.name == "Archive for redacted@internal")
        #expect(source.path == nil)
        #expect(source.totalTokens == 123)
        #expect(source.totalCostUSD == 4.5)
        #expect(redacted.projects.last?.name == "Ordinary project")
        #expect(redacted.projects.last?.path == nil)
        #expect(!json.contains("/Users/"))
        #expect(!json.contains("alice"))
        #expect(!json.contains("o'brien"))
        #expect(original.projects.first?.path == "/Users/alice/workspace")
        #expect(original.projects.first?.sources.first?.path == "/Users/alice/archive")
    }

    @Test
    func `full cost preserves project names paths and the complete payload`() throws {
        let payload = Self.costFixture()
        #expect(try Self.encoded(payload.redacted(mode: .full)) == Self.encoded(payload))
    }

    @Test(arguments: [DashboardIdentityMode.full, .redacted])
    func `identity usage keys merge only matching account rows and never mask a timeout`(
        mode: DashboardIdentityMode) async throws
    {
        let (clock, cache) = makeServeTestCache()
        let key = "usage-\(mode.rawValue):codex"
        let policy = CLIServeResponseCache.CachePolicy(ttl: 0, staleTTL: 10)
        let good = Self.cachedRow(#"{"provider":"codex","value":23}"#, account: "opaque-account")
        _ = await cache.completeFetch(good, for: key, policy: policy, now: clock.now(), shouldCache: true)
        clock.advance(by: 1)
        for account in ["opaque-account", "different-account"] {
            let error = Self.cachedRow(#"{"provider":"codex","error":{"message":"failed"}}"#, account: account)
            let response = await cache.completeFetch(
                error, for: key, policy: policy, now: clock.now(), shouldCache: false)
            let rows = try #require(JSONSerialization.jsonObject(with: response.body) as? [[String: Any]])
            #expect((rows.first?["value"] as? Int == 23) == (account == "opaque-account"))
            #expect(response.usageCacheKeys == [account])
        }
        let timedOut = await cache.completeFetch(
            Self.timeoutResponse, for: key, policy: policy, now: clock.now(), shouldCache: false)
        #expect(timedOut.status == .gatewayTimeout)
        #expect(timedOut.body == Self.timeoutResponse.body)
    }

    @Test(arguments: [DashboardIdentityMode.full, .redacted])
    func `identity cost keys preserve bounded row and whole timeout fallbacks`(
        mode: DashboardIdentityMode) async throws
    {
        let (clock, cache) = makeServeTestCache()
        let key = "cost-\(mode.rawValue):codex"
        let policy = CLIServeResponseCache.CachePolicy(ttl: 0, staleTTL: 10)
        let good = Self.cachedRow(#"{"provider":"codex","value":23}"#)
        _ = await cache.completeFetch(good, for: key, policy: policy, now: clock.now(), shouldCache: true)
        clock.advance(by: 1)
        for failed in [Self.cachedRow(#"{"provider":"codex","error":{"message":"failed"}}"#), Self.timeoutResponse] {
            let response = await cache.completeFetch(
                failed, for: key, policy: policy, now: clock.now(), shouldCache: false)
            let rows = try #require(JSONSerialization.jsonObject(with: response.body) as? [[String: Any]])
            #expect(response.status == .ok)
            #expect(rows.first?["value"] as? Int == 23)
        }
        clock.advance(by: 10)
        let expired = await cache.completeFetch(
            Self.timeoutResponse, for: key, policy: policy, now: clock.now(), shouldCache: false)
        #expect(expired.status == .gatewayTimeout)
        let error = Self.cachedRow(#"{"provider":"codex","error":{"message":"failed"}}"#)
        let expiredRow = await cache.completeFetch(
            error, for: key, policy: policy, now: clock.now(), shouldCache: false)
        let rows = try #require(JSONSerialization.jsonObject(with: expiredRow.body) as? [[String: Any]])
        #expect(rows.first?["error"] != nil)
    }

    @Test(arguments: ["usage", "cost"])
    func `last good rows cannot cross identity modes`(kind: String) async throws {
        let (clock, cache) = makeServeTestCache()
        let policy = CLIServeResponseCache.CachePolicy(ttl: 0, staleTTL: 10)
        let full = Self.cachedRow(#"{"provider":"codex","account":"alice@example.com"}"#, account: "opaque-account")
        _ = await cache.completeFetch(
            full, for: "\(kind)-full:codex", policy: policy, now: clock.now(), shouldCache: true)
        let error = Self.cachedRow(#"{"provider":"codex","error":{"message":"failed"}}"#, account: "opaque-account")
        let redacted = await cache.completeFetch(
            error, for: "\(kind)-redacted:codex", policy: policy, now: clock.now(), shouldCache: false)
        let rows = try #require(JSONSerialization.jsonObject(with: redacted.body) as? [[String: Any]])
        #expect(rows.first?["error"] != nil)
        #expect(rows.first?["account"] == nil)
    }

    private static func cachedRow(_ json: String, account: String? = nil) -> CLILocalHTTPResponse {
        CLILocalHTTPResponse(status: .ok, body: Data("[\(json)]".utf8), usageCacheKeys: [account])
    }

    private static var timeoutResponse: CLILocalHTTPResponse {
        CLILocalHTTPResponse(status: .gatewayTimeout, body: Data(#"{"error":"request timed out"}"#.utf8))
    }

    private static let now = Date(timeIntervalSince1970: 1_700_000_000)

    private static func usageFixture() -> ProviderPayload {
        let window = RateWindow(usedPercent: 23, windowMinutes: 300, resetsAt: self.now, resetDescription: nil)
        return ProviderPayload(
            provider: .codex,
            account: "Personal work label",
            version: "1.0.0",
            source: "fixture",
            status: nil,
            usage: UsageSnapshot(
                primary: window,
                secondary: nil,
                updatedAt: self.now,
                identity: ProviderIdentitySnapshot(
                    providerID: .codex,
                    accountEmail: "alice@example.com",
                    accountOrganization: "Acme Private Org",
                    loginMethod: "Pro")),
            credits: nil,
            antigravityPlanInfo: nil,
            openaiDashboard: OpenAIDashboardSnapshot(
                signedInEmail: "signed-in@example.com",
                accountID: "fixture-account-id",
                codeReviewRemainingPercent: 65,
                creditEvents: [],
                dailyBreakdown: [],
                usageBreakdown: [],
                creditsPurchaseURL: nil,
                primaryLimit: window,
                creditsRemaining: 17,
                accountPlan: "Pro",
                updatedAt: self.now),
            error: ProviderErrorPayload(
                code: 3,
                message: "Could not fetch usage for alice@example.com",
                kind: .provider),
            diagnostic: "Session belongs to o'brien@internal and jane.doe@[127.0.0.1]",
            now: self.now)
    }

    private static func costFixture() -> CostPayload {
        CostPayload(
            provider: "codex",
            source: "local",
            updatedAt: self.now,
            sessionTokens: 123,
            sessionCostUSD: 4.5,
            historyDays: 30,
            last30DaysTokens: 123,
            last30DaysCostUSD: 4.5,
            daily: [],
            projects: [
                CostProjectPayload(
                    name: "Workspace for alice@example.com",
                    path: "/Users/alice/workspace",
                    totalTokens: 123,
                    totalCostUSD: 4.5,
                    daily: [],
                    modelBreakdowns: nil,
                    sources: [CostProjectSourcePayload(
                        name: "Archive for o'brien@internal",
                        path: "/Users/alice/archive",
                        totalTokens: 123,
                        totalCostUSD: 4.5,
                        daily: [],
                        modelBreakdowns: nil)]),
                CostProjectPayload(
                    name: "Ordinary project",
                    path: "/Users/alice/ordinary",
                    totalTokens: 0,
                    totalCostUSD: 0,
                    daily: [],
                    modelBreakdowns: nil),
            ],
            totals: nil,
            error: nil)
    }

    private static func encoded(_ payload: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try #require(String(data: encoder.encode(payload), encoding: .utf8))
    }
}
