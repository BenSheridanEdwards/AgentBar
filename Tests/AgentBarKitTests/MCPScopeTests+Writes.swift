import Foundation
import Testing
@testable import AgentBarKit

extension MCPScopeTests {
    @Test
    func `read only switch dry runs leave the heartbeat and audit unchanged`() async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy.audit.logDryRuns = true
        let fixture = MCPWriteFixture(config: config)
        try await fixture.seed()
        let original = await fixture.registry.list(includeStale: true)
        fixture.clock.advance(by: 120)
        let result = try await MCPToolFixtures.call(
            "switch_account",
            arguments: #"{"agentId":"exec-auth-refactor","target":"codex-2","scope":"agent"}"#,
            service: fixture.service,
            readOnly: true)
        #expect(result["isError"] as? Bool == false)
        let switched = try AgentBarJSON.decoder().decode(SwitchResult.self, from: MCPToolFixtures.body(result))
        #expect(!switched.applied)
        #expect(switched.refusal == nil)
        #expect(switched.to == key("codex-2"))
        #expect(switched.env == nil)
        #expect(switched.lease == nil)
        #expect(await fixture.registry.list(includeStale: true) == original)
        #expect(await fixture.audit.records.isEmpty)
        #expect(await fixture.leases.values.isEmpty)
        #expect(await fixture.switcher.plans.isEmpty)
    }

    @Test
    func `agent writes complete successfully even when the injected read deadline fires immediately`() async throws {
        let fixture = ServiceFixture()
        let server = try AgentBarMCP.server(
            backend: MCPDelayedWriteBackend(service: fixture.service),
            grants: MCPToolFixtures.grant(),
            appVersion: nil,
            requestTimeout: 0.1,
            sleep: { _ in })
        let arguments = try MCPWriteFixtures.arguments(ServiceFixture.request())
        let replies = try await MCPFixtures.exchange([
            MCPFixtures.initialize,
            #"{"jsonrpc":"2.0","id":"write","method":"tools/call","params":{"# +
                #""name":"register_agent","arguments":\#(arguments)}}"#,
        ], server: server)
        #expect(replies.last?["id"] as? String == "write")
        let result = try MCPFixtures.object(replies.last?["result"])
        #expect(result["isError"] as? Bool == false)
        let registered = try AgentBarJSON.decoder().decode(AgentDTO.self, from: MCPToolFixtures.body(result))
        #expect(registered.id == ServiceFixture.id)
        #expect(await fixture.registry.agent(ServiceFixture.id) != nil)
    }
}

private struct MCPDelayedWriteBackend: AgentBarAPIBackend {
    let value: AgentBarService
    var appVersion: String? {
        nil
    }

    init(service: AgentBarService) { self.value = service }

    func service(for _: APIServicePurpose) async throws -> AgentBarService {
        // The injected deadline returns immediately; this fake gives it time to win if writes enter that path.
        try await Task.sleep(for: .milliseconds(100))
        return self.value
    }
}
