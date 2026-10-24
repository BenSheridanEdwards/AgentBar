import Foundation
import Testing
@testable import AgentBarKit

struct APIAuthorizerTests {
    static let headerCases: [(String?, APIAuthDecision)] = [
        (nil, .unauthenticated(.missing)),
        ("", .unauthenticated(.malformed)),
        ("Basic fixture", .unauthenticated(.malformed)),
        ("Bearer", .unauthenticated(.malformed)),
        ("Bearer ", .unauthenticated(.malformed)),
        ("Bearer    ", .unauthenticated(.malformed)),
        ("Bearerfixture", .unauthenticated(.malformed)),
        ("Bearer wrong", .unauthenticated(.invalid)),
        ("Bearer fixture extra", .unauthenticated(.invalid)),
        ("Bearer fixture", .allowed(Self.principal)),
        ("bearer fixture", .allowed(Self.principal)),
        ("bEaReR fixture", .allowed(Self.principal)),
        ("  Bearer   fixture  ", .allowed(Self.principal)),
    ]
    static let principal = APIPrincipal(name: "reader", scopes: [.read])

    @Test(arguments: Self.headerCases)
    func `only a valid bearer header authenticates`(header: String?, expected: APIAuthDecision) {
        let authorizer = APIAuthorizer(
            records: [Self.record()], hasher: FixtureHasher(), clock: ManualClock())
        #expect(authorizer.isConfigured)
        #expect(authorizer.authorize(authorizationHeader: header, requiring: .read) == expected)
    }

    @Test(arguments: Self.headerCases)
    func `no records always fails closed`(header: String?, _: APIAuthDecision) {
        let authorizer = APIAuthorizer(records: [], hasher: FixtureHasher(), clock: ManualClock())
        #expect(!authorizer.isConfigured)
        #expect(authorizer.authorize(authorizationHeader: header, requiring: .read) == .unauthenticated(.notConfigured))
    }

    @Test(arguments: [-1.0, 0, 1])
    func `expiry is inclusive and checked before scopes`(offset: TimeInterval) {
        let authorizer = APIAuthorizer(
            records: [Self.record(expiresAt: Fixtures.now.addingTimeInterval(offset))],
            hasher: FixtureHasher(),
            clock: ManualClock())
        let expected: APIAuthDecision = offset <= 0
            ? .unauthenticated(.expired)
            : .forbidden(principal: Self.principal, requiredScope: .accountsSwitch)
        #expect(authorizer.authorize(authorizationHeader: "Bearer fixture", requiring: .accountsSwitch) == expected)
    }

    @Test
    func `expiry uses the injected clock on each authorization`() {
        let clock = ManualClock()
        let authorizer = APIAuthorizer(
            records: [Self.record(expiresAt: Fixtures.now.addingTimeInterval(1))],
            hasher: FixtureHasher(),
            clock: clock)
        #expect(authorizer
            .authorize(authorizationHeader: "Bearer fixture", requiring: .read) == .allowed(Self.principal))
        clock.advance(by: 1)
        #expect(authorizer
            .authorize(authorizationHeader: "Bearer fixture", requiring: .read) == .unauthenticated(.expired))
    }

    @Test(arguments: APIScope.allCases)
    func `read scope grants no implied write or peer scopes`(scope: APIScope) {
        let authorizer = APIAuthorizer(records: [Self.record()], hasher: FixtureHasher(), clock: ManualClock())
        let expected: APIAuthDecision = scope == .read
            ? .allowed(Self.principal) : .forbidden(principal: Self.principal, requiredScope: scope)
        #expect(authorizer.authorize(authorizationHeader: "Bearer fixture", requiring: scope) == expected)
    }

    @Test(arguments: APIScope.allCases)
    func `explicit scopes authorize their operations`(scope: APIScope) {
        let record = Self.record(scopes: Set(APIScope.allCases))
        let authorizer = APIAuthorizer(records: [record], hasher: FixtureHasher(), clock: ManualClock())
        #expect(authorizer.authorize(authorizationHeader: "Bearer fixture", requiring: scope) == .allowed(
            APIPrincipal(name: record.name, scopes: record.scopes)))
    }

    @Test
    func `authentication exposes a principal before a separate scope decision`() throws {
        let authorizer = APIAuthorizer(records: [Self.record()], hasher: FixtureHasher(), clock: ManualClock())
        let principal = try authorizer.authenticate(authorizationHeader: "Bearer fixture").get()
        #expect(principal == Self.principal)
        #expect(authorizer.authorize(principal, requiring: .read) == .allowed(Self.principal))
        #expect(authorizer.authorize(principal, requiring: .accountsSwitch) == .forbidden(
            principal: Self.principal, requiredScope: .accountsSwitch))
    }

    @Test
    func `separate authentication still rejects expired tokens`() {
        let authorizer = APIAuthorizer(
            records: [Self.record(expiresAt: Fixtures.now)], hasher: FixtureHasher(), clock: ManualClock())
        #expect(authorizer.authenticate(authorizationHeader: "Bearer fixture") == .failure(.expired))
        #expect(authorizer.authenticate(authorizationHeader: nil) == .failure(.missing))
    }

    @Test(arguments: [0, 1, 2, 3])
    func `one hash and every record comparison run regardless of match position`(matchIndex: Int) {
        let records = (0..<3).map { index in
            APITokenRecord(
                name: "record-\(index)", digest: Self.digest(UInt8(index)), scopes: [.read], createdAt: Fixtures.now)
        }
        let hasher = RecordingHasher(value: Self.digest(UInt8(matchIndex)))
        let comparisons = ComparisonRecorder()
        let authorizer = APIAuthorizer(
            records: records,
            hasher: hasher,
            clock: ManualClock(),
            compareDigests: { lhs, rhs in comparisons.compare(lhs, rhs) })
        let result = authorizer.authorize(authorizationHeader: "Bearer fixture", requiring: .read)
        let expected: APIAuthDecision = matchIndex < records.count
            ? .allowed(APIPrincipal(name: "record-\(matchIndex)", scopes: [.read]))
            : .unauthenticated(.invalid)
        #expect(result == expected)
        #expect(hasher.tokens == ["fixture"])
        #expect(comparisons.visited == records.map(\.digest))
    }

    @Test(arguments: 0..<32)
    func `digest comparison detects a mismatch at every byte`(index: Int) throws {
        let digest = Self.digest(0)
        var bytes = digest.bytes
        bytes[index] = 1
        let mismatch = try #require(APITokenDigest(bytes: bytes))
        #expect(APIAuthorizer.constantTimeEquals(digest, digest))
        #expect(!APIAuthorizer.constantTimeEquals(digest, mismatch))
    }

    @Test
    func `an unrelated expired token does not change the matched principal`() {
        let authorizer = APIAuthorizer(
            records: [
                APITokenRecord(
                    name: "expired",
                    digest: Self.digest(2),
                    scopes: Set(APIScope.allCases),
                    createdAt: Fixtures.now.addingTimeInterval(-60),
                    expiresAt: Fixtures.now),
                Self.record(),
            ],
            hasher: FixtureHasher(),
            clock: ManualClock())
        #expect(authorizer
            .authorize(authorizationHeader: "Bearer fixture", requiring: .read) == .allowed(Self.principal))
    }

    private static func record(scopes: Set<APIScope> = [.read], expiresAt: Date? = nil) -> APITokenRecord {
        APITokenRecord(
            name: self.principal.name,
            digest: self.digest(1),
            scopes: scopes,
            createdAt: Fixtures.now.addingTimeInterval(-60),
            expiresAt: expiresAt)
    }

    private static func digest(_ byte: UInt8) -> APITokenDigest {
        APITokenDigest(bytes: Array(repeating: byte, count: 32))!
    }

    private struct FixtureHasher: APITokenHashing {
        func digest(of token: String) -> APITokenDigest {
            APIAuthorizerTests.digest(token == "fixture" ? 1 : 0)
        }
    }

    /// All mutable observations are protected by the lock.
    private final class RecordingHasher: APITokenHashing, @unchecked Sendable {
        private let lock = NSLock()
        private var observedTokens: [String] = []
        let value: APITokenDigest

        init(value: APITokenDigest) { self.value = value }

        var tokens: [String] {
            self.lock.withLock { self.observedTokens }
        }

        func digest(of token: String) -> APITokenDigest {
            self.lock.withLock { self.observedTokens.append(token) }
            return self.value
        }
    }

    /// Records comparisons while still executing the production XOR loop.
    private final class ComparisonRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var digests: [APITokenDigest] = []

        var visited: [APITokenDigest] {
            self.lock.withLock { self.digests }
        }

        func compare(_ lhs: APITokenDigest, _ rhs: APITokenDigest) -> Bool {
            self.lock.withLock { self.digests.append(rhs) }
            return APIAuthorizer.constantTimeEquals(lhs, rhs)
        }
    }
}
