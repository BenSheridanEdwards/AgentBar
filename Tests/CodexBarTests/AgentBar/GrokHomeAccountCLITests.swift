import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct GrokHomeAccountCLITests {
    @Test(arguments: ["system", "managed", "live"])
    func `Grok no op switches export an explicit absolute home and scrub the token`(kind: String) async throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        let home = fixture.userHome.appendingPathComponent("managed")
        try fixture.writeAuth(home: home, userID: "added", email: fixture.account.email)
        let account = ManagedGrokAccount(
            id: fixture.account.id,
            email: fixture.account.email,
            userID: "added",
            managedHomePath: "~/managed",
            createdAt: 1,
            updatedAt: 1,
            lastAuthenticatedAt: 1)
        try fixture.store.storeAccounts(ManagedGrokAccountSet(version: 1, accounts: [account]))
        if kind == "live" {
            try fixture.writeAuth(home: fixture.liveHome, userID: "added", email: fixture.account.email)
        }
        let mapping = try AccountMapping(
            accountKey: #require(AccountKey(rawValue: "grok-1")),
            provider: .grok,
            label: "Grok fixture",
            source: .init(
                kind: kind == "system" ? .grokSystem : .grokManaged,
                id: kind == "system" ? "live" : account.id.uuidString))
        let configURL = fixture.root.appendingPathComponent("config.json")
        // Opt Grok back in for this test because work policy excludes it by default.
        let config = AgentBarConfig(accounts: [mapping], accountPolicy: AccountPolicy(excludedProviders: []))
        try AgentBarJSON.encoder().encode(config).write(to: configURL)
        try AgentBarConfigFile(url: configURL).update {
            $0["version"] = Data("1".utf8)
            $0["providers"] = Data("[]".utf8)
        }
        let runtime = try AgentBarCLIRuntime.make(
            paths: fixture.paths,
            homes: AgentBarHomes(baseEnvironment: ["GROK_HOME": fixture.liveHome.path], userHome: fixture.userHome),
            configURL: configURL,
            usage: GrokCLISwitchUsage(mapping: mapping),
            inUse: NoInUseProcesses())
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors()).resolve(argv: [
            "accounts", "switch", "--agent", "fixture-agent", "--current", "grok-1", "--target", "grok-1",
            "--apply", "--format", "sh",
        ])
        let output = try await CodexBarCLI.accountsSwitchOutput(
            request: AccountsSwitchCommandRequest(path: invocation.path, values: invocation.parsedValues),
            runtime: runtime)
        let expected = kind == "managed" ? home.path : fixture.liveHome.path
        #expect(output.exitCode == 0)
        #expect(output.stdout.contains("export GROK_HOME='\(expected)'"))
        #expect(output.stdout.contains("unset GROK_OAUTH_TOKEN"))
    }

    @Test
    func `all accounts lists system then managed homes using the injected user home`() throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        let accounts = try #require(try fixture.resolve(all: true))
        #expect(accounts.map(\.id) == ["system", fixture.account.id.uuidString.lowercased()])
        #expect(accounts.map(\.active) == [true, false])
        #expect(accounts[0].homePath == fixture.userHome.appendingPathComponent(".grok").path)
        #expect(accounts[1].homePath == fixture.account.managedHomePath)
    }

    @Test
    func `dashboard managed owner uses system credentials when the owner is live`() throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        let systemHome = fixture.userHome.appendingPathComponent(".grok")
        try fixture.writeAuth(home: systemHome, userID: "added", email: fixture.account.email)
        let accounts = try #require(try fixture.resolve(all: true))
        #expect(accounts[1].homePath == systemHome.path)
    }

    @Test
    func `selectors match email case insensitively UUID or system`() throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        for selector in ["ADDED@EXAMPLE.COM", fixture.account.id.uuidString] {
            #expect(try fixture.resolve(label: selector)?.first?.id == fixture.account.id.uuidString.lowercased())
        }
        #expect(try fixture.resolve(label: "system")?.first?.id == "system")
        #expect(throws: GrokHomeAccountCLIError.accountNotFound("missing")) {
            try fixture.resolve(label: "missing")
        }
    }

    @Test
    func `ordinary usage follows managed selection and invalid selections fall back to system`() throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        #expect(try fixture.resolve() == nil)
        #expect(try fixture.resolve(active: .managedAccount(id: fixture.account.id))?.first?.active == true)
        #expect(try fixture.resolve(active: .managedAccount(id: UUID())) == nil)
    }

    @Test
    func `pasted tokens and index selection pause managed homes`() throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        #expect(try fixture.resolve(all: true, tokens: true) == nil)
        #expect(try fixture.resolve(label: "added@example.com", tokens: true) == nil)
        #expect(try fixture.resolve(index: 0) == nil)
    }

    @Test
    func `zero managed homes preserves ordinary ambient selection`() throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        try fixture.store.storeAccounts(ManagedGrokAccountSet(version: 1, accounts: []))
        #expect(try fixture.resolve(all: true) == nil)
        #expect(try fixture.resolve(label: "system") == nil)
    }

    @Test
    func `dashboard all accounts retains one system row with zero managed homes`() throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        try fixture.store.storeAccounts(ManagedGrokAccountSet(version: 1, accounts: []))
        let context = try TokenAccountCLIContext(
            selection: TokenAccountCLISelection(label: nil, index: nil, allAccounts: true),
            config: fixture.config(),
            verbose: false,
            baseEnvironment: ["HOME": fixture.userHome.path],
            managedGrokAccountStoreURL: fixture.paths.managedGrokAccounts,
            grokUserHome: fixture.userHome,
            configStore: CodexBarConfigStore(fileURL: fixture.root.appendingPathComponent("config.json")))
        #expect(try context.grokHomeAccounts()?.map(\.id) == ["system"])
    }

    @Test
    func `ambient resolution never selects a configured managed Grok home`() throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        let context = try TokenAccountCLIContext(
            selection: TokenAccountCLISelection(label: nil, index: nil, allAccounts: true),
            config: fixture.config(active: .managedAccount(id: fixture.account.id)),
            verbose: false,
            resolutionScope: .ambientAccount,
            baseEnvironment: ["HOME": fixture.userHome.path],
            managedGrokAccountStoreURL: fixture.paths.managedGrokAccounts,
            grokUserHome: fixture.userHome,
            configStore: CodexBarConfigStore(fileURL: fixture.root.appendingPathComponent("config.json")))
        #expect(try context.grokHomeAccounts() == nil)
    }

    @Test
    func `dashboard requests all Grok homes even without pasted tokens`() {
        let config = CodexBarConfig(providers: [ProviderConfig(id: .grok, enabled: true)])
        #expect(CodexBarCLI.serveIncludesConfiguredAccounts(provider: .grok, config: config, allAccounts: true))
        #expect(!CodexBarCLI.serveIncludesConfiguredAccounts(provider: .grok, config: config, allAccounts: false))
    }

    @Test
    func `display selection is independent from the live Grok owner`() async throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        let second = try fixture.addAccount(userID: "second", email: "second@example.com")
        try fixture.writeAuth(home: fixture.liveHome, userID: "added", email: fixture.account.email)
        let source = fixture.source(active: .managedAccount(id: second.id)) { _, context in
            let email = context.env["GROK_HOME"] == fixture.liveHome.path ? fixture.account.email : second.email
            return GrokUsageFixture.outcome(email: email)
        }
        let rows = try await source.observations()
        #expect(rows.map(\.isActive) == [true, false])
        #expect(rows.map(\.isDisplaySelected) == [false, true])
    }

    @Test
    func `unreadable stores refuse explicit and selected managed routes`() throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        try Data("invalid".utf8).write(to: fixture.paths.managedGrokAccounts)
        #expect(try fixture.resolve() == nil)
        #expect(throws: GrokHomeAccountCLIError.unreadableAccountStore) { try fixture.resolve(all: true) }
        #expect(throws: GrokHomeAccountCLIError.unreadableAccountStore) {
            try fixture.resolve(active: .managedAccount(id: fixture.account.id))
        }
    }

    @Test
    func `zero managed homes yields exactly one system observation with scoped OAuth`() async throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        try fixture.store.storeAccounts(ManagedGrokAccountSet(version: 1, accounts: []))
        let source = fixture.source { provider, context in
            #expect(provider == .grok)
            #expect(context.sourceMode == .oauth)
            #expect(context.env["GROK_HOME"] == fixture.liveHome.path)
            #expect(context.env["GROK_OAUTH_TOKEN"] == nil)
            return GrokUsageFixture.outcome(email: "live@example.com")
        }
        let rows = try await source.observations()
        #expect(rows.map(\.ref.accountId) == ["grok-system:live"])
        #expect(rows.first?.credentialState == .ok)
    }

    @Test
    func `two homes yield two distinct account observations and scrub ambient tokens`() async throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        let second = try fixture.addAccount(userID: "second", email: "second@example.com")
        let source = fixture.source { _, context in
            #expect(context.sourceMode == .oauth)
            #expect(context.env["GROK_OAUTH_TOKEN"] == nil)
            let email = context.env["GROK_HOME"] == second.managedHomePath
                ? second.email : fixture.account.email
            return GrokUsageFixture.outcome(email: email)
        }
        let rows = try await source.observations()
        #expect(rows.count == 2)
        #expect(Set(rows.map(\.ref.accountId)).count == 2)
        #expect(rows.allSatisfy { $0.ref.source == .grokManaged && $0.credentialState == .ok })
        #expect(source.cachedAccounts(for: .grok).count == 2)
    }

    @Test
    func `live managed owner uses the live home instead of its copied credentials`() async throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        try fixture.writeAuth(
            home: fixture.liveHome,
            userID: #require(fixture.account.userID),
            email: fixture.account.email)
        let source = fixture.source { _, context in
            #expect(context.env["GROK_HOME"] == fixture.liveHome.path)
            return GrokUsageFixture.outcome(email: fixture.account.email)
        }
        let rows = try await source.observations()
        #expect(rows.count == 1)
        #expect(rows.first?.isActive == true)
    }

    @Test
    func `foreign credentials prevent fetching and never expose usage`() async throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        try fixture.writeAuth(
            home: URL(fileURLWithPath: fixture.account.managedHomePath),
            userID: "foreign",
            email: fixture.account.email)
        let source = fixture.source { _, _ in
            Issue.record("Foreign home must be rejected before fetch")
            return GrokUsageFixture.outcome(email: fixture.account.email)
        }
        let rows = try await source.observations()
        #expect(rows.first?.credentialState == .needsReauth)
        #expect(rows.first?.windows.isEmpty == true)
    }

    @Test
    func `foreign fetched email fails closed even when auth owner matches`() async throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        let source = fixture.source { _, _ in GrokUsageFixture.outcome(email: "foreign@example.com") }
        let rows = try await source.observations()
        #expect(rows.first?.credentialState == .needsReauth)
        #expect(rows.first?.windows.isEmpty == true)
    }

    @Test
    func `missing fetched owner evidence discards successful managed usage`() async throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        let source = fixture.source { _, _ in GrokUsageFixture.outcome(email: nil) }
        let rows = try await source.observations()
        #expect(rows.first?.credentialState == .needsReauth)
        #expect(rows.first?.windows.isEmpty == true)
        #expect(rows.first?.measuredAt == nil)
    }

    @Test
    func `credential owner drift during a fetch discards its result`() async throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        let source = fixture.source { _, context in
            do {
                try fixture.writeAuth(
                    home: URL(fileURLWithPath: context.env["GROK_HOME"]!),
                    userID: "foreign",
                    email: "foreign@example.com")
            } catch { Issue.record(error) }
            return GrokUsageFixture.outcome(email: fixture.account.email)
        }
        let rows = try await source.observations()
        #expect(rows.first?.credentialState == .needsReauth)
    }

    @Test
    func `token observations take precedence over stored homes`() async throws {
        let fixture = try GrokUsageFixture()
        defer { fixture.remove() }
        let source = fixture.source(tokens: true) { _, context in
            #expect(context.env["GROK_OAUTH_TOKEN"] == "synthetic-token")
            return GrokUsageFixture.outcome(email: "token@example.com")
        }
        let rows = try await source.observations()
        #expect(rows.count == 1)
        #expect(rows.first?.ref.source == .tokenAccount)
    }
}

private struct GrokUsageFixture: Sendable {
    let root: URL
    let userHome: URL
    let liveHome: URL
    let paths: AgentBarStatePaths
    let account: ManagedGrokAccount

    var store: FileManagedGrokAccountStore {
        FileManagedGrokAccountStore(fileURL: self.paths.managedGrokAccounts)
    }

    init() throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        self.userHome = self.root.appendingPathComponent("user")
        self.liveHome = self.root.appendingPathComponent("live")
        self.paths = AgentBarStatePaths(root: self.root.appendingPathComponent("state"))
        self.account = ManagedGrokAccount(
            id: UUID(),
            email: "added@example.com",
            userID: "added",
            managedHomePath: self.paths.managedGrokHomes.appendingPathComponent(UUID().uuidString).path,
            createdAt: 1,
            updatedAt: 1,
            lastAuthenticatedAt: 1)
        try self.store.storeAccounts(ManagedGrokAccountSet(version: 1, accounts: [self.account]))
        try self.writeAuth(
            home: URL(fileURLWithPath: self.account.managedHomePath),
            userID: "added",
            email: self.account.email)
        try self.writeAuth(home: self.liveHome, userID: "live", email: "live@example.com")
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }

    func config(active: GrokActiveSource = .liveSystem, tokens: Bool = false) -> CodexBarConfig {
        let tokenData: ProviderTokenAccountData? = tokens ? ProviderTokenAccountData(
            version: 1,
            accounts: [ProviderTokenAccount(
                id: UUID(), label: "Pasted", token: "synthetic-token", addedAt: 0, lastUsed: nil)], activeIndex: 0) :
            nil
        var provider = ProviderConfig(id: .grok, enabled: true, tokenAccounts: tokenData)
        provider.grokActiveSource = active
        return CodexBarConfig(providers: [provider])
    }

    func resolve(
        label: String? = nil,
        index: Int? = nil,
        all: Bool = false,
        active: GrokActiveSource = .liveSystem,
        tokens: Bool = false) throws -> [GrokHomeCLIAccount]?
    {
        try GrokHomeAccountCLI.resolve(
            selection: TokenAccountCLISelection(label: label, index: index, allAccounts: all),
            config: self.config(active: active, tokens: tokens),
            baseEnvironment: ["HOME": self.userHome.path, "GROK_HOME": self.liveHome.path],
            userHome: self.userHome,
            store: self.store)
    }

    func source(
        active: GrokActiveSource = .liveSystem,
        tokens: Bool = false,
        fetch: @escaping CLIAgentBarUsageSource.UsageFetcher) -> CLIAgentBarUsageSource
    {
        CLIAgentBarUsageSource(
            config: self.config(active: active, tokens: tokens),
            paths: self.paths,
            homes: AgentBarHomes(
                baseEnvironment: [
                    "HOME": self.userHome.path,
                    "GROK_HOME": self.liveHome.path,
                    "GROK_OAUTH_TOKEN": "ambient",
                ],
                userHome: self.userHome),
            configURL: self.root.appendingPathComponent("config.json"),
            cached: false,
            fetchUsage: fetch)
    }

    func addAccount(userID: String, email: String) throws -> ManagedGrokAccount {
        let account = ManagedGrokAccount(
            id: UUID(),
            email: email,
            userID: userID,
            managedHomePath: self.paths.managedGrokHomes.appendingPathComponent(UUID().uuidString).path,
            createdAt: 1,
            updatedAt: 1,
            lastAuthenticatedAt: 1)
        try self.writeAuth(home: URL(fileURLWithPath: account.managedHomePath), userID: userID, email: email)
        try self.store.storeAccounts(ManagedGrokAccountSet(version: 1, accounts: [self.account, account]))
        return account
    }

    func writeAuth(home: URL, userID: String, email: String) throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["https://auth.x.ai::fixture": [
            "key": "synthetic-token", "user_id": userID, "email": email,
        ]]).write(to: home.appendingPathComponent("auth.json"))
    }

    static func outcome(email: String?) -> ProviderFetchOutcome {
        ProviderFetchOutcome(
            result: .success(ProviderFetchResult(
                usage: UsageSnapshot(
                    primary: RateWindow(usedPercent: 25, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
                    secondary: nil,
                    tertiary: nil,
                    updatedAt: Date(),
                    identity: ProviderIdentitySnapshot(
                        providerID: .grok, accountEmail: email, accountOrganization: nil, loginMethod: nil)),
                credits: nil,
                dashboard: nil,
                sourceLabel: "fixture",
                strategyID: "fixture",
                strategyKind: .oauth)),
            attempts: [])
    }
}

private struct GrokCLISwitchUsage: UsageSource {
    let mapping: AccountMapping

    func observations() async throws -> [AccountUsageObservation] {
        [AccountUsageObservation(
            ref: self.mapping.ref,
            credentialState: .ok,
            windows: [WindowSample(kind: .credits, usedPercent: 25, resetsAt: nil, windowMinutes: nil)],
            measuredAt: Date())]
    }
}
