import AgentBarKit
import Foundation

extension CodexBarCLI {
    static func handleServeRequest(
        _ request: CLILocalHTTPRequest,
        runtime: ServeRuntime) async -> CLILocalHTTPResponse
    {
        let response = await Self.routeServeRequest(request, runtime: runtime)
        let servesHTML = request.path == "/" && response.status == .ok && runtime.webUIEnabled
        return Self.addingSecurityHeaders(
            response,
            contentSecurityPolicy: servesHTML ? CLIServeWebUI.contentSecurityPolicy : Self.strictContentSecurityPolicy)
    }

    static let strictContentSecurityPolicy =
        "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"

    /// Replace existing policies case-insensitively so cached and error responses cannot weaken them.
    static func addingSecurityHeaders(
        _ response: CLILocalHTTPResponse,
        contentSecurityPolicy: String = Self.strictContentSecurityPolicy) -> CLILocalHTTPResponse
    {
        var headers = [
            ("X-Content-Type-Options", "nosniff"),
            ("X-Frame-Options", "DENY"),
            ("Referrer-Policy", "no-referrer"),
            ("Cache-Control", "no-store"),
            ("Content-Security-Policy", contentSecurityPolicy),
            ("Cross-Origin-Resource-Policy", "same-origin"),
        ]
        let mediaType = response.contentType.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespaces).lowercased()
        if mediaType == "text/html" {
            headers.append(("Cross-Origin-Opener-Policy", "same-origin"))
        }
        let names = Set(headers.map { $0.0.lowercased() })
        return CLILocalHTTPResponse(
            status: response.status,
            body: response.body,
            contentType: response.contentType,
            extraHeaders: response.extraHeaders.filter { !names.contains($0.0.lowercased()) } + headers,
            usageCacheKeys: response.usageCacheKeys)
    }

    static func serveRateLimitedResponse(retryAfterSeconds: Int) -> CLILocalHTTPResponse {
        self.serveJSON(
            ErrorDTO(error: "rate-limited"),
            status: .tooManyRequests,
            extraHeaders: [("Retry-After", String(retryAfterSeconds))])
    }

    /// The data routes (`/accounts`, `/usage`, `/cost`, `/dashboard/v1/snapshot`) carry account
    /// data; keep every response on them out of shared HTTP caches. Idempotent:
    /// responses that already declare a Cache-Control policy (e.g. 401s) pass
    /// through unchanged.
    static func addingNoStore(_ response: CLILocalHTTPResponse) -> CLILocalHTTPResponse {
        guard !response.extraHeaders.contains(where: { $0.0.lowercased() == "cache-control" }) else {
            return response
        }
        return CLILocalHTTPResponse(
            status: response.status,
            body: response.body,
            contentType: response.contentType,
            extraHeaders: response.extraHeaders + [("Cache-Control", "no-store")],
            usageCacheKeys: response.usageCacheKeys)
    }

    /// All data routes share the same bearer challenge and versioned auth error body.
    static func serveUnauthorizedResponse(failure: APIAuthFailure = .missing) -> CLILocalHTTPResponse {
        let challenge = failure == .invalid || failure == .expired ? "Bearer error=\"invalid_token\"" : "Bearer"
        return self.serveJSON(
            ErrorDTO(error: "unauthorized"),
            status: .unauthorized,
            extraHeaders: [
                ("WWW-Authenticate", challenge),
                ("Cache-Control", "no-store"),
            ])
    }
}

extension ServeRuntime {
    static func makeAuthenticatedLimiters(clock: any AgentBarClock) -> [APIScope: TokenBucketRateLimiter] {
        Dictionary(uniqueKeysWithValues: APIScope.allCases.map { scope in
            let capacity: Int
            let refill: Double
            switch scope {
            case .read, .agentsWrite, .peer:
                capacity = 20
                refill = 10
            case .accountsSwitch:
                capacity = 1
                refill = 1
            }
            return (scope, TokenBucketRateLimiter(capacity: capacity, refillPerSecond: refill, clock: clock))
        })
    }
}
