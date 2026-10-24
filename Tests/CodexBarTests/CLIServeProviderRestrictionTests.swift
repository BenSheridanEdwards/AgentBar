import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct CLIServeProviderRestrictionTests {
    private static let paths = ["/usage", "/cost", "/dashboard/v1/snapshot"]

    @Test(arguments: ["claude", "all", "both"])
    func `provider selections contain only enabled providers`(query: String) throws {
        let expected: Set<UsageProvider> = query == "claude" ? [.claude] : [.claude, .codex]
        let selection = try CodexBarCLI.serveProviderSelection(rawProvider: query, config: Self.config())
        let dashboard = try CodexBarCLI.dashboardSnapshotProviders(query, config: Self.config())

        #expect(Set(selection.asList) == expected)
        #expect(try Set(#require(dashboard)) == expected)
    }

    @Test(arguments: ["all", "both"])
    func `aggregate selections exclude a disabled primary provider`(query: String) throws {
        let config = Self.config(enabled: [.claude])
        let selection = try CodexBarCLI.serveProviderSelection(rawProvider: query, config: config)
        let dashboard = try CodexBarCLI.dashboardSnapshotProviders(query, config: config)

        #expect(selection.asList == [.claude])
        #expect(dashboard == [.claude])
    }

    @Test
    func `disabled explicit selections are rejected by both selection helpers`() {
        #expect(throws: (any Error).self) {
            try CodexBarCLI.serveProviderSelection(rawProvider: "gemini", config: Self.config())
        }
        #expect(throws: (any Error).self) {
            try CodexBarCLI.dashboardSnapshotProviders("gemini", config: Self.config())
        }
    }

    @Test(arguments: ["all", "both"])
    func `aggregate selections are rejected when none of their providers are enabled`(query: String) {
        let config = Self.config(enabled: [])
        #expect(throws: (any Error).self) {
            try CodexBarCLI.serveProviderSelection(rawProvider: query, config: config)
        }
        #expect(throws: (any Error).self) {
            try CodexBarCLI.dashboardSnapshotProviders(query, config: config)
        }
    }

    @Test
    func `an absent provider selects enabled providers and supports an empty configuration`() throws {
        let selected = try CodexBarCLI.serveProviderSelection(rawProvider: nil, config: Self.config())
        #expect(Set(selected.asList) == [.claude, .codex])
        let empty = try CodexBarCLI.serveProviderSelection(rawProvider: nil, config: Self.config(enabled: []))
        #expect(empty.asList.isEmpty)
    }

    @Test(arguments: CLIServeProviderRestrictionTests.paths)
    func `disabled providers return forbidden before a cached response can be reused`(path: String) async throws {
        try await Self.withRuntime { runtime in
            try await Self.seedResponse(path: path, provider: "gemini", runtime: runtime)
            let response = await Self.request(path: path, provider: "gemini", runtime: runtime)

            #expect(response.status == .forbidden)
            #expect(response.extraHeaders.contains { $0.0 == "Cache-Control" && $0.1 == "no-store" })
            let object = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: String])
            #expect(object == ["error": "provider not enabled"])
        }
    }

    @Test(arguments: CLIServeProviderRestrictionTests.paths, ["claude", "all", "both"])
    func `enabled provider requests retain successful cached responses`(path: String, query: String) async throws {
        try await Self.withRuntime { runtime in
            let body = try await Self.seedResponse(path: path, provider: query, runtime: runtime)
            let response = await Self.request(path: path, provider: query, runtime: runtime)

            #expect(response.status == .ok)
            #expect(response.body == body)
            #expect(response.extraHeaders.contains { $0.0 == "Cache-Control" && $0.1 == "no-store" })
        }
    }

    @Test(arguments: ["claude", "all", "both", "gemini"])
    func `dashboard shells enforce the same provider boundary without fetching`(query: String) async throws {
        try await Self.withRuntime { runtime in
            let response = await Self.request(
                path: "/dashboard/v1/snapshot", provider: query, detail: "shell", runtime: runtime)
            if query == "gemini" {
                #expect(response.status == .forbidden)
                return
            }
            #expect(response.status == .ok)
            let object = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
            let rows = try #require(object["providers"] as? [[String: Any]])
            let expected: Set<String> = query == "claude" ? ["claude"] : ["claude", "codex"]
            #expect(Set(rows.compactMap { $0["id"] as? String }) == expected)
            #expect(rows.allSatisfy { $0["enabled"] as? Bool == true })
        }
    }

    @Test(arguments: CLIServeProviderRestrictionTests.paths)
    func `unknown providers remain bad requests rather than disabled providers`(path: String) async throws {
        try await Self.withRuntime { runtime in
            let response = await Self.request(path: path, provider: "unknown-provider", runtime: runtime)
            #expect(response.status == .badRequest)
        }
    }

    private static func config(enabled: Set<UsageProvider> = [.claude, .codex]) -> CodexBarConfig {
        CodexBarConfig(providers: UsageProvider.allCases.map {
            ProviderConfig(id: $0.instanceID, enabled: enabled.contains($0))
        })
    }

    private static func withRuntime(body: (ServeRuntime) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"))
        try store.save(self.config())
        let (_, cache) = makeServeTestCache()
        let runtime = ServeRuntime(
            configStore: store,
            cache: cache,
            providerOperations: CLIServeOperationCoordinator(),
            costOperations: CLIServeOperationCoordinator(),
            refreshInterval: 60,
            requestTimeout: 5,
            healthVersion: "0.0.0-test",
            authorizer: makeServeTestAuthorizer(token: "fixture-token-012345678901234567890123456789"),
            dashboardIdentityMode: .redacted)
        // A cache-key regression must fail the assertion without starting any real provider work.
        await cache.operations.shutdown()
        await runtime.providerOperations.shutdown()
        await runtime.costOperations.shutdown()
        try await body(runtime)
    }

    @discardableResult
    private static func seedResponse(path: String, provider: String, runtime: ServeRuntime) async throws -> Data {
        let key: String = if path == "/dashboard/v1/snapshot" {
            try CodexBarCLI.serveDashboardOperationKey(
                identityMode: .redacted,
                usageBarsShowUsed: runtime.preferences().usageBarsShowUsed,
                provider: provider)
        } else {
            try CodexBarCLI.serveIdentityOperationKey(
                kind: String(path.dropFirst()), identityMode: .redacted, provider: provider)
        }
        let token = try CodexBarCLI.serveConfigCacheToken(for: self.config())
        let fingerprints: Set<String>
        if path == "/cost" {
            let period = runtime.preferences().costReportingPeriod
            let calendar = CostUsageBucketTimeZone.calendar(
                identifier: runtime.preferences().costTimeZone)
            let now = Date()
            fingerprints = Set([-86400.0, 0, 86400].map {
                token + period.identity(now: now.addingTimeInterval($0), calendar: calendar)
            })
        } else {
            fingerprints = [token]
        }
        let body = Data("{\"fixture\":\"\(provider)\"}".utf8)
        for fingerprint in fingerprints {
            _ = await runtime.cache.completeFetch(
                CLILocalHTTPResponse(status: .ok, body: body),
                for: CodexBarCLI.serveCacheKey(operationKey: key, configToken: fingerprint),
                policy: .init(ttl: 60, staleTTL: 60),
                now: runtime.cache.wallClock(),
                shouldCache: true)
        }
        return body
    }

    private static func request(
        path: String,
        provider: String,
        detail: String? = nil,
        runtime: ServeRuntime) async -> CLILocalHTTPResponse
    {
        var queryItems = ["provider": provider]
        if let detail { queryItems["detail"] = detail }
        return await CodexBarCLI.handleServeRequest(CLILocalHTTPRequest(
            method: "GET",
            target: path,
            host: "127.0.0.1",
            path: path,
            queryItems: queryItems,
            authorization: "Bearer fixture-token-012345678901234567890123456789"), runtime: runtime)
    }
}
