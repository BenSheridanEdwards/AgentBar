import Foundation

public struct APIPrincipal: Hashable, Sendable {
    public let name: String
    public let scopes: Set<APIScope>

    public init(name: String, scopes: Set<APIScope>) {
        self.name = name
        self.scopes = scopes
    }
}

public enum APIAuthFailure: String, Sendable {
    case missing, malformed, invalid, expired, notConfigured
}

public enum APIAuthDecision: Equatable, Sendable {
    case allowed(APIPrincipal)
    case unauthenticated(APIAuthFailure)
    case forbidden(principal: APIPrincipal, requiredScope: APIScope)
}

public struct APIAuthorizer: Sendable {
    private let records: [APITokenRecord]
    private let hasher: any APITokenHashing
    private let clock: any AgentBarClock
    private let compareDigests: @Sendable (APITokenDigest, APITokenDigest) -> Bool

    public init(
        records: [APITokenRecord],
        hasher: any APITokenHashing,
        clock: any AgentBarClock = SystemClock())
    {
        self.init(records: records, hasher: hasher, clock: clock, compareDigests: Self.constantTimeEquals)
    }

    /// Internal comparator seam lets tests observe every comparison without changing the public gate.
    init(
        records: [APITokenRecord],
        hasher: any APITokenHashing,
        clock: any AgentBarClock,
        compareDigests: @escaping @Sendable (APITokenDigest, APITokenDigest) -> Bool)
    {
        self.records = records
        self.hasher = hasher
        self.clock = clock
        self.compareDigests = compareDigests
    }

    public var isConfigured: Bool {
        !self.records.isEmpty
    }

    /// Reads only an Authorization header. All configured digests are compared before expiry or scope checks.
    public func authorize(authorizationHeader: String?, requiring scope: APIScope) -> APIAuthDecision {
        guard self.isConfigured else { return .unauthenticated(.notConfigured) }
        guard let authorizationHeader else { return .unauthenticated(.missing) }
        guard let token = Self.bearerToken(from: authorizationHeader) else {
            return .unauthenticated(.malformed)
        }
        let digest = self.hasher.digest(of: token)
        var matchingRecord: APITokenRecord?
        for record in self.records {
            // Do not short-circuit this comparison, even after a record has matched.
            let matches = self.compareDigests(digest, record.digest)
            if matches, matchingRecord == nil { matchingRecord = record }
        }
        guard let record = matchingRecord else { return .unauthenticated(.invalid) }
        if let expiresAt = record.expiresAt, expiresAt <= self.clock.now() {
            return .unauthenticated(.expired)
        }
        let principal = APIPrincipal(name: record.name, scopes: record.scopes)
        guard principal.scopes.contains(scope) else {
            return .forbidden(principal: principal, requiredScope: scope)
        }
        return .allowed(principal)
    }

    public static func bearerToken(from authorization: String?) -> String? {
        guard let authorization else { return nil }
        let trimmed = authorization.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = "Bearer "
        guard trimmed.count > scheme.count, trimmed.lowercased().hasPrefix(scheme.lowercased()) else {
            return nil
        }
        let token = trimmed.dropFirst(scheme.count).trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }

    /// Both values always contain 32 bytes; every byte participates without an early mismatch return.
    static func constantTimeEquals(_ lhs: APITokenDigest, _ rhs: APITokenDigest) -> Bool {
        var difference: UInt8 = 0
        for index in lhs.bytes.indices {
            difference |= lhs.bytes[index] ^ rhs.bytes[index]
        }
        return difference == 0
    }
}
