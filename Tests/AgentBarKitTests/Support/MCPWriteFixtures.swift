import Foundation
import Testing
@testable import AgentBarKit

enum MCPWriteFixtures {
    static func call(
        _ name: String,
        arguments: String,
        service: AgentBarService,
        allowSwitch: Bool = false,
        version: MCPProtocolVersion = .latest) async throws -> [String: Any]
    {
        let grant = try MCPGrant.resolve(allowSwitchFlag: allowSwitch, readOnly: false, config: nil).get()
        let server = AgentBarMCP.server(backend: APIFixtureBackend(value: service), grants: grant, appVersion: nil)
        let replies = try await MCPFixtures.exchange([
            #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":""# +
                version.rawValue + #""}}"#,
            #"{"jsonrpc":"2.0","id":"write-1","method":"tools/call","params":{"name":"\#(name)","# +
                #""arguments":\#(arguments)}}"#,
        ], server: server)
        #expect(replies.count == 2)
        let response = try #require(replies.last)
        #expect(response["id"] as? String == "write-1")
        return try MCPFixtures.object(response["result"])
    }

    static func arguments(_ value: some Encodable) throws -> String {
        try #require(String(data: AgentBarJSON.encoder().encode(value), encoding: .utf8))
    }

    static func validate(_ result: [String: Any], schema: String) throws {
        let content = try MCPFixtures.object(result["structuredContent"])
        let validator = try OpenAPIValidator(index: OpenAPISchemaIndex.load())
        #expect(try validator.validate(json: content, schema: schema).isEmpty)
        let structured = try AgentBarJSON.decoder().decode(
            ConfigJSON.self, from: JSONSerialization.data(withJSONObject: content))
        #expect(try AgentBarJSON.encoder().encode(structured) == MCPToolFixtures.body(result))
    }
}

struct MCPWriteFixture: Sendable {
    let clock = ManualClock()
    let trace = AgentLockTrace()
    let registry: InMemoryAgentRegistryStore
    let leases: RecordingLeaseStore
    let audit = InMemorySwitchAuditLog()
    let switcher: RecordingSwitcher
    let usage = StubUsageSource()
    let service: AgentBarService

    init(config: AgentBarConfig = Fixtures.standardConfig, busy: Bool = false, home: String? = nil) {
        self.registry = InMemoryAgentRegistryStore(
            machine: config.machine.id, policy: config.accountPolicy.agents, clock: self.clock)
        self.leases = RecordingLeaseStore(trace: self.trace)
        self.switcher = RecordingSwitcher(outcome: SwitchOutcome(env: home.map { SwitchEnvironment(codexHome: $0) }))
        self.service = AgentBarService(config: config, dependencies: AgentBarServiceDependencies(
            usage: self.usage,
            registry: self.registry,
            claims: NoClaims(),
            switcher: self.switcher,
            clock: self.clock,
            locks: RecordingSwitchLock(trace: self.trace, busy: busy),
            leases: self.leases,
            audit: self.audit))
    }

    func seed(current: String = "codex-1") async throws {
        _ = try await self.registry
            .register(AgentRegistrationValidator.validate(ServiceFixture.request(current: current)))
    }
}
