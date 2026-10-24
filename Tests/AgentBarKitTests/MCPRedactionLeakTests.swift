import Foundation
import Testing
@testable import AgentBarKit

struct MCPRedactionLeakTests {
    @Test(arguments: MCPLeakFixtures.tools, MCPProtocolVersion.allCases)
    func `every tool success keeps seeded identities out of the complete protocol line`(
        tool: String, version: MCPProtocolVersion) async throws
    {
        let fixture = APILeakFixture()
        if tool != "register_agent" { try await MCPLeakFixtures.seed(fixture) }
        let line = try await MCPLeakFixtures.call(
            tool: tool, arguments: MCPLeakFixtures.arguments(tool: tool), fixture: fixture, version: version)
        let result = try MCPLeakFixtures.result(line)
        #expect(result["isError"] as? Bool == false)
        #expect((result["structuredContent"] != nil) == version.hasStructuredContent)
        try Self.validate(result, schema: Self.schema(tool))
        try MCPLeakFixtures.expectNoLeaks(line)
    }

    @Test(arguments: MCPLeakFixtures.tools, MCPProtocolVersion.allCases)
    func `unknown argument errors redact identity markers in every tool and version`(
        tool: String, version: MCPProtocolVersion) async throws
    {
        let fixture = APILeakFixture()
        let arguments = try JSONSerialization.data(withJSONObject: [
            APILeakMarkers.detail + " " + MCPLeakFixtures.secret: APILeakMarkers.rawAccount,
        ])
        let line = try await MCPLeakFixtures.call(
            tool: tool, arguments: arguments, fixture: fixture, version: version)
        let error = try MCPToolFixtures.error(MCPLeakFixtures.result(line))
        #expect(error.error == "invalid-request")
        #expect(error.detail?.contains("unknown-key") == true)
        try MCPLeakFixtures.expectNoLeaks(line)
    }

    @Test(arguments: [APILeakScenario.conflict, .refusal, .switchUnavailable], MCPProtocolVersion.allCases)
    func `switch refusals preserve structured results without leaking adapter details or homes`(
        scenario: APILeakScenario, version: MCPProtocolVersion) async throws
    {
        let fixture = APILeakFixture(refusal: scenario.refusal)
        try await MCPLeakFixtures.seed(fixture)
        let line = try await MCPLeakFixtures.call(
            tool: "switch_account",
            arguments: MCPLeakFixtures.arguments(tool: "switch_account", apply: true),
            fixture: fixture,
            allowSwitch: true,
            version: version)
        let result = try MCPLeakFixtures.result(line)
        #expect(result["isError"] as? Bool == true)
        #expect((result["structuredContent"] != nil) == version.hasStructuredContent)
        let switched = try AgentBarJSON.decoder().decode(SwitchResult.self, from: MCPToolFixtures.body(result))
        #expect(!switched.applied)
        #expect(switched.refusal?.code == scenario.refusal)
        #expect(switched.refusal?.detail.contains("[redacted-email]") == true)
        #expect(switched.refusal?.detail.contains("[redacted-token]") == true)
        #expect(switched.env == nil)
        try Self.validate(result, schema: "SwitchResult")
        try MCPLeakFixtures.expectNoLeaks(line)
    }

    @Test(arguments: [nil, false, true] as [Bool?], MCPProtocolVersion.allCases)
    func `only granted applied switches expose their exact home in both result representations`(
        apply: Bool?, version: MCPProtocolVersion) async throws
    {
        let fixture = APILeakFixture()
        try await MCPLeakFixtures.seed(fixture)
        let line = try await MCPLeakFixtures.call(
            tool: "switch_account",
            arguments: MCPLeakFixtures.arguments(tool: "switch_account", apply: apply),
            fixture: fixture,
            allowSwitch: true,
            version: version)
        let result = try MCPLeakFixtures.result(line)
        #expect(result["isError"] as? Bool == false)
        #expect((result["structuredContent"] != nil) == version.hasStructuredContent)
        let switched = try AgentBarJSON.decoder().decode(SwitchResult.self, from: MCPToolFixtures.body(result))
        #expect(switched.applied == (apply == true))
        #expect(switched.env?.CODEX_HOME == (apply == true ? APILeakMarkers.switchHome : nil))
        if apply == true {
            #expect(switched.warnings.contains("[redacted-email]"))
            #expect(switched.warnings.contains("[redacted-token]"))
        }
        try Self.validate(result, schema: "SwitchResult")
        try MCPLeakFixtures.expectNoLeaks(line, permitsSwitchHome: apply == true)
    }

    @Test(arguments: ["register_agent", "heartbeat", "unregister_agent", "switch_account"])
    func `scope refusals never include request or configured identity data`(tool: String) async throws {
        let fixture = APILeakFixture()
        try await MCPLeakFixtures.seed(fixture)
        let line = try await MCPLeakFixtures.call(
            tool: tool,
            arguments: MCPLeakFixtures.arguments(tool: tool, apply: true),
            fixture: fixture,
            readOnly: tool != "switch_account")
        let error = try MCPToolFixtures.error(MCPLeakFixtures.result(line))
        #expect(error.error == "insufficient-scope")
        #expect(error.requiredScope == (tool == "switch_account" ? "accounts:switch" : "agents:write"))
        try MCPLeakFixtures.expectNoLeaks(line)
    }

    @Test(arguments: ["get_usage", "list_accounts", "recommend_account", "guard", "switch_account"])
    func `unavailable usage returns a redacted text only error`(tool: String) async throws {
        let scenario = APILeakScenario.usageUnavailable
        let fixture = APILeakFixture(failingUsage: scenario == .usageUnavailable)
        try await MCPLeakFixtures.seed(fixture)
        let line = try await MCPLeakFixtures.call(
            tool: tool, arguments: MCPLeakFixtures.arguments(tool: tool), fixture: fixture)
        let error = try MCPToolFixtures.error(MCPLeakFixtures.result(line))
        #expect(error.error == "usage-unavailable")
        try MCPLeakFixtures.expectNoLeaks(line)
    }

    @Test(arguments: ["heartbeat", "unregister_agent", "guard"])
    func `unknown agent errors never echo token shaped agent identifiers`(tool: String) async throws {
        let fixture = APILeakFixture()
        let request = try APILeakScenario.unknownAgent.request(credential: .all)
        let line = try await MCPLeakFixtures.call(tool: tool, arguments: request.body, fixture: fixture)
        let error = try MCPToolFixtures.error(MCPLeakFixtures.result(line))
        #expect(error.error == "unknown-agent")
        try MCPLeakFixtures.expectNoLeaks(line)
    }

    @Test(arguments: MCPLeakFixtures.tools)
    func `oversized tool arguments return redacted payload errors`(tool: String) async throws {
        let fixture = APILeakFixture()
        let cap = tool == "register_agent" || tool == "heartbeat" ? 65536 : 16384
        let arguments = try JSONSerialization.data(withJSONObject: [
            APILeakMarkers.email: APILeakMarkers.detail + String(repeating: "a", count: cap),
        ])
        let line = try await MCPLeakFixtures.call(tool: tool, arguments: arguments, fixture: fixture)
        let error = try MCPToolFixtures.error(MCPLeakFixtures.result(line))
        #expect(error.error == "payload-too-large")
        try MCPLeakFixtures.expectNoLeaks(line)
    }

    private static func schema(_ tool: String) -> String {
        switch tool {
        case "get_usage": "UsageDocument"
        case "list_accounts": "AccountsDocument"
        case "recommend_account": "RecommendationDocument"
        case "guard": "GuardResult"
        case "switch_account": "SwitchResult"
        case "register_agent": "Agent"
        case "heartbeat": "HeartbeatResult"
        default: "UnregisterAgentResult"
        }
    }

    private static func validate(_ result: [String: Any], schema: String) throws {
        let validator = try OpenAPIValidator(index: OpenAPISchemaIndex.load())
        let text = try JSONSerialization.jsonObject(with: MCPToolFixtures.body(result))
        #expect(try validator.validate(json: text, schema: schema).isEmpty)
        if let structured = result["structuredContent"] {
            #expect(try validator.validate(json: structured, schema: schema).isEmpty)
            #expect(try NSDictionary(dictionary: MCPFixtures.object(text)) ==
                NSDictionary(dictionary: MCPFixtures.object(structured)))
        }
    }
}
