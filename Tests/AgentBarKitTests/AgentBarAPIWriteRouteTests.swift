import AgentBarKit
import Foundation
import Testing

struct AgentBarAPIWriteRouteTests {
    static let agentPaths = ["agents/register", "agents/heartbeat", "agents/unregister"]
    static let writePaths = Self.agentPaths + ["accounts/switch"]

    @Test(arguments: Self.agentPaths, [false, true])
    func `agent writes require authentication and agents write scope before decoding`(
        path: String, authenticated: Bool) async throws
    {
        let fixture = ServiceFixture()
        let registered = try await fixture.register()
        fixture.clock.advance(by: 10)
        let handler = APIFixtures.handler(service: fixture.service, clock: fixture.clock)
        var request = Self.post(path, body: Data("not json".utf8))
        request.authorization = authenticated ? request.authorization : nil
        let response = await handler.handle(request)
        #expect(response.status == (authenticated ? 403 : 401))
        let error = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body)
        #expect(error.schemaVersion == 1)
        #expect(error.error == (authenticated ? "insufficient-scope" : "unauthorized"))
        #expect(error.requiredScope == (authenticated ? "agents:write" : nil))
        #expect(response.headers.first { $0.0 == "WWW-Authenticate" }?.1 == (authenticated ? nil : "Bearer"))
        #expect(await fixture.registry.list(includeStale: true) == [registered])
    }

    @Test
    func `agent lifecycle returns redacted schema shaped documents and persists updates`() async throws {
        let fixture = ServiceFixture()
        let handler = APIFixtures.handler(service: fixture.service, clock: fixture.clock, scopes: [.read, .agentsWrite])
        var registration = ServiceFixture.request()
        registration.name = "fixture.person@example.test"
        registration.current = CurrentAccountRequest(
            provider: .codex,
            accountKey: "codex-1",
            accountId: "raw-provider-id")
        let registered = try await handler.handle(Self.post("agents/register", value: registration))
        try #require(registered.status == 200)
        try Self.checkShape(registered, schema: "Agent")
        let agent = try AgentBarJSON.decoder().decode(AgentDTO.self, from: registered.body)
        #expect(agent.id == ServiceFixture.id)
        #expect(agent.name == "[redacted-email]")
        let registeredJSON = try #require(String(bytes: registered.body, encoding: .utf8))
        #expect(!registeredJSON.contains("raw-provider-id"))
        #expect(registered.headers.allSatisfy { $0.0 != "ETag" })
        fixture.clock.advance(by: 10)
        let heartbeat = try await handler.handle(Self.post("agents/heartbeat", value: HeartbeatRequest(
            agentId: ServiceFixture.id.rawValue, currentTask: .some("Contact fixture.person@example.test"))))
        try #require(heartbeat.status == 200)
        try Self.checkShape(heartbeat, schema: "HeartbeatResult")
        let updated = try AgentBarJSON.decoder().decode(HeartbeatResult.self, from: heartbeat.body)
        #expect(updated.ok)
        let listed = await handler.handle(APIFixtures.request("/api/v1/agents"))
        let updatedAgent = try #require(AgentBarJSON.decoder().decode(AgentsDocument.self, from: listed.body).agents
            .first)
        #expect(updatedAgent.lastHeartbeat == fixture.clock.now())
        #expect(updatedAgent.currentTask == "Contact [redacted-email]")
        #expect(await fixture.registry.agent(ServiceFixture.id)?.lastHeartbeat == fixture.clock.now())
        let removed = try await handler.handle(Self.post(
            "agents/unregister", value: UnregisterAgentRequest(agentId: ServiceFixture.id.rawValue)))
        try #require(removed.status == 200)
        try Self.checkShape(removed, schema: "UnregisterAgentResult")
        #expect(try AgentBarJSON.decoder().decode(UnregisterAgentResult.self, from: removed.body).registered)
        #expect(await fixture.registry.list(includeStale: true).isEmpty)
    }

    @Test(arguments: Self.writePaths, [nil, "text/plain", "application/json; charset=latin1", "application/json; x=y"])
    func `writes reject unsupported media types before mutation`(path: String, contentType: String?) async throws {
        let fixture = ServiceFixture()
        let handler = APIFixtures.handler(service: fixture.service, scopes: [.agentsWrite, .accountsSwitch])
        var request = Self.post(path, body: Data("{}".utf8))
        request.contentType = contentType
        let response = await handler.handle(request)
        #expect(response.status == 415)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "unsupported-media-type")
        #expect(await fixture.registry.list(includeStale: true).isEmpty)
    }

    @Test(arguments: Self.writePaths, ["http://evil.test", "null", "https://127.0.0.1:8765"])
    func `writes forbid cross origin requests before decoding`(path: String, origin: String) async throws {
        let handler = APIFixtures.handler(service: ServiceFixture().service, scopes: [.agentsWrite, .accountsSwitch])
        var request = Self.post(path, body: Data("not json".utf8))
        request.origin = origin
        let response = await handler.handle(request)
        #expect(response.status == 403)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "origin-forbidden")
    }

    @Test(arguments: ["application/json", "Application/JSON; Charset=UTF-8"], [false, true])
    func `JSON writes accept absent or same origin`(contentType: String, hasOrigin: Bool) async throws {
        let handler = APIFixtures.handler(service: ServiceFixture().service, scopes: [.agentsWrite])
        var request = try Self.post("agents/register", value: ServiceFixture.request())
        request.contentType = contentType
        request.origin = hasOrigin ? "http://127.0.0.1:8765" : nil
        #expect(await handler.handle(request).status == 200)
    }

    @Test(arguments: Self.writePaths)
    func `per route body caps return payload too large`(path: String) async throws {
        let handler = APIFixtures.handler(service: ServiceFixture().service, scopes: [.agentsWrite, .accountsSwitch])
        let cap = path == "agents/register" || path == "agents/heartbeat" ? 65536 : 16384
        let response = await handler.handle(Self.post(path, body: Data(repeating: 32, count: cap + 1)))
        #expect(response.status == 413)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "payload-too-large")
    }

    @Test
    func `registration accepts sixty KiB bodies with a validated inline avatar`() async throws {
        let fixture = ServiceFixture()
        let handler = APIFixtures.handler(service: fixture.service, scopes: [.agentsWrite])
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0, count: 32000)
        var registration = ServiceFixture.request()
        registration.avatar = "data:image/png;base64," + png.base64EncodedString()
        var request = try Self.post("agents/register", value: registration)
        request.body.append(Data(repeating: 32, count: 60 * 1024 - request.body.count))
        let response = await handler.handle(request)
        try #require(response.status == 200)
        #expect(try AgentBarJSON.decoder().decode(AgentDTO.self, from: response.body).avatar == registration.avatar)
    }

    @Test(arguments: Self.writePaths)
    func `write bodies use the strict decoder and reject unknown query parameters`(path: String) async throws {
        let handler = APIFixtures.handler(service: ServiceFixture().service, scopes: [.agentsWrite, .accountsSwitch])
        let response = await handler.handle(Self.post(path, body: Data(#"{"bogus":true}"#.utf8)))
        #expect(response.status == 400)
        let error = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body)
        #expect(error.error == "invalid-request")
        #expect(error.detail == "bogus: unknown-key")
        let queryHandler = APIFixtures.handler(
            service: ServiceFixture().service,
            scopes: [.agentsWrite, .accountsSwitch])
        var request = Self.post(path, body: Data("{}".utf8))
        request.query = [("bogus", "1")]
        let queryResponse = await queryHandler.handle(request)
        #expect(queryResponse.status == 400)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: queryResponse.body).error == "invalid-request")
    }

    @Test(arguments: ["agents/heartbeat", "agents/unregister"])
    func `unknown agents return the shared not found error`(path: String) async throws {
        let handler = APIFixtures.handler(service: ServiceFixture().service, scopes: [.agentsWrite])
        let response = await handler.handle(Self.post(path, body: Data(#"{"agentId":"unknown-agent"}"#.utf8)))
        #expect(response.status == 404)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "unknown-agent")
    }

    @Test(arguments: Self.writePaths)
    func `write routes advertise POST for unsupported methods`(path: String) async throws {
        let handler = APIFixtures.handler(service: ServiceFixture().service)
        let response = await handler.handle(APIRequest(path: "/api/v1/" + path))
        #expect(response.status == 405)
        #expect(response.headers.first { $0.0 == "Allow" }?.1 == "POST")
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "method-not-allowed")
    }

    @Test
    func `writes complete even when the read deadline would expire`() async throws {
        let fixture = ServiceFixture()
        let service = AgentBarService(config: Fixtures.standardConfig, dependencies: AgentBarServiceDependencies(
            usage: APIWriteSlowUsage(), registry: fixture.registry, clock: fixture.clock))
        let handler = APIFixtures.handler(
            service: service, scopes: [.agentsWrite], timeout: 0.001, sleep: { _ in })
        let response = try await handler.handle(Self.post("agents/register", value: ServiceFixture.request()))
        #expect(response.status == 200)
        #expect(await fixture.registry.agent(ServiceFixture.id) != nil)
    }

    static func post(_ path: String, value: some Encodable) throws -> APIRequest {
        try self.post(path, body: AgentBarJSON.encoder().encode(value))
    }

    static func post(_ path: String, body: Data) -> APIRequest {
        APIRequest(
            method: "POST",
            path: "/api/v1/" + path,
            authorization: "Bearer " + APIFixtures.token,
            contentType: "application/json",
            host: "127.0.0.1:8765",
            body: body,
            remoteKey: "127.0.0.1")
    }

    static func checkShape(_ response: APIResponse, schema: String) throws {
        let object = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        let shape = try OpenAPISchemaIndex.load().objectShape(schema: schema)
        #expect(Set(object.keys).isSubset(of: shape.properties))
        #expect(shape.required.isSubset(of: Set(object.keys)))
        #expect(response.contentType == "application/json; charset=utf-8")
    }
}

private struct APIWriteSlowUsage: UsageSource {
    func observations() async throws -> [AccountUsageObservation] {
        try await Task.sleep(for: .milliseconds(20))
        return Fixtures.observations
    }
}
