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
        #expect(serve.contains("default --host tailscale"))
        #expect(serve.contains("--allowed-host <name> ..."))
        #expect(serve.contains("--token-file <path>"))
        #expect(!serve.contains("--dashboard-token"))
        #expect(serve.contains("--allow-plain-http"))
        #expect(serve.contains("--web-ui"))
        #expect(serve.contains("GET /dashboard/v1/snapshot"))
        #expect(serve.contains("AGENTBAR_SERVE_TOKEN"))
        #expect(serve.contains("Transport is plain HTTP"))
        #expect(serve.contains("Tailscale encrypts the link"))
        #expect(serve.contains("--allow-plain-http is deprecated and has no effect"))
        #expect(!serve.contains("--host 0.0.0.0"))
        #expect(!serve.contains("never traverses the network"))
        #expect(root.contains("--token-file <path>"))
        #expect(!root.contains("--dashboard-token"))
        #expect(root.contains("--allow-plain-http"))
        #expect(root.contains("--allowed-host <name> ..."))
        #expect(root.contains("--web-ui"))
    }

    @Test
    func `serve host option parses and normalizes`() {
        #expect(CodexBarCLI.decodeServeHost(from: ParsedValues(
            positional: [],
            options: [:],
            flags: [])) == "tailscale")
        // Syntax decoding does not authorize a bind; the bind policy rejects wildcards.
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
        #expect(!CLIServeSecurity.isLoopbackHost("::1"))
        #expect(!CLIServeSecurity.isLoopbackHost("127.0.0.1.evil"))
        #expect(!CLIServeSecurity.isLoopbackHost("127.01.0.1"))
        #expect(!CLIServeSecurity.isLoopbackHost("0.0.0.0"))
        #expect(!CLIServeSecurity.isLoopbackHost("192.168.1.10"))

        #expect(CLIServeSecurity.allowedHosts(forBindHost: "127.0.0.1") == .loopbackOnly)
        #expect(CLIServeSecurity.allowedHosts(forBindHost: "127.0.0.2") == .loopbackOnly)
        #expect(CLIServeSecurity.allowedHosts(forBindHost: "0.0.0.0") == .loopbackOnly)
        #expect(CLIServeSecurity.allowedHosts(forBindHost: "192.168.1.10") == .loopbackOnly)
        #expect(CLIServeSecurity.allowedHosts(forBindHost: "100.64.0.1") == .loopbackAnd(["100.64.0.1"]))
    }

    @Test
    func `serve flags parse through the real commander signature`() throws {
        // Guards the ParsedValues key contract: keys are property names, so a
        // mismatch between --allow-plain-http and its decode key would silently
        // drop the flag. Parse real argv instead of hand-building ParsedValues.
        let parser = CommandParser(signature: CommandSignature.describe(ServeOptions()))
        let values = try parser.parse(arguments: [
            "--host", "100.64.0.1",
            "--dashboard-token", "secret",
            "--allow-plain-http",
            "--web-ui",
        ])
        let defaults = try parser.parse(arguments: [])

        #expect(CodexBarCLI.decodeServeHost(from: values) == "100.64.0.1")
        #expect(CodexBarCLI.decodeServeAllowPlainHTTP(from: values))
        #expect(CodexBarCLI.decodeServeWebUI(from: values))
        #expect(throws: CLIServeTokenError.argvTokenRejected) {
            try CodexBarCLI.resolveServeTokens(from: values, environment: [:])
        }
        #expect(CodexBarCLI.decodeServeHost(from: defaults) == "tailscale")
        #expect(!CodexBarCLI.decodeServeAllowPlainHTTP(from: defaults))
        #expect(!CodexBarCLI.decodeServeWebUI(from: defaults))
        #expect(throws: CLIServeTokenError.noTokenConfigured(legacyEnvPresent: false)) {
            try CodexBarCLI.resolveServeTokens(from: defaults, environment: [:])
        }
    }

    @Test(arguments: ["tailscale", "127.0.0.1", "localhost", "100.64.0.1", "0.0.0.0", "192.168.1.10"], [false, true])
    func `serve startup requires tokens regardless of host or plain-http flag`(
        host: String,
        allowPlainHTTP: Bool) throws
    {
        let values = ParsedValues(
            positional: [],
            options: ["host": [host]],
            flags: allowPlainHTTP ? ["allowPlainHTTP"] : [])

        #expect(throws: CLIServeTokenError.noTokenConfigured(legacyEnvPresent: false)) {
            try CodexBarCLI.resolveServeTokens(from: values, environment: [:])
        }
        let records = try CodexBarCLI.resolveServeTokens(
            from: values,
            environment: [ProductIdentity.serveTokenEnvironmentKey: String(repeating: "a", count: 32)])
        #expect(records.count == 1)
        #expect(records.first?.scopes == [.read])

        // The compatibility flag can no longer authorize a wildcard or LAN bind,
        // even when token resolution succeeded.
        if host == "0.0.0.0" || host == "192.168.1.10" {
            #expect(throws: CLIServeBindPolicy.Error.refusedHost(host)) {
                try CodexBarCLI.resolveServeBind(from: values, interfaceAddresses: { [] })
            }
        }
    }

    @Test(arguments: ["env", "token-file"])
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
