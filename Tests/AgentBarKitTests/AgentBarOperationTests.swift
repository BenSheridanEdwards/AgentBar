import Foundation
import Testing
@testable import AgentBarKit

struct AgentBarOperationTests {
    static let grants: Set<APIScope> = [.read, .agentsWrite, .accountsSwitch]
    static let reads: [ReadCase] = [
        ReadCase("version", .version),
        ReadCase("accounts", .accounts(provider: .codex), query: [("provider", "codex")]),
        ReadCase(
            "usage",
            .usage(
                role: .executor,
                agentID: ServiceFixture.id,
                provider: .codex,
                include: [.agents, .chains, .peers, .leases]),
            query: [
                ("role", "executor"),
                ("agent", ServiceFixture.id.rawValue),
                ("provider", "codex"),
                ("include", "agents,chains,peers,leases"),
            ]),
        ReadCase("chain", .chain(role: .reviewer), query: [("role", "reviewer")]),
        ReadCase(
            "recommend",
            .recommend(role: .executor, agentID: ServiceFixture.id, current: key("codex-1")),
            query: [("role", "executor"), ("agent", ServiceFixture.id.rawValue), ("current", "codex-1")]),
        ReadCase("agents", .agents(includeStale: true), query: [("includeStale", "true")]),
        ReadCase("leases", .leases),
    ]

    @Test(arguments: Self.reads)
    func `read operations return the same redacted bytes and status as HTTP`(_ test: ReadCase) async throws {
        let fixture = APILeakFixture()
        try await fixture.seed()
        let response = await fixture.handler().handle(APIFixtures.request("/api/v1/" + test.path, query: test.query))
        let result = await test.operation.execute(
            backend: APIFixtureBackend(value: fixture.service, appVersion: APILeakMarkers.detail),
            grants: Self.grants,
            surface: .mcp)
        #expect(result.status == 200)
        #expect(result.status == response.status)
        #expect(result.body == response.body)
        #expect(!result.retryable)
        #expect(!result.isSwitchRefusal)
        #expect(try APILeakMarkers.leaks(in: APIResponse(status: result.status, body: result.body)).isEmpty)
    }

    @Test(arguments: ["agents/register", "agents/heartbeat", "agents/unregister", "accounts/switch"])
    func `write operations return the same redacted bytes and status as HTTP`(path: String) async throws {
        let direct = APILeakFixture()
        let http = APILeakFixture()
        if path != "agents/register" {
            try await direct.seed()
            try await http.seed()
        }
        let body: Data
        let kind: AgentBarOperation.WriteKind
        switch path {
        case "agents/register":
            kind = .register
            body = try AgentBarJSON.encoder().encode(APILeakFixture.registration())
        case "agents/heartbeat":
            kind = .heartbeat
            body = try AgentBarJSON.encoder().encode(HeartbeatRequest(
                agentId: ServiceFixture.id.rawValue, currentTask: .some(APILeakMarkers.detail)))
        case "agents/unregister":
            kind = .unregister
            body = try AgentBarJSON.encoder().encode(UnregisterAgentRequest(agentId: ServiceFixture.id.rawValue))
        default:
            kind = .switchAccount
            body = try AgentBarJSON.encoder().encode(SwitchRequest(
                agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent))
        }
        let response = await http.handler().handle(AgentBarAPIWriteRouteTests.post(path, body: body))
        let result = try await AgentBarOperation.decodeWrite(kind, from: body).execute(
            backend: APIFixtureBackend(value: direct.service), grants: Self.grants, surface: .mcp)
        #expect(result.status == 200)
        #expect(result.status == response.status)
        #expect(result.body == response.body)
        #expect(!result.retryable)
        #expect(!result.isSwitchRefusal)
        #expect(try APILeakMarkers.leaks(in: APIResponse(status: result.status, body: result.body)).isEmpty)
    }

    @Test(arguments: [SwitchRefusalCode.lockBusy, .adapterFailed, .atFloor])
    func `switch refusals preserve the HTTP result body status and retry advice`(
        refusal: SwitchRefusalCode) async throws
    {
        let fixture = APILeakFixture(refusal: refusal)
        try await fixture.seed()
        let request = SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent, apply: true)
        let response = try await fixture.handler().handle(AgentBarAPIWriteRouteTests.post(
            "accounts/switch",
            value: request))
        let result = await AgentBarOperation.switchAccount(request).execute(
            backend: APIFixtureBackend(value: fixture.service), grants: Self.grants, surface: .mcp)
        #expect(result.status == refusal.httpStatus)
        #expect(result.body == response.body)
        #expect(result.isSwitchRefusal)
        #expect(result.retryable == (response.headers.first { $0.0 == "Retry-After" }?.1 == "1"))
        #expect(try AgentBarJSON.decoder().decode(SwitchResult.self, from: result.body).refusal?.code == refusal)
        #expect(try APILeakMarkers.leaks(in: APIResponse(status: result.status, body: result.body)).isEmpty)
    }

    @Test(arguments: [false, true])
    func `omitted apply stays a dry run even when configuration defaults to applying`(_ decoded: Bool) async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy.switching.dryRunByDefault = false
        let fixture = ServiceFixture(config: config, switcher: RecordingSwitcher())
        let registered = try await fixture.register()
        let body = Data(#"{"agentId":"exec-auth-refactor","target":"codex-2","scope":"agent"}"#.utf8)
        let operation = try decoded ? AgentBarOperation.decodeWrite(.switchAccount, from: body) :
            .switchAccount(SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent))
        let result = await operation.execute(
            backend: APIFixtureBackend(value: fixture.service), grants: [.read], surface: .mcp)
        try #require(result.status == 200)
        let switched = try AgentBarJSON.decoder().decode(SwitchResult.self, from: result.body)
        #expect(!switched.applied)
        #expect(switched.env == nil)
        #expect(switched.lease == nil)
        #expect(await fixture.registry.agent(ServiceFixture.id) == registered)
        #expect(try await fixture.service.leases().leases.isEmpty)
    }

    @Test(arguments: [AgentBarOperation.WriteKind.register, .heartbeat, .unregister, .switchAccount])
    func `write decoding enforces the HTTP body cap and strict keys`(kind: AgentBarOperation.WriteKind) throws {
        let cap = kind == .register || kind == .heartbeat ? 65536 : 16384
        #expect(throws: AgentBarServiceError.payloadTooLarge) {
            try AgentBarOperation.decodeWrite(kind, from: Data(repeating: 32, count: cap + 1))
        }
        #expect(throws: AgentBarServiceError.invalidRequest(field: "bogus", code: "unknown-key")) {
            try AgentBarOperation.decodeWrite(kind, from: Data(#"{"bogus":true}"#.utf8))
        }
    }

    @Test
    func `register accepts sixty KiB and returns the validated inline avatar`() async throws {
        let fixture = ServiceFixture()
        var request = ServiceFixture.request()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0, count: 32000)
        request.avatar = "data:image/png;base64," + png.base64EncodedString()
        var body = try AgentBarJSON.encoder().encode(request)
        body.append(Data(repeating: 32, count: 60 * 1024 - body.count))
        let result = try await AgentBarOperation.decodeWrite(.register, from: body).execute(
            backend: APIFixtureBackend(value: fixture.service), grants: Self.grants, surface: .mcp)
        try #require(result.status == 200)
        #expect(try AgentBarJSON.decoder().decode(AgentDTO.self, from: result.body).avatar == request.avatar)
    }

    @Test
    func `backend failures return only the generic configuration error for reads and writes`() async {
        let operations = Self.reads.map(\.operation) + [
            .guardCheck(agentID: ServiceFixture.id, role: nil, current: nil),
            .register(ServiceFixture.request()),
            .heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue)),
            .unregister(UnregisterAgentRequest(agentId: ServiceFixture.id.rawValue)),
            .switchAccount(SwitchRequest(agentId: ServiceFixture.id.rawValue, apply: false)),
            .switchAccount(SwitchRequest(agentId: ServiceFixture.id.rawValue, apply: true)),
        ]
        for operation in operations {
            let result = await operation.execute(
                backend: OperationUnavailableBackend(),
                grants: Self.grants,
                surface: .mcp)
            #expect(result.status == 503)
            #expect(result.body == APIResponse.error(status: 503, code: "config-unavailable").body)
            #expect(!result.retryable)
            #expect(!result.isSwitchRefusal)
        }
    }

    @Test
    func `guard returns the shared DTO and unknown agent error without an HTTP route`() async throws {
        let fixture = ServiceFixture()
        let operation = AgentBarOperation.guardCheck(agentID: ServiceFixture.id, role: nil, current: nil)
        let backend = APIFixtureBackend(value: fixture.service)
        let missing = await operation.execute(backend: backend, grants: [.read], surface: .mcp)
        #expect(missing.status == 404)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: missing.body).error == "unknown-agent")
        try await fixture.register()
        let result = await operation.execute(backend: backend, grants: [.read], surface: .mcp)
        let expected = try await fixture.service.guardCheck(agentID: ServiceFixture.id)
        #expect(result.status == 200)
        #expect(result.body == APIResponse.json(expected).body)
        let object = try #require(JSONSerialization.jsonObject(with: result.body) as? [String: Any])
        let validator = try OpenAPIValidator(index: OpenAPISchemaIndex.load())
        #expect(try validator.validate(json: object, schema: "GuardResult").isEmpty)
        let http = await APIFixtures.handler(service: fixture.service).handle(APIFixtures.request("/api/v1/guard"))
        #expect(http.status == 404)
    }

    @Test
    func `a shared read deadline returns timeout while HTTP writes finish`() async throws {
        let fixture = ServiceFixture()
        let backend = OperationSlowBackend(value: fixture.service)
        let operation = AgentBarOperation.accounts(provider: nil)
        let result = await OperationDeadline<AgentBarOperationResult>().run(
            timeout: 0.1,
            sleep: { try await Task.sleep(for: .seconds($0)) },
            timeoutValue: { AgentBarOperationResult(APIResponse.error(status: 504, code: "timeout")) },
            operation: { await operation.execute(backend: backend, grants: [.read], surface: .mcp) })
        #expect(result.status == 504)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: result.body).error == "timeout")
        let handler = APIContractFixtures.makeHandler(backend: backend, clock: fixture.clock, timeout: 0.1)
        let read = await handler.handle(APIFixtures.request("/api/v1/accounts"))
        #expect(read.status == 504)
        let write = try await handler.handle(AgentBarAPIWriteRouteTests.post(
            "agents/register",
            value: ServiceFixture.request()))
        #expect(write.status == 200)
        #expect(await fixture.registry.agent(ServiceFixture.id) != nil)
    }

    struct ReadCase: Sendable {
        let path: String
        let operation: AgentBarOperation
        let query: [(String, String?)]

        init(_ path: String, _ operation: AgentBarOperation, query: [(String, String?)] = []) {
            self.path = path
            self.operation = operation
            self.query = query
        }
    }
}

private struct OperationUnavailableBackend: AgentBarAPIBackend {
    struct Failure: Error, CustomStringConvertible {
        var description: String {
            APILeakMarkers.detail
        }
    }

    var appVersion: String? {
        "fixture"
    }

    func service(for _: APIServicePurpose) async throws -> AgentBarService { throw Failure() }
}

private struct OperationSlowBackend: AgentBarAPIBackend {
    let value: AgentBarService
    var appVersion: String? {
        "fixture"
    }

    func service(for _: APIServicePurpose) async throws -> AgentBarService {
        try await Task.sleep(for: .milliseconds(200))
        return self.value
    }
}
