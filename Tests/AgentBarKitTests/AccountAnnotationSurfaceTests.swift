import Foundation
import Testing
@testable import AgentBarKit

/// Observable account-annotation fields on the shared list, usage, HTTP and MCP documents.
struct AccountAnnotationSurfaceTests {
    private static let secretNote = "rotation " + APILeakMarkers.detail
    private static let scrubbedNote = "rotation [redacted-email] ~/project [redacted-token]"

    @Test
    func `list and usage documents carry status and canonical expiry without a usage observation`() async throws {
        var config = Fixtures.standardConfig
        config.accounts[0].status = .disabled
        config.accounts[0].expiresAt = try AccountExpiry(parsing: "2026-10-24")
        config.accounts[0].note = "weekend rotation"
        let codex = config.accounts[0].ref
        let observations = Fixtures.observations.filter { $0.ref != codex }
        let service = Self.service(config: config, usage: StubUsageSource(observations))
        let listed = try await Self.account(service.accounts(), key: "codex-1")
        #expect(listed["status"] as? String == "disabled")
        #expect(listed["expiresAt"] as? String == "2026-10-25T00:00:00Z")
        #expect(listed["note"] as? String == "weekend rotation")
        let usage = try await service.usage()
        let row = try Self.account(usage, key: "codex-1")
        #expect(row["status"] as? String == "disabled")
        #expect(row["expiresAt"] as? String == "2026-10-25T00:00:00Z")
        #expect(row["note"] as? String == "weekend rotation")
        #expect(row["error"] as? String == "usage-unavailable")
        #expect(row["measuredAt"] is NSNull)
        let observed = try Self.account(usage, key: "codex-2")
        #expect(observed["status"] is NSNull)
        #expect(observed["expiresAt"] is NSNull)
        #expect(observed["note"] is NSNull)
        let windows = try #require(observed["windows"] as? [String: Any])
        let session = try #require(windows["session"] as? [String: Any])
        #expect(session["remainingPercent"] as? Double == 64)
    }

    @Test
    func `provider filtering keeps only that provider annotation metadata`() async throws {
        var config = Fixtures.standardConfig
        config.accounts[0].status = .exhausted
        config.accounts[0].note = "codex rotation"
        config.accounts[4].status = .disabled
        config.accounts[4].note = "grok rotation"
        let service = Self.service(config: config)
        let codex = try await service.accounts(provider: .codex)
        #expect(codex.accounts.map(\.accountKey?.rawValue) == ["codex-1", "codex-2"])
        let rows = try Self.rows(codex)
        #expect(rows[0]["status"] as? String == "exhausted")
        #expect(rows[0]["note"] as? String == "codex rotation")
        #expect(rows[1]["status"] is NSNull)
        let encoded = try #require(String(bytes: AgentBarJSON.encoder().encode(codex), encoding: .utf8))
        #expect(!encoded.contains("grok rotation"))
        let grok = try await Self.rows(service.accounts(provider: .grok))
        #expect(grok.count == 1)
        #expect(grok[0]["status"] as? String == "disabled")
        #expect(grok[0]["note"] as? String == "grok rotation")
    }

    @Test
    func `fractional expiry survives list encoding and older documents decode as explicit nulls`() throws {
        let expiry = try AccountExpiry(parsing: "2026-10-23T14:01:55.123Z")
        let view = AccountUsageView(
            ref: AccountRef(provider: .codex, source: .codexManaged, opaqueID: "6F0C2A1E-0000-4000-8000-000000000001"),
            accountKey: key("codex-1"),
            label: "Codex 1",
            expiresAt: expiry)
        let encoded = try AgentBarJSON.encoder().encode(AccountSummaryDTO(view: view))
        let text = try #require(String(bytes: encoded, encoding: .utf8))
        #expect(text.contains("2026-10-23T14:01:55.123Z"))
        let legacy = Data("""
        {"accountKey":"codex-1","accountId":"codex-managed:6f0c2a1e-0000-4000-8000-000000000001",\
        "provider":"codex","label":"Codex 1","isActive":false,"credentialState":"ok","canSwitchTo":true}
        """.utf8)
        let summary = try AgentBarJSON.decoder().decode(AccountSummaryDTO.self, from: legacy)
        let object = try Self.object(summary)
        #expect(object["status"] is NSNull)
        #expect(object["expiresAt"] is NSNull)
        #expect(object["note"] is NSNull)
        let usageLegacy = Data("""
        {"accountKey":"codex-1","accountId":"codex-managed:6f0c2a1e-0000-4000-8000-000000000001",\
        "provider":"codex","label":"Codex 1","isActive":false,"credentialState":"ok","canSwitchTo":true,\
        "tier":"codex","windows":{},"atOrBelowFloor":false,"exhausted":false,"allowedNow":true,\
        "unrestricted":false,"requiresApproval":false,"claims":0,"inUseBy":[],"usageFresh":false}
        """.utf8)
        let usage = try AgentBarJSON.decoder().decode(AccountUsageDTO.self, from: usageLegacy)
        let usageObject = try Self.object(usage)
        #expect(usageObject["status"] is NSNull)
        #expect(usageObject["expiresAt"] is NSNull)
        #expect(usageObject["note"] is NSNull)
    }

    @Test
    func `shared JSON reports the identity redacted note and HTTP matches MCP`() async throws {
        let fixture = APILeakFixture()
        let response = await fixture.handler().handle(APIFixtures.request("/api/v1/accounts"))
        try #require(response.status == 200)
        let account = try Self.account(response.body, key: "codex-1")
        #expect(account["note"] as? String == Self.scrubbedNote)
        #expect(account["label"] as? String == "[redacted-email]")
        let body = try #require(String(bytes: response.body, encoding: .utf8))
        #expect(!body.contains(APILeakMarkers.email))
        #expect(!body.contains(APILeakMarkers.home))
        #expect(!body.contains(APILeakMarkers.token))
        #expect(account["note"] as? String != "[redacted]")
        let result = try await MCPToolFixtures.call("list_accounts", service: fixture.service)
        #expect(result["isError"] as? Bool == false)
        let text = try #require(String(bytes: MCPToolFixtures.body(result), encoding: .utf8))
        #expect(Data(text.utf8) == response.body)
        let structured = try MCPFixtures.object(result["structuredContent"])
        let structuredData = try JSONSerialization.data(withJSONObject: structured)
        let structuredJSON = try AgentBarJSON.decoder().decode(ConfigJSON.self, from: structuredData)
        #expect(try AgentBarJSON.encoder().encode(structuredJSON) == response.body)
        let usage = await fixture.handler().handle(APIFixtures.request("/api/v1/usage"))
        try #require(usage.status == 200)
        let usageAccount = try Self.account(usage.body, key: "codex-1")
        #expect(usageAccount["note"] as? String == Self.scrubbedNote)
        #expect(usageAccount["status"] is NSNull)
        #expect(try APILeakMarkers.leaks(in: usage).isEmpty)
    }

    @Test
    func `OpenAPI accepts annotated accounts chains and annotation refusals`() throws {
        let validator = try OpenAPIValidator(index: OpenAPISchemaIndex.load())
        let accounts: [String: Any] = [
            "schemaVersion": 1,
            "machine": "mini",
            "accounts": [[
                "accountKey": "codex-1",
                "accountId": "codex-managed:6F0C2A1E-0000-4000-8000-000000000001",
                "provider": "codex",
                "label": "Codex 1",
                "isActive": true,
                "credentialState": "ok",
                "canSwitchTo": true,
                "status": "disabled",
                "expiresAt": "2026-10-25T00:00:00.123Z",
                "note": "weekend rotation",
            ]],
        ]
        #expect(try validator.validate(json: accounts, schema: "AccountsDocument").isEmpty)
        let chain: [String: Any] = [
            "schemaVersion": 1,
            "machine": "mini",
            "role": "executor",
            "fallbackChain": [[
                "rank": 1,
                "accountKey": "codex-1",
                "provider": "codex",
                "tier": "codex",
                "allowedNow": false,
                "reason": "account-disabled",
            ]],
        ]
        #expect(try validator.validate(json: chain, schema: "ChainDocument").isEmpty)
        for code in ["account-disabled", "account-expired", "account-exhausted"] {
            let refusal: [String: Any] = [
                "schemaVersion": 1,
                "applied": false,
                "scope": "agent",
                "refusal": ["code": code, "detail": "Annotation blocks this account."],
            ]
            let violations = try validator.validate(json: refusal, schema: "SwitchResult")
            #expect(violations.isEmpty, "\(code): \(violations)")
        }
    }

    @Test(arguments: [
        ("disabled", "account-disabled"),
        ("exhausted", "account-exhausted"),
    ])
    func `annotation refusals are HTTP 422 and MCP errors`(status: String, code: String) async throws {
        var config = Fixtures.standardConfig
        config.accounts[1].status = AccountStatus(rawValue: status)
        let fixture = try await Self.switchFixture(config)
        let response = await fixture.handler.handle(fixture.request)
        #expect(response.status == 422)
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
        #expect(result.applied == false)
        #expect(result.refusal?.code.rawValue == code)
        #expect(result.env == nil)
        #expect(try OpenAPIValidator(index: OpenAPISchemaIndex.load())
            .validate(json: Self.object(response.body), schema: "SwitchResult").isEmpty)
        let mcp = try await MCPWriteFixtures.call(
            "switch_account",
            arguments: #"{"agentId":"exec-auth-refactor","target":"codex-2","apply":true}"#,
            service: fixture.service,
            allowSwitch: true)
        #expect(mcp["isError"] as? Bool == true)
        let body = try MCPToolFixtures.body(mcp)
        let decoded = try AgentBarJSON.decoder().decode(SwitchResult.self, from: body)
        #expect(decoded.refusal?.code.rawValue == code)
        #expect(decoded.refusal?.code.httpStatus == 422)
    }

    @Test
    func `an expired target is refused at the snapshot instant`() async throws {
        var config = Fixtures.standardConfig
        config.accounts[1].expiresAt = try AccountExpiry(parsing: "2026-10-23T14:02:00Z")
        let fixture = try await Self.switchFixture(config)
        let response = await fixture.handler.handle(fixture.request)
        #expect(response.status == 422)
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
        #expect(result.refusal?.code.rawValue == "account-expired")
        #expect(result.applied == false)
        let mcp = try await MCPWriteFixtures.call(
            "switch_account",
            arguments: #"{"agentId":"exec-auth-refactor","target":"codex-2","apply":false}"#,
            service: fixture.service,
            allowSwitch: true)
        #expect(mcp["isError"] as? Bool == true)
    }

    @Test
    func `applied switch homes stay granted while a note containing that home is scrubbed`() async throws {
        var config = Fixtures.standardConfig
        config.accounts[0].note = "rotation " + APILeakMarkers.switchHome + " " + APILeakMarkers.email
        let clock = ManualClock()
        let switcher = RecordingSwitcher(outcome: SwitchOutcome(env: SwitchEnvironment(
            codexHome: APILeakMarkers.switchHome)))
        let registry = InMemoryAgentRegistryStore(machine: config.machine.id, policy: .init(), clock: clock)
        let service = AgentBarService(config: config, dependencies: AgentBarServiceDependencies(
            usage: StubUsageSource(),
            registry: registry,
            switcher: switcher,
            clock: clock))
        _ = try await registry.register(AgentRegistrationValidator.validate(ServiceFixture.request()))
        let handler = APIFixtures.handler(service: service, clock: clock, scopes: [.read, .accountsSwitch])
        let applied = try await handler.handle(Self.switchRequest(apply: true))
        let appliedObject = try Self.object(applied.body)
        #expect(applied.status == 200, "\(appliedObject)")
        #expect(appliedObject["applied"] as? Bool == true)
        let switched = try AgentBarJSON.decoder().decode(SwitchResult.self, from: applied.body)
        #expect(switched.applied)
        #expect(switched.env?.CODEX_HOME == APILeakMarkers.switchHome)
        #expect(try APILeakMarkers.leaks(in: applied, permitsSwitchHome: true).isEmpty)
        // The switch scope allows one request per second. A second call in the same instant is rate-limited.
        clock.advance(by: 1)
        let dry = try await handler.handle(Self.switchRequest(apply: false))
        let preview = try AgentBarJSON.decoder().decode(SwitchResult.self, from: dry.body)
        #expect(preview.applied == false)
        #expect(preview.env == nil)
        #expect(try APILeakMarkers.leaks(in: dry).isEmpty)
        let accounts = await handler.handle(APIFixtures.request("/api/v1/accounts"))
        let note = try Self.account(accounts.body, key: "codex-1")["note"] as? String
        #expect(note == "rotation ~/agent-home [redacted-email]")
        #expect(try APILeakMarkers.leaks(in: accounts).isEmpty)
    }

    @Test
    func `a warm usage cache shows a later annotation edit without a second observation`() async throws {
        let clock = ManualClock()
        let base = StubUsageSource()
        let cached = CachedUsageSource(
            cache: UsageObservationCache(ttl: 60, clock: clock),
            key: Data("warm".utf8),
            base: base)
        var config = Fixtures.standardConfig
        let service = Self.service(config: config, usage: cached, clock: clock)
        let before = try await service.usage()
        let original = try Self.account(before, key: "codex-1")
        #expect(original["status"] is NSNull)
        #expect(original["note"] is NSNull)
        config.accounts[0].status = .disabled
        config.accounts[0].expiresAt = try AccountExpiry(parsing: "2026-10-24")
        config.accounts[0].note = "weekend rotation"
        await service.replaceConfig(AgentBarConfigLoader.Loaded(config: config, issues: []))
        let after = try await service.usage()
        let updated = try Self.account(after, key: "codex-1")
        #expect(updated["status"] as? String == "disabled")
        #expect(updated["expiresAt"] as? String == "2026-10-25T00:00:00Z")
        #expect(updated["note"] as? String == "weekend rotation")
        #expect(updated["measuredAt"] as? String == original["measuredAt"] as? String)
        let beforeWindows = try #require(original["windows"] as? [String: Any])
        let afterWindows = try #require(updated["windows"] as? [String: Any])
        let beforeSession = try #require(beforeWindows["session"] as? [String: Any])
        let afterSession = try #require(afterWindows["session"] as? [String: Any])
        #expect(afterSession["remainingPercent"] as? Double == beforeSession["remainingPercent"] as? Double)
        #expect(await base.calls == 1)
    }

    @Test
    func `the draft API version is 1 0 0 draft 6`() {
        #expect(AgentBarKit.apiVersion == "1.0.0-draft.6")
    }

    @Test
    func `account tool descriptions advertise manual status expiry and identity redacted notes`() async throws {
        let tools = try await MCPToolCatalogTests.catalog()
        let list = try #require(tools.first { $0["name"] as? String == "list_accounts" })
        let usage = try #require(tools.first { $0["name"] as? String == "get_usage" })
        let listDescription = try #require(list["description"] as? String)
        let usageDescription = try #require(usage["description"] as? String)
        #expect(listDescription.contains("manual status"))
        #expect(listDescription.contains("expiry"))
        #expect(listDescription.contains("identity-redacted"))
        #expect(usageDescription.contains("manual status"))
        #expect(usageDescription.contains("identity-redacted"))
    }

    private static func service(
        config: AgentBarConfig,
        usage: any UsageSource = StubUsageSource(),
        clock: ManualClock = ManualClock()) -> AgentBarService
    {
        AgentBarService(config: config, dependencies: AgentBarServiceDependencies(
            usage: usage,
            registry: InMemoryAgentRegistryStore(machine: config.machine.id, policy: .init(), clock: clock),
            clock: clock))
    }

    private static func switchFixture(_ config: AgentBarConfig) async throws -> (
        service: AgentBarService, handler: AgentBarAPIHandler, request: APIRequest)
    {
        let clock = ManualClock()
        let registry = InMemoryAgentRegistryStore(machine: config.machine.id, policy: .init(), clock: clock)
        let service = AgentBarService(config: config, dependencies: AgentBarServiceDependencies(
            usage: StubUsageSource(),
            registry: registry,
            switcher: RecordingSwitcher(outcome: SwitchOutcome(env: SwitchEnvironment(
                codexHome: APILeakMarkers.switchHome))),
            clock: clock))
        _ = try await registry.register(AgentRegistrationValidator.validate(ServiceFixture.request()))
        let handler = APIFixtures.handler(service: service, clock: clock, scopes: [.read, .accountsSwitch])
        return try (service, handler, Self.switchRequest(apply: true))
    }

    private static func switchRequest(apply: Bool?) throws -> APIRequest {
        try APIRequest(
            method: "POST",
            path: "/api/v1/accounts/switch",
            authorization: "Bearer \(APIFixtures.token)",
            contentType: "application/json",
            host: "127.0.0.1:8765",
            body: AgentBarJSON.encoder().encode(SwitchRequest(
                agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent, apply: apply)),
            remoteKey: "127.0.0.1")
    }

    private static func account(_ document: some Encodable, key: String) throws -> [String: Any] {
        try self.account(AgentBarJSON.encoder().encode(document), key: key)
    }

    private static func account(_ data: Data, key: String) throws -> [String: Any] {
        let match = try self.rows(data).first { $0["accountKey"] as? String == key }
        return try #require(match)
    }

    private static func rows(_ document: some Encodable) throws -> [[String: Any]] {
        try self.rows(AgentBarJSON.encoder().encode(document))
    }

    private static func rows(_ data: Data) throws -> [[String: Any]] {
        let root = try self.object(data)
        return try #require(root["accounts"] as? [[String: Any]])
    }

    private static func object(_ value: some Encodable) throws -> [String: Any] {
        try self.object(AgentBarJSON.encoder().encode(value))
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
