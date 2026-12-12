import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

@Suite(CodexCredentialFixtures())
struct CLIServeAPIWriteRouteTests {
    @Test
    func `HTTP agent lifecycle returns redacted documents and releases the persisted lease`() async throws {
        let world = try ServeAPIWriteWorld()
        defer { world.remove() }
        let runtime = world.runtime(scopes: [.read, .agentsWrite])
        let registered = try await world.post("agents/register", body: world.registration(), runtime: runtime)
        #expect(registered.status == .ok)
        let agent = try AgentBarJSON.decoder().decode(AgentDTO.self, from: registered.body)
        #expect(agent.id.rawValue == "worker")
        #expect(agent.name == "[redacted-email]")
        #expect(agent.currentTask == "Review ~/project")
        #expect(agent.current?.accountId == "redacted")
        #expect(Self.header("Cache-Control", registered) == "no-store")
        #expect(Self.header("Cross-Origin-Resource-Policy", registered) == "same-origin")
        #expect(Self.header("X-Frame-Options", registered) == "DENY")
        try await world.seedLease(agent: "worker")

        let heartbeat = await world.post(
            "agents/heartbeat", body: Data(#"{"agentId":"worker","currentTask":null}"#.utf8), runtime: runtime)
        #expect(heartbeat.status == .ok)
        let beat = try AgentBarJSON.decoder().decode(HeartbeatResult.self, from: heartbeat.body)
        #expect(beat.schemaVersion == 1)
        #expect(beat.ok)
        let listed = await world.get("agents", runtime: runtime)
        let listedAgents = try AgentBarJSON.decoder().decode(AgentsDocument.self, from: listed.body)
        #expect(listedAgents.agents.first?.currentTask == nil)

        let removed = await world.post(
            "agents/unregister", body: Data(#"{"agentId":"worker"}"#.utf8), runtime: runtime)
        #expect(removed.status == .ok)
        let result = try AgentBarJSON.decoder().decode(UnregisterAgentResult.self, from: removed.body)
        #expect(result.ok)
        #expect(result.registered)
        #expect(result.releasedLeases.map(\.rawValue) == ["lse_000001"])
        let after = await world.get("agents", runtime: runtime)
        #expect(try AgentBarJSON.decoder().decode(AgentsDocument.self, from: after.body).agents.isEmpty)
        let leases = await world.get("leases", runtime: runtime)
        #expect(try AgentBarJSON.decoder().decode(LeasesDocument.self, from: leases.body).leases.isEmpty)
    }

    @Test(arguments: ["agents/register", "agents/heartbeat", "agents/unregister", "accounts/switch"])
    func `FLEET and anonymous writes are refused before bodies can change disk`(route: String) async throws {
        let world = try ServeAPIWriteWorld()
        defer { world.remove() }
        _ = try await world.cliRuntime().service.register(world.registrationRequest())
        let before = try Data(contentsOf: world.paths.agentRegistry)
        let runtime = world.runtime(scopes: [.read])
        let refused = await world.post(route, body: Data("not JSON".utf8), runtime: runtime)
        #expect(refused.status == .forbidden)
        let error = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: refused.body)
        #expect(error.error == "insufficient-scope")
        #expect(error.requiredScope == (route == "accounts/switch" ? "accounts:switch" : "agents:write"))
        let anonymous = await world.post(route, body: Data("not JSON".utf8), token: nil, runtime: runtime)
        #expect(anonymous.status == .unauthorized)
        #expect(Self.header("WWW-Authenticate", anonymous) == "Bearer")
        #expect(try Data(contentsOf: world.paths.agentRegistry) == before)
        #expect(!FileManager.default.fileExists(atPath: world.paths.leases.path))
        #expect(!FileManager.default.fileExists(atPath: world.paths.audit.path))
    }

    @Test(arguments: [false, true])
    func `register scope cannot dry run or apply an account switch`(apply: Bool) async throws {
        let world = try ServeAPIWriteWorld()
        defer { world.remove() }
        _ = try await world.cliRuntime().service.register(world.registrationRequest())
        let before = try Data(contentsOf: world.paths.agentRegistry)
        let runtime = world.runtime(scopes: [.read, .agentsWrite])
        let body = try AgentBarJSON.encoder().encode(SwitchRequest(
            agentId: "worker", target: "codex-2", apply: apply))
        let response = await world.post("accounts/switch", body: body, runtime: runtime)
        #expect(response.status == .forbidden)
        let error = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body)
        #expect(error.requiredScope == "accounts:switch")
        let limited = await world.post("accounts/switch", body: body, runtime: runtime)
        #expect(limited.status == .tooManyRequests)
        #expect(Self.header("Retry-After", limited) == "1")
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: limited.body).error == "rate-limited")
        #expect(try Data(contentsOf: world.paths.agentRegistry) == before)
        #expect(!FileManager.default.fileExists(atPath: world.paths.leases.path))
        #expect(!FileManager.default.fileExists(atPath: world.paths.audit.path))
    }

    @Test
    func `full registry returns conflict and preserves the existing agent file`() async throws {
        let world = try ServeAPIWriteWorld(maxAgents: 1)
        defer { world.remove() }
        _ = try await world.cliRuntime().service.register(world.registrationRequest())
        let before = try Data(contentsOf: world.paths.agentRegistry)
        let response = try await world.post(
            "agents/register",
            body: world.registration(id: "other-worker"),
            runtime: world.runtime(scopes: [.read, .agentsWrite]))
        #expect(response.status == .conflict)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "registry-full")
        #expect(try Data(contentsOf: world.paths.agentRegistry) == before)
    }

    @Test
    func `held registry lock returns retryable conflict without modifying the agent file`() async throws {
        let world = try ServeAPIWriteWorld()
        defer { world.remove() }
        let cli = try world.cliRuntime(registryLockTimeout: .milliseconds(25))
        _ = try await cli.service.register(world.registrationRequest())
        let before = try Data(contentsOf: world.paths.agentRegistry)
        let runtime = world.runtime(
            scopes: [.read, .agentsWrite], backend: ServeAPIWriteFixedBackend(value: cli.service))
        let (entered, signal) = AsyncStream.makeStream(of: Bool.self)
        let (release, completion) = AsyncStream.makeStream(of: Bool.self)
        let owner = Task {
            defer { signal.finish() }
            try await FileSwitchLock(fileURL: world.paths.agentRegistryLock).withLock(timeout: .seconds(1)) {
                signal.yield(true)
                for await _ in release {
                    break
                }
            }
        }
        for await _ in entered {
            break
        }
        let response = try await world.post(
            "agents/register", body: world.registration(id: "other-worker"), runtime: runtime)
        completion.yield(true)
        completion.finish()
        try await owner.value
        #expect(response.status == .conflict)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "registry-busy")
        #expect(Self.header("Retry-After", response) == "1")
        #expect(try Data(contentsOf: world.paths.agentRegistry) == before)
    }

    @Test
    func `HTTP and CLI apply produce identical redacted JSON and retain only the requested environment`() async throws {
        let world = try ServeAPIWriteWorld()
        defer { world.remove() }
        try world.installManagedHome()
        try await world.seedLease(agent: "fixture-agent")
        let request = SwitchRequest(agentId: "fixture-agent", target: "codex-2", apply: true)
        let response = try await world.post(
            "accounts/switch",
            body: AgentBarJSON.encoder().encode(request),
            runtime: world.runtime(scopes: [.read, .agentsWrite, .accountsSwitch]))
        #expect(response.status == .ok)
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
        #expect(result.applied)
        #expect(result.refusal == nil)
        #expect(result.env?.CODEX_HOME == world.targetHome.path)
        #expect(result.env?.GROK_HOME == nil)
        #expect(result.env?.unset == ["OPENAI_API_KEY"])
        #expect(result.lease?.leaseId == "lse_000001")
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors()).resolve(arguments: [
            "accounts", "switch", "--agent", "fixture-agent", "--target", "codex-2", "--apply", "--json",
        ])
        let cli = try await CodexBarCLI.accountsSwitchOutput(
            request: AccountsSwitchCommandRequest(path: invocation.path, values: invocation.parsedValues),
            runtime: world.cliRuntime())
        #expect(cli.exitCode == 0)
        #expect(cli.stderr.isEmpty)
        #expect(response.body == Data(cli.stdout.utf8))
        let output = try #require(String(data: response.body, encoding: .utf8))
        #expect(!output.contains("fixture.person@example.test"))
        #expect(!output.contains("target-owner"))
        let audit = try String(contentsOf: world.paths.audit, encoding: .utf8).split(separator: "\n").map {
            try AgentBarJSON.decoder().decode(SwitchAuditRecord.self, from: Data($0.utf8))
        }
        #expect(audit.map(\.surface) == [.http, .cli])
        #expect(audit.map(\.applied) == [true, true])
    }

    @Test
    func `apply refreshes usage after a read has cached an eligible account`() async throws {
        let world = try ServeAPIWriteWorld()
        defer { world.remove() }
        try world.installManagedHome()
        let runtime = world.runtime(scopes: [.read, .accountsSwitch])
        let initial = await world.get("usage", runtime: runtime)
        #expect(initial.status == .ok)
        await world.usage.setRemaining(10)
        let cached = await world.get("usage", runtime: runtime)
        #expect(cached.status == .ok)
        #expect(cached.body == initial.body)
        let response = try await world.post(
            "accounts/switch",
            body: AgentBarJSON.encoder().encode(SwitchRequest(
                agentId: "fixture-agent", target: "codex-2", apply: true)),
            runtime: runtime)
        #expect(response.status == .unprocessableEntity)
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
        #expect(!result.applied)
        #expect(result.refusal?.code == .atFloor)
        #expect(result.env == nil)
        #expect(!FileManager.default.fileExists(atPath: world.paths.leases.path))
    }

    private static func header(_ name: String, _ response: CLILocalHTTPResponse) -> String? {
        response.extraHeaders.first { $0.0.caseInsensitiveCompare(name) == .orderedSame }?.1
    }
}

private struct ServeAPIWriteWorld: Sendable {
    static let token = String(repeating: "w", count: 32)
    static let machine = MachineID(rawValue: "fixture-mac")!
    static let ref = AccountRef(
        provider: .codex, source: .codexManaged, opaqueID: "00000000-0000-4000-8000-000000000002")
    let root: URL
    let configURL: URL
    let paths: AgentBarStatePaths
    let config: AgentBarConfig
    let clock = ServeAPIWriteClock()
    let usage = ServeAPIWriteUsage()

    init(maxAgents: Int = 64) throws {
        self.root = CodexCredentialFixtures.root.appendingPathComponent(UUID().uuidString)
        self.configURL = self.root.appendingPathComponent("config.json")
        self.paths = AgentBarStatePaths(root: self.root.appendingPathComponent("state"))
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        var config = AgentBarConfig(
            machine: MachineConfig(id: Self.machine),
            accounts: [AccountMapping(
                accountKey: AccountKey(rawValue: "codex-2")!,
                provider: .codex,
                label: "fixture.person@example.test",
                source: AccountSourceRef(
                    kind: Self.ref.source,
                    id: Self.ref.opaqueID))])
        config.accountPolicy.agents.maxAgents = maxAgents
        config.accountPolicy.audit.logDryRuns = true
        self.config = config
        try AgentBarJSON.encoder().encode(config).write(to: self.configURL)
        try AgentBarConfigFile(url: self.configURL).update {
            $0["version"] = Data("1".utf8)
            $0["providers"] = Data("[]".utf8)
        }
    }

    var targetHome: URL {
        self.root.appendingPathComponent("managed-codex-home")
    }

    var homes: AgentBarHomes {
        AgentBarHomes(baseEnvironment: [
            "HOME": self.root.path,
            "CODEX_HOME": self.root.appendingPathComponent("codex-home").path,
            "GROK_HOME": self.root.appendingPathComponent("grok-home").path,
        ], userHome: self.root)
    }

    func registrationRequest(id: String = "worker") -> RegisterAgentRequest {
        RegisterAgentRequest(
            name: "fixture.person@example.test",
            origin: "Fixture",
            role: .executor,
            executor: ModelSlotRequest(model: "fixture-model", provider: .codex),
            id: id,
            currentTask: "Review /Users/fixture-user/project",
            current: CurrentAccountRequest(provider: .codex, accountKey: "codex-2", accountId: "raw-provider-id"))
    }

    func registration(id: String = "worker") throws -> Data {
        try AgentBarJSON.encoder().encode(self.registrationRequest(id: id))
    }

    func cliRuntime(registryLockTimeout: Duration = .milliseconds(500)) throws -> AgentBarCLIRuntime {
        try AgentBarCLIRuntime.make(
            paths: self.paths,
            homes: self.homes,
            configURL: self.configURL,
            usage: self.usage,
            clock: self.clock,
            registry: FileAgentRegistryStore(
                fileURL: self.paths.agentRegistry,
                machine: Self.machine,
                policy: self.config.accountPolicy.agents,
                clock: self.clock,
                liveness: NoPIDLiveness(),
                lockTimeout: registryLockTimeout),
            inUse: NoInUseProcesses())
    }

    func runtime(scopes: Set<APIScope>, backend: (any AgentBarAPIBackend)? = nil) -> ServeRuntime {
        let backend = backend ?? CLIServeAPIBackend(
            paths: self.paths,
            homes: self.homes,
            configURL: self.configURL,
            appVersion: "fixture",
            refreshInterval: 60,
            usage: self.usage,
            clock: self.clock,
            inUse: NoInUseProcesses())
        return ServeRuntime(
            configStore: CodexBarConfigStore(fileURL: self.configURL),
            cache: CLIServeResponseCache(),
            providerOperations: CLIServeOperationCoordinator(),
            costOperations: CLIServeOperationCoordinator(),
            refreshInterval: 60,
            requestTimeout: 5,
            healthVersion: "fixture",
            authorizer: APIAuthorizer(
                records: [APITokenRecord(
                    name: "fixture",
                    digest: SwiftCryptoTokenHasher().digest(of: Self.token),
                    scopes: scopes,
                    createdAt: self.clock.now())],
                hasher: SwiftCryptoTokenHasher(),
                clock: self.clock),
            apiBackend: backend,
            preferences: { .init() },
            loadManagedAccounts: { [] },
            dashboardIdentityMode: .redacted,
            clock: self.clock)
    }

    func post(
        _ route: String,
        body: Data,
        token: String? = Self.token,
        runtime: ServeRuntime) async -> CLILocalHTTPResponse
    {
        let path = "/api/v1/" + route
        return await CodexBarCLI.handleServeRequest(CLILocalHTTPRequest(
            method: "POST",
            target: path,
            host: "127.0.0.1",
            path: path,
            queryItems: [:],
            authorization: token.map { "Bearer \($0)" },
            remoteAddress: "127.0.0.1",
            contentType: "application/json",
            contentLength: body.count,
            body: body), runtime: runtime)
    }

    func get(_ route: String, runtime: ServeRuntime) async -> CLILocalHTTPResponse {
        let path = "/api/v1/" + route
        return await CodexBarCLI.handleServeRequest(CLILocalHTTPRequest(
            method: "GET",
            target: path,
            host: "127.0.0.1",
            path: path,
            queryItems: [:],
            authorization: "Bearer \(Self.token)",
            remoteAddress: "127.0.0.1"), runtime: runtime)
    }

    func seedLease(agent: String) async throws {
        let lease = Lease(
            leaseId: LeaseID(rawValue: "lse_000001")!,
            accountKey: AccountKey(rawValue: "codex-2")!,
            machine: Self.machine,
            agentId: AgentID(rawValue: agent)!,
            scope: .agent,
            claimedAt: self.clock.now(),
            expiresAt: self.clock.now().addingTimeInterval(300))
        try await FileLeaseStore(fileURL: self.paths.leases, clock: self.clock).mutate { _ in ([lease], ()) }
    }

    func installManagedHome() throws {
        try FileManager.default.createDirectory(at: self.targetHome, withIntermediateDirectories: true)
        let auth = try JSONSerialization.data(withJSONObject: [
            "tokens": [
                "access_token": "synthetic-access", "refresh_token": "synthetic-refresh",
                "account_id": "target-owner",
            ],
        ], options: [.sortedKeys])
        try auth.write(to: self.targetHome.appendingPathComponent("auth.json"))
        let target = ManagedCodexAccount(
            id: UUID(uuidString: Self.ref.opaqueID)!,
            email: "fixture.person@example.test",
            providerAccountID: "target-owner",
            managedHomePath: self.targetHome.path,
            createdAt: 100,
            updatedAt: 100,
            lastAuthenticatedAt: 100)
        try FileManagedCodexAccountStore(fileURL: self.paths.root.appendingPathComponent("managed-codex-accounts.json"))
            .storeAccounts(ManagedCodexAccountSet(
                version: FileManagedCodexAccountStore.currentVersion, accounts: [target]))
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }
}

private struct ServeAPIWriteClock: AgentBarClock {
    func now() -> Date { Date(timeIntervalSince1970: 1_792_842_000) }
}

private actor ServeAPIWriteUsage: UsageSource {
    private var remaining = 80.0

    func setRemaining(_ remaining: Double) { self.remaining = remaining }

    func observations() async throws -> [AccountUsageObservation] {
        [AccountUsageObservation(
            ref: ServeAPIWriteWorld.ref,
            canSwitchTo: true,
            credentialState: .ok,
            windows: [WindowSample(
                kind: .session,
                usedPercent: 100 - self.remaining,
                resetsAt: nil,
                windowMinutes: nil)],
            measuredAt: ServeAPIWriteClock().now())]
    }
}

private struct ServeAPIWriteFixedBackend: AgentBarAPIBackend {
    let appVersion: String? = "fixture"
    let value: AgentBarService
    func service(for _: APIServicePurpose) async throws -> AgentBarService { self.value }
}
