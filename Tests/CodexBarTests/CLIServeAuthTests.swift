import AgentBarKit
import Commander
import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

/// Unit coverage for serve auth: option decoding, token resolution, startup
/// validation, and the scoped bearer-token gate with the CLI's SHA-256 hasher.
struct CLIServeAuthTests {
    @Test
    func `serve help documents dashboard token transport honestly`() {
        let serve = CodexBarCLI.serveHelp(version: "0.0.0")
        let root = CodexBarCLI.rootHelp(version: "0.0.0")

        #expect(serve.contains("--host <host>"))
        #expect(serve.contains("--dashboard-token <token>"))
        #expect(serve.contains("--allow-plain-http"))
        #expect(serve.contains("--web-ui"))
        #expect(serve.contains("GET /dashboard/v1/snapshot"))
        #expect(serve.contains("AGENTBAR_SERVE_TOKEN"))
        #expect(serve.contains("cleartext"))
        #expect(!serve.contains("never traverses the network"))
        #expect(root.contains("--dashboard-token <token>"))
        #expect(root.contains("--allow-plain-http"))
        #expect(root.contains("--web-ui"))
    }

    @Test
    func `serve host option parses and normalizes`() {
        #expect(CodexBarCLI.decodeServeHost(from: ParsedValues(
            positional: [],
            options: [:],
            flags: [])) == "127.0.0.1")
        #expect(CodexBarCLI.decodeServeHost(from: ParsedValues(
            positional: [],
            options: ["host": ["0.0.0.0"]],
            flags: [])) == "0.0.0.0")
        #expect(CodexBarCLI.decodeServeHost(from: ParsedValues(
            positional: [],
            options: ["host": ["  "]],
            flags: [])) == nil)
        #expect(CodexBarCLI.decodeServeHost(from: ParsedValues(
            positional: [],
            options: ["host": ["::1"]],
            flags: [])) == nil)
        #expect(CodexBarCLI.decodeServeHost(from: ParsedValues(
            positional: [],
            options: ["host": ["dashboard.local"]],
            flags: [])) == nil)
        #expect(CodexBarCLI.decodeServeHost(from: ParsedValues(
            positional: [],
            options: ["host": ["256.1.1.1"]],
            flags: [])) == nil)

        #expect(CLIServeSecurity.bindHost("localhost") == "127.0.0.1")
        #expect(CLIServeSecurity.bindHost(" LOCALHOST ") == "127.0.0.1")
        #expect(CLIServeSecurity.bindHost("0.0.0.0") == "0.0.0.0")
        #expect(CLIServeSecurity.bindHost("192.168.1.10") == "192.168.1.10")
        #expect(CLIServeSecurity.isSupportedIPv4BindHost("127.0.0.1"))
        #expect(CLIServeSecurity.isSupportedIPv4BindHost("0.0.0.0"))
        #expect(!CLIServeSecurity.isSupportedIPv4BindHost("::1"))
        #expect(!CLIServeSecurity.isSupportedIPv4BindHost("01.2.3.4"))

        #expect(CLIServeSecurity.isLoopbackHost("127.0.0.1"))
        #expect(CLIServeSecurity.isLoopbackHost("127.1.2.3"))
        #expect(CLIServeSecurity.isLoopbackHost("localhost"))
        #expect(CLIServeSecurity.isLoopbackHost("::1"))
        #expect(!CLIServeSecurity.isLoopbackHost("0.0.0.0"))
        #expect(!CLIServeSecurity.isLoopbackHost("192.168.1.10"))

        #expect(CLIServeSecurity.allowedHosts(forBindHost: "127.0.0.1") == .loopbackOnly)
        #expect(CLIServeSecurity.allowedHosts(forBindHost: "127.0.0.2") == .loopbackAnd(["127.0.0.2"]))
        #expect(CLIServeSecurity.allowedHosts(forBindHost: "0.0.0.0") == .any)
        #expect(CLIServeSecurity.allowedHosts(forBindHost: "192.168.1.10")
            == .loopbackAnd(["192.168.1.10"]))
    }

    @Test
    func `serve flags parse through the real commander signature`() throws {
        // Guards the ParsedValues key contract: keys are property names, so a
        // mismatch between --allow-plain-http and its decode key would silently
        // drop the flag. Parse real argv instead of hand-building ParsedValues.
        let parser = CommandParser(signature: CommandSignature.describe(ServeOptions()))
        let values = try parser.parse(arguments: [
            "--host", "0.0.0.0",
            "--dashboard-token", "secret",
            "--allow-plain-http",
            "--web-ui",
        ])
        let defaults = try parser.parse(arguments: [])

        #expect(CodexBarCLI.decodeServeHost(from: values) == "0.0.0.0")
        #expect(CodexBarCLI.decodeServeAllowPlainHTTP(from: values))
        #expect(CodexBarCLI.decodeServeWebUI(from: values))
        #expect(CodexBarCLI.resolveDashboardToken(from: values, environment: [:]) == .token("secret"))
        #expect(CodexBarCLI.decodeServeHost(from: defaults) == "127.0.0.1")
        #expect(!CodexBarCLI.decodeServeAllowPlainHTTP(from: defaults))
        #expect(!CodexBarCLI.decodeServeWebUI(from: defaults))
        #expect(CodexBarCLI.resolveDashboardToken(from: defaults, environment: [:]) == .absent)
    }

    @Test
    func `dashboard token resolution prefers the environment and rejects blanks`() {
        let flagValues = ParsedValues(
            positional: [],
            options: ["dashboardBearer": [" flag-token "]],
            flags: [])
        let emptyValues = ParsedValues(positional: [], options: [:], flags: [])
        let envOverride = Dictionary(uniqueKeysWithValues: [
            (CodexBarCLI.dashboardTokenEnvironmentVariable, "ENV_VALUE"),
        ])

        #expect(CodexBarCLI.resolveDashboardToken(
            from: emptyValues,
            environment: [:]) == .absent)
        #expect(CodexBarCLI.resolveDashboardToken(
            from: flagValues,
            environment: [:]) == .token("flag-token"))
        #expect(CodexBarCLI.resolveDashboardToken(
            from: flagValues,
            environment: envOverride) == .token("ENV_VALUE"))
        #expect(CodexBarCLI.resolveDashboardToken(
            from: emptyValues,
            environment: ["AGENTBAR_SERVE_TOKEN": "  "])
            == .empty(source: "AGENTBAR_SERVE_TOKEN"))
        #expect(CodexBarCLI.resolveDashboardToken(
            from: ParsedValues(positional: [], options: ["dashboardBearer": [""]], flags: []),
            environment: [:]) == .empty(source: "--dashboard-token"))
    }

    @Test
    func `serve startup validation enforces the token and plain-http matrix`() {
        // Loopback binds require a token, regardless of the plain-HTTP acceptance flag.
        #expect(CodexBarCLI.validateServeStartup(
            host: "127.0.0.1",
            hasConfiguredBearer: false,
            allowPlainHTTP: false) == .missingDashboardToken(host: "127.0.0.1"))
        #expect(CodexBarCLI.validateServeStartup(
            host: "localhost",
            hasConfiguredBearer: false,
            allowPlainHTTP: true) == .missingDashboardToken(host: "localhost"))
        #expect(CodexBarCLI.validateServeStartup(
            host: "127.0.0.1",
            hasConfiguredBearer: true,
            allowPlainHTTP: false) == nil)

        // Non-loopback without a token always errors.
        #expect(CodexBarCLI.validateServeStartup(
            host: "0.0.0.0",
            hasConfiguredBearer: false,
            allowPlainHTTP: false) == .missingDashboardToken(host: "0.0.0.0"))
        #expect(CodexBarCLI.validateServeStartup(
            host: "192.168.1.10",
            hasConfiguredBearer: false,
            allowPlainHTTP: true) == .missingDashboardToken(host: "192.168.1.10"))

        // Non-loopback with a token requires the explicit plain-HTTP acceptance.
        #expect(CodexBarCLI.validateServeStartup(
            host: "0.0.0.0",
            hasConfiguredBearer: true,
            allowPlainHTTP: false) == .plainHTTPNotAccepted(host: "0.0.0.0"))
        #expect(CodexBarCLI.validateServeStartup(
            host: "0.0.0.0",
            hasConfiguredBearer: true,
            allowPlainHTTP: true) == nil)
    }

    @Test(arguments: ["env", "dashboard-token"])
    func `startup token records grant only read scope`(name: String) {
        let authorizer = CodexBarCLI.makeServeAuthorizer(bearer: "secret", name: name)
        let principal = APIPrincipal(name: name, scopes: [.read])
        for scope in APIScope.allCases {
            let expected: APIAuthDecision = scope == .read
                ? .allowed(principal) : .forbidden(principal: principal, requiredScope: scope)
            #expect(authorizer.authorize(authorizationHeader: "Bearer secret", requiring: scope) == expected)
        }
    }

    @Test
    func `serve authorizer uses SHA256 digests and fails closed`() {
        let auth = makeServeTestAuthorizer(token: "secret")
        let unconfigured = makeServeTestAuthorizer(token: nil)
        let principal = APIPrincipal(name: "fixture", scopes: [.read])

        #expect(auth.isConfigured)
        #expect(!unconfigured.isConfigured)
        #expect(auth.authorize(authorizationHeader: "Bearer secret", requiring: .read) == .allowed(principal))
        #expect(auth.authorize(authorizationHeader: "  bearer secret ", requiring: .read) == .allowed(principal))
        #expect(auth.authorize(authorizationHeader: "Bearer wrong", requiring: .read) == .unauthenticated(.invalid))
        #expect(auth.authorize(authorizationHeader: "Bearer secret-longer", requiring: .read)
            == .unauthenticated(.invalid))
        #expect(auth.authorize(authorizationHeader: "secret", requiring: .read) == .unauthenticated(.malformed))
        #expect(auth.authorize(authorizationHeader: nil, requiring: .read) == .unauthenticated(.missing))
        // Query strings never carry credentials.
        let queryRequest = CLILocalHTTPRequest(
            method: "GET",
            target: "/dashboard/v1/snapshot?token=secret",
            host: "localhost",
            path: "/dashboard/v1/snapshot",
            queryItems: ["token": "secret"],
            authorization: nil)
        #expect(auth.authorize(authorizationHeader: queryRequest.authorization, requiring: .read)
            == .unauthenticated(.missing))
        #expect(unconfigured.authorize(authorizationHeader: "Bearer secret", requiring: .read)
            == .unauthenticated(.notConfigured))

        #expect(APIAuthorizer.bearerToken(from: "Bearer abc") == "abc")
        #expect(APIAuthorizer.bearerToken(from: "Bearer   ") == nil)
        #expect(APIAuthorizer.bearerToken(from: "Basic abc") == nil)
        #expect(APIAuthorizer.bearerToken(from: nil) == nil)

        let hasher = SwiftCryptoTokenHasher()
        #expect(hasher.digest(of: "abc") == APITokenDigest(
            hex: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        #expect(hasher.digest(of: "abc") != hasher.digest(of: "abd"))
        #expect(hasher.digest(of: "abc") != hasher.digest(of: "ab"))
        #expect(hasher.digest(of: "").bytes.count == 32)
    }

    @Test
    func `adding no-store preserves an existing cache-control header`() {
        let plain = CLILocalHTTPResponse(status: .ok, body: Data("[]".utf8))
        let declared = CLILocalHTTPResponse(
            status: .ok,
            body: Data("[]".utf8),
            extraHeaders: [("Cache-Control", "no-store")])

        let annotated = CodexBarCLI.addingNoStore(plain)
        let untouched = CodexBarCLI.addingNoStore(declared)

        #expect(annotated.extraHeaders.contains { $0 == ("Cache-Control", "no-store") })
        #expect(untouched.extraHeaders.count == 1)
        #expect(CodexBarCLI.addingNoStore(annotated).extraHeaders.count == 1)
    }

    @Test
    func `unauthorized response advertises bearer challenge and no-store`() {
        let response = CodexBarCLI.serveUnauthorizedResponse()

        #expect(response.status == .unauthorized)
        #expect(response.extraHeaders.contains { $0 == ("WWW-Authenticate", "Bearer") })
        #expect(response.extraHeaders.contains { $0 == ("Cache-Control", "no-store") })
        let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any]
        #expect(object?["schemaVersion"] as? Int == 1)
        #expect(object?["error"] as? String == "unauthorized")
    }
}
