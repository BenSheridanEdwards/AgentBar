import Foundation
import Testing
@testable import AgentBarKit

extension MCPWriteToolTests {
    @Test
    func `omitting apply stays a dry run with the default grant even when config defaults to applying`() async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy.switching.dryRunByDefault = false
        let fixture = MCPWriteFixture(config: config)
        try await fixture.seed()
        let result = try await MCPWriteFixtures.call(
            "switch_account",
            arguments: #"{"agentId":"exec-auth-refactor","target":"codex-2","scope":"agent"}"#,
            service: fixture.service)
        #expect(result["isError"] as? Bool == false)
        let switched = try AgentBarJSON.decoder().decode(SwitchResult.self, from: MCPToolFixtures.body(result))
        #expect(!switched.applied)
        #expect(switched.refusal == nil)
        #expect(switched.to == key("codex-2"))
        #expect(switched.lease == nil)
        #expect(switched.env == nil)
        #expect(await fixture.leases.values.isEmpty)
        #expect(await fixture.switcher.plans.isEmpty)
        try MCPWriteFixtures.validate(result, schema: "SwitchResult")
    }

    @Test
    func `opted in apply returns the claimed lease and switch environment in both contents`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fixture = MCPWriteFixture(home: root.appendingPathComponent("codex-home").path)
        try await fixture.seed()
        let result = try await MCPWriteFixtures.call(
            "switch_account",
            arguments: #"{"agentId":"exec-auth-refactor","target":"codex-2","scope":"agent","apply":true}"#,
            service: fixture.service,
            allowSwitch: true)
        #expect(result["isError"] as? Bool == false)
        let switched = try AgentBarJSON.decoder().decode(SwitchResult.self, from: MCPToolFixtures.body(result))
        #expect(switched.applied)
        #expect(switched.env?.CODEX_HOME == root.appendingPathComponent("codex-home").path)
        let lease = try #require(await fixture.leases.values.first)
        #expect(switched.lease?.leaseId == lease.leaseId.rawValue)
        #expect(lease.accountKey == key("codex-2"))
        #expect(lease.agentId == ServiceFixture.id)
        #expect(await fixture.switcher.plans.count == 1)
        #expect(fixture.trace.events.contains { $0.name == "switch.enter" })
        let audit = try #require(await fixture.audit.records.last)
        #expect(audit.surface == .mcp)
        #expect(audit.applied)
        try MCPWriteFixtures.validate(result, schema: "SwitchResult")
        let content = try MCPFixtures.object(result["structuredContent"])
        let environment = try MCPFixtures.object(content["env"])
        #expect(environment["CODEX_HOME"] as? String == switched.env?.CODEX_HOME)
    }

    @Test(arguments: MCPProtocolVersion.allCases, [false, true])
    func `floor and busy lock refusals return switch results with versioned structured content`(
        version: MCPProtocolVersion, busy: Bool) async throws
    {
        let fixture = MCPWriteFixture(busy: busy)
        try await fixture.seed(current: busy ? "codex-1" : "codex-2")
        let target = busy ? "codex-2" : "codex-1"
        let result = try await MCPWriteFixtures.call(
            "switch_account",
            arguments: #"{"agentId":"exec-auth-refactor","target":"\#(target)","scope":"agent","apply":true}"#,
            service: fixture.service,
            allowSwitch: true,
            version: version)
        #expect(result["isError"] as? Bool == true)
        let switched = try AgentBarJSON.decoder().decode(SwitchResult.self, from: MCPToolFixtures.body(result))
        #expect(!switched.applied)
        #expect(switched.refusal?.code == (busy ? .lockBusy : .atFloor))
        #expect(switched.env == nil)
        #expect(switched.lease == nil)
        #expect(await fixture.switcher.plans.isEmpty)
        #expect(await fixture.leases.values.isEmpty)
        #expect((result["structuredContent"] != nil) == (version >= .v2025_06_18))
        if version >= .v2025_06_18 { try MCPWriteFixtures.validate(result, schema: "SwitchResult") }
    }
}
