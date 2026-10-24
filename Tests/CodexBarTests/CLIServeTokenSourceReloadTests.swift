import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation
import Testing
@testable import CodexBarCLI
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct CLIServeTokenSourceReloadTests {
    @Test
    func `created store tokens authorize the next request and revocation returns 401`() async throws {
        let world = try TokenReloadWorld()
        defer { world.remove() }
        let runtime = try world.runtime()
        #expect(await world.request(world.envToken, runtime: runtime).status == .ok)
        let created = try await world.store.create(name: "fleet", scopes: [.read], now: world.clock.now())
        #expect(await world.request(created.rawToken, runtime: runtime).status == .ok)
        #expect(try await world.store.revoke(name: "fleet"))
        let refused = await world.request(created.rawToken, runtime: runtime)
        #expect(refused.status == .unauthorized)
        #expect(try JSONDecoder().decode(ErrorDTO.self, from: refused.body).error == "unauthorized")
        #expect(refused.extraHeaders.contains { $0.0 == "WWW-Authenticate" && $0.1.contains("invalid_token") })
    }

    @Test(arguments: ["corrupt", "mode", "deleted", "hardlink"])
    func `unsafe or missing store fails closed after startup while env remains usable`(change: String) async throws {
        let world = try TokenReloadWorld()
        defer { world.remove() }
        let created = try await world.store.create(name: "fleet", scopes: [.read], now: world.clock.now())
        let runtime = try world.runtime()
        #expect(await world.request(created.rawToken, runtime: runtime).status == .ok)
        switch change {
        case "corrupt": try Data("{secret-malformed".utf8).write(to: world.paths.apiTokens)
        case "mode": try #require(chmod(world.paths.apiTokens.path, 0o644) == 0)
        case "deleted": try FileManager.default.removeItem(at: world.paths.apiTokens)
        default:
            try FileManager.default.linkItem(
                at: world.paths.apiTokens, to: world.paths.root.appendingPathComponent("linked"))
        }
        #expect(await world.request(created.rawToken, runtime: runtime).status == .unauthorized)
        #expect(await world.request(world.envToken, runtime: runtime).status == .ok)
        if change == "mode" {
            let attributes = try FileManager.default.attributesOfItem(atPath: world.paths.apiTokens.path)
            #expect(attributes[.posixPermissions] as? Int == 0o644)
        }
    }

    @Test(arguments: [false, true])
    func `store name or digest collision cannot increase environment token scopes`(sameName: Bool) async throws {
        let world = try TokenReloadWorld()
        defer { world.remove() }
        _ = try await world.store.create(name: "seed", scopes: [.read], now: world.clock.now())
        let storeToken = sameName ? String(repeating: "s", count: 32) : world.envToken
        let record = APITokenRecord(
            name: sameName ? "env" : "operator",
            digest: SwiftCryptoTokenHasher().digest(of: storeToken),
            scopes: [.read, .accountsSwitch],
            createdAt: world.clock.now())
        try APITokenDocument(tokens: [record]).encode().write(to: world.paths.apiTokens)
        let source = try world.source()
        #expect(source.authorizer().authorize(authorizationHeader: "Bearer \(world.envToken)", requiring: .read)
            == .allowed(APIPrincipal(name: "env", scopes: [.read])))
        #expect(source.authorizer().authorize(
            authorizationHeader: "Bearer \(world.envToken)", requiring: .accountsSwitch)
            == .forbidden(principal: APIPrincipal(name: "env", scopes: [.read]), requiredScope: .accountsSwitch))
        let runtime = try world.runtime(source: source)
        #expect(await world.request(world.envToken, runtime: runtime).status == .ok)
        if sameName {
            #expect(await world.request(storeToken, runtime: runtime).status == .unauthorized)
        }
    }

    @Test
    func `a corrected store resumes authorization after corrupt data failed closed`() async throws {
        let world = try TokenReloadWorld()
        defer { world.remove() }
        let created = try await world.store.create(name: "fleet", scopes: [.read], now: world.clock.now())
        let saved = try Data(contentsOf: world.paths.apiTokens)
        let runtime = try world.runtime()
        #expect(await world.request(created.rawToken, runtime: runtime).status == .ok)
        try Data("{secret-malformed".utf8).write(to: world.paths.apiTokens)
        #expect(await world.request(created.rawToken, runtime: runtime).status == .unauthorized)
        try saved.write(to: world.paths.apiTokens)
        #expect(await world.request(created.rawToken, runtime: runtime).status == .ok)
    }

    @Test
    func `explicit token file equal to the store is loaded once and remains revocable`() async throws {
        let world = try TokenReloadWorld()
        defer { world.remove() }
        let created = try await world.store.create(name: "fleet", scopes: [.read], now: world.clock.now())
        let source = try world.source(tokenFile: world.paths.apiTokens.path, environment: [:])
        let runtime = try world.runtime(source: source)
        #expect(await world.request(created.rawToken, runtime: runtime).status == .ok)
        #expect(try await world.store.revoke(name: "fleet"))
        #expect(await world.request(created.rawToken, runtime: runtime).status == .unauthorized)
    }

    @Test(arguments: [false, true])
    func `explicit token file cannot bypass an unsafe store mode at startup`(uppercased: Bool) async throws {
        let world = try TokenReloadWorld()
        defer { world.remove() }
        let created = try await world.store.create(name: "fleet", scopes: [.read], now: world.clock.now())
        let tokenFile = uppercased
            ? world.paths.apiTokensDirectory.appendingPathComponent("TOKENS.JSON") : world.paths.apiTokens
        // This alias exists only on case-insensitive volumes; no second file is created by the fixture.
        if uppercased, !FileManager.default.fileExists(atPath: tokenFile.path) { return }
        try #require(chmod(world.paths.apiTokens.path, 0o400) == 0)
        let source = try world.source(tokenFile: tokenFile.path)
        let runtime = try world.runtime(source: source)
        #expect(await world.request(world.envToken, runtime: runtime).status == .ok)
        #expect(await world.request(created.rawToken, runtime: runtime).status == .unauthorized)
        let attributes = try FileManager.default.attributesOfItem(atPath: world.paths.apiTokens.path)
        #expect(attributes[.posixPermissions] as? Int == 0o400)
    }

    @Test
    func `store alone permits startup and no configured source refuses startup`() async throws {
        let world = try TokenReloadWorld()
        defer { world.remove() }
        #expect(throws: CLIServeTokenError.noTokenConfigured(legacyEnvPresent: false)) {
            try world.source(environment: [:])
        }
        let created = try await world.store.create(name: "fleet", scopes: [.read], now: world.clock.now())
        let runtime = try world.runtime(source: world.source(environment: [:]))
        #expect(await world.request(created.rawToken, runtime: runtime).status == .ok)
    }
}

private struct TokenReloadWorld {
    let paths: AgentBarStatePaths
    let store: FileAPITokenStore
    let clock = ServeTokenTestClock()
    let envToken = String(repeating: "e", count: 32)

    init() throws {
        self.paths = AgentBarStatePaths(root: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString))
        try FileManager.default.createDirectory(at: self.paths.root, withIntermediateDirectories: true)
        try #require(chmod(self.paths.root.path, 0o700) == 0)
        self.store = FileAPITokenStore(paths: self.paths, hasher: SwiftCryptoTokenHasher())
    }

    func source(tokenFile: String? = nil, environment: [String: String]? = nil) throws -> CLIServeTokenSource {
        try CodexBarCLI.resolveServeTokenSource(
            from: ParsedValues(positional: [], options: tokenFile.map { ["tokenFile": [$0]] } ?? [:], flags: []),
            environment: environment ?? ["AGENTBAR_SERVE_TOKEN": self.envToken],
            store: self.store,
            clock: self.clock)
    }

    func runtime(source: CLIServeTokenSource? = nil) throws -> ServeRuntime {
        try ServeRuntime(
            configStore: CodexBarConfigStore(fileURL: self.paths.root.appendingPathComponent("unused-config.json")),
            cache: CLIServeResponseCache(),
            providerOperations: CLIServeOperationCoordinator(),
            costOperations: CLIServeOperationCoordinator(),
            refreshInterval: 60,
            requestTimeout: 5,
            healthVersion: "test",
            authorizer: APIAuthorizer(records: [], hasher: SwiftCryptoTokenHasher()),
            tokenSource: source ?? self.source(),
            clock: self.clock)
    }

    func request(_ token: String, runtime: ServeRuntime) async -> CLILocalHTTPResponse {
        await CodexBarCLI.handleServeRequest(CLILocalHTTPRequest(
            method: "GET",
            target: "/health",
            host: "127.0.0.1",
            path: "/health",
            queryItems: [:],
            authorization: "Bearer \(token)"), runtime: runtime)
    }

    func remove() { try? FileManager.default.removeItem(at: self.paths.root) }
}
