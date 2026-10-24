import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct CLIServeRateLimitTests {
    @Test
    func `the twenty first request is limited and refill admits another request`() async throws {
        try await ServeSecurityFixture.withRuntime { fixture in
            for _ in 0..<20 {
                #expect(await fixture.request().status == .ok)
            }
            let response = await fixture.request()
            #expect(response.status == .tooManyRequests)
            #expect(ServeSecurityFixture.header("Retry-After", in: response) == "1")
            let error = try JSONDecoder().decode(ErrorDTO.self, from: response.body)
            #expect(error == ErrorDTO(error: "rate-limited"))
            fixture.clock.advance(by: 0.1)
            #expect(await fixture.request().status == .ok)
            #expect(await fixture.request().status == .tooManyRequests)
        }
    }

    @Test
    func `failed authentication blocks an address before hashing and refills after six seconds`() async throws {
        try await ServeSecurityFixture.withRuntime { fixture in
            for _ in 0..<10 {
                #expect(await fixture.request(token: "wrong").status == .unauthorized)
            }
            #expect(fixture.hasher.calls == 10)
            let response = await fixture.request(token: "wrong")
            #expect(response.status == .tooManyRequests)
            #expect(ServeSecurityFixture.header("Retry-After", in: response) == "6")
            #expect(await fixture.request().status == .tooManyRequests)
            #expect(fixture.hasher.calls == 10)
            #expect(await fixture.request(address: "127.0.0.2").status == .ok)
            fixture.clock.advance(by: 5.5)
            let waiting = await fixture.request()
            #expect(waiting.status == .tooManyRequests)
            #expect(ServeSecurityFixture.header("Retry-After", in: waiting) == "1")
            fixture.clock.advance(by: 0.5)
            #expect(await fixture.request().status == .ok)
            #expect(await fixture.request(token: "wrong").status == .unauthorized)
            #expect(await fixture.request().status == .tooManyRequests)
        }
    }

    @Test
    func `tokens have independent budgets shared across addresses and routes`() async throws {
        try await ServeSecurityFixture.withRuntime { fixture in
            for _ in 0..<20 {
                #expect(await fixture.request().status == .ok)
            }
            #expect(await fixture.request(path: "/accounts", address: "127.0.0.2").status == .tooManyRequests)
            #expect(await fixture.request(token: "second").status == .ok)
        }
    }

    @Test
    func `successful and scope forbidden authentication never spends the failure budget`() async throws {
        try await ServeSecurityFixture.withRuntime { fixture in
            for _ in 0..<20 {
                #expect(await fixture.request().status == .ok)
                #expect(await fixture.request(token: "no-read").status == .forbidden)
            }
            let limited = await fixture.request(token: "no-read")
            #expect(limited.status == .tooManyRequests)
            #expect(ServeSecurityFixture.header("Retry-After", in: limited) == "1")
            let error = try JSONDecoder().decode(ErrorDTO.self, from: limited.body)
            #expect(error == ErrorDTO(error: "rate-limited"))
            #expect(await fixture.request(token: "second").status == .ok)
            #expect(await fixture.request(token: "wrong").status == .unauthorized)
        }
    }

    @Test(arguments: [nil, "Basic invalid", "Bearer "] as [String?])
    func `missing and malformed headers also exhaust the failure budget`(authorization: String?) async throws {
        try await ServeSecurityFixture.withRuntime { fixture in
            let request = CLILocalHTTPRequest(
                method: "GET",
                target: "/health",
                host: "localhost",
                path: "/health",
                queryItems: [:],
                authorization: authorization,
                remoteAddress: "127.0.0.1")
            for _ in 0..<10 {
                #expect(await CodexBarCLI.handleServeRequest(request, runtime: fixture.runtime).status == .unauthorized)
            }
            #expect(await fixture.request().status == .tooManyRequests)
            #expect(fixture.hasher.calls == 0)
        }
    }
}

struct ServeSecurityFixture {
    let runtime: ServeRuntime
    let clock: ServeSecurityClock
    let hasher: ServeSecurityHasher

    static func withRuntime(
        healthVersion: String? = "test", body: (Self) async throws -> Void) async throws
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"))
        try store.save(CodexBarConfig(providers: UsageProvider.allCases.map {
            ProviderConfig(id: $0.instanceID, enabled: false)
        }))
        let clock = ServeSecurityClock()
        let hasher = ServeSecurityHasher()
        let records = ["first", "second", "no-read"].enumerated().map { index, token in
            APITokenRecord(
                name: token,
                digest: ServeSecurityHasher.digest(byte: UInt8(index + 1)),
                scopes: token == "no-read" ? [.peer] : [.read],
                createdAt: clock.now())
        }
        let runtime = ServeRuntime(
            configStore: store,
            cache: CLIServeResponseCache(),
            providerOperations: CLIServeOperationCoordinator(),
            costOperations: CLIServeOperationCoordinator(),
            refreshInterval: 60,
            requestTimeout: 5,
            healthVersion: healthVersion,
            authorizer: APIAuthorizer(records: records, hasher: hasher, clock: clock),
            dashboardIdentityMode: .redacted,
            webUIEnabled: true,
            clock: clock)
        // Unexpected provider work must fail locally instead of probing real accounts.
        await runtime.providerOperations.shutdown()
        await runtime.costOperations.shutdown()
        try await body(Self(runtime: runtime, clock: clock, hasher: hasher))
    }

    func request(
        path: String = "/health",
        method: String = "GET",
        token: String? = "first",
        address: String = "127.0.0.1",
        query: [String: String] = [:]) async -> CLILocalHTTPResponse
    {
        await CodexBarCLI.handleServeRequest(CLILocalHTTPRequest(
            method: method,
            target: path,
            host: "localhost",
            path: path,
            queryItems: query,
            authorization: token.map { "Bearer \(Self.token($0))" },
            remoteAddress: address), runtime: self.runtime)
    }

    static func token(_ name: String) -> String {
        name + String(repeating: "-", count: 32)
    }

    static func header(_ name: String, in response: CLILocalHTTPResponse) -> String? {
        response.extraHeaders.first { $0.0.lowercased() == name.lowercased() }?.1
    }
}

final class ServeSecurityClock: AgentBarClock, @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1000)
    func now() -> Date { self.lock.withLock { self.date } }
    func advance(by seconds: TimeInterval) { self.lock.withLock { self.date += seconds } }
}

final class ServeSecurityHasher: APITokenHashing, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var calls: Int {
        self.lock.withLock { self.count }
    }

    func digest(of token: String) -> APITokenDigest {
        self.lock.withLock { self.count += 1 }
        let byte: UInt8 = switch token {
        case ServeSecurityFixture.token("first"): 1
        case ServeSecurityFixture.token("second"): 2
        case ServeSecurityFixture.token("no-read"): 3
        default: 0
        }
        return Self.digest(byte: byte)
    }

    static func digest(byte: UInt8) -> APITokenDigest {
        // A fixed 32-byte digest is always valid.
        APITokenDigest(bytes: Array(repeating: byte, count: 32))!
    }
}
