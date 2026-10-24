import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIServeAPIRouteTests {
    @Test
    func `v1 accounts returns the CLI document with shared identity redaction`() async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let runtime = world.runtime()
        let response = await world.request(
            "/api/v1/accounts",
            runtime: runtime)
        #expect(response.status == .ok)
        let document = try AgentBarJSON.decoder().decode(
            AccountsDocument.self,
            from: response.body)
        #expect(document.machine.rawValue == "fixture-mac")
        #expect(document.accounts.map(\.accountKey?.rawValue) == ["codex-1"])
        #expect(document.accounts.first?.label == "[redacted-email] at ~/project")
        let cli = try world.cliRuntime()
        let expected = try await AgentBarJSON.encodeRedacted(cli.service.accounts())
        #expect(response.body == expected)
        let bodyText = try #require(String(
            data: response.body,
            encoding: .utf8))
        #expect(!bodyText.contains("fixture.person@example.test"))
        #expect(!bodyText.contains(world.root.path))
        #expect(Self.header("ETag", response) != nil)
        #expect(Self.header("Cache-Control", response) == "no-store")
        #expect(Self.header("Cross-Origin-Resource-Policy", response) == "same-origin")
        #expect(Self.header("X-Content-Type-Options", response) == "nosniff")
    }

    @Test
    func `v1 reads fresh configuration and malformed config returns a safe 503`() async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let runtime = world.runtime()
        #expect(await world.request(
            "/api/v1/accounts",
            runtime: runtime).status == .ok)
        try world.writeConfig(label: "Updated mapping")
        let updated = await world.request(
            "/api/v1/accounts",
            runtime: runtime)
        let document = try AgentBarJSON.decoder().decode(
            AccountsDocument.self,
            from: updated.body)
        #expect(document.accounts.first?.label == "Updated mapping")
        try Data("{fixture.person@example.test /Users/fixture-user".utf8).write(to: world.configURL)
        let failed = await world.request(
            "/api/v1/accounts",
            runtime: runtime)
        #expect(failed.status == .serviceUnavailable)
        #expect(try AgentBarJSON.decoder().decode(
            ErrorDTO.self,
            from: failed.body).error == "config-unavailable")
        let bodyText = try #require(String(
            data: failed.body,
            encoding: .utf8))
        #expect(!bodyText.contains("fixture.person"))
        #expect(!bodyText.contains("/Users/"))
    }

    @Test
    func `adapter preserves duplicate query items and conditional response headers`() async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let runtime = world.runtime()
        let duplicate = await world.request(
            "/api/v1/usage",
            queryPairs: [("role", "planner"), ("role", "executor")],
            runtime: runtime)
        #expect(duplicate.status == .badRequest)
        #expect(try AgentBarJSON.decoder().decode(
            ErrorDTO.self,
            from: duplicate.body).error == "invalid-request")
        let initial = await world.request(
            "/api/v1/accounts",
            runtime: runtime)
        let etag = try #require(Self.header("ETag", initial))
        let unchanged = await world.request(
            "/api/v1/accounts",
            ifNoneMatch: etag,
            runtime: runtime)
        #expect(unchanged.status == .notModified)
        #expect(unchanged.body.isEmpty)
        #expect(Self.header("ETag", unchanged) == etag)
        #expect(Self.header("Cache-Control", unchanged) == "no-store")
    }

    @Test
    func `v1 and legacy data routes share the same principal rate budget`() async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let runtime = world.runtime()
        for _ in 0..<10 {
            #expect(await world.request(
                "/api/v1/accounts",
                runtime: runtime).status == .ok)
            #expect(await world.request(
                "/health",
                runtime: runtime).status == .ok)
        }
        let blocked = await world.request(
            "/usage",
            runtime: runtime)
        #expect(blocked.status == .tooManyRequests)
        #expect(Self.header("Retry-After", blocked) == "1")
        #expect(try AgentBarJSON.decoder().decode(
            ErrorDTO.self,
            from: blocked.body).error == "rate-limited")
    }

    @Test(arguments: ["/api/v1/accounts", "/usage"])
    func `v1 and legacy data routes require read before malformed config is loaded`(path: String) async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        try Data("{not json".utf8).write(to: world.configURL)
        let runtime = world.runtime(scopes: [.agentsWrite])
        let rejected = await world.request(
            path,
            runtime: runtime)
        #expect(rejected.status == .forbidden)
        let error = try AgentBarJSON.decoder().decode(
            ErrorDTO.self,
            from: rejected.body)
        #expect(error == ErrorDTO(
            error: "insufficient-scope",
            requiredScope: "read"))
        let anonymous = await world.request(
            path,
            token: nil,
            runtime: runtime)
        #expect(anonymous.status == .unauthorized)
        #expect(Self.header("WWW-Authenticate", anonymous) == "Bearer")
    }

    @Test(arguments: ["/usage", "/dashboard/v1/snapshot"])
    func `legacy reads accept shared Agent Bar configuration`(path: String) async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let response = await CodexBarCLI.handleServeRequest(
            CLILocalHTTPRequest(
                method: "GET",
                target: path,
                host: "127.0.0.1",
                path: path,
                queryItems: path == "/dashboard/v1/snapshot" ? ["detail": "shell"] : [:],
                authorization: "Bearer \(ServeAPIWorld.token)"),
            runtime: world.runtime())
        let body = try #require(String(data: response.body, encoding: .utf8))
        #expect(response.status == .ok, Comment(rawValue: body))
        if path == "/usage" {
            #expect(body == "[]")
        } else {
            let json = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
            #expect(json["schemaVersion"] as? Int == 1)
            #expect((json["providers"] as? [Any])?.isEmpty == true)
        }
    }

    @Test
    func `legacy dashboard shell uses injected display preferences`() async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        try CodexBarConfigStore(fileURL: world.configURL).save(CodexBarConfig(providers: UsageProvider.allCases.map {
            ProviderConfig(id: $0.instanceID, enabled: false)
        }))
        let runtime = world.runtime(preferences: { CLIServePreferences(usageBarsShowUsed: true) })
        let response = await CodexBarCLI.handleServeRequest(
            CLILocalHTTPRequest(
                method: "GET",
                target: "/dashboard/v1/snapshot?detail=shell",
                host: "127.0.0.1",
                path: "/dashboard/v1/snapshot",
                queryItems: ["detail": "shell"],
                authorization: "Bearer \(ServeAPIWorld.token)"),
            runtime: runtime)
        let body = try #require(String(data: response.body, encoding: .utf8))
        #expect(response.status == .ok, Comment(rawValue: body))
        let json = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        let host = try #require(json["host"] as? [String: Any])
        #expect(host["usageBarsShowUsed"] as? Bool == true)
    }

    @Test
    func `legacy accounts use only the injected managed account metadata`() async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let id = try #require(UUID(uuidString: ServeAPIWorld.ref.opaqueID))
        let account = ManagedCodexAccount(
            id: id,
            email: "fixture.person@example.test",
            providerAccountID: "private-provider-id",
            workspaceLabel: "Fixture workspace",
            workspaceAccountID: nil,
            authFingerprint: nil,
            managedHomePath: world.root.appendingPathComponent("managed-home").path,
            createdAt: 1,
            updatedAt: 2,
            lastAuthenticatedAt: 3)
        let response = await world.request(
            "/accounts",
            runtime: world.runtime(loadManagedAccounts: { [account] }))
        #expect(response.status == .ok)
        let json = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        let accounts = try #require(json["accounts"] as? [[String: Any]])
        #expect(accounts.compactMap { $0["id"] as? String } == ["codex-managed:\(id.uuidString.lowercased())"])
        let bodyText = try #require(String(
            data: response.body,
            encoding: .utf8))
        #expect(!bodyText.contains(world.root.path))
        #expect(!bodyText.contains("private-provider-id"))
    }

    private static func header(_ name: String, _ response: CLILocalHTTPResponse) -> String? {
        response.extraHeaders.first { $0.0.caseInsensitiveCompare(name) == .orderedSame }?.1
    }
}
