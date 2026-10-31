import AgentBarKit
import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import CodexBarCLI
@testable import CodexBarCore

/// Raw-socket coverage for `agentbar serve`: boots the real `CLILocalHTTPServer` on an
/// ephemeral port, writes HTTP/1.1 bytes over a plain TCP connection, and asserts on the
/// raw response bytes. This exercises header parsing and response serialization on the
/// wire instead of calling the router or handlers directly.
///
/// Serialized: every case runs its own server whose accept loop occupies a cooperative
/// thread; running them concurrently starves the pool and stalls unrelated suites.
@Suite(.serialized)
struct CLIServeRawHTTPTests {
    private static let serveToken = String(repeating: "s", count: 32)
    private static let invalidToken = String(repeating: "w", count: 32)
    @Test
    func `raw server serializes status body and extra headers on the wire`() async throws {
        try await Self.withServer(handler: { _ in
            CLILocalHTTPResponse(
                status: .ok,
                body: Data(#"{"status":"ok"}"#.utf8),
                extraHeaders: [("X-Test", "value")])
        }, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 200 OK")
            #expect(response.headerValue("Content-Type") == "application/json; charset=utf-8")
            #expect(response.headerValue("Content-Length") == "15")
            #expect(response.headerValue("Connection") == "close")
            #expect(response.headerValue("X-Test") == "value")
            #expect(response.body == #"{"status":"ok"}"#)
        })
    }

    @Test
    func `raw server rejects non loopback host headers by default`() async throws {
        try await Self.withServer(handler: { _ in Self.okResponse() }, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "GET /health HTTP/1.1\r\nHost: evil.test\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 403 Forbidden")
            try Self.expectTransportError(response, code: "forbidden-host")
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `raw server accepts a configured non loopback host alongside loopback`() async throws {
        try await Self.withServer(
            allowedHosts: .loopbackAnd(["dashboard.local"]),
            handler: { _ in Self.okResponse() },
            body: { port in
                let allowed = try await Self.rawExchange(
                    port: port,
                    request: "GET /health HTTP/1.1\r\nHost: dashboard.local:8080\r\n\r\n")
                let loopback = try await Self.rawExchange(
                    port: port,
                    request: "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
                let disallowed = try await Self.rawExchange(
                    port: port,
                    request: "GET /health HTTP/1.1\r\nHost: evil.test\r\n\r\n")

                #expect(allowed.statusLine == "HTTP/1.1 200 OK")
                #expect(loopback.statusLine == "HTTP/1.1 200 OK")
                #expect(disallowed.statusLine == "HTTP/1.1 403 Forbidden")
                Self.expectSecurityHeaders(disallowed)
            })
    }

    @Test
    func `raw server rejects duplicate host headers`() async throws {
        try await Self.withServer(handler: { _ in Self.okResponse() }, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\nHost: localhost\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 400 Bad Request")
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `raw server rejects duplicate authorization headers`() async throws {
        try await Self.withServer(handler: { _ in Self.okResponse() }, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: [
                    "GET /health HTTP/1.1",
                    "Host: 127.0.0.1",
                    "Authorization: Bearer one",
                    "Authorization: Bearer two",
                    "",
                    "",
                ].joined(separator: "\r\n"))

            #expect(response.statusLine == "HTTP/1.1 400 Bad Request")
            try Self.expectTransportError(response, code: "invalid-request")
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `raw server passes the authorization header to the handler`() async throws {
        try await Self.withServer(handler: { request in
            CLILocalHTTPResponse(
                status: .ok,
                body: Data((request.authorization ?? "none").utf8),
                contentType: "text/plain")
        }, body: { port in
            let withHeader = try await Self.rawExchange(
                port: port,
                request: "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(Self.serveToken)\r\n\r\n")
            let withoutHeader = try await Self.rawExchange(
                port: port,
                request: "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")

            #expect(withHeader.body == "Bearer \(Self.serveToken)")
            #expect(withoutHeader.body == "none")
        })
    }

    // MARK: - Serve auth (production handler)

    @Test
    func `raw server records the socket peer address instead of forwarded headers`() async throws {
        try await Self.withServer(handler: { request in
            CLILocalHTTPResponse(status: .ok, body: Data((request.remoteAddress ?? "missing").utf8))
        }, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "GET /health HTTP/1.1\r\nHost: localhost\r\n"
                    + "X-Forwarded-For: 192.0.2.1\r\nForwarded: for=192.0.2.2\r\n\r\n")
            #expect(response.statusLine == "HTTP/1.1 200 OK")
            #expect(response.body == "127.0.0.1")
        })
    }

    @Test
    func `token burst exhaustion returns 429 with retry and security headers on the wire`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, clock: RawHTTPClock(), body: { port in
            let request = "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(Self.serveToken)\r\n\r\n"
            for _ in 0..<20 {
                let response = try await Self.rawExchange(port: port, request: request)
                #expect(response.statusLine == "HTTP/1.1 200 OK")
            }
            let response = try await Self.rawExchange(port: port, request: request)
            #expect(response.statusLine == "HTTP/1.1 429 Too Many Requests")
            #expect(response.headerValue("Retry-After") == "1")
            Self.expectSecurityHeaders(response)
            let error = try JSONDecoder().decode(ErrorDTO.self, from: Data(response.body.utf8))
            #expect(error.error == "rate-limited")
        })
    }

    @Test
    func `usage wire cache cannot replay full identities after redaction is enabled`() async throws {
        try await CLIServeDashboardIdentityTests.withIdentityModeRuntimes { full, redacted in
            let hidesPersonalInfo = LockIsolated(false)
            try await Self.withServer(handler: { request in
                await CodexBarCLI.handleServeRequest(request, runtime: hidesPersonalInfo.value ? redacted : full)
            }, body: { port in
                let request = "GET /usage HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer fixture-token-012345678901234567890123456789\r\n\r\n"
                let before = try await Self.rawExchange(port: port, request: request)
                hidesPersonalInfo.setValue(true)
                let after = try await Self.rawExchange(port: port, request: request)
                #expect(before.statusLine == "HTTP/1.1 200 OK")
                #expect(before.body.contains("private@example.com"))
                #expect(after.statusLine == "HTTP/1.1 200 OK")
                #expect(after.body == "[]")
                Self.expectSecurityHeaders(after)
            })
        }
    }

    @Test
    func `enabled web UI rejects anonymous and query token requests with JSON on the wire`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, webUI: true, body: { port in
            for path in ["/", "/icons/ProviderIcon-claude.svg"] {
                for query in ["", "?token=\(Self.serveToken)", "?access_token=\(Self.serveToken)"] {
                    let response = try await Self.rawExchange(
                        port: port,
                        request: "GET \(path)\(query) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")

                    #expect(response.statusLine == "HTTP/1.1 401 Unauthorized")
                    #expect(response.headerValue("WWW-Authenticate") == "Bearer")
                    #expect(response.headerValue("Content-Type") == "application/json; charset=utf-8")
                    try Self.expectTransportError(response, code: "unauthorized")
                    let object = try #require(
                        JSONSerialization.jsonObject(with: Data(response.body.utf8)) as? [String: Any])
                    #expect(Set(object.keys) == ["schemaVersion", "error"])
                    Self.expectSecurityHeaders(response)
                    #expect(!response.body.lowercased().contains("<html"))
                    #expect(!response.body.lowercased().contains("<svg"))
                    #expect(!response.body.contains(Self.serveToken))
                }
            }
        })
    }

    @Test
    func `enabled web UI returns authorized static HTML with no-store`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, webUI: true, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer \(Self.serveToken)\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 200 OK")
            #expect(response.headerValue("Content-Type") == "text/html; charset=utf-8")
            Self.expectSecurityHeaders(response, contentSecurityPolicy: CLIServeWebUI.contentSecurityPolicy)
            #expect(response.headerValues("Cross-Origin-Opener-Policy") == ["same-origin"])
            #expect(response.body.contains("Agent Bar Dashboard"))
            #expect(response.body.contains("/dashboard/v1/snapshot"))

            let icon = try await Self.rawExchange(
                port: port,
                request: "GET /icons/ProviderIcon-claude.svg HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer \(Self.serveToken)\r\n\r\n")
            #expect(icon.statusLine == "HTTP/1.1 200 OK")
            #expect(icon.headerValue("Content-Type") == "image/svg+xml")
            Self.expectSecurityHeaders(icon)
        })
    }

    @Test
    func `web UI and icons are disabled by default`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, body: { port in
            for path in ["/", "/icons/ProviderIcon-claude.svg"] {
                for authorization in ["", "Authorization: Bearer \(Self.serveToken)\r\n"] {
                    let response = try await Self.rawExchange(
                        port: port,
                        request: "GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\n\(authorization)\r\n")

                    #expect(response.statusLine == "HTTP/1.1 404 Not Found")
                    Self.expectSecurityHeaders(response)
                }
            }
        })
    }

    @Test
    func `snapshot without credentials returns 401 with challenge and no-store`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "GET /dashboard/v1/snapshot HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 401 Unauthorized")
            #expect(response.headerValue("WWW-Authenticate") == "Bearer")
            Self.expectSecurityHeaders(response)
            let object = try #require(
                JSONSerialization.jsonObject(with: Data(response.body.utf8)) as? [String: Any])
            #expect(object["schemaVersion"] as? Int == 1)
            #expect(object["error"] as? String == "unauthorized")
            #expect(Set(object.keys) == ["schemaVersion", "error"])
        })
    }

    @Test
    func `snapshot with wrong token returns 401`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "GET /dashboard/v1/snapshot HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer \(Self.invalidToken)\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 401 Unauthorized")
            #expect(response.headerValue("WWW-Authenticate") == #"Bearer error="invalid_token""#)
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `snapshot with correct token returns decodable JSON with no-store`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "GET /dashboard/v1/snapshot HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer \(Self.serveToken)\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 200 OK")
            Self.expectSecurityHeaders(response)
            #expect(response.headerValues("Cache-Control").count == 1)
            let object = try #require(
                JSONSerialization.jsonObject(with: Data(response.body.utf8)) as? [String: Any])
            #expect(object["schemaVersion"] as? Int == 1)
            #expect((object["providers"] as? [Any])?.isEmpty == true)
            #expect(object["host"] is [String: Any])
        })
    }

    @Test
    func `snapshot shell returns minimal provider rows without invoking fetches`() async throws {
        let providerWorkRequested = LockIsolated(false)
        let operations = CLIServeOperationCoordinator<UsageCommandOutput>(now: {
            providerWorkRequested.setValue(true)
            // Reject an accidental request before its provider source can start.
            return ContinuousClock.now + .seconds(120)
        })
        let config = CodexBarConfig(providers: [
            ProviderConfig(id: .claude, enabled: true),
            ProviderConfig(id: .codex, enabled: false),
        ])
        try await Self.withServeRuntime(
            token: Self.serveToken,
            config: config,
            providerOperations: operations,
            body: { port in
                let response = try await Self.rawExchange(
                    port: port,
                    request: "GET /dashboard/v1/snapshot?detail=shell HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                        + "Authorization: Bearer \(Self.serveToken)\r\n\r\n")

                #expect(response.statusLine == "HTTP/1.1 200 OK")
                Self.expectSecurityHeaders(response)
                #expect(providerWorkRequested.value == false)
                let object = try #require(
                    JSONSerialization.jsonObject(with: Data(response.body.utf8)) as? [String: Any])
                let providers = try #require(object["providers"] as? [[String: Any]])
                #expect(providers.count == 1)
                #expect(providers[0]["id"] as? String == "claude")
                #expect(Set(providers[0].keys) == ["id", "name", "enabled", "display"])
            })
    }

    @Test
    func `snapshot shell supports provider filter and rejects invalid query values`() async throws {
        let config = CodexBarConfig(providers: [
            ProviderConfig(id: .claude, enabled: true),
            ProviderConfig(id: .codex, enabled: true),
        ])
        try await Self.withServeRuntime(token: Self.serveToken, config: config, body: { port in
            let filtered = try await Self.rawExchange(
                port: port,
                request: "GET /dashboard/v1/snapshot?detail=shell&provider=codex HTTP/1.1\r\n"
                    + "Host: 127.0.0.1\r\nAuthorization: Bearer \(Self.serveToken)\r\n\r\n")
            let invalidProvider = try await Self.rawExchange(
                port: port,
                request: "GET /dashboard/v1/snapshot?provider=missing HTTP/1.1\r\n"
                    + "Host: 127.0.0.1\r\nAuthorization: Bearer \(Self.serveToken)\r\n\r\n")
            let invalidDetail = try await Self.rawExchange(
                port: port,
                request: "GET /dashboard/v1/snapshot?detail=summary HTTP/1.1\r\n"
                    + "Host: 127.0.0.1\r\nAuthorization: Bearer \(Self.serveToken)\r\n\r\n")

            let object = try #require(
                JSONSerialization.jsonObject(with: Data(filtered.body.utf8)) as? [String: Any])
            let providers = try #require(object["providers"] as? [[String: Any]])
            #expect(filtered.statusLine == "HTTP/1.1 200 OK")
            #expect(providers.compactMap { $0["id"] as? String } == ["codex"])
            #expect(invalidProvider.statusLine == "HTTP/1.1 400 Bad Request")
            #expect(invalidProvider.body == #"{"error":"Unknown provider 'missing'."}"#)
            #expect(invalidDetail.statusLine == "HTTP/1.1 400 Bad Request")
            #expect(invalidDetail.body == #"{"error":"Unknown dashboard detail 'summary'."}"#)
        })
    }

    @Test
    func `snapshot never accepts the token from the query string`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "GET /dashboard/v1/snapshot?token=secret HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 401 Unauthorized")
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `snapshot with duplicate authorization headers returns 400`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: [
                    "GET /dashboard/v1/snapshot HTTP/1.1",
                    "Host: 127.0.0.1",
                    "Authorization: Bearer \(Self.serveToken)",
                    "Authorization: Bearer \(Self.serveToken)",
                    "",
                    "",
                ].joined(separator: "\r\n"))

            #expect(response.statusLine == "HTTP/1.1 400 Bad Request")
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `snapshot rejects non get methods with 405`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "POST /dashboard/v1/snapshot HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer \(Self.serveToken)\r\nContent-Length: 0\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 405 Method Not Allowed")
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `dashboard missing routes return no-store`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "GET /dashboard/v1/missing HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 404 Not Found")
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `snapshot fails closed when no token is configured`() async throws {
        try await Self.withServeRuntime(token: nil, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "GET /dashboard/v1/snapshot HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer anything\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 401 Unauthorized")
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `usage and cost responses carry no-store on the wire`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, body: { port in
            let usage = try await Self.rawExchange(
                port: port,
                request: "GET /usage HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(Self.serveToken)\r\n\r\n")
            let cost = try await Self.rawExchange(
                port: port,
                request: "GET /cost HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(Self.serveToken)\r\n\r\n")

            #expect(usage.statusLine == "HTTP/1.1 200 OK")
            Self.expectSecurityHeaders(usage)
            #expect(usage.headerValues("Cache-Control").count == 1)
            // All providers are disabled in this runtime, so /cost forbids the request,
            // but even error responses on account-data routes stay uncacheable.
            #expect(cost.statusLine == "HTTP/1.1 403 Forbidden")
            #expect(cost.body == #"{"error":"provider not enabled"}"#)
            Self.expectSecurityHeaders(cost)
        })
    }

    @Test
    func `accounts routes return metadata only with no-store and unknown ids return 404`() async throws {
        let accountID = try #require(UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"))
        let config = CodexBarConfig(providers: [
            ProviderConfig(
                id: .gemini,
                enabled: true,
                tokenAccounts: ProviderTokenAccountData(
                    version: 1,
                    accounts: [ProviderTokenAccount(
                        id: accountID,
                        label: "Local Gemini",
                        token: "must-not-leak",
                        addedAt: 1,
                        lastUsed: nil)],
                    activeIndex: 0)),
        ])
        let wireID = "token-account:gemini:\(accountID.uuidString.lowercased())"
        try await Self.withServeRuntime(token: Self.serveToken, config: config, body: { port in
            let list = try await Self.rawExchange(
                port: port,
                request: "GET /accounts HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer \(Self.serveToken)\r\n\r\n")
            #expect(list.statusLine == "HTTP/1.1 200 OK")
            Self.expectSecurityHeaders(list)
            #expect(!list.body.contains("must-not-leak"))
            let listObject = try #require(
                JSONSerialization.jsonObject(with: Data(list.body.utf8)) as? [String: Any])
            let accounts = try #require(listObject["accounts"] as? [[String: Any]])
            #expect(accounts.count == 1)
            #expect(accounts.first?["id"] as? String == wireID)
            #expect(accounts.first?["provider"] as? String == "gemini")
            #expect(accounts.first?["active"] as? Bool == true)

            let detail = try await Self.rawExchange(
                port: port,
                request: "GET /accounts/\(wireID) HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer \(Self.serveToken)\r\n\r\n")
            #expect(detail.statusLine == "HTTP/1.1 200 OK")
            Self.expectSecurityHeaders(detail)
            let detailObject = try #require(
                JSONSerialization.jsonObject(with: Data(detail.body.utf8)) as? [String: Any])
            #expect(detailObject["id"] as? String == wireID)

            let missing = try await Self.rawExchange(
                port: port,
                request: "GET /accounts/unknown HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer \(Self.serveToken)\r\n\r\n")
            #expect(missing.statusLine == "HTTP/1.1 404 Not Found")
            Self.expectSecurityHeaders(missing)

            let methodNotAllowed = try await Self.rawExchange(
                port: port,
                request: "POST /accounts HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 0\r\n\r\n")
            #expect(methodNotAllowed.statusLine == "HTTP/1.1 405 Method Not Allowed")
            Self.expectSecurityHeaders(methodNotAllowed)
        })
    }

    @Test
    func `every data route requires a token on loopback`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, body: { port in
            for path in ["/health", "/accounts", "/accounts/x", "/usage", "/cost", "/dashboard/v1/snapshot"] {
                let denied = try await Self.rawExchange(
                    port: port,
                    request: "GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
                #expect(denied.statusLine == "HTTP/1.1 401 Unauthorized")
                #expect(denied.headerValue("WWW-Authenticate") == "Bearer")
                Self.expectSecurityHeaders(denied)
            }
            let usageAllowed = try await Self.rawExchange(
                port: port,
                request: "GET /usage HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer \(Self.serveToken)\r\n\r\n")
            let accountsAllowed = try await Self.rawExchange(
                port: port,
                request: "GET /accounts HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer \(Self.serveToken)\r\n\r\n")
            #expect(usageAllowed.statusLine == "HTTP/1.1 200 OK")
            Self.expectSecurityHeaders(usageAllowed)
            #expect(accountsAllowed.statusLine == "HTTP/1.1 200 OK")
            Self.expectSecurityHeaders(accountsAllowed)
        })
    }

    @Test
    func `account authentication precedes config reads and errors do not expose storage details`() async throws {
        try await Self.withServeRuntime(
            token: Self.serveToken, rawConfigJSON: "{not json", body: { port in
                for path in ["/accounts", "/accounts/unknown"] {
                    let denied = try await Self.rawExchange(
                        port: port,
                        request: "GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
                    #expect(denied.statusLine == "HTTP/1.1 401 Unauthorized")
                    Self.expectSecurityHeaders(denied)

                    let allowed = try await Self.rawExchange(
                        port: port,
                        request: "GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                            + "Authorization: Bearer \(Self.serveToken)\r\n\r\n")
                    #expect(allowed.statusLine == "HTTP/1.1 500 Internal Server Error")
                    Self.expectSecurityHeaders(allowed)
                    #expect(allowed.body == #"{"error":"could not load accounts"}"#)
                }
            })
    }

    @Test
    func `dashboard error responses carry no-store`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, rawConfigJSON: "{not json", body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "GET /dashboard/v1/snapshot HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Authorization: Bearer \(Self.serveToken)\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 500 Internal Server Error")
            Self.expectSecurityHeaders(response)
            #expect(response.headerValues("Cache-Control").count == 1)
        })
    }

    @Test
    func `health requires a read token`() async throws {
        try await Self.withServeRuntime(token: Self.serveToken, body: { port in
            let denied = try await Self.rawExchange(
                port: port,
                request: "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            #expect(denied.statusLine == "HTTP/1.1 401 Unauthorized")
            #expect(denied.headerValue("WWW-Authenticate") == "Bearer")
            Self.expectSecurityHeaders(denied)

            let response = try await Self.rawExchange(
                port: port,
                request: "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(Self.serveToken)\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 200 OK")
            Self.expectSecurityHeaders(response)
            let object = try #require(
                JSONSerialization.jsonObject(with: Data(response.body.utf8)) as? [String: Any])
            #expect(object["status"] as? String == "ok")
        })
    }

    @Test
    func `snapshot response preserves usage cache metadata`() async throws {
        let store = testConfigStore(suiteName: "CLIServeRawHTTPTests-\(UUID().uuidString)")
        defer { try? store.deleteIfPresent() }
        try store.save(CodexBarConfig(providers: UsageProvider.allCases.map {
            ProviderConfig(id: $0.instanceID, enabled: false)
        }))
        let runtime = ServeRuntime(
            configStore: store,
            cache: CLIServeResponseCache(),
            providerOperations: CLIServeOperationCoordinator(),
            costOperations: CLIServeOperationCoordinator(),
            refreshInterval: 60,
            requestTimeout: 5,
            healthVersion: "0.0.0-test",
            authorizer: makeServeTestAuthorizer(token: Self.serveToken))
        let request = CLILocalHTTPRequest(
            method: "GET",
            target: "/dashboard/v1/snapshot",
            host: "127.0.0.1",
            path: "/dashboard/v1/snapshot",
            queryItems: [:],
            authorization: "Bearer \(Self.serveToken)")

        let response = await CodexBarCLI.handleServeRequest(request, runtime: runtime)

        #expect(response.status == .ok)
        #expect(response.usageCacheKeys != nil)
        #expect(response.usageCacheKeys?.isEmpty == true)
    }

    // MARK: - Harness

    private static func expectSecurityHeaders(
        _ response: RawHTTPResponse,
        contentSecurityPolicy: String =
            "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
    {
        for (name, value) in [
            ("X-Content-Type-Options", "nosniff"),
            ("X-Frame-Options", "DENY"),
            ("Referrer-Policy", "no-referrer"),
            ("Cache-Control", "no-store"),
            ("Cross-Origin-Resource-Policy", "same-origin"),
            ("Content-Security-Policy", contentSecurityPolicy),
        ] {
            #expect(response.headerValues(name) == [value])
        }
    }

    /// Boots the production serve handler with an isolated config store whose providers
    /// are all disabled, so snapshot fetches stay local while the full route/auth/cache
    /// path is exercised end to end.
    ///
    /// The listener always binds loopback. `webUI` opts into static assets, and
    /// `rawConfigJSON` replaces the stored config with raw bytes to provoke config-load failures.
    static func withServeRuntime(
        token: String?,
        webUI: Bool = false,
        config: CodexBarConfig? = nil,
        rawConfigJSON: String? = nil,
        providerOperations: CLIServeOperationCoordinator<UsageCommandOutput> = CLIServeOperationCoordinator(),
        clock: any AgentBarClock = SystemClock(),
        body: (UInt16) async throws -> Void) async throws
    {
        let store = testConfigStore(suiteName: "CLIServeRawHTTPTests-\(UUID().uuidString)")
        defer { try? store.deleteIfPresent() }
        try store.save(config ?? CodexBarConfig(providers: UsageProvider.allCases.map {
            ProviderConfig(id: $0.instanceID, enabled: false)
        }))
        if let rawConfigJSON {
            try Data(rawConfigJSON.utf8).write(to: store.fileURL)
        }

        let runtime = ServeRuntime(
            configStore: store,
            cache: CLIServeResponseCache(),
            providerOperations: providerOperations,
            costOperations: CLIServeOperationCoordinator(),
            refreshInterval: 60,
            requestTimeout: 5,
            healthVersion: "0.0.0-test",
            authorizer: makeServeTestAuthorizer(token: token),
            webUIEnabled: webUI,
            clock: clock)
        try await Self.withServer(
            handler: { request in
                await CodexBarCLI.handleServeRequest(request, runtime: runtime)
            },
            body: body)
    }

    static func okResponse() -> CLILocalHTTPResponse {
        CLILocalHTTPResponse(status: .ok, body: Data(#"{"status":"ok"}"#.utf8))
    }

    /// Runs `body` against a live server bound to an ephemeral loopback port.
    static func withServer(
        allowedHosts: CLILocalHTTPAllowedHosts = .loopbackOnly,
        totalReadTimeoutMilliseconds: Int64 = 10000,
        handler: @escaping CLILocalHTTPServer.Handler,
        body: (UInt16) async throws -> Void) async throws
    {
        let listening = ServeListeningSignal()
        let server = CLILocalHTTPServer(
            host: "127.0.0.1",
            port: 0,
            allowedHosts: allowedHosts,
            totalReadTimeoutMilliseconds: totalReadTimeoutMilliseconds,
            handler: handler)
        let task = Task {
            // A bind/listen failure must release the startup waiter so the test reports the error.
            defer { listening.signal() }
            try await server.run {
                listening.signal()
            }
        }

        await listening.wait()
        if server.listeningPort == nil {
            try await task.value
        }
        do {
            let port = try #require(server.listeningPort)
            try await body(port)
        } catch {
            server.stop()
            _ = try? await task.value
            throw error
        }
        server.stop()
        try await task.value
    }

    struct RawHTTPResponse {
        let statusLine: String
        let headers: [(String, String)]
        let body: String

        func headerValue(_ name: String) -> String? {
            self.headers.first { $0.0.lowercased() == name.lowercased() }?.1
        }

        func headerValues(_ name: String) -> [String] {
            self.headers.filter { $0.0.lowercased() == name.lowercased() }.map(\.1)
        }
    }

    enum RawHTTPExchangeError: Error {
        case connectFailed
        case sendFailed
        case malformedResponse
    }

    /// Writes `request` bytes over a fresh TCP connection and reads the raw response to EOF.
    /// Runs on a Dispatch thread so the blocking socket calls cannot starve the cooperative
    /// pool the server's accept loop and handler tasks run on.
    static func rawExchange(
        port: UInt16,
        request: String,
        afterRequest: @escaping @Sendable (Int32) throws -> Void = { _ in },
        beforeClose: @escaping @Sendable () -> Void = {}) async throws -> RawHTTPResponse
    {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result {
                    try Self.performRawExchange(
                        port: port, request: request, afterRequest: afterRequest, beforeClose: beforeClose)
                })
            }
        }
    }

    private static func performRawExchange(
        port: UInt16,
        request: String,
        afterRequest: (Int32) throws -> Void,
        beforeClose: () -> Void) throws -> RawHTTPResponse
    {
        #if canImport(Darwin)
        let streamType = SOCK_STREAM
        #else
        let streamType = Int32(SOCK_STREAM.rawValue)
        #endif
        let fd = socket(AF_INET, streamType, 0)
        guard fd >= 0 else { throw RawHTTPExchangeError.connectFailed }
        defer {
            beforeClose()
            close(fd)
        }

        var timeout = timeval(tv_sec: 60, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1 else {
            throw RawHTTPExchangeError.connectFailed
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                connect(fd, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw RawHTTPExchangeError.connectFailed }

        let requestData = Data(request.utf8)
        let sent = requestData.withUnsafeBytes { rawBuffer -> Int in
            guard let base = rawBuffer.baseAddress else { return -1 }
            var total = 0
            while total < requestData.count {
                let count = send(fd, base.advanced(by: total), requestData.count - total, 0)
                guard count > 0 else { return -1 }
                total += count
            }
            return total
        }
        guard sent == requestData.count else { throw RawHTTPExchangeError.sendFailed }
        try afterRequest(fd)

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let bufferSize = buffer.count
        while true {
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                recv(fd, rawBuffer.baseAddress, bufferSize, 0)
            }
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }

        return try Self.parseRawResponse(data)
    }

    private static func parseRawResponse(_ data: Data) throws -> RawHTTPResponse {
        guard let separator = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[..<separator.lowerBound], encoding: .utf8)
        else {
            throw RawHTTPExchangeError.malformedResponse
        }
        let body = String(data: data[separator.upperBound...], encoding: .utf8) ?? ""

        let lines = head.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else { throw RawHTTPExchangeError.malformedResponse }
        var headers: [(String, String)] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw RawHTTPExchangeError.malformedResponse }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers.append((name, value))
        }
        return RawHTTPResponse(statusLine: statusLine, headers: headers, body: body)
    }
}

// MARK: - Request body transport

extension CLIServeRawHTTPTests {
    @Test
    func `raw server delivers a complete POST body at the 64 KiB cap`() async throws {
        try await Self.withServer(handler: Self.bodySizeResponse, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "POST /api/v1/agents/register HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Content-Length: 65536\r\n\r\n" + String(repeating: "a", count: 65536))

            #expect(response.statusLine == "HTTP/1.1 200 OK")
            #expect(response.body == #"{"bytes":65536}"#)
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `raw server rejects an oversized POST from its head without requesting its body`() async throws {
        try await Self.withServer(handler: Self.bodySizeResponse, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "POST /api/v1/agents/register HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Content-Length: 65537\r\nExpect: 100-continue\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 413 Payload Too Large")
            try Self.expectTransportError(response, code: "payload-too-large")
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `raw server requires a POST content length before invoking its handler`() async throws {
        try await Self.withServer(handler: Self.bodySizeResponse, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "POST /api/v1/agents/register HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")

            #expect(response.statusLine == "HTTP/1.1 411 Length Required")
            try Self.expectTransportError(response, code: "length-required")
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `raw server sends one continue response before waiting for the POST body`() async throws {
        try await Self.withServer(handler: Self.bodySizeResponse, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "POST /api/v1/agents/register HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Content-Length: 12\r\nExpect: 100-continue\r\n\r\n",
                afterRequest: { fd in
                    #expect(try Self.readResponseHead(fd) == "HTTP/1.1 100 Continue\r\n\r\n")
                    try Self.sendBody("hello world!", to: fd)
                })

            #expect(response.statusLine == "HTTP/1.1 200 OK")
            #expect(response.body == #"{"bytes":12}"#)
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `raw server rejects a POST body cut short by the client`() async throws {
        try await Self.withServer(handler: Self.bodySizeResponse, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "POST /api/v1/agents/register HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Content-Length: 12\r\n\r\nshort",
                afterRequest: { fd in _ = shutdown(fd, Int32(SHUT_WR)) })

            #expect(response.statusLine == "HTTP/1.1 400 Bad Request")
            try Self.expectTransportError(response, code: "invalid-request")
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `raw server rejects a body paused beyond the five second idle limit`() async throws {
        try await Self.withServer(handler: Self.bodySizeResponse, body: { port in
            let response = try await Self.rawExchange(
                port: port,
                request: "POST /api/v1/agents/register HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                    + "Content-Length: 12\r\n\r\na",
                afterRequest: { _ in Thread.sleep(forTimeInterval: 6) })

            #expect(response.statusLine == "HTTP/1.1 400 Bad Request")
            try Self.expectTransportError(response, code: "invalid-request")
            Self.expectSecurityHeaders(response)
        })
    }

    @Test
    func `raw server applies the total read deadline to a continuously trickled body`() async throws {
        try await Self.withServer(
            totalReadTimeoutMilliseconds: 1500,
            handler: Self.bodySizeResponse,
            body: { port in
                let writer = BodyTrickler()
                let response = try await Self.rawExchange(
                    port: port,
                    request: "POST /api/v1/agents/register HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                        + "Content-Length: 65536\r\n\r\n",
                    afterRequest: { fd in writer.start(fd: fd) },
                    beforeClose: { writer.stop() })

                #expect(!writer.completedAllWrites)
                #expect(response.statusLine == "HTTP/1.1 400 Bad Request")
                try Self.expectTransportError(response, code: "invalid-request")
                Self.expectSecurityHeaders(response)
            })
    }

    private final class BodyTrickler: @unchecked Sendable {
        private let lock = NSLock()
        private let finished = DispatchGroup()
        private var stopped = false
        private var completed = false

        var completedAllWrites: Bool {
            self.lock.withLock { self.completed }
        }

        func start(fd: Int32) {
            self.finished.enter()
            Thread.detachNewThread { [self] in
                defer { self.finished.leave() }
                for _ in 0..<20 {
                    guard !self.lock.withLock({ self.stopped }) else { return }
                    do { try CLIServeRawHTTPTests.sendBody("a", to: fd) } catch { return }
                    Thread.sleep(forTimeInterval: 0.3)
                }
                self.lock.withLock { self.completed = true }
            }
        }

        func stop() {
            self.lock.withLock { self.stopped = true }
            #expect(self.finished.wait(timeout: .now() + 60) == .success)
        }
    }

    private static func bodySizeResponse(_ request: CLILocalHTTPRequest) async -> CLILocalHTTPResponse {
        CodexBarCLI.addingSecurityHeaders(CLILocalHTTPResponse(
            status: .ok,
            body: Data("{\"bytes\":\(request.body.count)}".utf8)))
    }

    private static func expectTransportError(_ response: RawHTTPResponse, code: String) throws {
        let error = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: Data(response.body.utf8))
        #expect(error.schemaVersion == 1)
        #expect(error.error == code)
        #expect(error.detail == nil)
        #expect(error.requiredScope == nil)
        #expect(error.retryAfter == nil)
    }

    private static func readResponseHead(_ fd: Int32) throws -> String {
        var data = Data()
        while data.count < 16384 {
            var byte: UInt8 = 0
            let count = recv(fd, &byte, 1, 0)
            guard count == 1 else { throw RawHTTPExchangeError.malformedResponse }
            data.append(byte)
            if data.suffix(4) == Data("\r\n\r\n".utf8) {
                return try #require(String(bytes: data, encoding: .utf8))
            }
        }
        throw RawHTTPExchangeError.malformedResponse
    }

    private static func sendBody(_ body: String, to fd: Int32) throws {
        #if canImport(Darwin)
        let flags: Int32 = 0
        #else
        let flags = Int32(MSG_NOSIGNAL)
        #endif
        let bytes = Array(body.utf8)
        let sent = bytes.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, flags) }
        guard sent == bytes.count else { throw RawHTTPExchangeError.sendFailed }
    }
}

private struct RawHTTPClock: AgentBarClock {
    func now() -> Date { Date(timeIntervalSince1970: 1000) }
}

final class ServeListeningSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var isSignaled = false

    func signal() {
        let continuation = self.lock.withLock {
            self.isSignaled = true
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume()
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let shouldResume = self.lock.withLock {
                guard !self.isSignaled else { return true }
                self.continuation = continuation
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }
}
