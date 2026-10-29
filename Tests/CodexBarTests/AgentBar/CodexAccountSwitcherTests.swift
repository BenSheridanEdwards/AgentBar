import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Darwin
import Foundation
import Testing

@Suite(.serialized, CodexCredentialFixtures())
@MainActor
struct CodexAccountSwitcherTests {
    @Test(arguments: [false, true])
    func `linked managed bot target refuses an external login by a different owner`(logout: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        let home = URL(fileURLWithPath: fixture.target.managedHomePath)
        try fixture.targetData.write(to: fixture.container.liveHomeURL.appendingPathComponent("auth.json"))
        try ManagedLiveCredentialHome(home: home, live: fixture.container.liveHomeURL)
            .attach(expectedAuth: fixture.targetData)
        if logout {
            try FileManager.default.removeItem(at: fixture.container.liveHomeURL.appendingPathComponent("auth.json"))
        } else {
            // Shared workspace IDs do not establish which person owns the credential.
            try fixture.container.writeLiveOAuthAuthFile(email: "foreign@example.com", accountID: "acct-target")
        }
        let result = try await fixture.apply(scope: .agent)
        #expect(!result.applied)
        #expect(result.refusal?.code == .credential)
        #expect(result.env == nil)
        #expect(await fixture.leases.leases(now: Fixture.now).isEmpty)
    }

    @Test
    func `machine switching refuses a linked target whose owner changed externally`() async throws {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        try fixture.targetData.write(to: fixture.container.liveHomeURL.appendingPathComponent("auth.json"))
        try ManagedLiveCredentialHome(
            home: URL(fileURLWithPath: fixture.target.managedHomePath), live: fixture.container.liveHomeURL)
            .attach(expectedAuth: fixture.targetData)
        let external = try fixture.container.writeLiveOAuthAuthFile(
            email: "foreign@example.com", accountID: "acct-target")
        let result = try await fixture.apply(scope: .machine)
        #expect(!result.applied)
        #expect(result.refusal?.code == .credential)
        #expect(result.env == nil)
        #expect(try fixture.container.liveAuthData() == external)
        #expect(await fixture.leases.leases(now: Fixture.now).isEmpty)
    }

    @Test(arguments: CodexSwitchScopeCase.allCases)
    func `default and requested scopes select isolated homes or preserve and promote`(
        _ scope: CodexSwitchScopeCase) async throws
    {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        let registry = try Data(contentsOf: fixture.container.managedStoreURL)
        let service = fixture.service(defaultScope: scope.defaultScope)

        let result = try await service.switchAccount(
            SwitchRequest(agentId: "fixture-agent", target: "codex-2", scope: scope.request, apply: true),
            current: Self.key("codex-1"))

        #expect(result.applied)
        #expect(result.refusal == nil)
        #expect(result.scope == scope.expected)
        #expect(result.scopeSource == (scope.request == nil ? .default : .request))
        #expect(!result.handoffRequired)
        #expect(try fixture.container.managedAuthData(for: fixture.target) == fixture.targetData)
        let leases = await fixture.leases.leases(now: Fixture.now)
        #expect(leases.count == 1)
        #expect(leases.first?.scope == scope.expected)
        #expect(leases.first?.accountKey == Self.key("codex-2"))
        if scope.expected == .agent {
            #expect(result.env?.CODEX_HOME == fixture.target.managedHomePath)
            #expect(result.env?.unset == ["OPENAI_API_KEY"])
            #expect(try fixture.container.liveAuthData() == fixture.liveData)
            #expect(try Data(contentsOf: fixture.container.managedStoreURL) == registry)
            #expect(await fixture.postChecks.load().isEmpty)
            #expect(!result.warnings.contains("codex-app-server-restart-recommended"))
        } else {
            try await fixture.expectPromotion(result)
        }
    }

    @Test(arguments: [false, true])
    func `live targets use the default home and a machine lease without writing credentials`(
        managed: Bool) async throws
    {
        let fixture = try Fixture(managedLive: managed)
        defer { fixture.container.tearDown() }
        let registry = try Data(contentsOf: fixture.container.managedStoreURL)
        let result = try await fixture.service().switchAccount(
            SwitchRequest(agentId: "fixture-agent", target: "codex-1", apply: true),
            current: Self.key("codex-2"))

        #expect(result.applied)
        #expect(result.scope == .agent)
        #expect(result.env != nil)
        #expect(result.env?.CODEX_HOME == fixture.container.liveHomeURL.path)
        #expect(result.env?.unset == ["OPENAI_API_KEY"])
        #expect(result.warnings.contains("uses-default-home"))
        #expect(try fixture.container.liveAuthData() == fixture.liveData)
        #expect(try fixture.container.managedAuthData(for: fixture.target) == fixture.targetData)
        #expect(try Data(contentsOf: fixture.container.managedStoreURL) == registry)
        #expect(await fixture.leases.leases(now: Fixture.now).first?.scope == .machine)
        #expect(await fixture.postChecks.load().isEmpty)
    }

    @Test(arguments: ["codex-1", "codex-2"])
    func `shared switch env exports the target home despite inherited managed home`(target: String) async throws {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        let result = try await fixture.service(baseEnvironment: [
            "HOME": fixture.container.rootURL.path,
            "CODEX_HOME": fixture.target.managedHomePath,
        ]).switchAccount(
            SwitchRequest(agentId: "fixture-agent", target: target, apply: true),
            current: Self.key(target == "codex-1" ? "codex-2" : "codex-1"))
        #expect(result.applied)
        #expect(result.refusal == nil)
        #expect(result.env?.CODEX_HOME == (target == "codex-1"
                ? fixture.container.liveHomeURL.path : fixture.target.managedHomePath))
        #expect(result.env?.unset == ["OPENAI_API_KEY"])
    }

    @Test(arguments: SwitchScope.allCases)
    func `missing managed authentication refuses and rolls back the claim`(_ scope: SwitchScope) async throws {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        try FileManager.default.removeItem(at: URL(fileURLWithPath: fixture.target.managedHomePath)
            .appendingPathComponent("auth.json"))
        let result = try await fixture.apply(scope: scope)

        try await fixture.expectRefusal(result, code: .credential)
        #expect(try fixture.container.loadAccounts().accounts.count == 1)
    }

    @Test(arguments: ["not-json", "{}"], SwitchScope.allCases)
    func `malformed or unresolved target authentication fails closed`(_ auth: String, scope: SwitchScope) async throws {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        let authURL = URL(fileURLWithPath: fixture.target.managedHomePath).appendingPathComponent("auth.json")
        let data = Data(auth.utf8)
        try data.write(to: authURL)
        let result = try await fixture.apply(scope: scope)

        try await fixture.expectRefusal(result, code: .credential)
        #expect(try Data(contentsOf: authURL) == data)
    }

    @Test(arguments: ["not-json", "{}"])
    func `unreadable live identity cannot permit a second credential writer`(_ auth: String) async throws {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        let data = Data(auth.utf8)
        try data.write(to: fixture.container.liveHomeURL.appendingPathComponent("auth.json"))
        let result = try await fixture.apply(scope: .agent)

        #expect(!result.applied)
        #expect(result.refusal?.code == .credential)
        #expect(result.env == nil)
        #expect(try fixture.container.liveAuthData() == data)
        #expect(try fixture.container.managedAuthData(for: fixture.target) == fixture.targetData)
        #expect(await fixture.leases.leases(now: Fixture.now).isEmpty)
        #expect(await fixture.postChecks.load().isEmpty)
    }

    @Test(arguments: SwitchScope.allCases)
    func `a selected workspace differing from saved authentication cannot switch`(_ scope: SwitchScope) async throws {
        let fixture = try Fixture(targetIsLive: true, workspaceAccountID: "acct-another-workspace")
        defer { fixture.container.tearDown() }
        let result = try await fixture.apply(scope: scope)

        try await fixture.expectRefusal(result, code: .adapterFailed)
        #expect(try fixture.container.managedAuthData(for: fixture.target) == fixture.targetData)
    }

    @Test(arguments: SwitchScope.allCases)
    func `a disappeared managed registry row is an unknown target`(_ scope: SwitchScope) async throws {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        try fixture.container.persistAccounts([])
        let result = try await fixture.apply(scope: scope)

        try await fixture.expectRefusal(result, code: .unknownTarget)
        #expect(try fixture.container.managedAuthData(for: fixture.target) == fixture.targetData)
    }

    @Test
    func `fixture auth files for one identity are byte identical`() throws {
        // Promotion copies live auth into the matching managed home, so the tests compare bytes.
        for _ in 0..<20 {
            let fixture = try Fixture(managedLive: true)
            defer { fixture.container.tearDown() }
            let live = try #require(fixture.managedLive)
            #expect(try fixture.container.managedAuthData(for: live) == fixture.liveData)
        }
    }

    @Test(arguments: [false, true])
    func `machine promotion ignores inherited managed homes including a symlink alias`(alias: Bool) async throws {
        let fixture = try Fixture(managedLive: true)
        defer { fixture.container.tearDown() }
        let live = try #require(fixture.managedLive)
        let managedHome = URL(fileURLWithPath: live.managedHomePath, isDirectory: true)
        let home = alias ? fixture.container.rootURL.appendingPathComponent("live-alias") : managedHome
        if alias {
            try FileManager.default.createSymbolicLink(at: home, withDestinationURL: managedHome)
        }
        let before = try fixture.container.managedAuthData(for: live)
        let result = try await fixture.service(liveHome: home).switchAccount(
            SwitchRequest(agentId: "fixture-agent", target: "codex-2", scope: .machine, apply: true),
            current: Self.key("codex-1"))

        try await fixture.expectPromotion(result)
        #expect(try fixture.container.managedAuthData(for: live) == before)
        #expect(try fixture.container.managedAuthData(for: fixture.target) == fixture.targetData)
    }

    @Test
    func `a held provider lock returns lock busy without a credential write`() async throws {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        let lockURL = try #require(fixture.container.fileStore.lockURL)
        let descriptor = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        #expect(descriptor >= 0)
        guard descriptor >= 0 else { return }
        defer { _ = flock(descriptor, LOCK_UN); _ = close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        let result = try await fixture.apply(scope: .machine)

        try await fixture.expectRefusal(result, code: .lockBusy)
        #expect(try fixture.container.loadAccounts().accounts.count == 1)
    }

    @Test
    func `live matching uses runtime identity despite a stale saved email`() async throws {
        let fixture = try Fixture(targetIsLive: true)
        defer { fixture.container.tearDown() }
        let result = try await fixture.apply(scope: .agent)

        #expect(result.applied)
        #expect(result.env?.CODEX_HOME == fixture.container.liveHomeURL.path)
        #expect(result.env?.unset == ["OPENAI_API_KEY"])
        #expect(result.warnings.contains("uses-default-home"))
        #expect(try fixture.container.liveAuthData() == fixture.liveData)
    }

    @Test(arguments: [nil, "", "  "] as [String?])
    func `missing or blank Codex home uses only the injected user home`(_ value: String?) async throws {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        let userHome = fixture.container.rootURL.appendingPathComponent("fallback", isDirectory: true)
        let fallback = userHome.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        let authURL = fallback.appendingPathComponent("auth.json")
        try fixture.liveData.write(to: authURL)
        var environment = ["HOME": fixture.container.rootURL.path]
        environment["CODEX_HOME"] = value
        let result = try await fixture.service(baseEnvironment: environment, userHome: userHome).switchAccount(
            SwitchRequest(agentId: "fixture-agent", target: "codex-2", scope: .machine, apply: true),
            current: Self.key("codex-1"))

        #expect(result.applied)
        #expect(result.warnings.contains("codex-app-server-restart-recommended"))
        #expect(try Data(contentsOf: authURL) == fixture.targetData)
        #expect(try fixture.container.liveAuthData() == fixture.liveData)
        let displaced = try #require(fixture.container.loadAccounts().accounts.first { $0.id != fixture.target.id })
        #expect(try fixture.container.managedAuthData(for: displaced) == fixture.liveData)
    }

    @Test
    func `converged machine promotion does not recommend restarting the app server`() async throws {
        let fixture = try Fixture(targetIsLive: true)
        defer { fixture.container.tearDown() }
        let registry = try Data(contentsOf: fixture.container.managedStoreURL)
        let result = try await fixture.apply(scope: .machine)

        #expect(result.applied)
        #expect(result.refusal == nil)
        #expect(result.env == nil)
        #expect(!result.warnings.contains("codex-app-server-restart-recommended"))
        #expect(try fixture.container.liveAuthData() == fixture.liveData)
        #expect(try Data(contentsOf: fixture.container.managedStoreURL) == registry)
    }

    @Test
    func `provider handoffs return the target Codex home without promoting`() async throws {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        let result = try await fixture.service(defaultScope: .machine).switchAccount(
            SwitchRequest(agentId: "fixture-agent", target: "codex-2", scope: .machine, apply: true),
            current: Self.key("claude-1"))

        #expect(result.applied)
        #expect(result.handoffRequired)
        #expect(result.scope == .agent)
        #expect(result.scopeSource == .request)
        #expect(result.env?.CODEX_HOME == fixture.target.managedHomePath)
        #expect(result.env?.unset == ["OPENAI_API_KEY"])
        #expect(result.warnings.contains("scope-ignored-for-handoff"))
        #expect(try fixture.container.liveAuthData() == fixture.liveData)
        #expect(await fixture.postChecks.load().isEmpty)
    }

    @Test
    func `OpenCode Go handoff has no environment even when its usage is exhausted`() async throws {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        let result = try await fixture.service().switchAccount(
            SwitchRequest(agentId: "fixture-agent", target: "opencodego", apply: true),
            current: Self.key("codex-1"))

        #expect(result.applied)
        #expect(result.handoffRequired)
        #expect(result.env == nil)
        #expect(result.warnings.contains("opencodego-exhausted"))
        #expect(try fixture.container.liveAuthData() == fixture.liveData)
        #expect(try fixture.container.managedAuthData(for: fixture.target) == fixture.targetData)
    }

    private static func key(_ value: String) -> AccountKey { AccountKey(rawValue: value)! }
}

enum CodexSwitchScopeCase: String, CaseIterable, Sendable {
    case defaultAgent, defaultMachine, requestedAgent, requestedMachine

    var defaultScope: SwitchScope {
        switch self {
        case .defaultAgent, .requestedMachine: .agent
        case .defaultMachine, .requestedAgent: .machine
        }
    }

    var request: SwitchScope? {
        switch self {
        case .defaultAgent, .defaultMachine: nil
        case .requestedAgent: .agent
        case .requestedMachine: .machine
        }
    }

    var expected: SwitchScope {
        self.request ?? self.defaultScope
    }
}

@MainActor
private struct Fixture {
    static let now = Date(timeIntervalSince1970: 1_792_842_000)
    let container: CodexAccountPromotionTestContainer
    let target: ManagedCodexAccount
    let managedLive: ManagedCodexAccount?
    let liveData: Data
    let targetData: Data
    let leases = InMemoryLeaseStore()
    let postChecks = InMemoryPostCheckStore()

    init(managedLive: Bool = false, targetIsLive: Bool = false, workspaceAccountID: String? = nil) throws {
        self.container = try CodexAccountPromotionTestContainer(
            suiteName: "agentbar-codex-switch-\(UUID().uuidString)",
            liveHomeName: ".codex")
        self.liveData = try self.container.writeLiveOAuthAuthFile(
            email: "original@example.com", accountID: "acct-original")
        self.target = try self.container.createManagedAccount(
            persistedEmail: targetIsLive ? "stale@example.com" : "target@example.com",
            authEmail: targetIsLive ? "original@example.com" : "target@example.com",
            authAccountID: targetIsLive ? "acct-original" : "acct-target",
            workspaceAccountID: workspaceAccountID)
        self.targetData = try self.container.managedAuthData(for: self.target)
        self.managedLive = try managedLive ? self.container.createManagedAccount(
            persistedEmail: "original@example.com", authAccountID: "acct-original") : nil
        try self.container.persistAccounts([self.target] + [self.managedLive].compactMap(\.self))
    }

    func service(
        defaultScope: SwitchScope = .agent,
        liveHome: URL? = nil,
        baseEnvironment: [String: String]? = nil,
        userHome: URL? = nil) -> AgentBarService
    {
        var policy = AccountPolicy.default
        policy.switching.defaultScope[.codex] = defaultScope
        let machine = MachineID(rawValue: "fixture-mac")!
        let clock = FixtureClock(date: Self.now)
        let config = AgentBarConfig(
            machine: MachineConfig(id: machine), accounts: self.mappings, accountPolicy: policy)
        let homes = AgentBarHomes(
            baseEnvironment: baseEnvironment ?? [
                "HOME": self.container.rootURL.path,
                "CODEX_HOME": (liveHome ?? self.container.liveHomeURL).path,
                "OPENAI_API_KEY": "synthetic-environment-key",
            ],
            userHome: userHome ?? self.container.rootURL)
        let switcher = CodexAccountSwitcher(
            store: self.container.fileStore,
            managedHomesRoot: self.container.managedHomesURL,
            homes: homes,
            fileManager: NoHomeLookupFileManager(fallback: self.container.rootURL))
        return AgentBarService(config: config, dependencies: AgentBarServiceDependencies(
            usage: FixtureUsage(mappings: self.mappings, date: Self.now),
            registry: InMemoryAgentRegistryStore(machine: machine, policy: policy.agents, clock: clock),
            switcher: CompositeAccountSwitcher(codex: switcher),
            clock: clock,
            leases: self.leases,
            postChecks: self.postChecks,
            liveAccounts: FixtureLiveAccounts()))
    }

    func apply(scope: SwitchScope) async throws -> SwitchResult {
        try await self.service().switchAccount(
            SwitchRequest(agentId: "fixture-agent", target: "codex-2", scope: scope, apply: true),
            current: AccountKey(rawValue: "codex-1")!)
    }

    func expectPromotion(_ result: SwitchResult) async throws {
        #expect(result.env == nil)
        #expect(result.warnings.contains("codex-app-server-restart-recommended"))
        #expect(try self.container.liveAuthData() == self.targetData)
        let accounts = try self.container.loadAccounts().accounts
        #expect(accounts.count == 2)
        let displaced = try #require(accounts.first { $0.id != self.target.id })
        #expect(displaced.email == "original@example.com")
        #expect(displaced.managedHomePath.hasPrefix(self.container.managedHomesURL.path + "/"))
        #expect(try self.container.managedAuthData(for: displaced) == self.liveData)
        let checks = await self.postChecks.load()
        #expect(checks.count == 1)
        #expect(checks.first?.expected.rawValue == "codex-2")
        #expect(checks.first?.previous?.rawValue == "codex-1")
        #expect(checks.first?.dueAt == Self.now.addingTimeInterval(600))
    }

    func expectRefusal(_ result: SwitchResult, code: SwitchRefusalCode) async throws {
        #expect(!result.applied)
        #expect(result.refusal?.code == code)
        #expect(result.lease == nil)
        #expect(result.env == nil)
        #expect(result.refusal?.detail.contains(self.container.rootURL.path) == false)
        #expect(result.refusal?.detail.contains("@") == false)
        #expect(try self.container.liveAuthData() == self.liveData)
        #expect(await self.leases.leases(now: Self.now).isEmpty)
        #expect(await self.postChecks.load().isEmpty)
    }

    private var mappings: [AccountMapping] {
        [
            Self.mapping(
                "codex-1",
                provider: .codex,
                source: self.managedLive == nil ? .codexSystem : .codexManaged,
                id: self.managedLive?.id.uuidString ?? "live"),
            Self.mapping("codex-2", provider: .codex, source: .codexManaged, id: self.target.id.uuidString),
            Self.mapping("claude-1", provider: .claude, source: .claudeSwap, id: "1"),
            Self.mapping("opencodego", provider: .opencodego, source: .opencodegoAmbient, id: "default"),
        ]
    }

    private static func mapping(
        _ key: String, provider: AccountProvider, source: AccountSourceKind, id: String) -> AccountMapping
    {
        AccountMapping(
            accountKey: AccountKey(rawValue: key)!,
            provider: provider,
            label: key,
            source: AccountSourceRef(kind: source, id: id))
    }
}

private struct FixtureUsage: UsageSource {
    let mappings: [AccountMapping]
    let date: Date

    func observations() async throws -> [AccountUsageObservation] {
        self.mappings.map { mapping in
            AccountUsageObservation(
                ref: mapping.ref,
                isActive: mapping.accountKey.rawValue == "codex-1",
                canSwitchTo: true,
                credentialState: .ok,
                windows: [.session, .weekly].map {
                    WindowSample(
                        kind: $0,
                        usedPercent: mapping.provider == .opencodego ? 100 : 20,
                        resetsAt: self.date.addingTimeInterval(3600),
                        windowMinutes: 300)
                },
                measuredAt: self.date)
        }
    }
}

private struct FixtureClock: AgentBarClock {
    let date: Date
    func now() -> Date { self.date }
}

private struct FixtureLiveAccounts: LiveAccountSource {
    func liveAccounts(mappings _: [AccountMapping]) async -> [AccountProvider: AccountKey] {
        [.codex: AccountKey(rawValue: "codex-1")!]
    }
}

private final class NoHomeLookupFileManager: FileManager, @unchecked Sendable {
    let fallback: URL

    init(fallback: URL) {
        self.fallback = fallback
        super.init()
    }

    override var homeDirectoryForCurrentUser: URL {
        Issue.record("Codex switching must use the injected home instead of discovering the current user's home")
        return self.fallback
    }
}
