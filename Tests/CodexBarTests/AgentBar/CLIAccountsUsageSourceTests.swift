import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

extension CLIAccountsCommandTests {
    struct UsageSourceTests {
        @Test
        func `provider failures preserve other accounts and drain every child`() async throws {
            let fixture = try AccountsUsageFixture()
            defer { fixture.remove() }
            let config = try CodexBarConfig.decode(from: Data(#"""
            {"version":1,"providers":[{"id":"codex","enabled":true},{"id":"claude","enabled":true},
            {"id":"grok","enabled":true},{"id":"opencodego","enabled":true}],
            "accounts":[{"accountKey":"codex-1","provider":"codex","label":"Codex 1",
            "source":{"kind":"codex-managed","id":"00000000-0000-0000-0000-000000000001"}}]}
            """#.utf8))
            let calls = AccountsUsageCalls()
            let source = fixture.source(config: config, cached: false) { provider in
                #expect(ProviderInteractionContext.current == .background)
                await calls.started(provider)
                if provider == .codex { throw AccountsUsageFailure.privateDiagnostic }
                for _ in 0..<5 {
                    await Task.yield()
                }
                await calls.finished(provider)
                return [AccountsUsageFixture.account(provider: provider)]
            }
            let observations = try await ProviderInteractionContext.$current.withValue(.userInitiated) {
                try await source.observations()
            }
            #expect(await calls.startedProviders == Set([.codex, .claude, .grok, .opencodego]))
            #expect(await calls.finishedProviders == Set([.claude, .grok, .opencodego]))
            #expect(observations.filter { $0.ref.provider != .codex }.count == 3)
            let failed = try #require(observations.first { $0.ref.accountId ==
                    "codex-managed:00000000-0000-0000-0000-000000000001"
            })
            #expect(failed.credentialState == .unknown)
            #expect(failed.error != nil)
            #expect(failed.windows.isEmpty)
            let encoded = try AgentBarJSON.encoder().encode(observations)
            let text = try #require(String(data: encoded, encoding: .utf8))
            #expect(!text.contains("private@example.com"))
            #expect(!text.contains("sk-synthetic"))
            #expect(!text.contains("/Users/private"))
        }

        @Test
        func `collection respects enabled providers and the supported account boundary`() async throws {
            let fixture = try AccountsUsageFixture()
            defer { fixture.remove() }
            let config = CodexBarConfig(providers: [
                ProviderConfig(id: .codex, enabled: false),
                ProviderConfig(id: .grok, enabled: true),
                ProviderConfig(id: .cursor, enabled: true),
            ])
            let calls = AccountsUsageCalls()
            let source = fixture.source(config: config, cached: false) { provider in
                await calls.started(provider)
                return [AccountsUsageFixture.account(provider: provider)]
            }
            let observations = try await source.observations()
            #expect(await calls.startedProviders == Set([.grok]))
            #expect(observations.map(\.ref.accountId) == ["grok-system:live"])
        }

        @Test
        func `cached usage reads only injected saved snapshots and keeps measurement age`() async throws {
            let fixture = try AccountsUsageFixture()
            defer { fixture.remove() }
            let account = try fixture.writeCodexCache()
            try fixture.writeClaudeCache()
            var codex = ProviderConfig(id: .codex, enabled: true)
            codex.codexActiveSource = .managedAccount(id: account.id)
            var claude = ProviderConfig(id: .claude, enabled: true)
            claude.claudeSwapEnabled = true
            // The path is deliberately absent. Cached collection must never execute it.
            claude.claudeSwapExecutablePath = fixture.root.appendingPathComponent("missing-cswap").path
            let config = try fixture.claudeConfig(providers: [codex, claude])
            let calls = AccountsUsageCalls()
            let source = fixture.source(config: config, cached: true) { provider in
                await calls.started(provider)
                throw AccountsUsageFailure.privateDiagnostic
            }
            let observations = try await CodexCredentialFileAccess.withFixtureScope(.init(roots: [fixture.root])) {
                try await source.observations()
            }
            #expect(await calls.startedProviders.isEmpty)
            let managed = try #require(observations.first { $0.ref.source == .codexManaged })
            #expect(managed.ref.opaqueID == account.id.uuidString.lowercased())
            #expect(managed.isDisplaySelected)
            #expect(!managed.isActive)
            #expect(managed.measuredAt == AccountsUsageFixture.measuredAt)
            #expect(managed.windows.first?.usedPercent == 78)
            let retained = try #require(observations.first { $0.ref.accountId == "claude-swap:2" })
            #expect(retained.measuredAt == AccountsUsageFixture.measuredAt)
            #expect(retained.windows.first?.usedPercent == 39)
            #expect(retained.isActive)
            #expect(retained.localLoginState == .signedIn)
        }

        @Test
        func `ambient collection scopes every home and uses only the injected fetcher`() async throws {
            let fixture = try AccountsUsageFixture()
            defer { fixture.remove() }
            let calls = AccountsUsageCalls()
            let source = CLIAgentBarUsageSource(
                config: CodexBarConfig(providers: [ProviderConfig(id: .grok, enabled: true)]),
                paths: AgentBarStatePaths(root: fixture.root),
                homes: AgentBarHomes(baseEnvironment: ["PATH": fixture.root.path], userHome: fixture.root),
                configURL: fixture.root.appendingPathComponent("config.json"),
                cached: false,
                fetchUsage: { provider, context in
                    await calls.started(provider)
                    #expect(provider == .grok)
                    #expect(ProviderInteractionContext.current == .background)
                    #expect(context.env["HOME"] == fixture.root.path)
                    #expect(context.env["CODEX_HOME"] == fixture.root.appendingPathComponent(".codex").path)
                    #expect(context.env["GROK_HOME"] == fixture.root.appendingPathComponent(".grok").path)
                    #expect(context.env["CLAUDE_CONFIG_DIR"] == nil)
                    #expect(context.env["PATH"] == fixture.root.path)
                    return ProviderFetchOutcome(result: .success(ProviderFetchResult(
                        usage: AccountsUsageFixture.snapshot(used: 20),
                        credits: nil,
                        dashboard: nil,
                        sourceLabel: "fixture",
                        strategyID: "fixture",
                        strategyKind: .oauth)), attempts: [])
                })
            let observations = try await source.observations()
            #expect(await calls.startedProviders == Set([.grok]))
            #expect(observations.count == 1)
            #expect(observations.first?.ref.accountId == "grok-system:live")
            #expect(observations.first?.isActive == true)
            #expect(observations.first?.credentialState == .ok)
            #expect(observations.first?.windows.first?.usedPercent == 20)
            #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("config.json").path))
        }

        @Test
        func `Claude list uses native login with a temporary home and ignores the legacy adapter`() async throws {
            let fixture = try AccountsUsageFixture()
            defer { fixture.remove() }
            try fixture.writeClaudeLogin()
            var claude = ProviderConfig(id: .claude, enabled: true)
            claude.claudeSwapEnabled = true
            claude.claudeSwapExecutablePath = fixture.root.appendingPathComponent("missing-adapter").path
            let calls = AccountsUsageCalls()
            let source = try CLIAgentBarUsageSource(
                config: fixture.claudeConfig(providers: [claude]),
                paths: AgentBarStatePaths(root: fixture.root),
                homes: AgentBarHomes(baseEnvironment: ["PATH": fixture.root.path], userHome: fixture.root),
                configURL: fixture.root.appendingPathComponent("config.json"),
                cached: false,
                fetchUsage: { _, _ in
                    Issue.record("Native Claude enumeration fell through to a provider fetch")
                    return ProviderFetchOutcome(result: .failure(AccountsUsageFailure.privateDiagnostic), attempts: [])
                },
                nativeClaudeRefresh: {
                    await calls.started(.claude)
                    return .init(
                        identity: .init(email: "fixture@example.com"),
                        state: .signedIn,
                        usage: AccountsUsageFixture.snapshot(used: 39).replacing(identity: .value(.init(
                            providerID: .claude,
                            accountEmail: "fixture@example.com",
                            accountOrganization: nil,
                            loginMethod: nil))))
                },
                now: { AccountsUsageFixture.measuredAt })
            let observations = try await source.observations()
            #expect(await calls.startedProviders == Set([.claude]))
            #expect(observations.count == 1)
            #expect(observations.first?.ref.accountId == "claude-swap:2")
            #expect(observations.first?.isActive == true)
            #expect(observations.first?.credentialState == .ok)
            #expect(observations.first?.windows.first?.usedPercent == 39)
            let cache = fixture.root.appendingPathComponent("claude-native-usage.json")
            #expect(FileManager.default.fileExists(atPath: cache.path))
        }

        @Test
        func `live Codex matching uses the live home while another managed account keeps its own home`() async throws {
            let fixture = try AccountsUsageFixture()
            defer { fixture.remove() }
            let routing = try AccountsCodexRoutingFixture(root: fixture.root)
            let calls = AccountsCodexHomeCalls()
            let source = CLIAgentBarUsageSource(
                config: routing.config,
                paths: AgentBarStatePaths(root: fixture.root),
                homes: AgentBarHomes(baseEnvironment: [
                    "PATH": fixture.root.path,
                    "CODEX_HOME": routing.liveHome.path,
                ], userHome: fixture.root),
                configURL: fixture.root.appendingPathComponent("config.json"),
                cached: false,
                fetchUsage: { provider, context in
                    #expect(provider == .codex)
                    #expect(ProviderInteractionContext.current == .background)
                    let home = context.env["CODEX_HOME"] ?? "missing-home"
                    await calls.record(home)
                    let used = home == routing.liveHome.path ? 78.0 : 36.0
                    return ProviderFetchOutcome(result: .success(ProviderFetchResult(
                        usage: AccountsUsageFixture.snapshot(used: used),
                        credits: nil,
                        dashboard: nil,
                        sourceLabel: "fixture",
                        strategyID: "fixture",
                        strategyKind: .oauth)), attempts: [])
                })
            let observations = try await CodexCredentialFileAccess.withFixtureScope(.init(roots: [fixture.root])) {
                try await source.observations()
            }
            #expect(await calls.paths.count == 2)
            #expect(await Set(calls.paths) == Set([routing.liveHome.path, routing.second.managedHomePath]))
            #expect(observations.count == 2)
            let first = try #require(observations.first {
                $0.ref.opaqueID == routing.first.id.uuidString.lowercased()
            })
            let second = try #require(observations.first {
                $0.ref.opaqueID == routing.second.id.uuidString.lowercased()
            })
            #expect(first.ref.source == .codexManaged)
            #expect(first.isActive)
            #expect(!first.isDisplaySelected)
            #expect(first.canSwitchTo)
            #expect(first.windows.first?.usedPercent == 78)
            #expect(second.ref.source == .codexManaged)
            #expect(!second.isActive)
            #expect(second.isDisplaySelected)
            #expect(second.canSwitchTo)
            #expect(second.windows.first?.usedPercent == 36)
            for (url, original) in routing.authBytes {
                #expect(try Data(contentsOf: url) == original)
            }
        }

        @Test
        func `inherited managed home cannot replace system account usage or credential status`() async throws {
            let fixture = try AccountsUsageFixture()
            defer { fixture.remove() }
            let routing = try AccountsCodexRoutingFixture(root: fixture.root)
            // The system identity is distinct from every saved managed account.
            try JSONEncoder().encode(ManagedCodexAccountSet(version: 3, accounts: [routing.second]))
                .write(to: fixture.root.appendingPathComponent("managed-codex-accounts.json"))
            let calls = AccountsCodexHomeCalls()
            let source = CLIAgentBarUsageSource(
                config: routing.config,
                paths: AgentBarStatePaths(root: fixture.root),
                homes: AgentBarHomes(baseEnvironment: [
                    "PATH": fixture.root.path,
                    "CODEX_HOME": routing.second.managedHomePath,
                ], userHome: fixture.root),
                configURL: fixture.root.appendingPathComponent("config.json"),
                cached: false,
                fetchUsage: { _, context in
                    let home = context.env["CODEX_HOME"] ?? "missing-home"
                    await calls.record(home)
                    return ProviderFetchOutcome(result: .success(ProviderFetchResult(
                        usage: AccountsUsageFixture.snapshot(used: home == routing.liveHome.path ? 100 : 39),
                        credits: nil,
                        dashboard: nil,
                        sourceLabel: "fixture",
                        strategyID: "fixture",
                        strategyKind: .oauth)), attempts: [])
                },
                now: { AccountsUsageFixture.measuredAt })
            let observations = try await CodexCredentialFileAccess.withFixtureScope(.init(roots: [fixture.root])) {
                try await source.observations()
            }
            let system = try #require(observations.first { $0.ref.source == .codexSystem })
            #expect(system.measuredAt == AccountsUsageFixture.measuredAt)
            #expect(system.dataConfidence == .exact)
            #expect(system.credentialState == .ok)
            #expect(system.canSwitchTo)
            #expect(system.windows.first?.usedPercent == 100)
            let mapping = try AccountMapping(
                accountKey: #require(AccountKey(rawValue: "codex-1")),
                provider: .codex,
                label: "System",
                source: AccountSourceRef(kind: .codexSystem, id: "live"))
            let views = AccountInventoryBuilder.build(mappings: [mapping], observations: observations)
            let evaluation = AccountPolicyEngine(policy: .default).evaluate(
                PolicyInput(accounts: views, now: AccountsUsageFixture.measuredAt))
            #expect(evaluation.evaluation(for: mapping.accountKey)?.reason == .exhausted)
            let managed = try #require(observations.first { $0.ref.source == .codexManaged })
            #expect(managed.windows.first?.usedPercent == 39)
            #expect(await Set(calls.paths) == Set([routing.liveHome.path, routing.second.managedHomePath]))
            for (url, original) in routing.authBytes {
                #expect(try Data(contentsOf: url) == original)
            }
        }

        @Test
        func `cached Grok tokens take precedence over an ambient system observation`() async throws {
            let fixture = try AccountsUsageFixture()
            defer { fixture.remove() }
            let token = ProviderTokenAccount(
                id: UUID(), label: "Fixture", token: "synthetic-token", addedAt: 0, lastUsed: nil)
            let config = CodexBarConfig(providers: [ProviderConfig(
                id: .grok,
                enabled: true,
                tokenAccounts: ProviderTokenAccountData(version: 1, accounts: [token], activeIndex: 0))])
            let source = fixture.source(config: config, cached: true) { _ in
                Issue.record("Cached collection attempted a live fetch")
                return []
            }
            let observations = try await source.observations()
            #expect(observations.count == 1)
            #expect(observations.first?.ref.source == .tokenAccount)
            #expect(observations.first?.ref.opaqueID.lowercased() == token.id.uuidString.lowercased())
            #expect(observations.first?.windows.isEmpty == true)
            let encoded = try AgentBarJSON.encoder().encode(observations)
            let text = try #require(String(data: encoded, encoding: .utf8))
            #expect(!text.contains("synthetic-token"))
        }
    }
}

private enum AccountsUsageFailure: Error, LocalizedError {
    case privateDiagnostic

    var errorDescription: String? {
        "private@example.com /Users/private/auth.json sk-synthetic"
    }
}

private actor AccountsUsageCalls {
    private(set) var startedProviders: Set<UsageProvider> = []
    private(set) var finishedProviders: Set<UsageProvider> = []

    func started(_ provider: UsageProvider) { self.startedProviders.insert(provider) }
    func finished(_ provider: UsageProvider) { self.finishedProviders.insert(provider) }
}

private struct AccountsUsageFixture {
    static let measuredAt = Date(timeIntervalSince1970: 1_800_000_000)
    let root: URL

    init() throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    func source(
        config: CodexBarConfig,
        cached: Bool,
        collectLive: @escaping CLIAgentBarUsageSource.ProviderCollector) -> CLIAgentBarUsageSource
    {
        CLIAgentBarUsageSource(
            config: config,
            paths: AgentBarStatePaths(root: self.root),
            homes: AgentBarHomes(baseEnvironment: [
                "HOME": self.root.path,
                "CODEX_HOME": self.root.appendingPathComponent("codex-home").path,
                "GROK_HOME": self.root.appendingPathComponent("grok-home").path,
                "PATH": self.root.appendingPathComponent("bin").path,
            ], userHome: self.root),
            configURL: self.root.appendingPathComponent("config.json"),
            cached: cached,
            collectLive: collectLive)
    }

    func writeCodexCache() throws -> ManagedCodexAccount {
        let account = ManagedCodexAccount(
            id: UUID(),
            email: "fixture@example.com",
            workspaceAccountID: "fixture-workspace",
            managedHomePath: self.root.appendingPathComponent("managed-home").path,
            createdAt: 0,
            updatedAt: 0,
            lastAuthenticatedAt: nil)
        try JSONEncoder().encode(ManagedCodexAccountSet(version: 3, accounts: [account]))
            .write(to: self.root.appendingPathComponent("managed-codex-accounts.json"))
        let snapshot = Self.snapshot(used: 78)
        let payload: [String: Any] = try [
            "version": 1,
            "records": [[
                "accountIdentity": [
                    "normalizedEmail": account.email,
                    "workspaceAccountID": "fixture-workspace",
                    "storedAccountID": account.id.uuidString,
                ],
                "snapshot": JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)),
            ]],
        ]
        try JSONSerialization.data(withJSONObject: payload)
            .write(to: self.root.appendingPathComponent("codex-account-snapshots.json"))
        return account
    }

    func claudeConfig(providers: [ProviderConfig]) throws -> CodexBarConfig {
        var config = CodexBarConfig(providers: providers)
        try config.setOpaqueSection("accounts", data: Data(#"""
        [{"accountKey":"claude-2","provider":"claude","label":"Fixture",
        "source":{"kind":"claude-swap","id":"2"},"email":"fixture@example.com"}]
        """#.utf8))
        return config
    }

    func writeClaudeLogin() throws {
        try Data(#"{"oauthAccount":{"emailAddress":"fixture@example.com"}}"#.utf8)
            .write(to: self.root.appendingPathComponent(".claude.json"))
    }

    func writeClaudeCache() throws {
        try self.writeClaudeLogin()
        try ClaudeNativeUsageStore(root: self.root).save(
            email: "fixture@example.com", usage: Self.snapshot(used: 39), accountKey: "claude-2")
    }

    static func account(provider: UsageProvider) -> ProviderAccountUsageSnapshot {
        let identity = switch provider {
        case .claude: ProviderAccountIdentity(source: "claude-swap", opaqueID: "2")
        case .grok: ProviderAccountIdentity(source: "grok-home", opaqueID: "system")
        default: ProviderAccountIdentity(source: "token", opaqueID: "00000000-0000-0000-0000-000000000002")
        }
        return ProviderAccountUsageSnapshot(
            id: identity,
            provider: provider,
            displayLabel: "Fixture",
            isActive: true,
            canActivate: true,
            snapshot: Self.snapshot(used: 20),
            error: nil,
            sourceLabel: nil)
    }

    static func snapshot(used: Double) -> UsageSnapshot {
        UsageSnapshot(
            primary: RateWindow(usedPercent: used, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: self.measuredAt,
            dataConfidence: .exact)
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }
}

private actor AccountsCodexHomeCalls {
    private(set) var paths: [String] = []

    func record(_ path: String) { self.paths.append(path) }
}

private struct AccountsCodexRoutingFixture {
    let liveHome: URL
    let first: ManagedCodexAccount
    let second: ManagedCodexAccount
    let config: CodexBarConfig
    let authBytes: [URL: Data]

    init(root: URL) throws {
        self.liveHome = root.appendingPathComponent(".codex", isDirectory: true)
        self.first = try Self.managedAccount(root: root, ordinal: 1)
        self.second = try Self.managedAccount(root: root, ordinal: 2)
        var codex = ProviderConfig(id: .codex, enabled: true, source: .oauth)
        codex.codexActiveSource = .managedAccount(id: self.second.id)
        self.config = CodexBarConfig(providers: [codex])
        let metadata = ManagedCodexAccountSet(version: 3, accounts: [self.first, self.second])
        try JSONEncoder().encode(metadata).write(to: root.appendingPathComponent("managed-codex-accounts.json"))
        let firstAuth = URL(fileURLWithPath: self.first.managedHomePath).appendingPathComponent("auth.json")
        let secondAuth = URL(fileURLWithPath: self.second.managedHomePath).appendingPathComponent("auth.json")
        let liveAuth = self.liveHome.appendingPathComponent("auth.json")
        let firstBytes = try Data(contentsOf: firstAuth)
        try FileManager.default.createDirectory(at: self.liveHome, withIntermediateDirectories: true)
        try firstBytes.write(to: liveAuth)
        self.authBytes = try [firstAuth: firstBytes, secondAuth: Data(contentsOf: secondAuth), liveAuth: firstBytes]
    }

    private static func managedAccount(root: URL, ordinal: Int) throws -> ManagedCodexAccount {
        let email = "account-\(ordinal)@example.com"
        let accountID = "fixture-workspace-\(ordinal)"
        let home = root.appendingPathComponent("managed-codex-\(ordinal)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let header = try JSONSerialization.data(withJSONObject: ["alg": "none"])
        let payload = try JSONSerialization.data(withJSONObject: [
            "email": email,
            "https://api.openai.com/auth": ["chatgpt_account_id": accountID, "chatgpt_plan_type": "plus"],
        ])
        let token = "\(self.base64URL(header)).\(self.base64URL(payload))."
        let auth = try JSONSerialization.data(withJSONObject: ["tokens": [
            "idToken": token,
            "accessToken": "synthetic-access-\(ordinal)",
            "refreshToken": "synthetic-refresh-\(ordinal)",
            "accountId": accountID,
        ]])
        try auth.write(to: home.appendingPathComponent("auth.json"))
        return ManagedCodexAccount(
            id: UUID(),
            email: email,
            providerAccountID: accountID,
            workspaceAccountID: accountID,
            authFingerprint: CodexAuthFingerprint.fingerprint(data: auth),
            managedHomePath: home.path,
            createdAt: 0,
            updatedAt: 0,
            lastAuthenticatedAt: nil)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
    }
}
