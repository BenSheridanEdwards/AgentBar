import AgentBarKit
import Foundation
import Testing

struct FleetUsageBackoffTests {
    @Test
    func `accounts and usage publish retry deadlines while preserving last known windows`() async throws {
        let deadline = "2026-10-23T14:51:35Z"
        let original = Fixtures.observation("claude-1", windows: [Fixtures.sample(.session, 42)])
        var json = try #require(JSONSerialization.jsonObject(
            with: AgentBarJSON.encoder().encode(original)) as? [String: Any])
        json["usageRetryAt"] = deadline
        json["error"] = "usage-unavailable"
        let observation = try AgentBarJSON.decoder().decode(
            AccountUsageObservation.self, from: JSONSerialization.data(withJSONObject: json))
        let fixture = ServiceFixture(usage: StubUsageSource([observation]))
        let handler = APIFixtures.handler(service: fixture.service, clock: fixture.clock)
        for path in ["accounts", "usage"] {
            let response = await handler.handle(APIFixtures.request("/api/v1/\(path)"))
            try #require(response.status == 200)
            let document = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
            let accounts = try #require(document["accounts"] as? [[String: Any]])
            let claude = try #require(accounts.first { $0["accountKey"] as? String == "claude-1" })
            #expect(claude["usageRetryAt"] as? String == deadline)
            if path == "usage" {
                let windows = try #require(claude["windows"] as? [String: Any])
                let session = try #require(windows["session"] as? [String: Any])
                #expect(session["remainingPercent"] as? Double == 42)
                #expect(claude["usageFresh"] as? Bool == false)
            }
        }
    }

    @Test
    func `old observations without retry metadata still decode and serve`() async throws {
        let observation = Fixtures.observation("claude-1", windows: [Fixtures.sample(.session, 42)])
        var json = try #require(JSONSerialization.jsonObject(
            with: AgentBarJSON.encoder().encode(observation)) as? [String: Any])
        json.removeValue(forKey: "usageRetryAt")
        let decoded = try AgentBarJSON.decoder().decode(
            AccountUsageObservation.self, from: JSONSerialization.data(withJSONObject: json))
        let fixture = ServiceFixture(usage: StubUsageSource([decoded]))
        let document = try await fixture.service.accounts()
        let encoded = try AgentBarJSON.encodeRedacted(document)
        let root = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let accounts = try #require(root["accounts"] as? [[String: Any]])
        let claude = try #require(accounts.first { $0["accountKey"] as? String == "claude-1" })
        #expect(claude["usageRetryAt"] is NSNull)
    }
}
