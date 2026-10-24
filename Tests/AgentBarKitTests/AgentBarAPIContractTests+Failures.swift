import Foundation
import Testing
@testable import AgentBarKit

extension AgentBarAPIContractTests {
    @Test(arguments: [
        "/api/v1/usage", "/api/v1/recommend", "/api/v1/agents", "/api/v1/agents/register",
        "/api/v1/agents/heartbeat", "/api/v1/agents/unregister", "/api/v1/accounts/switch",
    ], [RegistryError.busy, .unavailable])
    func `registry conflicts and failures validate on every affected operation`(
        path: String,
        error: RegistryError) async throws
    {
        let clock = ManualClock()
        let service = AgentBarService(config: Fixtures.standardConfig, dependencies: AgentBarServiceDependencies(
            usage: StubUsageSource(), registry: FailingAgentRegistryStore(error), clock: clock))
        let entry = try Self.entry(path)
        for item in APIContractFixtures.authorizedEntries.filter({ $0.entry.path == path }) {
            var request = try APIContractFixtures.request(entry: entry, credential: item.credential)
            if path == "/api/v1/usage" { request.query.append(("agent", ServiceFixture.id.rawValue)) }
            let response = await APIContractFixtures.handler(
                service: service, clock: clock, credential: item.credential).handle(request)
            #expect(response.status == (error == .busy ? 409 : 503))
            if error == .busy { #expect(response.headers.contains { $0.0 == "Retry-After" && $0.1 == "1" }) }
            try Self.validate(response, entry: entry)
        }
    }

    @Test(arguments: [APIContractCredential.register, .writeOnly, .all])
    func `a full registry returns its declared conflict response`(credential: APIContractCredential) async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy.agents.maxAgents = 1
        let fixture = ServiceFixture(config: config)
        try await fixture.register()
        let entry = try Self.entry("/api/v1/agents/register")
        var request = try APIContractFixtures.request(entry: entry, credential: credential)
        var registration = ServiceFixture.request()
        registration.id = "second-fixture-agent"
        request.body = try AgentBarJSON.encoder().encode(registration)
        let response = await APIContractFixtures.handler(
            service: fixture.service, clock: fixture.clock, credential: credential).handle(request)
        #expect(response.status == 409)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "registry-full")
        try Self.validate(response, entry: entry)
    }

    @Test(arguments: ["/api/v1/accounts", "/api/v1/usage", "/api/v1/chain", "/api/v1/recommend"], [
        APIContractCredential.read, .register, .switcher, .all,
    ])
    func `usage failures retain the declared service unavailable envelope`(
        path: String, credential: APIContractCredential) async throws
    {
        let fixture = ServiceFixture()
        try await fixture.register()
        await fixture.usage.setFailing(true)
        let entry = try Self.entry(path)
        let response = try await APIContractFixtures.handler(
            service: fixture.service, clock: fixture.clock, credential: credential)
            .handle(APIContractFixtures.request(entry: entry, credential: credential))
        #expect(response.status == 503)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "usage-unavailable")
        try Self.validate(response, entry: entry)
    }

    enum SwitchCase: CaseIterable, Sendable {
        case dryRun, applied, atFloor, unknownTarget, conflict, unavailable

        var status: Int {
            switch self {
            case .dryRun, .applied: 200
            case .atFloor, .unknownTarget: 422
            case .conflict: 409
            case .unavailable: 503
            }
        }

        var target: String {
            switch self {
            case .atFloor: "codex-1"
            case .unknownTarget: "missing-account"
            default: "codex-2"
            }
        }

        var refusal: SwitchRefusal? {
            switch self {
            case .conflict: SwitchRefusal(code: .lockBusy, detail: "Fixture lock is busy")
            case .unavailable: SwitchRefusal(code: .switcherUnavailable, detail: "Fixture adapter is unavailable")
            default: nil
            }
        }
    }

    @Test(arguments: SwitchCase.allCases, [APIContractCredential.switcher, .switchOnly, .all])
    func `switch plans applies and refusals select the declared union response`(
        scenario: SwitchCase,
        credential: APIContractCredential) async throws
    {
        let fixture = ServiceFixture(switcher: RecordingSwitcher(
            outcome: SwitchOutcome(env: SwitchEnvironment(codexHome: "/fixture/codex", unset: ["OPENAI_API_KEY"])),
            refusal: scenario.refusal))
        try await fixture.register()
        let entry = try Self.entry("/api/v1/accounts/switch")
        var request = try APIContractFixtures.request(entry: entry, credential: credential)
        request.body = try AgentBarJSON.encoder().encode(SwitchRequest(
            agentId: ServiceFixture.id.rawValue,
            target: scenario.target,
            scope: .agent,
            apply: scenario != .dryRun))
        let response = await APIContractFixtures.handler(
            service: fixture.service, clock: fixture.clock, credential: credential).handle(request)
        #expect(response.status == scenario.status)
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
        #expect(result.applied == (scenario == .applied))
        #expect((result.env != nil) == (scenario == .applied))
        #expect((result.lease != nil) == (scenario == .applied))
        try Self.validate(response, entry: entry)
        if scenario == .applied {
            let leasesEntry = try Self.entry("/api/v1/leases")
            let leases = try await APIContractFixtures.handler(service: fixture.service, clock: fixture.clock)
                .handle(APIContractFixtures.request(entry: leasesEntry))
            #expect(leases.status == 200)
            #expect(try AgentBarJSON.decoder().decode(LeasesDocument.self, from: leases.body).leases.count == 1)
            try Self.validate(leases, entry: leasesEntry)
        }
    }
}
