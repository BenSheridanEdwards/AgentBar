import Foundation
import Testing
@testable import AgentBarKit

struct MCPWriteToolTests {
    @Test
    func `registration returns the example agent and persists it for subsequent usage`() async throws {
        let fixture = ServiceFixture()
        let example = try AgentBarJSON.decoder().decode(AgentDTO.self, from: Data(DTOExamples.agent.utf8))
        let request = RegisterAgentRequest(
            name: example.name,
            origin: example.origin,
            role: example.role,
            executor: ModelSlotRequest(model: "gpt-5-codex", provider: .codex),
            id: example.id.rawValue,
            avatar: example.avatar,
            currentTask: example.currentTask,
            planner: ModelSlotRequest(model: "claude-opus", provider: .claude),
            current: CurrentAccountRequest(provider: .codex, accountKey: "codex-2"))
        let result = try await MCPWriteFixtures.call(
            "register_agent", arguments: MCPWriteFixtures.arguments(request), service: fixture.service)
        #expect(result["isError"] as? Bool == false)
        let agent = try AgentBarJSON.decoder().decode(AgentDTO.self, from: MCPToolFixtures.body(result))
        #expect(agent.id == example.id)
        #expect(agent.name == example.name)
        #expect(agent.tier == example.tier)
        #expect(agent.expiresAt == fixture.clock.now().addingTimeInterval(600))
        try MCPWriteFixtures.validate(result, schema: "Agent")
        let usage = try await MCPToolFixtures.call(
            "get_usage", arguments: #"{"include":["agents"]}"#, service: fixture.service)
        let listed = try AgentBarJSON.decoder().decode(UsageDocument.self, from: MCPToolFixtures.body(usage))
        #expect(listed.agents?.first?.id == agent.id)
        #expect(listed.agents?.first?.expiresAt == agent.expiresAt)
        #expect(await fixture.registry.agent(agent.id)?.name == example.name)
    }

    @Test
    func `heartbeat renews the registered agent and updates the task visible in usage`() async throws {
        let fixture = ServiceFixture()
        try await fixture.register()
        fixture.clock.advance(by: 120)
        let result = try await MCPWriteFixtures.call(
            "heartbeat",
            arguments: #"{"agentId":"exec-auth-refactor","currentTask":"Next unit"}"#,
            service: fixture.service)
        #expect(result["isError"] as? Bool == false)
        let heartbeat = try AgentBarJSON.decoder().decode(HeartbeatResult.self, from: MCPToolFixtures.body(result))
        #expect(heartbeat.ok)
        #expect(heartbeat.expiresAt == fixture.clock.now().addingTimeInterval(600))
        try MCPWriteFixtures.validate(result, schema: "HeartbeatResult")
        let usage = try await MCPToolFixtures.call(
            "get_usage", arguments: #"{"include":["agents"]}"#, service: fixture.service)
        let agent = try #require(AgentBarJSON.decoder().decode(
            UsageDocument.self, from: MCPToolFixtures.body(usage)).agents?.first)
        #expect(agent.currentTask == "Next unit")
        #expect(agent.lastHeartbeat == fixture.clock.now())
        #expect(agent.expiresAt == heartbeat.expiresAt)
    }

    @Test(arguments: ["heartbeat", "unregister_agent"])
    func `unknown agents return text only unknown agent errors`(tool: String) async throws {
        let fixture = ServiceFixture()
        let result = try await MCPWriteFixtures.call(
            tool, arguments: #"{"agentId":"unknown-agent"}"#, service: fixture.service)
        #expect(try MCPToolFixtures.error(result).error == "unknown-agent")
        #expect(await fixture.registry.list(includeStale: true).isEmpty)
    }

    @Test
    func `a full registry refuses registration without replacing the existing agent`() async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy.agents.maxAgents = 1
        let fixture = ServiceFixture(config: config)
        let original = try await fixture.register()
        var request = ServiceFixture.request()
        request.id = "second-agent"
        let result = try await MCPWriteFixtures.call(
            "register_agent", arguments: MCPWriteFixtures.arguments(request), service: fixture.service)
        #expect(try MCPToolFixtures.error(result).error == "registry-full")
        #expect(await fixture.registry.list(includeStale: true) == [original])
    }

    @Test(arguments: ["register_agent", "heartbeat", "unregister_agent"])
    func `a busy registry returns the shared tool error`(tool: String) async throws {
        let service = AgentBarService(config: Fixtures.standardConfig, dependencies: AgentBarServiceDependencies(
            usage: StubUsageSource(), registry: FailingAgentRegistryStore(.busy), clock: ManualClock()))
        let arguments = try tool == "register_agent" ? MCPWriteFixtures.arguments(ServiceFixture.request()) :
            #"{"agentId":"exec-auth-refactor"}"#
        let result = try await MCPWriteFixtures.call(tool, arguments: arguments, service: service)
        let error = try MCPToolFixtures.error(result)
        #expect(error.error == "registry-busy")
        #expect(error.detail == "Agent registry is busy; retry shortly")
    }

    @Test
    func `unregister releases the agents leases and audits the MCP surface`() async throws {
        let lease = AgentLifecycleFixture.lease()
        let fixture = AgentLifecycleFixture(leases: [lease])
        _ = try await fixture.registry.register(AgentRegistrationValidator.validate(AgentLifecycleFixture.request()))
        let result = try await MCPWriteFixtures.call(
            "unregister_agent", arguments: #"{"agentId":"worker-a"}"#, service: fixture.service)
        #expect(result["isError"] as? Bool == false)
        let removed = try AgentBarJSON.decoder().decode(UnregisterAgentResult.self, from: MCPToolFixtures.body(result))
        #expect(removed.registered)
        #expect(removed.releasedLeases == [lease.leaseId])
        try MCPWriteFixtures.validate(result, schema: "UnregisterAgentResult")
        let usage = try await MCPToolFixtures.call(
            "get_usage", arguments: #"{"include":["agents","leases"]}"#, service: fixture.service)
        let document = try AgentBarJSON.decoder().decode(UsageDocument.self, from: MCPToolFixtures.body(usage))
        #expect(document.agents?.isEmpty == true)
        #expect(await fixture.leases.values.isEmpty)
        let records = await fixture.audit.records
        #expect(records.count == 1)
        let record = try #require(records.first)
        let audit = try MCPFixtures.object(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(record)))
        #expect(audit["surface"] as? String == "mcp")
        #expect(audit["action"] as? String == "lease-release")
        #expect(audit["lease"] as? String == lease.leaseId.rawValue)
    }

    @Test(arguments: [60 * 1024, 64 * 1024, 64 * 1024 + 1])
    func `registration enforces its canonical argument byte cap with an inline avatar`(size: Int) async throws {
        let fixture = ServiceFixture()
        var request = ServiceFixture.request()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0, count: 32000)
        request.avatar = "data:image/png;base64," + png.base64EncodedString()
        request.currentTask = "Task"
        let padding = try size - AgentBarJSON.encoder().encode(request).count
        // Escaped controls occupy six JSON bytes each and are stripped by the shared task sanitizer.
        request.currentTask = "Task" + String(repeating: "\u{1}", count: padding / 6) +
            String(repeating: "x", count: padding % 6)
        let arguments = try MCPWriteFixtures.arguments(request)
        #expect(arguments.utf8.count == size)
        let result = try await MCPWriteFixtures.call(
            "register_agent", arguments: arguments, service: fixture.service)
        if size > 64 * 1024 {
            #expect(try MCPToolFixtures.error(result).error == "payload-too-large")
            #expect(await fixture.registry.list(includeStale: true).isEmpty)
        } else {
            #expect(result["isError"] as? Bool == false)
            let agent = try AgentBarJSON.decoder().decode(AgentDTO.self, from: MCPToolFixtures.body(result))
            #expect(agent.avatar == request.avatar)
            #expect(agent.currentTask == "Task" + String(repeating: "x", count: padding % 6))
        }
    }

    @Test
    func `unknown nested write arguments identify the rejected path before registration`() async throws {
        let fixture = ServiceFixture()
        let result = try await MCPWriteFixtures.call(
            "register_agent",
            arguments: #"{"name":"Worker","origin":"Fixture","role":"executor","executor":null,"# +
                #""planner":{"model":"fixture-model","provider":"claude","foo":true}}"#,
            service: fixture.service)
        let error = try MCPToolFixtures.error(result)
        #expect(error.error == "invalid-request")
        #expect(error.detail == "planner.foo: unknown-key")
        #expect(await fixture.registry.list(includeStale: true).isEmpty)
    }
}
