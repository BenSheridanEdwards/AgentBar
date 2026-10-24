import Foundation

public struct APILimiters: Sendable {
    public let authenticated: [APIScope: TokenBucketRateLimiter]
    public let failedAuth: TokenBucketRateLimiter

    public init(clock: any AgentBarClock = SystemClock()) {
        self.authenticated = Dictionary(uniqueKeysWithValues: APIScope.allCases.map { scope in
            let switchScope = scope == .accountsSwitch
            return (scope, TokenBucketRateLimiter(
                capacity: switchScope ? 1 : 20, refillPerSecond: switchScope ? 1 : 10, clock: clock))
        })
        self.failedAuth = TokenBucketRateLimiter(capacity: 10, refillPerSecond: 1.0 / 6, clock: clock)
    }

    public init(authenticated: [APIScope: TokenBucketRateLimiter], failedAuth: TokenBucketRateLimiter) {
        self.authenticated = authenticated
        self.failedAuth = failedAuth
    }
}

public enum APIGateDecision: Sendable {
    case allowed(APIPrincipal)
    case rejected(APIResponse)
}

/// The same ordered authentication, scope and rate-limit checks guard every API surface.
public struct APIGate: Sendable {
    private let authorizer: @Sendable () -> APIAuthorizer
    private let limiters: APILimiters

    public init(authorizer: @escaping @Sendable () -> APIAuthorizer, limiters: APILimiters) {
        self.authorizer = authorizer
        self.limiters = limiters
    }

    public func authorize(_ request: APIRequest, requiring scope: APIScope) -> APIGateDecision {
        if case let .limited(seconds) = self.limiters.failedAuth.check(key: request.remoteKey) {
            return self.rateLimited(seconds: seconds)
        }
        if let header = request.authorization, !Self.isBoundedBearer(header) {
            return self.unauthorized(.malformed, remoteKey: request.remoteKey)
        }
        let authorizer = self.authorizer()
        switch authorizer.authenticate(authorizationHeader: request.authorization) {
        case let .failure(failure):
            return self.unauthorized(failure, remoteKey: request.remoteKey)
        case let .success(principal):
            guard case .allowed = authorizer.authorize(principal, requiring: scope) else {
                return .rejected(.error(
                    status: 403,
                    code: "insufficient-scope",
                    requiredScope: scope.rawValue,
                    headers: [("Cache-Control", "no-store")]))
            }
            guard let limiter = self.limiters.authenticated[scope] else {
                return .rejected(.error(status: 500, code: "internal-error"))
            }
            if case let .limited(seconds) = limiter.take(key: principal.name) {
                return self.rateLimited(seconds: seconds)
            }
            return .allowed(principal)
        }
    }

    private static func isBoundedBearer(_ header: String) -> Bool {
        // The transport caps the entire head at 16 KiB; keep direct callers bounded too.
        guard header.utf8.count <= 16384,
              let token = APIAuthorizer.bearerToken(from: header),
              (32...4096).contains(token.utf8.count)
        else { return false }
        return token.utf8.allSatisfy { $0 > 32 && $0 < 127 }
    }

    private func unauthorized(_ failure: APIAuthFailure, remoteKey: String) -> APIGateDecision {
        if case let .limited(seconds) = self.limiters.failedAuth.take(key: remoteKey) {
            return self.rateLimited(seconds: seconds)
        }
        let challenge = failure == .invalid || failure == .expired ? "Bearer error=\"invalid_token\"" : "Bearer"
        return .rejected(.error(
            status: 401,
            code: "unauthorized",
            headers: [("WWW-Authenticate", challenge), ("Cache-Control", "no-store")]))
    }

    private func rateLimited(seconds: Int) -> APIGateDecision {
        .rejected(.error(
            status: 429,
            code: "rate-limited",
            headers: [("Retry-After", String(seconds)), ("Cache-Control", "no-store")]))
    }
}
