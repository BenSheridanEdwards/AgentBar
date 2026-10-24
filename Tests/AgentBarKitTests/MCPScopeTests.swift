import Foundation
import Testing
@testable import AgentBarKit

struct MCPScopeTests {
    @Test
    func `default grant refuses apply before backend usage locks leases audit or switching`() async throws {
        let fixture = MCPScopeFixture()
        let original = try await fixture.registry
            .register(AgentRegistrationValidator.validate(ServiceFixture.request()))
        fixture.clock.advance(by: 120)
        let server = try AgentBarMCP.server(
            backend: fixture.backend, grants: MCPToolFixtures.grant(), appVersion: nil)
        let replies = try await MCPFixtures.exchange([
            MCPFixtures.initialize,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"switch_account","arguments":{"# +
                #""agentId":"exec-auth-refactor","target":"codex-2","scope":"agent","apply":true}}}"#,
        ], server: server)
        let result = try MCPFixtures.object(replies.last?["result"])
        let error = try MCPToolFixtures.error(result)
        #expect(error.error == "insufficient-scope")
        #expect(error.requiredScope == "accounts:switch")
        #expect(error.detail == "switch_account apply requires the accounts:switch grant " +
            "(agentbar mcp --allow-switch or mcp.allowSwitch)")
        #expect(await fixture.backend.calls == 0)
        #expect(await fixture.usage.calls == 0)
        #expect(await fixture.lock.calls == 0)
        #expect(await fixture.leases.calls == 0)
        #expect(await fixture.audit.calls == 0)
        #expect(await fixture.switcher.plans.isEmpty)
        #expect(await fixture.registry.list(includeStale: true) == [original])
    }

    @Test(arguments: ["register_agent", "heartbeat", "unregister_agent"])
    func `read only agent writes return scope errors and leave registry unchanged`(_ name: String) async throws {
        let fixture = MCPScopeFixture()
        let original = try await fixture.registry
            .register(AgentRegistrationValidator.validate(ServiceFixture.request()))
        fixture.clock.advance(by: 120)
        let body = try name == "register_agent" ? AgentBarJSON.encoder().encode(ServiceFixture.request()) :
            AgentBarJSON.encoder().encode(UnregisterAgentRequest(agentId: ServiceFixture.id.rawValue))
        let arguments = try #require(String(data: body, encoding: .utf8))
        let server = try AgentBarMCP.server(
            backend: fixture.backend, grants: MCPToolFixtures.grant(readOnly: true), appVersion: nil)
        let replies = try await MCPFixtures.exchange([
            MCPFixtures.initialize,
            #"{"jsonrpc":"2.0","id":"denied","method":"tools/call","params":{"# +
                #""name":"\#(name)","arguments":\#(arguments)}}"#,
        ], server: server)
        #expect(replies.last?["id"] as? String == "denied")
        let error = try MCPToolFixtures.error(MCPFixtures.object(replies.last?["result"]))
        #expect(error.error == "insufficient-scope")
        #expect(error.requiredScope == "agents:write")
        #expect(await fixture.backend.calls == 0)
        #expect(await fixture.usage.calls == 0)
        #expect(await fixture.registry.list(includeStale: true) == [original])
        #expect(await fixture.leases.calls == 0)
        #expect(await fixture.audit.calls == 0)
    }

    @Test
    func `invalid switch arguments are rejected before grant checks or backend access`() async throws {
        let fixture = MCPScopeFixture()
        let server = try AgentBarMCP.server(
            backend: fixture.backend, grants: MCPToolFixtures.grant(), appVersion: nil)
        let replies = try await MCPFixtures.exchange([
            MCPFixtures.initialize,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"switch_account","arguments":{"# +
                #""agentId":"exec-auth-refactor","apply":true,"bogus":1}}}"#,
        ], server: server)
        let error = try MCPToolFixtures.error(MCPFixtures.object(replies.last?["result"]))
        #expect(error.error == "invalid-request")
        #expect(error.detail == "bogus: unknown-key")
        #expect(await fixture.backend.calls == 0)
    }
}

private struct MCPScopeFixture {
    let clock = ManualClock()
    let usage = StubUsageSource()
    let switcher = RecordingSwitcher()
    let lock = MCPScopeLock()
    let leases = MCPScopeLeases()
    let audit = MCPScopeAudit()
    let registry: InMemoryAgentRegistryStore
    let backend: MCPScopeBackend

    init() {
        var config = Fixtures.standardConfig
        config.accountPolicy.audit.logDryRuns = true
        self.registry = InMemoryAgentRegistryStore(machine: config.machine.id, policy: .init(), clock: self.clock)
        self.backend = MCPScopeBackend(service: AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: self.usage,
                registry: self.registry,
                switcher: self.switcher,
                clock: self.clock,
                locks: self.lock,
                leases: self.leases,
                audit: self.audit)))
    }
}

private actor MCPScopeBackend: AgentBarAPIBackend {
    let value: AgentBarService
    nonisolated let appVersion: String? = nil
    private(set) var calls = 0

    init(service: AgentBarService) { self.value = service }

    func service(for _: APIServicePurpose) async throws -> AgentBarService {
        self.calls += 1
        return self.value
    }
}

private actor MCPScopeLock: SwitchLocking {
    private(set) var calls = 0

    func withSwitchLock<T: Sendable>(
        timeout _: Duration,
        _ body: @Sendable () async throws(SwitchRefusal) -> T) async throws(SwitchRefusal) -> T
    {
        self.calls += 1
        return try await body()
    }
}

private actor MCPScopeLeases: LeaseStoring {
    private(set) var calls = 0

    func leases(now _: Date) async throws -> [Lease] {
        self.calls += 1
        return []
    }

    func mutate<T: Sendable>(
        _ body: @Sendable ([Lease]) throws(SwitchRefusal) -> ([Lease], T)) async throws(SwitchRefusal) -> T
    {
        self.calls += 1
        return try body([]).1
    }
}

private actor MCPScopeAudit: SwitchAuditing {
    private(set) var calls = 0
    func append(_: SwitchAuditRecord) async { self.calls += 1 }
}
