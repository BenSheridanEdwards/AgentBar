import AgentBarKit
import Foundation
import Testing

extension AgentBarAPIWriteRouteTests {
    @Test
    func `switch requires authentication before reading its body`() async throws {
        let fixture = APIWriteSwitchFixture()
        var request = try fixture.request()
        request.authorization = nil
        request.body = Data("invalid json".utf8)
        let response = await fixture.handler().handle(request)
        #expect(response.status == 401)
        #expect(response.headers.contains { $0 == "WWW-Authenticate" && $1 == "Bearer" })
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "unauthorized")
        #expect(try await fixture.service.leases().leases.isEmpty)
        #expect(await fixture.audit.records.isEmpty)
        #expect(await fixture.switcher.selected == key("codex-1"))
    }

    @Test(arguments: [Set<APIScope>([.read]), Set<APIScope>([.read, .agentsWrite])])
    func `read and register tokens cannot dry run apply or parse a switch`(_ scopes: Set<APIScope>) async throws {
        let fixture = APIWriteSwitchFixture()
        _ = try await fixture.service.register(ServiceFixture.request())
        let before = try await fixture.service.agents()
        fixture.clock.advance(by: 30)
        let handler = fixture.handler(scopes: scopes)
        for apply in [nil, false, true] as [Bool?] {
            let response = try await handler.handle(fixture.request(apply: apply))
            #expect(response.status == 403)
            let error = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body)
            #expect(error.error == "insufficient-scope")
            #expect(error.requiredScope == "accounts:switch")
            let limited = try await handler.handle(fixture.request(apply: apply))
            #expect(limited.status == 429)
            #expect(limited.headers.contains { $0 == "Retry-After" && $1 == "1" })
            #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: limited.body).error == "rate-limited")
            fixture.clock.advance(by: 1)
        }
        var malformed = try fixture.request()
        malformed.body = Data("invalid json".utf8)
        malformed.contentType = "text/plain"
        let denied = await handler.handle(malformed)
        #expect(denied.status == 403)
        #expect(try await fixture.service.agents() == before)
        #expect(try await fixture.service.leases().leases.isEmpty)
        #expect(await fixture.audit.records.isEmpty)
        #expect(await fixture.switcher.selected == key("codex-1"))
    }

    @Test(arguments: [false, true])
    func `HTTP missing apply and false apply remain dry runs when policy defaults to apply`(
        _ explicit: Bool) async throws
    {
        var config = Fixtures.standardConfig
        config.accountPolicy.switching.dryRunByDefault = false
        config.accountPolicy.audit.logDryRuns = true
        let fixture = APIWriteSwitchFixture(config: config)
        _ = try await fixture.service.register(ServiceFixture.request())
        let before = try await fixture.service.agents()
        fixture.clock.advance(by: 30)
        let response = try await fixture.handler().handle(fixture.request(apply: explicit ? false : nil))
        #expect(response.status == 200)
        try Self.checkShape(response, schema: "SwitchResult")
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
        #expect(!result.applied)
        #expect(result.to == key("codex-2"))
        #expect(result.refusal == nil)
        #expect(result.env == nil)
        #expect(result.lease == nil)
        #expect(try await fixture.service.agents() == before)
        #expect(try await fixture.service.leases().leases.isEmpty)
        #expect(await fixture.audit.records.isEmpty)
        #expect(await fixture.switcher.selected == key("codex-1"))
        let json = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        #expect(json["env"] is NSNull)
        #expect(json["lease"] is NSNull)
        #expect(json["refusal"] is NSNull)
    }

    @Test
    func `switch and register scope together permit dry run audit and heartbeat`() async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy.audit.logDryRuns = true
        let fixture = APIWriteSwitchFixture(config: config)
        _ = try await fixture.service.register(ServiceFixture.request())
        fixture.clock.advance(by: 30)
        let response = try await fixture.handler(scopes: [.read, .accountsSwitch, .agentsWrite])
            .handle(fixture.request())
        #expect(response.status == 200)
        try Self.checkShape(response, schema: "SwitchResult")
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
        #expect(!result.applied)
        #expect(result.env == nil)
        #expect(try await fixture.service.agents().agents.first?.lastHeartbeat == fixture.clock.now())
        #expect(try await fixture.service.agents().agents.first?.current?.accountKey == key("codex-1"))
        let record = try #require(await fixture.audit.records.first)
        #expect(!record.applied)
        #expect(record.surface == .http)
        #expect(try await fixture.service.leases().leases.isEmpty)
        #expect(await fixture.switcher.selected == key("codex-1"))
    }

    @Test
    func `applied HTTP switch returns its lease and environment while scrubbing other identities`() async throws {
        let fixture = APIWriteSwitchFixture()
        _ = try await fixture.service.register(ServiceFixture.request())
        let response = try await fixture.handler().handle(fixture.request(apply: true))
        #expect(response.status == 200)
        #expect(response.contentType == "application/json; charset=utf-8")
        try Self.checkShape(response, schema: "SwitchResult")
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
        #expect(result.schemaVersion == 1)
        #expect(result.applied)
        #expect(result.refusal == nil)
        #expect(result.from == key("codex-1"))
        #expect(result.to == key("codex-2"))
        #expect(result.env?.CODEX_HOME == APIWriteSwitcher.home)
        let lease = try #require(try await fixture.service.leases().leases.first)
        #expect(result.lease?.leaseId == lease.leaseId.rawValue)
        #expect(lease.accountKey == key("codex-2"))
        #expect(await fixture.switcher.selected == key("codex-2"))
        #expect(await fixture.audit.records.first?.surface == .http)
        #expect(await fixture.audit.records.first?.applied == true)
        let body = try #require(String(bytes: response.body, encoding: .utf8))
        #expect(!body.contains("fixture.person@example.test"))
        #expect(!body.contains(APIWriteSwitcher.token))
        #expect(result.warnings.contains("[redacted-email]"))
        #expect(result.warnings.contains("[redacted-token]"))
    }

    @Test(arguments: ["codex-1", "unknown-account"])
    func `switch planning refusals are unprocessable SwitchResult bodies`(_ target: String) async throws {
        let fixture = APIWriteSwitchFixture()
        let response = try await fixture.handler().handle(fixture.request(target: target, apply: true))
        #expect(response.status == 422)
        try Self.checkShape(response, schema: "SwitchResult")
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
        #expect(result.refusal?.code == (target == "codex-1" ? .atFloor : .unknownTarget))
        #expect(!result.applied)
        #expect(result.env == nil)
        #expect(result.lease == nil)
        #expect(try await fixture.service.leases().leases.isEmpty)
        #expect(await fixture.switcher.selected == key("codex-1"))
    }

    @Test
    func `unavailable switcher returns 503 SwitchResult and releases its lease`() async throws {
        let fixture = APIWriteSwitchFixture(unavailable: true)
        let response = try await fixture.handler().handle(fixture.request(apply: true))
        #expect(response.status == 503)
        try Self.checkShape(response, schema: "SwitchResult")
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
        #expect(result.refusal?.code == .switcherUnavailable)
        #expect(!result.applied)
        #expect(result.env == nil)
        #expect(result.lease == nil)
        #expect(try await fixture.service.leases().leases.isEmpty)
    }

    @Test
    func `held switch lock returns conflict with a retry header and no switch`() async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy.switching.lockTimeoutMilliseconds = 25
        let fixture = APIWriteSwitchFixture(config: config)
        let gate = APIWriteSwitchGate()
        let holding = Task {
            try await fixture.lock.withSwitchLock(timeout: .seconds(1)) { () async throws(SwitchRefusal) in
                await gate.suspend()
            }
        }
        await gate.waitUntilSuspended()
        let response = try await fixture.handler().handle(fixture.request(apply: true))
        await gate.release()
        try await holding.value
        #expect(response.status == 409)
        #expect(response.headers.contains { $0 == "Retry-After" && $1 == "1" })
        try Self.checkShape(response, schema: "SwitchResult")
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
        #expect(result.refusal?.code == .lockBusy)
        #expect(!result.applied)
        #expect(result.env == nil)
        #expect(try await fixture.service.leases().leases.isEmpty)
        #expect(await fixture.switcher.selected == key("codex-1"))
    }

    @Test
    func `second switch within one second is rate limited before mutation`() async throws {
        let fixture = APIWriteSwitchFixture()
        let handler = fixture.handler()
        let first = try await handler.handle(fixture.request(apply: true))
        #expect(first.status == 200)
        let before = try await fixture.service.leases()
        let audit = await fixture.audit.records
        let second = try await handler.handle(fixture.request(target: "grok-1", apply: true))
        #expect(second.status == 429)
        #expect(second.headers.contains { $0 == "Retry-After" && $1 == "1" })
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: second.body).error == "rate-limited")
        #expect(try await fixture.service.leases() == before)
        #expect(await fixture.audit.records == audit)
        #expect(await fixture.switcher.selected == key("codex-2"))
        fixture.clock.advance(by: 1)
        let later = try await handler.handle(fixture.request())
        #expect(later.status == 200)
    }
}

private struct APIWriteSwitchFixture {
    let clock = ManualClock()
    let leases = InMemoryLeaseStore()
    let audit = InMemorySwitchAuditLog()
    let lock = InMemorySwitchLock()
    let switcher = APIWriteSwitcher()
    let service: AgentBarService

    init(config: AgentBarConfig = Fixtures.standardConfig, unavailable: Bool = false) {
        self.service = AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: StubUsageSource(),
                registry: InMemoryAgentRegistryStore(machine: config.machine.id, policy: .init(), clock: self.clock),
                switcher: unavailable ? UnavailableAccountSwitcher() : self.switcher,
                clock: self.clock,
                locks: self.lock,
                leases: self.leases,
                audit: self.audit))
    }

    func handler(scopes: Set<APIScope> = [.read, .accountsSwitch]) -> AgentBarAPIHandler {
        APIFixtures.handler(service: self.service, clock: self.clock, scopes: scopes)
    }

    func request(target: String = "codex-2", apply: Bool? = nil) throws -> APIRequest {
        try APIRequest(
            method: "POST",
            path: "/api/v1/accounts/switch",
            authorization: "Bearer \(APIFixtures.token)",
            contentType: "application/json",
            host: "127.0.0.1:8765",
            body: AgentBarJSON.encoder().encode(SwitchRequest(
                agentId: ServiceFixture.id.rawValue, target: target, scope: .agent, apply: apply)),
            remoteKey: "127.0.0.1")
    }
}

private actor APIWriteSwitcher: AccountSwitcher {
    static let home = "/Users/fixture-user/agent-home"
    static let token = "abt_" + String(repeating: "x", count: 43)
    private(set) var selected = key("codex-1")

    func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        self.selected = plan.to
        return SwitchOutcome(
            env: SwitchEnvironment(codexHome: Self.home),
            warnings: ["fixture.person@example.test", Self.token])
    }
}

private actor APIWriteSwitchGate {
    private var suspended: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func suspend() async {
        await withCheckedContinuation { continuation in
            self.suspended = continuation
            self.observer?.resume()
            self.observer = nil
        }
    }

    func waitUntilSuspended() async {
        guard self.suspended == nil else { return }
        await withCheckedContinuation { self.observer = $0 }
    }

    func release() {
        self.suspended?.resume()
        self.suspended = nil
    }
}
