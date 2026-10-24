import AgentBarKit
import Foundation
import Testing

struct AgentBarAPIReadRouteTests {
    @Test
    func `read routes return the same redacted documents as the core service`() async throws {
        let fixture = ServiceFixture()
        try await fixture.register()
        let handler = APIFixtures.handler(service: fixture.service, clock: fixture.clock)
        let rows: [(String, Data)] = try await [
            ("accounts", AgentBarJSON.encodeRedacted(fixture.service.accounts())),
            ("usage", AgentBarJSON.encodeRedacted(fixture.service.usage())),
            ("chain", AgentBarJSON.encodeRedacted(fixture.service.chain(role: nil))),
            ("recommend", AgentBarJSON.encodeRedacted(fixture.service.recommend())),
            ("agents", AgentBarJSON.encodeRedacted(fixture.service.agents())),
            ("leases", AgentBarJSON.encodeRedacted(fixture.service.leases())),
        ]
        for (path, expected) in rows {
            let response = await handler.handle(APIFixtures.request("/api/v1/\(path)"))
            #expect(response.status == 200)
            #expect(response.body == expected)
            #expect(response.contentType == "application/json; charset=utf-8")
        }
    }

    @Test
    func `usage includes agent tiers and requested chains`() async throws {
        let fixture = ServiceFixture()
        try await fixture.register()
        let handler = APIFixtures.handler(service: fixture.service)
        let response = await handler.handle(APIFixtures.request(
            "/api/v1/usage", query: [("include", "agents,chains,peers,leases")]))
        try #require(response.status == 200)
        let document = try AgentBarJSON.decoder().decode(UsageDocument.self, from: response.body)
        #expect(document.agents?.first?.id == ServiceFixture.id)
        #expect(document.fallbackChains != nil)
        let json = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        let agents = try #require(json["agents"] as? [[String: Any]])
        #expect(agents.first?["tier"] != nil)
    }

    @Test
    func `recommend only heartbeats for an agents write principal`() async throws {
        let fixture = ServiceFixture()
        let registered = try await fixture.register()
        fixture.clock.advance(by: 10)
        let query: [(String, String?)] = [("agent", ServiceFixture.id.rawValue)]
        let read = APIFixtures.handler(service: fixture.service, clock: fixture.clock)
        #expect(await read.handle(APIFixtures.request("/api/v1/recommend", query: query)).status == 200)
        #expect(try await fixture.registry.agent(ServiceFixture.id)?.lastHeartbeat == registered.lastHeartbeat)
        let write = APIFixtures.handler(service: fixture.service, clock: fixture.clock, scopes: [.read, .agentsWrite])
        #expect(await write.handle(APIFixtures.request("/api/v1/recommend", query: query)).status == 200)
        #expect(try await fixture.registry.agent(ServiceFixture.id)?.lastHeartbeat == fixture.clock.now())
    }

    @Test
    func `leases returns the fixture claim without optional cursor fields`() async throws {
        let fixture = ServiceFixture()
        let lease = try Lease(
            leaseId: #require(LeaseID(rawValue: "lse_000001")),
            accountKey: key("codex-1"),
            machine: Fixtures.mini,
            agentId: ServiceFixture.id,
            scope: .agent,
            claimedAt: Fixtures.now,
            expiresAt: Fixtures.now.addingTimeInterval(60))
        let service = AgentBarService(config: Fixtures.standardConfig, dependencies: AgentBarServiceDependencies(
            usage: fixture.usage,
            registry: fixture.registry,
            clock: fixture.clock,
            leases: InMemoryLeaseStore(leases: [lease])))
        let response = await APIFixtures.handler(service: service).handle(APIFixtures.request("/api/v1/leases"))
        try #require(response.status == 200)
        #expect(try AgentBarJSON.decoder().decode(LeasesDocument.self, from: response.body).leases == [lease])
        let json = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        #expect(json["cursor"] == nil)
        #expect(json["revision"] == nil)
    }

    @Test
    func `health preserves status and version with the versioned liveness fields`() async {
        let handler = APIFixtures.handler(service: ServiceFixture().service)
        let response = await handler.handle(APIFixtures.request("/health"))
        #expect(response.status == 200)
        #expect(response.body == Data(
            #"{"ok":true,"schemaVersion":1,"status":"ok","version":"1.2.3-fixture"}"#.utf8))
    }

    @Test
    func `version reports the configured machine and OpenAPI version`() async throws {
        let handler = APIFixtures.handler(service: ServiceFixture().service)
        let response = await handler.handle(APIFixtures.request("/api/v1/version"))
        try #require(response.status == 200)
        let json = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("docs/openapi/agentbar-v1.yaml")
        let yaml = try String(contentsOf: url, encoding: .utf8)
        let versionLine = try #require(yaml.split(separator: "\n").first { $0.hasPrefix("  version:") })
        let version = versionLine.dropFirst("  version:".count).trimmingCharacters(in: .whitespaces)
        #expect(json["apiVersion"] as? String == version)
        #expect(json["machine"] as? String == "mini")
        #expect(json["version"] as? String == "1.2.3-fixture")
        #expect(json["schemaVersion"] as? Int == 1)
    }

    @Test
    func `matching etags return an empty 304 and registry edits change the tag`() async throws {
        let fixture = ServiceFixture()
        let handler = APIFixtures.handler(service: fixture.service)
        let first = await handler.handle(APIFixtures.request("/api/v1/agents"))
        try #require(first.status == 200)
        let tag = try #require(first.headers.first { $0.0 == "ETag" }?.1)
        #expect(tag.count == 34)
        let repeated = await handler.handle(APIFixtures.request("/api/v1/agents", etag: tag))
        #expect(repeated.status == 304)
        #expect(repeated.body.isEmpty)
        #expect(repeated.headers.first { $0.0 == "ETag" }?.1 == tag)
        try await fixture.register()
        let changed = await handler.handle(APIFixtures.request("/api/v1/agents", etag: tag))
        #expect(changed.status == 200)
        #expect(changed.headers.first { $0.0 == "ETag" }?.1 != tag)
    }

    @Test
    func `deferred routes authenticate and authorize before returning not implemented`() async throws {
        let fixture = ServiceFixture()
        let handler = APIFixtures.handler(service: fixture.service)
        for path in ["/api/v1/peers", "/api/v1/events"] {
            let response = await handler.handle(APIFixtures.request(path))
            #expect(response.status == 501)
            #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "not-implemented")
            #expect(await handler.handle(APIRequest(path: path)).status == 401)
        }
        let peer = await handler.handle(APIFixtures.request("/api/v1/peer/state"))
        #expect(peer.status == 403)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: peer.body).requiredScope == "peer")
        let peerHandler = APIFixtures.handler(service: fixture.service, scopes: [.peer])
        #expect(await peerHandler.handle(APIFixtures.request("/api/v1/peer/state")).status == 501)
        let claim = APIFixtures.handler(service: fixture.service, scopes: [.accountsSwitch])
        #expect(await claim.handle(APIFixtures.request("/api/v1/leases", method: "POST")).status == 501)
    }

    @Test
    func `unknown paths and wrong methods return versioned errors before authentication`() async throws {
        let handler = APIFixtures.handler(service: ServiceFixture().service)
        let missing = await handler.handle(APIRequest(path: "/api/v1/nope"))
        #expect(missing.status == 404)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: missing.body).error == "not-found")
        for method in ["DELETE", "HEAD", "OPTIONS", "POST"] {
            let response = await handler.handle(APIRequest(method: method, path: "/api/v1/usage"))
            #expect(response.status == 405)
            #expect(response.headers.first { $0.0 == "Allow" }?.1 == "GET")
            #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "method-not-allowed")
        }
    }

    @Test
    func `usage failures have a generic service unavailable envelope`() async throws {
        let fixture = ServiceFixture()
        await fixture.usage.setFailing(true)
        let response = await APIFixtures.handler(service: fixture.service).handle(APIFixtures.request("/api/v1/usage"))
        #expect(response.status == 503)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "usage-unavailable")
    }

    @Test(arguments: [0.0, Double.greatestFiniteMagnitude])
    func `read deadlines preserve disabled timeouts and bound excessive timeouts`(timeout: Double) async {
        let fixture = ServiceFixture()
        let service = AgentBarService(config: Fixtures.standardConfig, dependencies: AgentBarServiceDependencies(
            usage: APISlowUsageSource(), registry: fixture.registry, clock: fixture.clock))
        let handler = APIFixtures.handler(service: service, timeout: timeout, sleep: { duration in
            // This fixture scheduler only supports the same bounded horizon as serve.
            guard duration <= 86400 else { throw CancellationError() }
        })
        let response = await handler.handle(APIFixtures.request("/api/v1/usage"))
        #expect(response.status == (timeout == 0 ? 200 : 504))
    }

    @Test
    func `a timed out read leaves its usage fetch available for the next request`() async throws {
        let fixture = ServiceFixture()
        let source = APIHeldUsageSource()
        let cache = UsageObservationCache(ttl: 60, clock: fixture.clock)
        let service = AgentBarService(config: Fixtures.standardConfig, dependencies: AgentBarServiceDependencies(
            usage: CachedUsageSource(
                cache: cache,
                key: Data("fixture".utf8),
                base: source),
            registry: fixture.registry,
            clock: fixture.clock))
        let handler = APIFixtures.handler(service: service, clock: fixture.clock, timeout: 0.1)
        let pending = Task { await handler.handle(APIFixtures.request("/api/v1/usage")) }
        await source.waitUntilSuspended()
        let first = await pending.value
        #expect(first.status == 504)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: first.body).error == "timeout")
        await source.release()
        let second = await handler.handle(APIFixtures.request("/api/v1/usage"))
        #expect(second.status == 200)
    }
}

private actor APIHeldUsageSource: UsageSource {
    enum Failure: Error { case fetchedAgain }

    var continuation: CheckedContinuation<[AccountUsageObservation], Never>?
    var started: CheckedContinuation<Void, Never>?
    var released = false

    func observations() async throws -> [AccountUsageObservation] {
        // A fresh fetch would fail: only the completed cached observation can produce the second 200.
        if self.released { throw Failure.fetchedAgain }
        return await withCheckedContinuation {
            self.continuation = $0
            self.started?.resume()
            self.started = nil
        }
    }

    func waitUntilSuspended() async {
        if self.continuation != nil { return }
        await withCheckedContinuation { self.started = $0 }
    }

    func release() {
        self.released = true
        self.continuation?.resume(returning: Fixtures.observations)
        self.continuation = nil
    }
}

private struct APISlowUsageSource: UsageSource {
    func observations() async throws -> [AccountUsageObservation] {
        try await Task.sleep(for: .milliseconds(50))
        return Fixtures.observations
    }
}
