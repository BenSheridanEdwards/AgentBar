import AgentBarKit
import Foundation
import Testing

extension AgentBarOperationTests {
    @Test
    func `applied switches return byte identical HTTP JSON including the authorized environment`() async throws {
        let direct = OperationSelectionFixture(machine: "mini")
        let http = OperationSelectionFixture(machine: "mini")
        let request = SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent, apply: true)
        let result = await AgentBarOperation.switchAccount(request).execute(
            backend: APIFixtureBackend(value: direct.service), grants: Self.grants, surface: .mcp)
        let response = try await APIFixtures.handler(service: http.service, scopes: Self.grants)
            .handle(AgentBarAPIWriteRouteTests.post("accounts/switch", value: request))
        try #require(result.status == 200)
        #expect(result.status == response.status)
        #expect(result.body == response.body)
        #expect(!result.retryable)
        #expect(!result.isSwitchRefusal)
        let switched = try AgentBarJSON.decoder().decode(SwitchResult.self, from: result.body)
        #expect(switched.applied)
        #expect(switched.env?.CODEX_HOME == "/Users/fixture-user/mini")
    }

    @Test
    func `reads agent writes and applied switches use their respective backend snapshots`() async throws {
        let backend = OperationSelectionBackend()
        let version = await AgentBarOperation.version.execute(backend: backend, grants: Self.grants, surface: .mcp)
        try #require(version.status == 200)
        #expect(try AgentBarJSON.decoder().decode(VersionDocument.self, from: version.body).machine.rawValue == "read")
        let registration = await AgentBarOperation.register(ServiceFixture.request()).execute(
            backend: backend, grants: Self.grants, surface: .mcp)
        try #require(registration.status == 200)
        #expect(try AgentBarJSON.decoder().decode(AgentDTO.self, from: registration.body).machine.rawValue == "write")
        let request = SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent, apply: true)
        let applied = await AgentBarOperation.switchAccount(request).execute(
            backend: backend, grants: Self.grants, surface: .mcp)
        try #require(applied.status == 200)
        #expect(try AgentBarJSON.decoder().decode(SwitchResult.self, from: applied.body).env?.CODEX_HOME ==
            "/Users/fixture-user/apply")
    }

    @Test(arguments: [RegistryError.busy, .unavailable, .registryFull(max: 1)])
    func `service errors preserve the HTTP error body status and retry advice`(_ error: RegistryError) async throws {
        let fixture = ServiceFixture()
        let service = AgentBarService(config: Fixtures.standardConfig, dependencies: AgentBarServiceDependencies(
            usage: fixture.usage, registry: FailingAgentRegistryStore(error), clock: fixture.clock))
        let request = ServiceFixture.request()
        let result = await AgentBarOperation.register(request).execute(
            backend: APIFixtureBackend(value: service), grants: Self.grants, surface: .mcp)
        let response = try await APIFixtures.handler(service: service, scopes: Self.grants)
            .handle(AgentBarAPIWriteRouteTests.post("agents/register", value: request))
        #expect(result.status == response.status)
        #expect(result.body == response.body)
        #expect(result.status == (error == .unavailable ? 503 : 409))
        #expect(result.retryable == (error == .busy))
        #expect(!result.isSwitchRefusal)
    }
}

private struct OperationSelectionBackend: AgentBarAPIBackend {
    let read = OperationSelectionFixture(machine: "read")
    let write = OperationSelectionFixture(machine: "write")
    let apply = OperationSelectionFixture(machine: "apply")
    var appVersion: String? {
        "fixture"
    }

    func service(for purpose: APIServicePurpose) async throws -> AgentBarService {
        switch purpose {
        case .read: self.read.service
        case .write: self.write.service
        case .applySwitch: self.apply.service
        }
    }
}

private struct OperationSelectionFixture: Sendable {
    let service: AgentBarService

    init(machine: String) {
        let clock = ManualClock()
        var config = Fixtures.standardConfig
        config.machine.id = MachineID(rawValue: machine)!
        self.service = AgentBarService(config: config, dependencies: AgentBarServiceDependencies(
            usage: StubUsageSource(),
            registry: InMemoryAgentRegistryStore(machine: config.machine.id, policy: .init(), clock: clock),
            switcher: RecordingSwitcher(outcome: SwitchOutcome(
                env: SwitchEnvironment(codexHome: "/Users/fixture-user/" + machine))),
            clock: clock,
            idGenerator: OperationFixedLeaseID()))
    }
}

private struct OperationFixedLeaseID: LeaseIDGenerating {
    func next() -> LeaseID { LeaseID(rawValue: "lse_000001")! }
}
