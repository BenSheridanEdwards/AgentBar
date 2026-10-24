import AgentBarKit
import Foundation
import Testing

extension AgentBarAPIReadRouteTests {
    @Test
    func `maximum length machine identifiers remain decodable and unchanged`() async throws {
        let machine = try MachineID(validating: "machine-" + String(repeating: "m", count: 24))
        var config = Fixtures.standardConfig
        config.machine.id = machine
        let handler = APIFixtures.handler(service: ServiceFixture(config: config).service)

        let response = await handler.handle(APIFixtures.request("/api/v1/version"))

        try #require(response.status == 200)
        let document = try AgentBarJSON.decoder().decode(VersionDocument.self, from: response.body)
        #expect(document.machine == machine)
    }

    @Test
    func `usage preserves maximum length measurement machine identifiers`() async throws {
        let machine = try MachineID(validating: "machine-" + String(repeating: "m", count: 24))
        let observation = AccountUsageObservation(
            ref: Fixtures.standardConfig.accounts[0].ref,
            measuredAt: Fixtures.now,
            measuredBy: machine)
        let fixture = ServiceFixture(usage: StubUsageSource([observation]))
        let handler = APIFixtures.handler(service: fixture.service)

        let response = await handler.handle(APIFixtures.request("/api/v1/usage"))

        try #require(response.status == 200)
        let document = try AgentBarJSON.decoder().decode(UsageDocument.self, from: response.body)
        #expect(document.accounts.contains { $0.measuredBy == machine })
    }

    @Test
    func `maximum length account keys remain decodable and unchanged`() async throws {
        let accountKey = try AccountKey(validating: "account-" + String(repeating: "a", count: 24))
        var config = Fixtures.standardConfig
        config.accounts[0].accountKey = accountKey
        let handler = APIFixtures.handler(service: ServiceFixture(config: config).service)

        let response = await handler.handle(APIFixtures.request("/api/v1/accounts"))

        try #require(response.status == 200)
        let document = try AgentBarJSON.decoder().decode(AccountsDocument.self, from: response.body)
        #expect(document.accounts.contains { $0.accountKey == accountKey })
    }

    @Test(arguments: ["agents", "leases"])
    func `maximum length agent identifiers remain decodable and unchanged`(route: String) async throws {
        let agentID = try AgentID(validating: "agent-" + String(repeating: "a", count: 42))
        let fixture = ServiceFixture()
        var request = ServiceFixture.request()
        request.id = agentID.rawValue
        try await fixture.register(request)
        let lease = try Lease(
            leaseId: #require(LeaseID(rawValue: "lse_000001")),
            accountKey: key("codex-1"),
            machine: Fixtures.mini,
            agentId: agentID,
            scope: .agent,
            claimedAt: Fixtures.now,
            expiresAt: Fixtures.now.addingTimeInterval(60))
        let service = AgentBarService(config: Fixtures.standardConfig, dependencies: AgentBarServiceDependencies(
            usage: fixture.usage,
            registry: fixture.registry,
            clock: fixture.clock,
            leases: InMemoryLeaseStore(leases: [lease])))
        let handler = APIFixtures.handler(service: service)

        let response = await handler.handle(APIFixtures.request("/api/v1/\(route)"))

        try #require(response.status == 200)
        if route == "agents" {
            let document = try AgentBarJSON.decoder().decode(AgentsDocument.self, from: response.body)
            #expect(document.agents.first?.id == agentID)
        } else {
            let document = try AgentBarJSON.decoder().decode(LeasesDocument.self, from: response.body)
            #expect(document.leases.first?.agentId == agentID)
        }
    }

    @Test
    func `secret shaped agent identifiers remain redacted in decodable responses`() async throws {
        let token = "abt_" + String(repeating: "s", count: 43)
        let fixture = ServiceFixture()
        var request = ServiceFixture.request()
        request.id = token
        try await fixture.register(request)
        let handler = APIFixtures.handler(service: fixture.service)

        let response = await handler.handle(APIFixtures.request("/api/v1/agents"))

        try #require(response.status == 200)
        #expect(try !#require(String(data: response.body, encoding: .utf8)).contains(token))
        let usage = await handler.handle(APIFixtures.request("/api/v1/usage"))
        #expect(usage.status == 200)
        #expect(try !#require(String(data: usage.body, encoding: .utf8)).contains(token))
        let document = try AgentBarJSON.decoder().decode(AgentsDocument.self, from: response.body)
        #expect(document.agents.first?.id.rawValue == "redacted")
    }

    @Test
    func `usage preserves qualified references to maximum length agent identifiers`() async throws {
        let agentID = try AgentID(validating: "agent-" + String(repeating: "a", count: 42))
        let fixture = ServiceFixture()
        var request = ServiceFixture.request()
        request.id = agentID.rawValue
        try await fixture.register(request)
        let handler = APIFixtures.handler(service: fixture.service)

        let response = await handler.handle(APIFixtures.request("/api/v1/usage"))

        try #require(response.status == 200)
        let document = try AgentBarJSON.decoder().decode(UsageDocument.self, from: response.body)
        let account = try #require(document.accounts.first { $0.accountKey == key("codex-1") })
        #expect(account.inUseBy == ["mini/\(agentID.rawValue)"])
    }
}
