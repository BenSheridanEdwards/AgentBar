import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct CLIServeScopeGateTests {
    private static let dataPaths = [
        "/health", "/accounts", "/accounts/x", "/usage", "/cost", "/dashboard/v1/snapshot",
    ]
    private static let token = String(repeating: "s", count: 32)
    private static let invalidToken = String(repeating: "w", count: 32)
    private static let now = Date(timeIntervalSince1970: 1000)

    @Test
    func `serve help explains authenticated web assets and planned browser access`() {
        let help = CodexBarCLI.serveHelp(version: "0.0.0-test")
        #expect(help.contains("require a bearer token with read scope"))
        #expect(help.contains("anonymous requests get 401"))
        #expect(help.contains("plain browser tab"))
        #expect(help.contains("Preferences"))
        #expect(help.contains("never a token in the URL"))
        #expect(!help.contains("without auth"))
        #expect(!help.contains("browser-entered token"))
    }

    @Test(arguments: CLIServeScopeGateTests.dataPaths)
    func `every data route rejects missing malformed and invalid tokens before reading config`(
        path: String) async throws
    {
        try await Self.withRuntime(rawConfigJSON: "{not json") { runtime, fileManager in
            let headers: [String?] = [nil, "Basic secret", "Bearer ", "Bearer \(Self.invalidToken)"]
            for header in headers {
                let response = await Self.request(path, authorization: header, runtime: runtime)

                #expect(response.status == .unauthorized)
                #expect(Self.header("Cache-Control", in: response) == "no-store")
                let challenge = header == "Bearer \(Self.invalidToken)" ? "Bearer error=\"invalid_token\"" : "Bearer"
                #expect(Self.header("WWW-Authenticate", in: response) == challenge)
                let error = try JSONDecoder().decode(ErrorDTO.self, from: response.body)
                #expect(error == ErrorDTO(error: "unauthorized"))
                #expect(fileManager.configChecks == 0)
            }
        }
    }

    @Test(arguments: CLIServeScopeGateTests.dataPaths)
    func `a read token reaches every data route and keeps its normal response`(path: String) async throws {
        try await Self.withRuntime { runtime, fileManager in
            let response = await Self.request(path, authorization: "Bearer \(Self.token)", runtime: runtime)
            // No providers are enabled, so cost is forbidden and x is an unknown account.
            let expectedStatus = path == "/cost" ? 403 : (path == "/accounts/x" ? 404 : 200)
            #expect(response.status.code == expectedStatus)
            #expect(Self.header("WWW-Authenticate", in: response) == nil)
            #expect(path == "/health" || fileManager.configChecks > 0)

            // Reuse the runtime after an authorized request to cover populated response caches too.
            let unauthorized = await Self.request(path, runtime: runtime)
            #expect(unauthorized.status == .unauthorized)
            #expect(Self.header("Cache-Control", in: unauthorized) == "no-store")
        }
    }

    @Test(arguments: CLIServeScopeGateTests.dataPaths)
    func `an empty authorizer fails closed even with a bearer`(path: String) async throws {
        let authorizer = APIAuthorizer(records: [], hasher: SwiftCryptoTokenHasher())
        try await Self.withRuntime(authorizer: authorizer, rawConfigJSON: "{not json") { runtime, fileManager in
            let response = await Self.request(path, authorization: "Bearer \(Self.token)", runtime: runtime)

            #expect(response.status == .unauthorized)
            #expect(Self.header("WWW-Authenticate", in: response) == "Bearer")
            #expect(Self.header("Cache-Control", in: response) == "no-store")
            let error = try JSONDecoder().decode(ErrorDTO.self, from: response.body)
            #expect(error == ErrorDTO(error: "unauthorized"))
            #expect(fileManager.configChecks == 0)
        }
    }

    @Test(arguments: CLIServeScopeGateTests.dataPaths)
    func `expired tokens return invalid token before scope and config checks`(path: String) async throws {
        for expiry in [Self.now.addingTimeInterval(-1), Self.now] {
            let authorizer = Self.authorizer(scopes: [], expiresAt: expiry)
            try await Self.withRuntime(authorizer: authorizer, rawConfigJSON: "{not json") { runtime, fileManager in
                let response = await Self.request(path, authorization: "Bearer \(Self.token)", runtime: runtime)

                #expect(response.status == .unauthorized)
                #expect(Self.header("WWW-Authenticate", in: response) == "Bearer error=\"invalid_token\"")
                #expect(Self.header("Cache-Control", in: response) == "no-store")
                let error = try JSONDecoder().decode(ErrorDTO.self, from: response.body)
                #expect(error == ErrorDTO(error: "unauthorized"))
                #expect(fileManager.configChecks == 0)
            }
        }
    }

    @Test(arguments: CLIServeScopeGateTests.dataPaths)
    func `other scopes cannot substitute for read on any data route`(path: String) async throws {
        for scope in [APIScope.accountsSwitch, .agentsWrite, .peer] {
            try await Self.withRuntime(
                authorizer: Self.authorizer(scopes: [scope]),
                rawConfigJSON: "{not json")
            { runtime, fileManager in
                let response = await Self.request(path, authorization: "Bearer \(Self.token)", runtime: runtime)

                #expect(response.status == .forbidden)
                #expect(Self.header("Cache-Control", in: response) == "no-store")
                #expect(Self.header("WWW-Authenticate", in: response) == nil)
                let error = try JSONDecoder().decode(ErrorDTO.self, from: response.body)
                #expect(error == ErrorDTO(
                    error: "insufficient-scope",
                    requiredScope: "read"))
                #expect(fileManager.configChecks == 0)
            }
        }
    }

    @Test(arguments: CLIServeScopeGateTests.dataPaths)
    func `query tokens never authorize data routes`(path: String) async throws {
        try await Self.withRuntime(rawConfigJSON: "{not json") { runtime, fileManager in
            let response = await Self.request(
                path,
                queryItems: ["token": "secret", "access_token": "secret"],
                runtime: runtime)

            #expect(response.status == .unauthorized)
            #expect(Self.header("WWW-Authenticate", in: response) == "Bearer")
            #expect(Self.header("Cache-Control", in: response) == "no-store")
            #expect(fileManager.configChecks == 0)
        }
    }

    @Test(arguments: ["/", "/icons/ProviderIcon-claude.svg"])
    func `static web routes are disabled by default and require read when enabled`(path: String) async throws {
        try await Self.withRuntime(rawConfigJSON: "{not json") { runtime, fileManager in
            for authorization in [nil, "Bearer \(Self.token)"] {
                let response = await Self.request(path, authorization: authorization, runtime: runtime)
                #expect(response.status == .notFound)
                #expect(Self.header("WWW-Authenticate", in: response) == nil)
                #expect(fileManager.configChecks == 0)
            }
        }
        try await Self.withRuntime(webUIEnabled: true, rawConfigJSON: "{not json") { runtime, fileManager in
            let anonymous = await Self.request(path, runtime: runtime)
            try Self.expectUnauthorizedStaticResponse(anonymous)
            let response = await Self.request(path, authorization: "Bearer \(Self.token)", runtime: runtime)
            #expect(response.status == .ok)
            #expect(response.contentType == (path == "/" ? "text/html; charset=utf-8" : "image/svg+xml"))
            #expect(!response.body.isEmpty)
            #expect(Self.header("WWW-Authenticate", in: response) == nil)
            #expect(Self.header("Cache-Control", in: response) == "no-store")
            if path == "/" {
                #expect(Self.header("Content-Security-Policy", in: response) == CLIServeWebUI.contentSecurityPolicy)
                #expect(Self.header("Cross-Origin-Opener-Policy", in: response) == "same-origin")
            }
            #expect(fileManager.configChecks == 0)
        }
        try await Self.withRuntime(
            authorizer: Self.authorizer(scopes: [.agentsWrite]), webUIEnabled: true, rawConfigJSON: "{not json")
        { runtime, fileManager in
            let response = await Self.request(path, authorization: "Bearer \(Self.token)", runtime: runtime)
            #expect(response.status == .forbidden)
            let error = try JSONDecoder().decode(ErrorDTO.self, from: response.body)
            #expect(error == ErrorDTO(error: "insufficient-scope", requiredScope: "read"))
            #expect(fileManager.configChecks == 0)
        }
    }

    @Test(arguments: ["/", "/icons/ProviderIcon-claude.svg"])
    func `valid tokens in URL queries never authorize enabled web routes`(path: String) async throws {
        try await Self.withRuntime(webUIEnabled: true, rawConfigJSON: "{not json") { runtime, fileManager in
            for name in ["token", "access_token"] {
                let raw = "GET \(path)?\(name)=\(Self.token) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
                let request = try CLILocalHTTPRequest.parse(Data(raw.utf8)).get()
                let response = await CodexBarCLI.handleServeRequest(request, runtime: runtime)

                try Self.expectUnauthorizedStaticResponse(response)
                let body = try #require(String(bytes: response.body, encoding: .utf8))
                #expect(!body.contains(Self.token))
                #expect(fileManager.configChecks == 0)
            }
        }
    }

    @Test(arguments: ["/health", "/", "/icons/ProviderIcon-claude.svg"])
    func `health and disabled web routes serialize no-store with and without valid auth`(path: String) async throws {
        try await Self.withRuntime(rawConfigJSON: "{not json") { runtime, fileManager in
            let headers: [String?] = [nil, "Bearer \(Self.invalidToken)", "Bearer \(Self.token)"]
            for header in headers {
                let response = await Self.request(path, authorization: header, runtime: runtime)
                let expectedStatus: CLIHTTPStatus = path == "/health"
                    ? (header == "Bearer \(Self.token)" ? .ok : .unauthorized)
                    : .notFound
                #expect(response.status == expectedStatus)
                #expect(Self.header("Cache-Control", in: response) == "no-store")
                let serialized = try #require(String(bytes: response.serialized, encoding: .utf8))
                let serializedHeaders = serialized
                    .components(separatedBy: "\r\n\r\n")[0]
                    .components(separatedBy: "\r\n")
                #expect(serializedHeaders.filter { $0 == "Cache-Control: no-store" }.count == 1)
                #expect(fileManager.configChecks == 0)
            }
        }
    }

    private static func expectUnauthorizedStaticResponse(_ response: CLILocalHTTPResponse) throws {
        #expect(response.status == .unauthorized)
        #expect(response.contentType == "application/json; charset=utf-8")
        #expect(self.header("WWW-Authenticate", in: response) == "Bearer")
        #expect(self.header("Cache-Control", in: response) == "no-store")
        let error = try JSONDecoder().decode(ErrorDTO.self, from: response.body)
        #expect(error == ErrorDTO(error: "unauthorized"))
        let object = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        #expect(Set(object.keys) == ["schemaVersion", "error"])
        let body = try #require(String(bytes: response.body, encoding: .utf8)).lowercased()
        #expect(!body.contains("<html"))
        #expect(!body.contains("<svg"))
    }

    private static func authorizer(scopes: Set<APIScope>, expiresAt: Date? = nil) -> APIAuthorizer {
        let hasher = SwiftCryptoTokenHasher()
        return APIAuthorizer(
            records: [APITokenRecord(
                name: "test",
                digest: hasher.digest(of: self.token),
                scopes: scopes,
                createdAt: self.now.addingTimeInterval(-100),
                expiresAt: expiresAt)],
            hasher: hasher,
            clock: ScopeGateClock(date: self.now))
    }

    private static func request(
        _ path: String,
        authorization: String? = nil,
        queryItems: [String: String] = [:],
        runtime: ServeRuntime) async -> CLILocalHTTPResponse
    {
        await CodexBarCLI.handleServeRequest(CLILocalHTTPRequest(
            method: "GET",
            target: path,
            host: "127.0.0.1",
            path: path,
            queryItems: queryItems,
            authorization: authorization), runtime: runtime)
    }

    private static func header(_ name: String, in response: CLILocalHTTPResponse) -> String? {
        response.extraHeaders.first { $0.0.lowercased() == name.lowercased() }?.1
    }

    private static func withRuntime(
        authorizer: APIAuthorizer? = nil,
        webUIEnabled: Bool = false,
        rawConfigJSON: String? = nil,
        body: (ServeRuntime, ScopeGateConfigFileManager) async throws -> Void) async throws
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configURL = directory.appendingPathComponent("config.json")
        let store = CodexBarConfigStore(fileURL: configURL)
        try store.save(CodexBarConfig(providers: UsageProvider.allCases.map {
            ProviderConfig(id: $0.instanceID, enabled: false)
        }))
        if let rawConfigJSON {
            try Data(rawConfigJSON.utf8).write(to: configURL)
        }
        let fileManager = ScopeGateConfigFileManager(configPath: configURL.path)
        let runtime = ServeRuntime(
            configStore: CodexBarConfigStore(fileURL: configURL, fileManager: fileManager),
            cache: CLIServeResponseCache(),
            providerOperations: CLIServeOperationCoordinator(),
            costOperations: CLIServeOperationCoordinator(),
            refreshInterval: 60,
            requestTimeout: 5,
            healthVersion: "0.0.0-test",
            authorizer: authorizer ?? self.authorizer(scopes: [.read]),
            webUIEnabled: webUIEnabled)
        try await body(runtime, fileManager)
    }
}

private struct ScopeGateClock: AgentBarClock {
    let date: Date
    func now() -> Date { self.date }
}

private final class ScopeGateConfigFileManager: FileManager, @unchecked Sendable {
    private let configPath: String
    private let lock = NSLock()
    private var checks = 0

    init(configPath: String) {
        self.configPath = configPath
        super.init()
    }

    var configChecks: Int {
        self.lock.withLock { self.checks }
    }

    override func fileExists(atPath path: String) -> Bool {
        self.lock.withLock { self.checks += 1 }
        guard path == self.configPath else { return false }
        return FileManager.default.fileExists(atPath: path)
    }
}
