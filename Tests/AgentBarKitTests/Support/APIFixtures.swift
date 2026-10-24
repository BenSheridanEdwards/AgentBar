import AgentBarKit
import Foundation

struct APIFixtureBackend: AgentBarAPIBackend {
    let value: AgentBarService
    var appVersion: String? = "1.2.3-fixture"

    func service(for _: APIServicePurpose) async throws -> AgentBarService { self.value }
}

/// A deterministic test digest; production supplies SHA-256 from the host.
struct APIFixtureHasher: APITokenHashing {
    func digest(of token: String) -> APITokenDigest {
        var bytes = [UInt8](repeating: 0, count: 32)
        for (index, byte) in token.utf8.enumerated() {
            bytes[index % 32] = bytes[index % 32] &* 31 &+ byte
        }
        return APITokenDigest(bytes: bytes)!
    }
}

enum APIFixtures {
    static let token = String(repeating: "r", count: 40)

    static func handler(
        service: AgentBarService,
        clock: ManualClock = ManualClock(),
        scopes: Set<APIScope> = [.read],
        timeout: TimeInterval = 5,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) })
        -> AgentBarAPIHandler
    {
        let records = [APITokenRecord(
            name: "fixture",
            digest: APIFixtureHasher().digest(of: self.token),
            scopes: scopes,
            createdAt: clock.now())]
        return AgentBarAPIHandler(
            tokens: { records },
            hasher: APIFixtureHasher(),
            limiters: APILimiters(clock: clock),
            backend: APIFixtureBackend(value: service),
            clock: clock,
            requestTimeout: timeout,
            sleep: sleep)
    }

    static func request(
        _ path: String, query: [(String, String?)] = [], etag: String? = nil, method: String = "GET") -> APIRequest
    {
        APIRequest(
            method: method,
            path: path,
            query: query,
            authorization: "Bearer \(self.token)",
            ifNoneMatch: etag,
            remoteKey: "127.0.0.1")
    }
}
