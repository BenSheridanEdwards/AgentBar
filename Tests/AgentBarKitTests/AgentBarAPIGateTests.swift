import Foundation
import Testing
@testable import AgentBarKit

struct AgentBarAPIGateTests {
    static let readPaths = [
        "/health", "/api/v1/version", "/api/v1/accounts", "/api/v1/usage",
        "/api/v1/chain", "/api/v1/recommend", "/api/v1/agents", "/api/v1/leases",
    ]

    struct Credential: Sendable {
        let header: String?
        let status: Int
        let challenge: String?
        let scope: String?

        init(_ header: String?, _ status: Int, challenge: String? = nil, scope: String? = nil) {
            self.header = header
            self.status = status
            self.challenge = challenge
            self.scope = scope
        }
    }

    static let credentials = [
        Credential(nil, 401, challenge: "Bearer"),
        Credential("Basic fixture", 401, challenge: "Bearer"),
        Credential("Bearer " + String(repeating: "s", count: 31), 401, challenge: "Bearer"),
        Credential("Bearer " + Self.token("invalid"), 401, challenge: "Bearer error=\"invalid_token\""),
        Credential("Bearer " + Self.token("expired"), 401, challenge: "Bearer error=\"invalid_token\""),
        Credential("Bearer " + Self.token("write-only"), 403, scope: "read"),
        Credential("Bearer " + Self.token("read"), 200),
        Credential("Bearer " + Self.token("register"), 200),
        Credential("Bearer " + Self.token("switch"), 200),
    ]

    @Test(arguments: Self.readPaths, Self.credentials)
    func `every read route authenticates and requires explicit read scope`(
        path: String,
        credential: Credential) async throws
    {
        let response = await Self.handler().handle(APIRequest(
            method: "GET", path: path, authorization: credential.header, remoteKey: "127.0.0.1"))
        #expect(response.status == credential.status)
        #expect(response.headers.first { $0.0 == "WWW-Authenticate" }?.1 == credential.challenge)
        if response.status != 200 {
            let error = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body)
            #expect(error.schemaVersion == 1)
            #expect(error.error == (credential.status == 403 ? "insufficient-scope" : "unauthorized"))
            #expect(error.requiredScope == credential.scope)
        }
    }

    @Test
    func `the twenty first read in a burst is throttled and the budget refills`() async throws {
        let clock = ManualClock()
        let handler = Self.handler(clock: clock)
        let request = APIRequest(
            method: "GET", path: "/health", authorization: "Bearer " + Self.token("read"), remoteKey: "127.0.0.1")
        for _ in 0..<20 {
            #expect(await handler.handle(request).status == 200)
        }
        let limited = await handler.handle(request)
        #expect(limited.status == 429)
        #expect(limited.headers.first { $0.0 == "Retry-After" }?.1 == "1")
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: limited.body).error == "rate-limited")
        clock.advance(by: 0.1)
        #expect(await handler.handle(request).status == 200)
    }

    @Test
    func `failed authentication throttles the address before a later valid token`() async {
        let clock = ManualClock()
        let handler = Self.handler(clock: clock)
        let invalid = APIRequest(
            method: "GET", path: "/health", authorization: "Bearer " + Self.token("invalid"), remoteKey: "127.0.0.1")
        for _ in 0..<10 {
            #expect(await handler.handle(invalid).status == 401)
        }
        #expect(await handler.handle(invalid).status == 429)
        let valid = APIRequest(
            method: "GET", path: "/health", authorization: "Bearer " + Self.token("read"), remoteKey: "127.0.0.1")
        let limited = await handler.handle(valid)
        #expect(limited.status == 429)
        #expect(limited.headers.first { $0.0 == "Retry-After" }?.1 == "6")
        let otherAddress = APIRequest(
            method: "GET", path: "/health", authorization: "Bearer " + Self.token("read"), remoteKey: "127.0.0.2")
        #expect(await handler.handle(otherAddress).status == 200)
        clock.advance(by: 6)
        #expect(await handler.handle(valid).status == 200)
    }

    @Test
    func `scope refusals exhaust the required scope budget without spending the read budget`() async throws {
        let handler = Self.handler()
        let request = APIRequest(
            method: "GET", path: "/api/v1/peer/state", authorization: "Bearer " + Self.token("read"))
        for _ in 0..<20 {
            let refused = await handler.handle(request)
            #expect(refused.status == 403)
            #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: refused.body).requiredScope == "peer")
        }
        let limited = await handler.handle(request)
        #expect(limited.status == 429)
        #expect(limited.headers.first { $0.0 == "Retry-After" }?.1 == "1")
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: limited.body).error == "rate-limited")
        #expect(await handler.handle(APIRequest(
            method: "GET", path: "/health", authorization: "Bearer " + Self.token("read"))).status == 200)
    }

    @Test(arguments: [APIScope.agentsWrite, .accountsSwitch])
    func `read tokens exhaust write route budgets on scope refusals and refill`(scope: APIScope) async throws {
        let clock = ManualClock()
        let handler = Self.handler(clock: clock)
        let switches = scope == .accountsSwitch
        let path = switches ? "/api/v1/accounts/switch" : "/api/v1/agents/register"
        let body = switches
            ? Data(#"{"agentId":"fixture-agent","target":"recommended","apply":true}"#.utf8)
            : try AgentBarJSON.encoder().encode(ServiceFixture.request())
        let request = APIRequest(
            method: "POST",
            path: path,
            authorization: "Bearer " + Self.token("read"),
            contentType: "application/json",
            body: body)
        for _ in 0..<(switches ? 1 : 20) {
            let refused = await handler.handle(request)
            #expect(refused.status == 403)
            #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: refused.body) == ErrorDTO(
                error: "insufficient-scope", requiredScope: scope.rawValue))
        }
        let limited = await handler.handle(request)
        #expect(limited.status == 429)
        #expect(limited.headers.first { $0.0 == "Retry-After" }?.1 == "1")
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: limited.body) == ErrorDTO(error: "rate-limited"))
        let siblingPath = switches ? "/api/v1/leases" : "/api/v1/agents/heartbeat"
        #expect(await handler.handle(APIRequest(
            method: "POST", path: siblingPath, authorization: "Bearer " + Self.token("read"))).status == 429)
        let agents = await handler.handle(APIRequest(
            path: "/api/v1/agents", authorization: "Bearer " + Self.token("read")))
        #expect(agents.status == 200)
        #expect(try AgentBarJSON.decoder().decode(AgentsDocument.self, from: agents.body).agents.isEmpty)
        let otherPrincipal = await handler.handle(APIRequest(
            method: "POST", path: path, authorization: "Bearer " + Self.token("register")))
        #expect(otherPrincipal.status == (switches ? 403 : 415))
        clock.advance(by: switches ? 1 : 0.1)
        #expect(await handler.handle(request).status == 403)
        #expect(await handler.handle(request).status == 429)
    }

    @Test
    func `principals have independent read budgets shared across routes`() async {
        let handler = Self.handler()
        for index in 0..<20 {
            #expect(await handler.handle(APIRequest(
                method: "GET",
                path: Self.readPaths[index % Self.readPaths.count],
                authorization: "Bearer " + Self.token("read"))).status == 200)
        }
        #expect(await handler.handle(APIRequest(
            method: "GET", path: "/api/v1/accounts", authorization: "Bearer " + Self.token("read"))).status == 429)
        #expect(await handler.handle(APIRequest(
            method: "GET", path: "/api/v1/accounts", authorization: "Bearer " + Self.token("register"))).status == 200)
    }

    enum CredentialBoundary: String, CaseIterable, Sendable {
        case maximum, oversized, whitespace, nonASCII, oversizedHeader

        var token: String {
            switch self {
            case .maximum: String(repeating: "a", count: 4096)
            case .oversized: String(repeating: "a", count: 4097)
            case .whitespace: String(repeating: "a", count: 32) + " fixture"
            case .nonASCII: String(repeating: "é", count: 32)
            case .oversizedHeader: String(repeating: "a", count: 32)
            }
        }

        var header: String {
            (self == .oversizedHeader ? String(repeating: " ", count: 16384) : "") + "Bearer " + self.token
        }
    }

    @Test(arguments: CredentialBoundary.allCases)
    func `HTTP bearer credentials enforce length and printable ASCII bounds`(
        boundary: CredentialBoundary) async throws
    {
        let fixture = ServiceFixture()
        let record = APITokenRecord(
            name: "bounded", digest: GateHasher().digest(of: boundary.token), scopes: [.read], createdAt: Fixtures.now)
        let handler = AgentBarAPIHandler(
            tokens: { [record] },
            hasher: GateHasher(),
            limiters: APILimiters(clock: fixture.clock),
            backend: Backend(value: fixture.service),
            clock: fixture.clock)
        let response = await handler.handle(APIRequest(path: "/health", authorization: boundary.header))
        #expect(response.status == (boundary == .maximum ? 200 : 401))
        if boundary != .maximum {
            #expect(response.headers.first { $0.0 == "WWW-Authenticate" }?.1 == "Bearer")
            #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "unauthorized")
        }
    }

    private static func token(_ name: String) -> String {
        name + String(repeating: "-fixture", count: 5)
    }

    private static func handler(clock: ManualClock = ManualClock()) -> AgentBarAPIHandler {
        let fixture = ServiceFixture(clock: clock)
        let records = [
            Self.record("read", scopes: [.read]),
            Self.record("register", scopes: [.read, .agentsWrite]),
            Self.record("switch", scopes: [.read, .accountsSwitch]),
            Self.record("write-only", scopes: [.agentsWrite]),
            Self.record("expired", scopes: [.read], expiresAt: Fixtures.now),
        ]
        return AgentBarAPIHandler(
            tokens: { records },
            hasher: GateHasher(),
            limiters: APILimiters(clock: clock),
            backend: Backend(value: fixture.service),
            clock: clock)
    }

    private static func record(_ name: String, scopes: Set<APIScope>, expiresAt: Date? = nil) -> APITokenRecord {
        APITokenRecord(
            name: name,
            digest: GateHasher().digest(of: self.token(name)),
            scopes: scopes,
            createdAt: Fixtures.now.addingTimeInterval(-60),
            expiresAt: expiresAt)
    }

    private struct Backend: AgentBarAPIBackend {
        let value: AgentBarService
        let appVersion: String? = "0.1.0"

        func service(for _: APIServicePurpose) async throws -> AgentBarService { self.value }
    }

    private struct GateHasher: APITokenHashing {
        func digest(of token: String) -> APITokenDigest {
            var bytes = [UInt8](repeating: 0, count: 32)
            for (index, byte) in token.utf8.enumerated() {
                bytes[index % bytes.count] &+= byte
            }
            return APITokenDigest(bytes: bytes)!
        }
    }
}
