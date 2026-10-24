import Foundation
import Testing
@testable import AgentBarKit

struct AgentBarAPIContractTests {
    private static let schemaIndex = Result { try OpenAPISchemaIndex.load() }

    @Test(arguments: APIContractFixtures.entries, APIContractCredential.allCases)
    func `every route and credential returns its declared response contract`(
        entry: APIRouteTable.Entry,
        credential: APIContractCredential) async throws
    {
        let fixture = ServiceFixture(switcher: RecordingSwitcher())
        try await fixture.register()
        let handler = APIContractFixtures.handler(
            service: fixture.service, clock: fixture.clock, credential: credential)
        let response = try await handler.handle(APIContractFixtures.request(entry: entry, credential: credential))
        #expect(try response.status == (APIContractFixtures.expectedStatus(entry, credential: credential)))
        try Self.validate(response, entry: entry)
        if response.status == 401 {
            #expect(response.headers.contains { $0.0 == "WWW-Authenticate" })
        } else if response.status == 403 {
            let error = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body)
            let required = try APIContractFixtures.requiredScopes(entry)
            let requiredScope = try #require(error.requiredScope)
            #expect(required == [requiredScope])
        }
    }

    @Test(arguments: APIContractFixtures.authorizedEntries)
    func `unknown queries and throttling use each authorized operation error contract`(
        item: APIContractFixtures.RouteCredential) async throws
    {
        let entry = item.entry
        let fixture = ServiceFixture()
        let handler = APIContractFixtures.handler(
            service: fixture.service, clock: fixture.clock, credential: item.credential)
        var request = try APIContractFixtures.request(entry: entry, credential: item.credential)
        request.query = [("unknown", "1")]
        let burst = entry.route.requiredScope == .accountsSwitch ? 1 : 20
        for _ in 0..<burst {
            let response = await handler.handle(request)
            #expect(response.status == 400)
            try Self.validate(response, entry: entry)
        }
        let limited = await handler.handle(request)
        #expect(limited.status == 429)
        #expect(limited.headers.contains { $0.0 == "Retry-After" })
        try Self.validate(limited, entry: entry)
    }

    @Test(arguments: APIContractFixtures.entries, APIContractCredential.allCases)
    func `unsupported methods use the operation contract before authentication`(
        entry: APIRouteTable.Entry,
        credential: APIContractCredential) async throws
    {
        let fixture = ServiceFixture()
        let handler = APIContractFixtures.handler(
            service: fixture.service, clock: fixture.clock, credential: credential)
        var request = try APIContractFixtures.request(entry: entry, credential: credential)
        request.method = "DELETE"
        let unsupported = await handler.handle(request)
        #expect(unsupported.status == 405)
        #expect(unsupported.headers.contains { $0.0 == "Allow" && $0.1.contains(entry.method) })
        try Self.validate(unsupported, entry: entry)
    }

    @Test(arguments: APIContractFixtures.authorizedReads)
    func `conditional reads declare a bodyless response and preserve their ETag`(
        item: APIContractFixtures.RouteCredential) async throws
    {
        let entry = item.entry
        let fixture = ServiceFixture()
        try await fixture.register()
        let handler = APIContractFixtures.handler(
            service: fixture.service, clock: fixture.clock, credential: item.credential)
        var request = try APIContractFixtures.request(entry: entry, credential: item.credential)
        let initial = await handler.handle(request)
        try #require(initial.status == 200)
        try Self.validate(initial, entry: entry)
        request.ifNoneMatch = try #require(initial.headers.first { $0.0 == "ETag" }?.1)
        let unchanged = await handler.handle(request)
        #expect(unchanged.status == 304)
        #expect(unchanged.body.isEmpty)
        #expect(unchanged.headers.first { $0.0 == "ETag" }?.1 == request.ifNoneMatch)
        try Self.validate(unchanged, entry: entry)
    }

    enum WriteRejection: CaseIterable, Sendable {
        case malformed, oversized, mediaType, origin

        var status: Int {
            switch self {
            case .malformed: 400
            case .oversized: 413
            case .mediaType: 415
            case .origin: 403
            }
        }

        func apply(to request: inout APIRequest) {
            switch self {
            case .malformed: request.body = Data(#"{"unknown":true}"#.utf8)
            case .oversized: request.body = Data(repeating: 32, count: 65537)
            case .mediaType: request.contentType = "text/plain"
            case .origin: request.origin = "http://evil.test"
            }
        }
    }

    @Test(arguments: APIContractFixtures.authorizedWrites, WriteRejection.allCases)
    func `write validation refusals satisfy the operation response schema`(
        item: APIContractFixtures.RouteCredential,
        rejection: WriteRejection) async throws
    {
        let entry = item.entry
        let fixture = ServiceFixture()
        let handler = APIContractFixtures.handler(
            service: fixture.service, clock: fixture.clock, credential: item.credential)
        var request = try APIContractFixtures.request(entry: entry, credential: item.credential)
        rejection.apply(to: &request)
        let response = await handler.handle(request)
        #expect(response.status == rejection.status)
        try Self.validate(response, entry: entry)
        #expect(try await fixture.service.agents().agents.isEmpty)
    }

    @Test(arguments: APIContractFixtures.authorizedServices)
    func `unavailable configuration satisfies every service operation error contract`(
        item: APIContractFixtures.RouteCredential) async throws
    {
        let entry = item.entry
        let handler = APIContractFixtures.makeHandler(
            backend: APIContractUnavailableBackend(), clock: ManualClock(), credential: item.credential)
        let response = try await handler.handle(APIContractFixtures.request(entry: entry, credential: item.credential))
        #expect(response.status == 503)
        try Self.validate(response, entry: entry)
    }

    @Test(arguments: APIContractFixtures.authorizedReads.filter { $0.entry.path != "/health" })
    func `read deadlines return the declared timeout envelope`(
        item: APIContractFixtures.RouteCredential) async throws
    {
        let entry = item.entry
        let gate = APIContractDeadlineGate()
        let handler = APIContractFixtures.makeHandler(
            backend: APIContractDelayedBackend(gate: gate),
            clock: ManualClock(),
            credential: item.credential,
            timeout: 0.01,
            sleep: { _ in await gate.waitUntilStarted() })
        let response = try await handler.handle(APIContractFixtures.request(entry: entry, credential: item.credential))
        await gate.release()
        #expect(response.status == 504)
        try Self.validate(response, entry: entry)
    }

    @Test(arguments: ["/api/v1/agents", "/api/v1/leases"], [
        APIContractCredential.read, .register, .switcher, .all,
    ])
    func `cursor expiry uses the declared gone response`(
        path: String, credential: APIContractCredential) async throws
    {
        let fixture = ServiceFixture()
        let entry = try Self.entry(path)
        var request = try APIContractFixtures.request(entry: entry, credential: credential)
        request.query = [("since", "fixture-cursor")]
        let response = await APIContractFixtures.handler(
            service: fixture.service, clock: fixture.clock, credential: credential).handle(request)
        #expect(response.status == 410)
        try Self.validate(response, entry: entry)
    }

    @Test(arguments: ["/api/v1/agents/heartbeat", "/api/v1/agents/unregister"], [
        APIContractCredential.register, .writeOnly, .all,
    ])
    func `unknown agents use the declared not found response`(
        path: String, credential: APIContractCredential) async throws
    {
        let fixture = ServiceFixture()
        let entry = try Self.entry(path)
        let response = try await APIContractFixtures.handler(
            service: fixture.service, clock: fixture.clock, credential: credential)
            .handle(APIContractFixtures.request(entry: entry, credential: credential))
        #expect(response.status == 404)
        try Self.validate(response, entry: entry)
    }

    @Test
    func `unknown paths use Error and cannot silently resolve to a schema`() async throws {
        let fixture = ServiceFixture()
        let response = await APIContractFixtures.handler(service: fixture.service, clock: fixture.clock)
            .handle(APIRequest(path: "/api/v1/no-such-route"))
        #expect(response.status == 404)
        let index = try Self.schemaIndex.get()
        let violations = try OpenAPIValidator(index: index).validate(
            json: JSONSerialization.jsonObject(with: response.body), schema: "Error")
        #expect(violations.isEmpty, "\(violations)")
        #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
            try index.responseSchema(method: "GET", path: "/api/v1/no-such-route", status: 404)
        }
        #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
            try index.responseSchema(method: "GET", path: "/api/v1/usage", status: 418)
        }
    }

    static func entry(_ path: String) throws -> APIRouteTable.Entry {
        try #require(APIContractFixtures.entries.first { $0.path == path })
    }

    static func validate(_ response: APIResponse, entry: APIRouteTable.Entry) throws {
        let index = try Self.schemaIndex.get()
        let schema = try index.responseSchema(method: entry.method, path: entry.path, status: response.status)
        let context = "\(entry.method) \(entry.path) \(response.status)"
        if let schema {
            #expect(response.contentType == "application/json; charset=utf-8", "\(context)")
            let violations = try OpenAPIValidator(index: index).validate(
                json: JSONSerialization.jsonObject(with: response.body), schema: schema)
            #expect(violations.isEmpty, "\(context): \(violations)")
        } else {
            #expect(response.body.isEmpty, "\(context) declares no response body")
        }
    }
}

private struct APIContractUnavailableBackend: AgentBarAPIBackend {
    let appVersion: String? = nil
    func service(for _: APIServicePurpose) async throws -> AgentBarService {
        throw StubUsageSource.Failure.unavailable
    }
}

private struct APIContractDelayedBackend: AgentBarAPIBackend {
    let appVersion: String? = nil
    let gate: APIContractDeadlineGate

    func service(for _: APIServicePurpose) async throws -> AgentBarService {
        await self.gate.suspend()
        throw StubUsageSource.Failure.unavailable
    }
}

private actor APIContractDeadlineGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func suspend() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.observer?.resume()
            self.observer = nil
        }
    }

    func waitUntilStarted() async {
        guard self.continuation == nil else { return }
        await withCheckedContinuation { self.observer = $0 }
    }

    func release() {
        self.continuation?.resume()
        self.continuation = nil
    }
}
