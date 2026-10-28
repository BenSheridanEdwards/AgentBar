import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing

struct GrokHomeSwitcherTests {
    @Test
    func `managed target returns its isolated home and scrubs the OAuth override without writes`() async throws {
        let fixture = try GrokSwitchFixture()
        defer { fixture.tearDown() }
        let registry = try Data(contentsOf: fixture.storeURL)
        let result = try await fixture.apply()

        #expect(result.applied)
        #expect(result.scope == .agent)
        #expect(result.env?.GROK_HOME == fixture.target.managedHomePath)
        #expect(result.env?.unset == ["GROK_OAUTH_TOKEN"])
        #expect(!result.warnings.contains("uses-default-home"))
        #expect(await fixture.leases.leases(now: GrokSwitchFixture.now).first?.scope == .agent)
        #expect(try Data(contentsOf: fixture.liveAuthURL) == fixture.liveData)
        #expect(try Data(contentsOf: fixture.targetAuthURL) == fixture.targetData)
        #expect(try Data(contentsOf: fixture.storeURL) == registry)
    }

    @Test
    func `system target clears the Grok home and records a machine lease`() async throws {
        let fixture = try GrokSwitchFixture()
        defer { fixture.tearDown() }
        let result = try await fixture.apply(target: "grok-1", current: "grok-2")

        #expect(result.applied)
        #expect(result.scope == .agent)
        #expect(result.env?.GROK_HOME == nil)
        #expect(result.env?.unset == ["GROK_HOME", "GROK_OAUTH_TOKEN"])
        #expect(result.warnings.contains("uses-default-home"))
        #expect(await fixture.leases.leases(now: GrokSwitchFixture.now).first?.scope == .machine)
        #expect(try Data(contentsOf: fixture.liveAuthURL) == fixture.liveData)
    }

    @Test
    func `matching live principal uses default home despite a changed email`() async throws {
        let fixture = try GrokSwitchFixture(targetIsLive: true)
        defer { fixture.tearDown() }
        let result = try await fixture.apply()

        #expect(result.applied)
        #expect(result.env?.GROK_HOME == nil)
        #expect(result.env?.unset == ["GROK_HOME", "GROK_OAUTH_TOKEN"])
        #expect(result.warnings.contains("uses-default-home"))
        #expect(await fixture.leases.leases(now: GrokSwitchFixture.now).first?.scope == .machine)
        #expect(try Data(contentsOf: fixture.targetAuthURL) == fixture.targetData)
    }

    @Test
    func `a foreign principal sharing the stored email refuses the switch`() async throws {
        let fixture = try GrokSwitchFixture()
        defer { fixture.tearDown() }
        let foreign = try GrokSwitchFixture.auth(userID: "foreign-owner", email: fixture.target.email)
        try foreign.write(to: fixture.targetAuthURL)
        let result = try await fixture.apply()

        await fixture.expectRefusal(result, code: .credential)
        #expect(try Data(contentsOf: fixture.targetAuthURL) == foreign)
    }

    @Test(arguments: ["not-json", "{}", "{\"https://auth.x.ai::fixture\":{\"key\":\"synthetic-key\"}}"])
    func `malformed or unidentified live credentials cannot permit a second writer`(_ contents: String) async throws {
        let fixture = try GrokSwitchFixture()
        defer { fixture.tearDown() }
        let data = Data(contents.utf8)
        try data.write(to: fixture.liveAuthURL)
        let result = try await fixture.apply()

        await fixture.expectRefusal(result, code: .credential)
        #expect(try Data(contentsOf: fixture.liveAuthURL) == data)
    }

    @Test(arguments: [false, true])
    func `missing managed credentials or registry rows refuse without a lease`(missingRow: Bool) async throws {
        let fixture = try GrokSwitchFixture()
        defer { fixture.tearDown() }
        if missingRow {
            try fixture.store.storeAccounts(ManagedGrokAccountSet(version: 1, accounts: []))
        } else {
            try FileManager.default.removeItem(at: fixture.targetAuthURL)
        }
        let result = try await fixture.apply()

        await fixture.expectRefusal(result, code: missingRow ? .unknownTarget : .credential)
    }

    @Test
    func `machine scope is refused by the planner`() async throws {
        let fixture = try GrokSwitchFixture()
        defer { fixture.tearDown() }
        let result = try await fixture.apply(scope: .machine)

        await fixture.expectRefusal(result, code: .scopeUnsupported)
        #expect(try Data(contentsOf: fixture.liveAuthURL) == fixture.liveData)
        #expect(try Data(contentsOf: fixture.targetAuthURL) == fixture.targetData)
    }

    @Test(arguments: [nil, "", "  ", "~/.grok"] as [String?])
    func `home fallback and tilde use only the injected user home`(_ override: String?) async throws {
        let fixture = try GrokSwitchFixture()
        defer { fixture.tearDown() }
        var environment = ["HOME": fixture.root.path]
        environment["GROK_HOME"] = override
        let result = try await fixture.apply(target: "grok-1", current: "grok-2", environment: environment)

        #expect(result.applied)
        #expect(result.warnings.contains("uses-default-home"))
        #expect(try Data(contentsOf: fixture.liveAuthURL) == fixture.liveData)
    }

    @Test
    func `symbolic authentication links fail closed and leave their destination unchanged`() async throws {
        let fixture = try GrokSwitchFixture()
        defer { fixture.tearDown() }
        try FileManager.default.removeItem(at: fixture.targetAuthURL)
        try FileManager.default.createSymbolicLink(at: fixture.targetAuthURL, withDestinationURL: fixture.liveAuthURL)
        let result = try await fixture.apply()

        await fixture.expectRefusal(result, code: .credential)
        #expect(try Data(contentsOf: fixture.liveAuthURL) == fixture.liveData)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: fixture.targetAuthURL.path) ==
            fixture.liveAuthURL.path)
    }

    @Test
    func `live resolver returns a system ref without managed accounts and nil without authentication`() throws {
        let fixture = try GrokSwitchFixture()
        defer { fixture.tearDown() }
        let matcher = GrokLiveAccountMatcher(homes: fixture.homes())
        #expect(try matcher.liveAccount(in: []) == AccountRef(provider: .grok, source: .grokSystem, opaqueID: "live"))
        try FileManager.default.removeItem(at: fixture.liveAuthURL)
        #expect(try matcher.liveAccount(in: [fixture.target]) == nil)
    }
}

private struct GrokSwitchFixture {
    static let now = Date(timeIntervalSince1970: 1_792_842_000)
    let root: URL
    let storeURL: URL
    let store: FileManagedGrokAccountStore
    let target: ManagedGrokAccount
    let liveAuthURL: URL
    let targetAuthURL: URL
    let liveData: Data
    let targetData: Data
    let leases = InMemoryLeaseStore()

    init(targetIsLive: Bool = false) throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let liveHome = self.root.appendingPathComponent(".grok", isDirectory: true)
        let targetHome = self.root.appendingPathComponent("managed-home", isDirectory: true)
        try FileManager.default.createDirectory(at: liveHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetHome, withIntermediateDirectories: true)
        self.liveAuthURL = liveHome.appendingPathComponent("auth.json")
        self.targetAuthURL = targetHome.appendingPathComponent("auth.json")
        self.liveData = try Self.auth(userID: "live-owner", email: "live@example.com")
        self.targetData = try Self.auth(
            userID: targetIsLive ? "live-owner" : "target-owner", email: "new-target@example.com")
        try self.liveData.write(to: self.liveAuthURL)
        try self.targetData.write(to: self.targetAuthURL)
        self.target = ManagedGrokAccount(
            id: UUID(),
            email: "old-target@example.com",
            userID: targetIsLive ? "live-owner" : "target-owner",
            managedHomePath: targetHome.path,
            createdAt: 100,
            updatedAt: 100,
            lastAuthenticatedAt: 100)
        self.storeURL = self.root.appendingPathComponent("managed-grok-accounts.json")
        self.store = FileManagedGrokAccountStore(fileURL: self.storeURL)
        try self.store.storeAccounts(ManagedGrokAccountSet(version: 1, accounts: [self.target]))
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: self.root)
    }

    func homes(environment: [String: String]? = nil) -> AgentBarHomes {
        AgentBarHomes(baseEnvironment: environment ?? [
            "HOME": self.root.path,
            "GROK_HOME": self.liveAuthURL.deletingLastPathComponent().path,
            "GROK_OAUTH_TOKEN": "synthetic-override",
        ], userHome: self.root)
    }

    func apply(
        target: String = "grok-2",
        current: String = "grok-1",
        scope: SwitchScope? = nil,
        environment: [String: String]? = nil) async throws -> SwitchResult
    {
        let machine = MachineID(rawValue: "fixture-mac")!
        let mappings = [
            AccountMapping(
                accountKey: AccountKey(rawValue: "grok-1")!,
                provider: .grok,
                label: "Grok 1",
                source: AccountSourceRef(kind: .grokSystem, id: "live")),
            AccountMapping(
                accountKey: AccountKey(rawValue: "grok-2")!,
                provider: .grok,
                label: "Grok 2",
                source: AccountSourceRef(kind: .grokManaged, id: self.target.id.uuidString)),
        ]
        let homes = self.homes(environment: environment)
        let config = AgentBarConfig(
            machine: MachineConfig(id: machine),
            accounts: mappings,
            accountPolicy: AccountPolicy(excludedProviders: []))
        let clock = GrokSwitchClock()
        let service = AgentBarService(config: config, dependencies: AgentBarServiceDependencies(
            usage: GrokSwitchUsage(mappings: mappings),
            registry: InMemoryAgentRegistryStore(machine: machine, policy: config.accountPolicy.agents, clock: clock),
            switcher: GrokHomeSwitcher(store: self.store, homes: homes),
            clock: clock,
            leases: self.leases,
            liveAccounts: GrokSwitchLiveAccounts(
                matcher: GrokLiveAccountMatcher(homes: homes),
                accounts: [self.target])))
        return try await service.switchAccount(
            SwitchRequest(agentId: "fixture-agent", target: target, scope: scope, apply: true),
            current: AccountKey(rawValue: current)!)
    }

    func expectRefusal(_ result: SwitchResult, code: SwitchRefusalCode) async {
        #expect(!result.applied)
        #expect(result.refusal?.code == code)
        #expect(result.env == nil)
        #expect(result.lease == nil)
        #expect(result.refusal?.detail.contains(self.root.path) == false)
        #expect(result.refusal?.detail.contains("@") == false)
        #expect(await self.leases.leases(now: Self.now).isEmpty)
    }

    static func auth(userID: String, email: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "https://auth.x.ai::fixture": [
                "key": "synthetic-key", "auth_mode": "oidc", "user_id": userID, "email": email,
            ],
        ], options: [.sortedKeys])
    }
}

private struct GrokSwitchClock: AgentBarClock {
    func now() -> Date { GrokSwitchFixture.now }
}

private struct GrokSwitchUsage: UsageSource {
    let mappings: [AccountMapping]

    func observations() async throws -> [AccountUsageObservation] {
        self.mappings.map {
            AccountUsageObservation(
                ref: $0.ref,
                canSwitchTo: true,
                credentialState: .ok,
                windows: [WindowSample(kind: .credits, usedPercent: 20, resetsAt: nil, windowMinutes: nil)],
                measuredAt: GrokSwitchFixture.now)
        }
    }
}

private struct GrokSwitchLiveAccounts: LiveAccountSource {
    let matcher: GrokLiveAccountMatcher
    let accounts: [ManagedGrokAccount]

    func liveAccounts(mappings: [AccountMapping]) async -> [AccountProvider: AccountKey] {
        guard let ref = try? self.matcher.liveAccount(in: self.accounts),
              let mapping = mappings.first(where: { $0.ref == ref })
        else { return [:] }
        return [.grok: mapping.accountKey]
    }
}
