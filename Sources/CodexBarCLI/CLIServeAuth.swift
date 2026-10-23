import AgentBarKit
import CodexBarCore
import Crypto
import Foundation

struct SwiftCryptoTokenHasher: APITokenHashing {
    func digest(of token: String) -> APITokenDigest {
        // SHA-256 always produces the 32 bytes required by APITokenDigest.
        APITokenDigest(bytes: Array(SHA256.hash(data: Data(token.utf8))))!
    }
}

enum CLIServeSecurity {
    /// Normalizes the bind host for the IPv4 socket layer; `localhost` binds `127.0.0.1`.
    static func bindHost(_ host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.lowercased() == "localhost" ? "127.0.0.1" : trimmed
    }

    static func isLoopbackHost(_ host: String) -> Bool {
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "localhost" || normalized == "::1" || normalized == "[::1]" {
            return true
        }
        if normalized.hasPrefix("127.") {
            return true
        }
        return normalized == "0:0:0:0:0:0:0:1"
    }

    static func isWildcardHost(_ host: String) -> Bool {
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "0.0.0.0" || normalized == "::" || normalized == "[::]"
    }

    static func isSupportedIPv4BindHost(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty,
                  part.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                  let value = UInt8(part)
            else {
                return false
            }
            return String(value) == part
        }
    }

    /// Host header values the server accepts for a given bind host: loopback names for
    /// loopback binds, any host for wildcard binds (clients reach those through any of
    /// the machine's addresses), and loopback plus the configured name otherwise.
    static func allowedHosts(forBindHost bindHost: String) -> CLILocalHTTPAllowedHosts {
        let normalized = bindHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "127.0.0.1" || normalized == "localhost" || normalized == "::1"
            || normalized == "[::1]" || normalized == "0:0:0:0:0:0:0:1"
        {
            return .loopbackOnly
        }
        if self.isWildcardHost(bindHost) {
            return .any
        }
        return .loopbackAnd([normalized])
    }
}

enum CLIServeStartupError: LocalizedError, Equatable {
    case missingDashboardToken(host: String)
    case plainHTTPNotAccepted(host: String)

    var errorDescription: String? {
        switch self {
        case let .missingDashboardToken(host):
            "--dashboard-token (or \(ProductIdentity.serveTokenEnvironmentKey)) "
                + "is required for agentbar serve on --host '\(host)', including loopback."
        case let .plainHTTPNotAccepted(host):
            "Refusing to serve the dashboard token over cleartext HTTP on non-loopback --host '\(host)'. "
                + "Pass --allow-plain-http to accept that the bearer token crosses the network "
                + "unencrypted on every request."
        }
    }
}

extension CodexBarCLI {
    /// Raw startup tokens grant read access only; scoped records are handled by APIAuthorizer.
    static func makeServeAuthorizer(
        bearer: String?,
        name: String = "env",
        clock: any AgentBarClock = SystemClock()) -> APIAuthorizer
    {
        let hasher = SwiftCryptoTokenHasher()
        let records = bearer.map {
            [APITokenRecord(name: name, digest: hasher.digest(of: $0), scopes: [.read], createdAt: clock.now())]
        } ?? []
        return APIAuthorizer(records: records, hasher: hasher, clock: clock)
    }

    /// Every bind needs a token. Non-loopback binds also need explicit plain-HTTP acceptance.
    static func validateServeStartup(
        host: String,
        hasConfiguredBearer: Bool,
        allowPlainHTTP: Bool) -> CLIServeStartupError?
    {
        guard hasConfiguredBearer else { return .missingDashboardToken(host: host) }
        guard !CLIServeSecurity.isLoopbackHost(host) else { return nil }
        guard allowPlainHTTP else { return .plainHTTPNotAccepted(host: host) }
        return nil
    }
}
