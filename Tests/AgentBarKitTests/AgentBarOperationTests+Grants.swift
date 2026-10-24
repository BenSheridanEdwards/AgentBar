import AgentBarKit
import Foundation
import Testing

extension AgentBarOperationTests {
    @Test(arguments: [false, true], [ServiceOperation.recommend, .guardCheck])
    func `recommend and guard refresh the visible heartbeat only with the agent write grant`(
        _ writesAgents: Bool, _ kind: ServiceOperation) async throws
    {
        let fixture = ServiceFixture()
        let original = try await fixture.register()
        fixture.clock.advance(by: 120)
        let operation: AgentBarOperation = switch kind {
        case .recommend: .recommend(role: nil, agentID: ServiceFixture.id, current: nil)
        default: .guardCheck(agentID: ServiceFixture.id, role: nil, current: nil)
        }
        let backend = APIFixtureBackend(value: fixture.service)
        let response = await operation.execute(
            backend: backend,
            grants: writesAgents ? [.read, .agentsWrite] : [.read],
            surface: .mcp)
        try #require(response.status == 200)
        if case .recommend = kind {
            let result = try AgentBarJSON.decoder().decode(RecommendationDocument.self, from: response.body)
            #expect(result.recommendedNext.accountKey == key("codex-2"))
        } else {
            let result = try AgentBarJSON.decoder().decode(GuardResult.self, from: response.body)
            #expect(!result.ok)
            #expect(result.target?.accountKey == key("codex-2"))
        }
        let listed = await AgentBarOperation.agents(includeStale: true).execute(
            backend: backend, grants: [.read], surface: .mcp)
        try #require(listed.status == 200)
        let stored = try #require(AgentBarJSON.decoder().decode(AgentsDocument.self, from: listed.body).agents.first)
        #expect(stored.lastHeartbeat == (writesAgents ? fixture.clock.now() : original.lastHeartbeat))
        #expect(stored.expiresAt == (writesAgents ? fixture.clock.now().addingTimeInterval(600) : original.expiresAt))
        #expect(stored.current?.accountKey == original.current?.accountKey)
    }

    @Test(arguments: [false, true], [SwitchSurface.mcp, .http])
    func `dry run switch audits and heartbeats only with the agent write grant on its supplied surface`(
        _ writesAgents: Bool, _ surface: SwitchSurface) async throws
    {
        let fixture = OperationDryRunFixture()
        let original = try await fixture.service.register(ServiceFixture.request())
        fixture.clock.advance(by: 120)
        let backend = APIFixtureBackend(value: fixture.service)
        let response = await AgentBarOperation.switchAccount(SwitchRequest(
            agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent, apply: false)).execute(
            backend: backend,
            grants: writesAgents ? [.read, .agentsWrite] : [.read],
            surface: surface)
        try #require(response.status == 200)
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
        #expect(!result.applied)
        #expect(result.to == key("codex-2"))
        #expect(result.env == nil)
        #expect(result.lease == nil)
        let listed = await AgentBarOperation.agents(includeStale: true).execute(
            backend: backend, grants: [.read], surface: surface)
        let stored = try #require(AgentBarJSON.decoder().decode(AgentsDocument.self, from: listed.body).agents.first)
        #expect(stored.lastHeartbeat == (writesAgents ? fixture.clock.now() : original.lastHeartbeat))
        let records = await fixture.audit.records
        #expect(records.count == (writesAgents ? 1 : 0))
        if writesAgents {
            let record = try #require(records.first)
            let json = try #require(JSONSerialization.jsonObject(
                with: AgentBarJSON.encoder().encode(record)) as? [String: Any])
            #expect(json["surface"] as? String == surface.rawValue)
            #expect(json["applied"] as? Bool == false)
        }
        let leases = await AgentBarOperation.leases.execute(backend: backend, grants: [.read], surface: surface)
        #expect(try AgentBarJSON.decoder().decode(LeasesDocument.self, from: leases.body).leases.isEmpty)
    }

    @Test(arguments: [false, true])
    func `applied switch environment is retained only with the switch grant and other identities stay redacted`(
        _ permitsSwitch: Bool) async throws
    {
        let fixture = APILeakFixture()
        try await fixture.seed()
        let response = await AgentBarOperation.switchAccount(SwitchRequest(
            agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent, apply: true)).execute(
            backend: APIFixtureBackend(value: fixture.service),
            grants: permitsSwitch ? [.read, .accountsSwitch] : [.read],
            surface: .mcp)
        try #require(response.status == 200)
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
        #expect(result.applied)
        #expect(result.refusal == nil)
        let expectedHome = permitsSwitch ? APILeakMarkers.switchHome : "~/agent-home"
        #expect(result.env?.CODEX_HOME == expectedHome)
        #expect(try APILeakMarkers.leaks(
            in: APIResponse(status: response.status, body: response.body),
            permitsSwitchHome: permitsSwitch).isEmpty)
    }

    @Test(arguments: [SwitchSurface.mcp, .http])
    func `unregister releases leases and records the supplied transport surface`(
        _ surface: SwitchSurface) async throws
    {
        let lease = AgentLifecycleFixture.lease()
        let fixture = AgentLifecycleFixture(leases: [lease])
        _ = try await fixture.service.register(AgentLifecycleFixture.request())
        let backend = APIFixtureBackend(value: fixture.service)
        let response = await AgentBarOperation.unregister(UnregisterAgentRequest(
            agentId: AgentLifecycleFixture.first.rawValue)).execute(
            backend: backend, grants: [.read, .agentsWrite], surface: surface)
        try #require(response.status == 200)
        let result = try AgentBarJSON.decoder().decode(UnregisterAgentResult.self, from: response.body)
        #expect(result.registered)
        #expect(result.releasedLeases == [lease.leaseId])
        let agents = await AgentBarOperation.agents(includeStale: true).execute(
            backend: backend, grants: [.read], surface: surface)
        #expect(try AgentBarJSON.decoder().decode(AgentsDocument.self, from: agents.body).agents.isEmpty)
        let leases = await AgentBarOperation.leases.execute(backend: backend, grants: [.read], surface: surface)
        #expect(try AgentBarJSON.decoder().decode(LeasesDocument.self, from: leases.body).leases.isEmpty)
        let records = await fixture.audit.records
        #expect(records.count == 1)
        let record = try #require(records.first)
        let json = try #require(JSONSerialization.jsonObject(
            with: AgentBarJSON.encoder().encode(record)) as? [String: Any])
        #expect(json["surface"] as? String == surface.rawValue)
        #expect(json["action"] as? String == "lease-release")
        #expect(json["lease"] as? String == lease.leaseId.rawValue)
    }
}

private struct OperationDryRunFixture {
    let clock = ManualClock()
    let audit = InMemorySwitchAuditLog()
    let service: AgentBarService

    init() {
        var config = Fixtures.standardConfig
        config.accountPolicy.audit.logDryRuns = true
        self.service = AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: StubUsageSource(),
                registry: InMemoryAgentRegistryStore(machine: config.machine.id, policy: .init(), clock: self.clock),
                clock: self.clock,
                audit: self.audit))
    }
}
