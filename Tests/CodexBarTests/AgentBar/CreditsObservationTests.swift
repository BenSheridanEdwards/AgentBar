import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCore

struct CreditsObservationTests {
    @Test
    func `shared workspace credits cannot establish per account spending`() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = CodexExtraUsageCost.attaching(
            to: UsageSnapshot(primary: nil, secondary: nil, updatedAt: now),
            credits: CreditsSnapshot(
                remaining: 100, events: [], updatedAt: now, balanceIsWorkspace: true),
            planLimitReached: true)
        let observation = try #require(AccountObservationMapper.map(provider: .codex, snapshot: snapshot))
        let credits = try #require(observation.credits)
        #expect(credits.balance == nil)
        #expect(credits.planLimitReached == true)
    }

    @Test
    func `OAuth observations retain the providers explicit plan limit signal`() throws {
        let data = Data("""
        {"rate_limit":{"limit_reached":true,"primary_window":{
          "used_percent":20,"limit_window_seconds":18000,"reset_at":1800003600}},
         "credits":{"has_credits":true,"unlimited":false,"balance":"100"}}
        """.utf8)
        let result = try CodexOAuthFetchStrategy._mapResultForTesting(data, credentials: CodexOAuthCredentials(
            accessToken: "fixture", refreshToken: "fixture", idToken: nil, accountId: nil, lastRefresh: nil))
        let observation = try #require(AccountObservationMapper.map(provider: .codex, snapshot: result.usage))
        let json = try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(observation))
            as? [String: Any])
        let credits = try #require(json["credits"] as? [String: Any])
        #expect(credits["balance"] as? Double == 100)
        #expect(credits["planLimitReached"] as? Bool == true)
    }

    @Test(arguments: [0.0, 100.0])
    func `Codex account observations retain fetched credit balances including zero`(_ balance: Double) throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = CodexExtraUsageCost.attaching(
            to: UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 20,
                    windowMinutes: 300,
                    resetsAt: now.addingTimeInterval(3600),
                    resetDescription: nil),
                secondary: nil,
                updatedAt: now,
                dataConfidence: .exact),
            credits: CreditsSnapshot(remaining: balance, events: [], updatedAt: now))
        // Account caches must preserve the signal as well as live observations.
        let restored = try JSONDecoder().decode(UsageSnapshot.self, from: JSONEncoder().encode(snapshot))
        let observation = try #require(AccountObservationMapper.map(provider: .codex, snapshot: restored))
        let json = try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(observation))
            as? [String: Any])
        let credits = try #require(json["credits"] as? [String: Any])
        #expect(credits["balance"] as? Double == balance)
    }

    @Test(arguments: [UsageProvider.claude, .opencodego])
    func `other providers do not reinterpret extra usage as Codex credits`(_ provider: UsageProvider) throws {
        let snapshot = CodexExtraUsageCost.attaching(
            to: UsageSnapshot(primary: nil, secondary: nil, updatedAt: Date()),
            credits: CreditsSnapshot(remaining: 100, events: [], updatedAt: Date()))
        let observation = try #require(AccountObservationMapper.map(
            provider: provider,
            identity: provider == .claude ? .init(source: "claude-swap", opaqueID: "1") : nil,
            snapshot: snapshot))
        let json = try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(observation))
            as? [String: Any])
        #expect(json["credits"] == nil)
    }
}
