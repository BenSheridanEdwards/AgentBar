import Foundation
import Testing
@testable import AgentBarKit

struct MCPReadToolTests {
    @Test
    func `usage includes registered agents and tiers in the API document`() async throws {
        let fixture = ServiceFixture()
        try await fixture.register()
        let result = try await MCPToolFixtures.call(
            "get_usage", arguments: #"{"include":["agents"]}"#, service: fixture.service)
        #expect(result["isError"] as? Bool == false)
        let body = try MCPToolFixtures.body(result)
        let usage = try AgentBarJSON.decoder().decode(UsageDocument.self, from: body)
        #expect(usage.agents?.first?.id == ServiceFixture.id)
        let document = try MCPFixtures.object(result["structuredContent"])
        let agents = try #require(document["agents"] as? [[String: Any]])
        #expect(agents.first?["tier"] != nil)
        try self.validate(document, schema: "UsageDocument")
    }

    @Test
    func `accounts filter by provider and validate against the API schema`() async throws {
        let result = try await MCPToolFixtures.call(
            "list_accounts", arguments: #"{"provider":"codex"}"#, service: ServiceFixture().service)
        #expect(result["isError"] as? Bool == false)
        let document = try MCPFixtures.object(result["structuredContent"])
        let accounts = try #require(document["accounts"] as? [[String: Any]])
        #expect(accounts.count == 2)
        #expect(accounts.allSatisfy { $0["provider"] as? String == "codex" })
        try self.validate(document, schema: "AccountsDocument")
    }

    @Test(arguments: ["codex-1", "codex-2"])
    func `guard and recommendation agree on switching and headroom`(current: String) async throws {
        let fixture = ServiceFixture()
        try await fixture.register(ServiceFixture.request(current: current))
        let arguments = #"{"agentId":"exec-auth-refactor"}"#
        let recommendation = try await MCPToolFixtures.call(
            "recommend_account", arguments: arguments, service: fixture.service)
        let guardResult = try await MCPToolFixtures.call("guard", arguments: arguments, service: fixture.service)
        #expect(recommendation["isError"] as? Bool == false)
        #expect(guardResult["isError"] as? Bool == false)
        let planner = try MCPFixtures.object(recommendation["structuredContent"])
        let check = try MCPFixtures.object(guardResult["structuredContent"])
        let next = try MCPFixtures.object(planner["recommendedNext"])
        #expect(check["ok"] as? Bool == (current == "codex-2"))
        #expect(check["action"] as? String == (current == "codex-2" ? "stay" : "switch-account"))
        if current == "codex-2" {
            #expect(check["target"] is NSNull)
        } else {
            let target = try MCPFixtures.object(check["target"])
            #expect(target["accountKey"] as? String == next["accountKey"] as? String)
        }
        try self.validate(planner, schema: "RecommendationDocument")
        try self.validate(check, schema: "GuardResult")
    }

    @Test
    func `an unknown guard caller needs an explicit current account`() async throws {
        let fixture = ServiceFixture()
        let refused = try await MCPToolFixtures.call(
            "guard", arguments: #"{"agentId":"unknown"}"#, service: fixture.service)
        #expect(try MCPToolFixtures.error(refused).error == "unknown-agent")
        let allowed = try await MCPToolFixtures.call(
            "guard", arguments: #"{"agentId":"unknown","current":"codex-2"}"#, service: fixture.service)
        #expect(allowed["isError"] as? Bool == false)
        #expect(try MCPFixtures.object(allowed["structuredContent"])["ok"] as? Bool == true)
    }

    @Test(arguments: [false, true], ["guard", "recommend_account"])
    func `read grants control heartbeat visible in subsequent usage`(readOnly: Bool, tool: String) async throws {
        let fixture = ServiceFixture()
        let registered = try await fixture.register()
        fixture.clock.advance(by: 120)
        let result = try await MCPToolFixtures.call(
            tool, arguments: #"{"agentId":"exec-auth-refactor"}"#, service: fixture.service, readOnly: readOnly)
        #expect(result["isError"] as? Bool == false)
        let usage = try await MCPToolFixtures.call(
            "get_usage", arguments: #"{"include":["agents"]}"#, service: fixture.service)
        let document = try AgentBarJSON.decoder().decode(UsageDocument.self, from: MCPToolFixtures.body(usage))
        #expect(document.agents?.first?.lastHeartbeat == (readOnly ? registered.lastHeartbeat : fixture.clock.now()))
    }

    @Test(arguments: MCPProtocolVersion.allCases, ["get_usage", "list_accounts", "recommend_account", "guard"])
    func `read results provide structured content only in supporting versions`(
        version: MCPProtocolVersion, tool: String) async throws
    {
        let fixture = ServiceFixture()
        try await fixture.register()
        let arguments = tool == "guard" ? #"{"agentId":"exec-auth-refactor"}"# : nil
        let result = try await MCPToolFixtures.call(
            tool, arguments: arguments, service: fixture.service, version: version)
        #expect(result["isError"] as? Bool == false)
        #expect((result["structuredContent"] != nil) == (version >= .v2025_06_18))
        #expect(try !MCPToolFixtures.body(result).isEmpty)
    }

    @Test(arguments: [
        (#"{"role":"chef"}"#, "role: invalid-value"),
        (#"{"bogus":1}"#, "bogus: unknown-key"),
        (#"{"agentId":"Bad Id"}"#, "agentId: invalid-value"),
        (#"{"include":["nope"]}"#, "include: invalid-value"),
        (#"{"include":["agents","agents"]}"#, "include: invalid-value"),
        (#"{"include":["agents","chains","peers","leases","agents"]}"#, "include: invalid-value"),
        (#"{"provider":"other"}"#, "provider: invalid-value"),
        (#"{"role":42}"#, "body: invalid-json"),
    ])
    func `invalid read arguments produce text only API errors`(arguments: String, detail: String) async throws {
        let result = try await MCPToolFixtures.call(
            "get_usage",
            arguments: arguments,
            service: ServiceFixture().service)
        let error = try MCPToolFixtures.error(result)
        #expect(error.error == "invalid-request")
        #expect(error.detail == detail)
    }

    @Test(arguments: ["role", "provider", "include"])
    func `typed argument errors match the equivalent HTTP query bytes`(field: String) async throws {
        let fixture = ServiceFixture()
        let value = field == "include" ? #"["nope"]"# : #""nope""#
        let result = try await MCPToolFixtures.call(
            "get_usage", arguments: #"{"\#(field)":\#(value)}"#, service: fixture.service)
        let http = await APIFixtures.handler(service: fixture.service).handle(
            APIFixtures.request("/api/v1/usage", query: [(field, "nope")]))
        #expect(try MCPToolFixtures.body(result) == http.body)
    }

    @Test
    func `read argument byte cap accepts the boundary and refuses the next byte`() async throws {
        for size in [16384, 16385] {
            let arguments = #"{"role":"\#(String(repeating: "x", count: size - 11))"}"#
            #expect(arguments.utf8.count == size)
            let result = try await MCPToolFixtures.call(
                "get_usage", arguments: arguments, service: ServiceFixture().service)
            #expect(try MCPToolFixtures.error(result)
                .error == (size == 16384 ? "invalid-request" : "payload-too-large"))
        }
    }

    @Test(arguments: [false, true])
    func `read results and service errors redact fixture identities`(failingUsage: Bool) async throws {
        let fixture = APILeakFixture(failingUsage: failingUsage)
        try await fixture.seed()
        for tool in ["get_usage", "list_accounts", "recommend_account", "guard"] {
            let arguments = tool == "get_usage" ? #"{"include":["agents"]}"# :
                (tool == "list_accounts" ? "{}" : #"{"agentId":"exec-auth-refactor"}"#)
            let result = try await MCPToolFixtures.call(tool, arguments: arguments, service: fixture.service)
            let bytes = try JSONSerialization.data(withJSONObject: result, options: [.withoutEscapingSlashes])
            let text = try #require(String(data: bytes, encoding: .utf8))
            for marker in [APILeakMarkers.email, APILeakMarkers.home, APILeakMarkers.token, APILeakMarkers.rawAccount] {
                #expect(!text.contains(marker))
            }
            #expect(result["isError"] as? Bool == failingUsage)
        }
    }

    private func validate(_ json: [String: Any], schema: String) throws {
        let validator = try OpenAPIValidator(index: OpenAPISchemaIndex.load())
        #expect(try validator.validate(json: json, schema: schema).isEmpty)
    }
}
