import Foundation
import Testing
@testable import AgentBarKit

extension AgentBarSurfaceParityTests {
    @Test(arguments: ["register_agent", "heartbeat", "unregister_agent", "switch_account"], [false, true])
    func `write tool text and structured content equal fresh HTTP fixture responses`(
        tool: String, allowSwitch: Bool) async throws
    {
        let mcp = APILeakFixture(logDryRuns: tool == "switch_account", idGenerator: MCPParityLeaseID())
        let http = APILeakFixture(logDryRuns: tool == "switch_account", idGenerator: MCPParityLeaseID())
        if tool != "register_agent" {
            try await MCPLeakFixtures.seed(mcp)
            try await MCPLeakFixtures.seed(http)
        }
        let path = Self.writePath(tool)
        let arguments = try MCPLeakFixtures.arguments(tool: tool)
        let response = await http.handler().handle(AgentBarAPIWriteRouteTests.post(path, body: arguments))
        try #require(response.status == 200)
        let line = try await MCPLeakFixtures.call(
            tool: tool, arguments: arguments, fixture: mcp, allowSwitch: allowSwitch)
        try self.expectWriteParity(line: line, response: response)
        try MCPLeakFixtures.expectNoLeaks(line)
        if tool == "switch_account" { try await self.expectAuditParity(mcp: mcp, http: http) }
    }

    @Test
    func `applied switch has byte identical HTTP output and records each transport surface`() async throws {
        let mcp = APILeakFixture(idGenerator: MCPParityLeaseID())
        let http = APILeakFixture(idGenerator: MCPParityLeaseID())
        try await MCPLeakFixtures.seed(mcp)
        try await MCPLeakFixtures.seed(http)
        let arguments = try MCPLeakFixtures.arguments(tool: "switch_account", apply: true)
        let response = await http.handler().handle(AgentBarAPIWriteRouteTests.post("accounts/switch", body: arguments))
        try #require(response.status == 200)
        let line = try await MCPLeakFixtures.call(
            tool: "switch_account", arguments: arguments, fixture: mcp, allowSwitch: true)
        try self.expectWriteParity(line: line, response: response)
        try MCPLeakFixtures.expectNoLeaks(line, permitsSwitchHome: true)
        try await self.expectAuditParity(mcp: mcp, http: http)
    }

    private func expectAuditParity(mcp: APILeakFixture, http: APILeakFixture) async throws {
        let mcpRecords = await mcp.audit.records
        let httpRecords = await http.audit.records
        try #require(mcpRecords.count == 1)
        try #require(httpRecords.count == 1)
        #expect(mcpRecords[0].surface == .mcp)
        #expect(httpRecords[0].surface == .http)
        var mcpAudit = try MCPFixtures.object(JSONSerialization.jsonObject(with: AgentBarJSON.encoder()
                .encode(mcpRecords[0])))
        var httpAudit = try MCPFixtures.object(JSONSerialization.jsonObject(with: AgentBarJSON.encoder()
                .encode(httpRecords[0])))
        mcpAudit.removeValue(forKey: "surface")
        httpAudit.removeValue(forKey: "surface")
        #expect(NSDictionary(dictionary: mcpAudit) == NSDictionary(dictionary: httpAudit))
    }

    private static func writePath(_ tool: String) -> String {
        switch tool {
        case "register_agent": "agents/register"
        case "heartbeat": "agents/heartbeat"
        case "unregister_agent": "agents/unregister"
        default: "accounts/switch"
        }
    }

    private func expectWriteParity(line: Data, response: APIResponse) throws {
        let result = try MCPLeakFixtures.result(line)
        #expect(result["isError"] as? Bool == false)
        #expect(try MCPToolFixtures.body(result) == response.body)
        let structured = try MCPFixtures.object(result["structuredContent"])
        let structuredData = try JSONSerialization.data(withJSONObject: structured)
        let value = try AgentBarJSON.decoder().decode(ConfigJSON.self, from: structuredData)
        #expect(try AgentBarJSON.encoder().encode(value) == response.body)
    }
}

private struct MCPParityLeaseID: LeaseIDGenerating {
    func next() -> LeaseID { LeaseID(rawValue: "lse_000001")! }
}
