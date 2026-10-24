import Foundation
import Testing
@testable import AgentBarKit

enum MCPLeakFixtures {
    static let tools = [
        "get_usage", "list_accounts", "recommend_account", "guard",
        "switch_account", "register_agent", "heartbeat", "unregister_agent",
    ]
    static let secret = "sk-" + String(repeating: "s", count: 32)
    static let markers = APILeakMarkers.values + [Self.secret, APILeakMarkers.detail]

    static func registration() -> RegisterAgentRequest {
        var request = APILeakFixture.registration()
        request.currentTask = APILeakMarkers.detail + " " + self.secret
        return request
    }

    static func seed(_ fixture: APILeakFixture) async throws {
        _ = try await fixture.registry.register(AgentRegistrationValidator.validate(self.registration()))
    }

    static func arguments(tool: String, apply: Bool? = nil) throws -> Data {
        switch tool {
        case "register_agent":
            try AgentBarJSON.encoder().encode(self.registration())
        case "heartbeat":
            try AgentBarJSON.encoder().encode(HeartbeatRequest(
                agentId: ServiceFixture.id.rawValue,
                currentTask: .some(APILeakMarkers.detail + " " + self.secret)))
        case "switch_account":
            try AgentBarJSON.encoder().encode(SwitchRequest(
                agentId: ServiceFixture.id.rawValue,
                target: "codex-2",
                scope: .agent,
                apply: apply,
                reason: APILeakMarkers.detail))
        case "unregister_agent", "guard", "recommend_account":
            try AgentBarJSON.encoder().encode(UnregisterAgentRequest(agentId: ServiceFixture.id.rawValue))
        case "get_usage":
            Data(#"{"include":["agents","chains","leases"]}"#.utf8)
        default:
            Data("{}".utf8)
        }
    }

    static func call(
        tool: String,
        arguments: Data,
        fixture: APILeakFixture,
        allowSwitch: Bool = false,
        readOnly: Bool = false,
        version: MCPProtocolVersion = .latest) async throws -> Data
    {
        let grants = try MCPGrant.resolve(
            allowSwitchFlag: allowSwitch ? true : nil, readOnly: readOnly, config: nil).get()
        let server = AgentBarMCP.server(
            backend: APIFixtureBackend(value: fixture.service), grants: grants, appVersion: "1.2.3-fixture")
        let request = try ConfigJSON.object([
            "jsonrpc": .string("2.0"), "id": .string("mcp-client"), "method": .string("tools/call"),
            "params": .object([
                "name": .string(tool),
                "arguments": AgentBarJSON.decoder().decode(ConfigJSON.self, from: arguments),
            ]),
        ])
        let initialize =
            #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"\#(version.rawValue)"}}"#
        let (exit, lines) = try await MCPFixtures.transcript([
            Data((initialize + "\n").utf8),
            AgentBarJSON.encoder().encode(request) + Data([0x0A]),
        ], server: server)
        #expect(exit == .eof)
        try #require(lines.count == 2)
        let response = try MCPFixtures.response(lines[1])
        #expect(response["id"] as? String == "mcp-client")
        #expect(response["error"] == nil)
        return lines[1]
    }

    static func result(_ line: Data) throws -> [String: Any] {
        try MCPFixtures.object(MCPFixtures.response(line)["result"])
    }

    static func expectNoLeaks(_ line: Data, permitsSwitchHome: Bool = false) throws {
        var response = try MCPFixtures.response(line)
        if permitsSwitchHome {
            var result = try MCPFixtures.object(response["result"])
            #expect(result["isError"] as? Bool == false)
            let body = try self.removingSwitchHome(JSONSerialization.jsonObject(with: MCPToolFixtures.body(result)))
            let text = try #require(String(
                data: JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes]),
                encoding: .utf8))
            var content = try #require(result["content"] as? [[String: Any]])
            try #require(content.count == 1)
            content[0]["text"] = text
            result["content"] = content
            if let structured = result["structuredContent"] {
                result["structuredContent"] = try self.removingSwitchHome(structured)
            }
            response["result"] = result
        }
        let normalized = try JSONSerialization.data(withJSONObject: response, options: [.withoutEscapingSlashes])
        for marker in self.markers {
            #expect(normalized.range(of: Data(marker.utf8)) == nil, "MCP output leaked \(marker)")
        }
    }

    private static func removingSwitchHome(_ value: Any) throws -> [String: Any] {
        var body = try MCPFixtures.object(value)
        #expect(body["applied"] as? Bool == true)
        var env = try MCPFixtures.object(body["env"])
        #expect(env["CODEX_HOME"] as? String == APILeakMarkers.switchHome)
        env.removeValue(forKey: "CODEX_HOME")
        body["env"] = env
        return body
    }
}
