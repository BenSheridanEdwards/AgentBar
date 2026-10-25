import Foundation
import Testing
@testable import AgentBarKit

struct AgentBarSurfaceParityTests {
    @Test(arguments: [[AccountProvider.grok], [], [.codex, .opencodego]])
    func `HTTP and MCP usage policy expose configured provider exclusions`(
        excludedProviders: [AccountProvider]) async throws
    {
        var config = Fixtures.standardConfig
        config.accountPolicy.excludedProviders = excludedProviders
        let fixture = ServiceFixture(config: config)
        let handler = APIFixtures.handler(service: fixture.service)
        let response = await handler.handle(APIFixtures.request("/api/v1/usage"))
        #expect(response.status == 200)
        let http = try MCPFixtures.object(JSONSerialization.jsonObject(with: response.body))
        let httpPolicy = try MCPFixtures.object(http["policy"])
        #expect(httpPolicy["excludedProviders"] as? [String] == excludedProviders.map(\.rawValue))
        let result = try await MCPToolFixtures.call("get_usage", service: fixture.service)
        #expect(result["isError"] as? Bool == false)
        let document = try MCPFixtures.object(result["structuredContent"])
        let policy = try MCPFixtures.object(document["policy"])
        #expect(policy["excludedProviders"] as? [String] == excludedProviders.map(\.rawValue))
    }

    @Test(arguments: [false, true])
    func `list accounts text and structured content equal the HTTP response`(filtered: Bool) async throws {
        try await self.expectParity(
            tool: "list_accounts",
            arguments: filtered ? .object(["provider": .string("codex")]) : .object([:]),
            path: "accounts",
            query: filtered ? [("provider", "codex")] : [])
    }

    @Test(arguments: 0..<16)
    func `every usage include combination has byte identical HTTP and MCP documents`(mask: Int) async throws {
        let names = ["agents", "chains", "peers", "leases"]
        let included = names.enumerated().compactMap { index, name in
            mask & (1 << index) == 0 ? nil : name
        }
        var query: [(String, String?)] = [
            ("role", "executor"),
            ("agent", ServiceFixture.id.rawValue),
            ("provider", "codex"),
        ]
        if !included.isEmpty { query.append(("include", included.joined(separator: ","))) }
        try await self.expectParity(
            tool: "get_usage",
            arguments: .object([
                "role": .string("executor"),
                "agentId": .string(ServiceFixture.id.rawValue),
                "provider": .string("codex"),
                "include": .array(included.map(ConfigJSON.string)),
            ]),
            path: "usage",
            query: query)
    }

    @Test(arguments: [false, true])
    func `recommendation text and structured content equal the HTTP response`(explicit: Bool) async throws {
        try await self.expectParity(
            tool: "recommend_account",
            arguments: explicit ? .object([
                "role": .string("executor"),
                "agentId": .string(ServiceFixture.id.rawValue),
                "current": .string("codex-1"),
            ]) : .object([:]),
            path: "recommend",
            query: explicit ? [
                ("role", "executor"),
                ("agent", ServiceFixture.id.rawValue),
                ("current", "codex-1"),
            ] : [])
    }

    private func expectParity(
        tool: String,
        arguments: ConfigJSON,
        path: String,
        query: [(String, String?)]) async throws
    {
        let fixture = APILeakFixture()
        try await fixture.seed()
        let response = await fixture.handler(credential: .register).handle(APIFixtures.request(
            "/api/v1/" + path, query: query))
        try #require(response.status == 200)
        let grants = try MCPGrant.resolve(allowSwitchFlag: nil, readOnly: false, config: nil).get()
        let server = AgentBarMCP.server(
            backend: APIFixtureBackend(value: fixture.service),
            grants: grants,
            appVersion: "1.2.3-fixture")
        let request = ConfigJSON.object([
            "jsonrpc": .string("2.0"),
            "id": .string("parity"),
            "method": .string("tools/call"),
            "params": .object(["name": .string(tool), "arguments": arguments]),
        ])
        let messages = try await MCPFixtures.exchange([
            MCPFixtures.initialize,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #require(String(data: AgentBarJSON.encoder().encode(request), encoding: .utf8)),
        ], server: server)
        try #require(messages.count == 2)
        let reply = messages[1]
        #expect(reply["id"] as? String == "parity")
        #expect(reply["error"] == nil)
        let result = try MCPFixtures.object(reply["result"])
        #expect(result["isError"] as? Bool == false)
        let content = try #require(result["content"] as? [[String: Any]])
        try #require(content.count == 1)
        #expect(content[0]["type"] as? String == "text")
        let text = try #require(content[0]["text"] as? String)
        #expect(Data(text.utf8) == response.body)
        let structured = try MCPFixtures.object(result["structuredContent"])
        let structuredData = try JSONSerialization.data(withJSONObject: structured)
        let structuredJSON = try AgentBarJSON.decoder().decode(ConfigJSON.self, from: structuredData)
        #expect(try AgentBarJSON.encoder().encode(structuredJSON) == response.body)
        #expect(try APILeakMarkers.leaks(in: APIResponse(status: 200, body: Data(text.utf8))).isEmpty)
    }
}
