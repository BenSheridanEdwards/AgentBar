import AgentBarBridge
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct ClaudeActiveAccountIdentityInvalidationTests {
    @Test
    func `native identity change cannot publish prior account usage after a failed refresh`() async throws {
        let fixture = try self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let old = Self.usage(email: "old@example.com", reset: true)
        try fixture.cache.save(email: "old@example.com", usage: old, accountKey: nil)
        fixture.store._setSnapshotForTesting(old, provider: .claude)
        self.installCollector(in: fixture, email: "new@example.com") {
            .init(identity: .init(email: "new@example.com"), state: .signedIn, issue: .usageUnavailable)
        }

        await self.refresh(fixture.store)

        #expect(fixture.store.snapshot(for: .claude) == nil)
        #expect(fixture.store.error(for: .claude) != nil)
        let active = fixture.store.claudeSwapAccountSnapshots.first { $0.isActive }
        #expect(active?.accountEmail == "new@example.com")
        #expect(active?.snapshot == nil)
    }

    @Test
    func `native identity change publishes fresh usage`() async throws {
        let fixture = try self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let old = Self.usage(email: "old@example.com", reset: true)
        try fixture.cache.save(email: "old@example.com", usage: old, accountKey: nil)
        fixture.store._setSnapshotForTesting(old, provider: .claude)
        let fresh = Self.usage(email: "new@example.com")
        self.installCollector(in: fixture, email: "new@example.com") {
            .init(identity: .init(email: "new@example.com"), state: .signedIn, usage: fresh, attested: true)
        }

        await self.refresh(fixture.store)

        let snapshot = fixture.store.snapshot(for: .claude)
        #expect(snapshot?.accountEmail(for: .claude) == "new@example.com")
        #expect(snapshot?.primary?.resetsAt == nil)
        #expect(snapshot?.updatedAt == fresh.updatedAt)
    }

    @Test
    func `stable native identity retains only its own measurement on failure`() async throws {
        let fixture = try self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let cached = Self.usage(email: "old@example.com")
        try fixture.cache.save(email: "old@example.com", usage: cached, accountKey: nil)
        self.installCollector(in: fixture, email: "old@example.com") {
            .init(identity: .init(email: "old@example.com"), state: .signedIn, issue: .usageUnavailable)
        }

        await self.refresh(fixture.store)

        let active = fixture.store.claudeSwapAccountSnapshots.first { $0.isActive }
        #expect(active?.snapshot?.updatedAt == cached.updatedAt)
        #expect(active?.usesLastKnownUsage == true)
        #expect(fixture.store.snapshot(for: .claude) == nil)
    }

    @Test
    func `first native identity observation admits its matching cached measurement`() async throws {
        let fixture = try self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let cached = Self.usage(email: "new@example.com")
        try fixture.cache.save(email: "new@example.com", usage: cached, accountKey: nil)
        self.installCollector(in: fixture, email: "new@example.com") {
            .init(identity: .init(email: "new@example.com"), state: .signedIn)
        }

        await self.refresh(fixture.store)

        #expect(fixture.store.snapshot(for: .claude)?.accountEmail(for: .claude) == "new@example.com")
        #expect(fixture.store.snapshot(for: .claude)?.updatedAt == cached.updatedAt)
        #expect(fixture.store.claudeSwapAccountSnapshots.first { $0.isActive }?.usesLastKnownUsage == false)
    }

    @Test
    func `missing native identity cannot publish a previous account measurement`() async throws {
        let fixture = try self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let old = Self.usage(email: "old@example.com")
        try fixture.cache.save(email: "old@example.com", usage: old, accountKey: nil)
        fixture.store._setSnapshotForTesting(old, provider: .claude)
        fixture.store.claudeNativeCollectorOverride = .init(
            mappings: [],
            environment: ["HOME": fixture.root.path],
            store: fixture.cache,
            reader: .init { _ in throw ClaudeNativeReadError.disabled },
            refresh: {
                Issue.record("Missing identity must not read credentials")
                return .init(identity: nil, state: .unavailable)
            })

        await self.refresh(fixture.store)

        #expect(fixture.store.snapshot(for: .claude) == nil)
        #expect(fixture.store.claudeSwapAccountSnapshots.isEmpty)
    }

    @Test(arguments: [false, true])
    func `identity switch during native fetch rejects both failed and successful stale results`(
        succeeds: Bool) async throws
    {
        let fixture = try self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let email = ClaudeNativeFixtureBox("old@example.com")
        let old = Self.usage(email: "old@example.com", reset: true)
        fixture.store._setSnapshotForTesting(old, provider: .claude)
        fixture.store.claudeNativeCollectorOverride = .init(
            mappings: [],
            environment: ["HOME": fixture.root.path],
            store: fixture.cache,
            reader: .init { _ in
                Data("{\"oauthAccount\":{\"emailAddress\":\"\(email.read())\"}}".utf8)
            },
            refresh: {
                email.update { $0 = "new@example.com" }
                return .init(
                    identity: .init(email: "old@example.com"),
                    state: .signedIn,
                    usage: succeeds ? old : nil,
                    issue: succeeds ? nil : .usageUnavailable)
            },
            now: { ClaudeNativeUsageServiceTests.now.addingTimeInterval(120) })

        await self.refresh(fixture.store)

        #expect(fixture.store.snapshot(for: .claude) == nil)
        let active = fixture.store.claudeSwapAccountSnapshots.first { $0.isActive }
        #expect(active?.accountEmail == "new@example.com")
        #expect(active?.snapshot == nil)
        #expect(try fixture.cache.load().measurements["old@example.com"] == nil)
    }

    @Test
    func `identity disappearance during successful native fetch discards stale result`() async throws {
        let fixture = try self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let hasIdentity = ClaudeNativeFixtureBox(true)
        let old = Self.usage(email: "old@example.com", reset: true)
        fixture.store._setSnapshotForTesting(old, provider: .claude)
        fixture.store.claudeNativeCollectorOverride = .init(
            mappings: [],
            environment: ["HOME": fixture.root.path],
            store: fixture.cache,
            reader: .init { _ in
                guard hasIdentity.read() else { throw ClaudeNativeReadError.missing }
                return Data(#"{"oauthAccount":{"emailAddress":"old@example.com"}}"#.utf8)
            },
            refresh: {
                hasIdentity.update { $0 = false }
                return .init(identity: .init(email: "old@example.com"), state: .signedIn, usage: old)
            },
            now: { ClaudeNativeUsageServiceTests.now.addingTimeInterval(120) })

        await self.refresh(fixture.store)

        #expect(fixture.store.snapshot(for: .claude) == nil)
        #expect(fixture.store.claudeSwapAccountSnapshots.isEmpty)
        #expect(try fixture.cache.load().measurements["old@example.com"] == nil)
    }

    @Test
    func `account and credential probes share fetch environment profile roots`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-profile-roots-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let alternate = root.appendingPathComponent("alternate", isDirectory: true)
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".claude", isDirectory: true),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: alternate, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data(#"{"oauthAccount":{"accountUuid":"home-account"}}"#.utf8)
            .write(to: home.appendingPathComponent(".claude/.config.json"))
        try Data("home".utf8).write(to: home.appendingPathComponent(".claude/.credentials.json"))
        try Data(#"{"oauthAccount":{"accountUuid":"alternate-account"}}"#.utf8)
            .write(to: alternate.appendingPathComponent(".config.json"))
        try Data("alternate".utf8).write(to: alternate.appendingPathComponent(".credentials.json"))

        let homeEnvironment = ["HOME": home.path]
        let alternateEnvironment = [
            "HOME": home.path,
            "CLAUDE_CONFIG_DIR": alternate.path,
        ]
        let (homeIdentity, alternateIdentity, homeExpected, alternateExpected, homeFingerprint, alternateFingerprint) =
            ClaudeOAuthCredentialsStore
                .withEnvironmentCredentialsURLForTesting {
                    (
                        UsageStore._activeClaudeAccountIdentityFromEnvironmentForTesting(homeEnvironment),
                        UsageStore._activeClaudeAccountIdentityFromEnvironmentForTesting(alternateEnvironment),
                        UsageStore._activeClaudeAccountIdentityForTesting("home-account", environment: homeEnvironment),
                        UsageStore._activeClaudeAccountIdentityForTesting(
                            "alternate-account",
                            environment: alternateEnvironment),
                        ClaudeOAuthCredentialsStore
                            .currentCredentialsFileFingerprintWithoutPromptForAuthGate(environment: homeEnvironment),
                        ClaudeOAuthCredentialsStore
                            .currentCredentialsFileFingerprintWithoutPromptForAuthGate(
                                environment: alternateEnvironment))
                }

        #expect(homeIdentity == homeExpected)
        #expect(alternateIdentity == alternateExpected)
        #expect(homeIdentity != alternateIdentity)
        #expect(homeFingerprint?.contains(home.appendingPathComponent(".claude/.credentials.json").path) == true)
        #expect(alternateFingerprint?.contains(alternate.appendingPathComponent(".credentials.json").path) == true)
        #expect(homeFingerprint != alternateFingerprint)
    }

    @Test
    func `active account identity follows and scopes Claude config directory`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"oauthAccount":{"accountUuid":"config-account"}}"#.utf8)
            .write(to: root.appendingPathComponent(".config.json"))
        let environment = ["CLAUDE_CONFIG_DIR": root.path]

        let (observed, expected, defaultIdentity) = ClaudeOAuthCredentialsStore
            .withEnvironmentCredentialsURLForTesting {
                (
                    UsageStore._activeClaudeAccountIdentityFromEnvironmentForTesting(environment),
                    UsageStore._activeClaudeAccountIdentityForTesting(
                        "config-account",
                        environment: environment),
                    UsageStore._activeClaudeAccountIdentityForTesting("config-account"))
            }

        #expect(observed == expected)
        #expect(observed != defaultIdentity)
    }

    @Test
    func `same account identity remains stable when preferred config file appears`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-config-stability-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let accountData = Data(#"{"oauthAccount":{"accountUuid":"stable-account"}}"#.utf8)
        try accountData.write(to: root.appendingPathComponent(".claude.json"))
        let environment = ["CLAUDE_CONFIG_DIR": root.path]

        let (fallbackIdentity, preferredIdentity) = try ClaudeOAuthCredentialsStore
            .withEnvironmentCredentialsURLForTesting {
                let fallbackIdentity = UsageStore._activeClaudeAccountIdentityFromEnvironmentForTesting(environment)
                try accountData.write(to: root.appendingPathComponent(".config.json"))
                return (
                    fallbackIdentity,
                    UsageStore._activeClaudeAccountIdentityFromEnvironmentForTesting(environment))
            }

        #expect(fallbackIdentity == preferredIdentity)
    }

    @Test(arguments: [false, true])
    func `configured token account cache survives ambient account and credentials file noise`(
        succeeds: Bool) async throws
    {
        let fixture = try self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let settings = fixture.store.settings
        settings.claudeUsageDataSource = .cli
        settings.addTokenAccount(
            provider: .claude,
            label: "Saved OAuth",
            token: "Bearer sk-ant-oat-saved-token")
        let account = try #require(settings.selectedTokenAccount(for: .claude))
        let prior = Self.usage(email: "selected@example.com", reset: true)
        let fresh = UsageSnapshot(
            primary: RateWindow(usedPercent: 35, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: prior.updatedAt.addingTimeInterval(60),
            identity: prior.identity)
        fixture.store.cacheTokenAccountSnapshot(
            provider: .claude, account: account, snapshot: prior, sourceLabel: "oauth")
        let identityKey = UsageStore._claudeActiveAccountIdentityDefaultsKeyForTesting()
        let ambientIdentity = UsageStore._activeClaudeAccountIdentityForTesting("account-a")
        settings.userDefaults.set(ambientIdentity, forKey: identityKey)
        let identity = ClaudeNativeFixtureBox("account-a")
        let credentialsURL = fixture.root.appendingPathComponent("missing-credentials.json")

        let store = fixture.store
        try await Self.withNoisyCredentialsFile(at: credentialsURL) { @MainActor in
            #expect(!FileManager.default.fileExists(atPath: credentialsURL.path))
            #expect(identity.read() == "account-a")
            store._test_providerFetchOutcomeOverride = { _ in
                identity.update { $0 = "account-b" }
                do {
                    try FileManager.default.createDirectory(
                        at: credentialsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data("changed".utf8).write(to: credentialsURL)
                } catch {
                    Issue.record("Could not change synthetic credentials: \(error)")
                }
                return succeeds
                    ? ProviderFetchOutcome(
                        result: .success(ProviderFetchResult(
                            usage: fresh,
                            credits: nil,
                            dashboard: nil,
                            sourceLabel: "oauth",
                            strategyID: "test.selected-success",
                            strategyKind: .oauth)),
                        attempts: [])
                    : ProviderFetchOutcome(result: .failure(ClaudeStatusProbeError.timedOut), attempts: [])
            }
            await UsageStore.withActiveClaudeAccountUuidResolverForTesting(
                { identity.read() },
                { await self.refresh(store) })
            let credentials = try String(contentsOf: credentialsURL, encoding: .utf8)
            #expect(credentials == "changed")
        }

        #expect(identity.read() == "account-b")
        let cached = fixture.store.accountSnapshots[.claude] ?? []
        #expect(cached.count == 1)
        let selected = cached.first(where: { $0.account.id == account.id })
        let entry = try #require(selected)
        if succeeds {
            #expect(entry.snapshot?.updatedAt == fresh.updatedAt)
            #expect(entry.snapshot?.primary?.usedPercent == fresh.primary?.usedPercent)
            #expect(entry.error == nil)
            #expect(fixture.store.snapshot(for: .claude)?.updatedAt == fresh.updatedAt)
            #expect(fixture.store.error(for: .claude) == nil)
        } else {
            #expect(entry.snapshot == nil)
            #expect(entry.error == ClaudeStatusProbeError.timedOut.localizedDescription)
            #expect(fixture.store.snapshot(for: .claude) == nil)
            #expect(fixture.store.error(for: .claude) == ClaudeStatusProbeError.timedOut.localizedDescription)
        }
        #expect(settings.userDefaults.string(forKey: identityKey) == ambientIdentity)
    }

    /// Runs `operation` with isolated credentials-file tracking and a synthetic credentials URL.
    /// Nonisolated so the non-Sendable helper closures never cross off the main actor.
    private nonisolated static func withNoisyCredentialsFile(
        at url: URL,
        _ operation: @escaping @Sendable () async throws -> Void) async throws
    {
        try await ClaudeOAuthCredentialsStore.withIsolatedCredentialsFileTrackingForTesting {
            try await ClaudeOAuthCredentialsStore.withCredentialsURLOverrideForTesting(url) {
                try await operation()
            }
        }
    }

    private func makeFixture() throws -> NativeIdentityFixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = testSettingsStore(
            suiteName: "ClaudeActiveAccountIdentityInvalidationTests",
            userDefaults: InMemoryUserDefaults(),
            config: .init(providers: [ProviderConfig(id: .claude, enabled: true)]))
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.costUsageEnabled = false
        let store = UsageStore(
            fetcher: .init(environment: ["HOME": root.path]),
            browserDetection: .init(homeDirectory: root.path),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: ["HOME": root.path])
        store._test_widgetSnapshotSaveOverride = { _ in }
        return .init(root: root, store: store, cache: .init(root: root))
    }

    private func installCollector(
        in fixture: NativeIdentityFixture,
        email: String,
        refresh: @escaping ClaudeNativeAccountCollector.Refresh)
    {
        fixture.store.claudeNativeCollectorOverride = .init(
            mappings: [],
            environment: ["HOME": fixture.root.path],
            store: fixture.cache,
            reader: .init { _ in Data("{\"oauthAccount\":{\"emailAddress\":\"\(email)\"}}".utf8) },
            refresh: refresh,
            now: { ClaudeNativeUsageServiceTests.now.addingTimeInterval(120) })
    }

    private func refresh(_ store: UsageStore) async {
        await ProviderInteractionContext.$current.withValue(.userInitiated) {
            await store.refreshProvider(.claude)
        }
    }

    private static func usage(email: String, reset: Bool = false) -> UsageSnapshot {
        let now = ClaudeNativeUsageServiceTests.now
        return UsageSnapshot(
            primary: RateWindow(
                usedPercent: 20,
                windowMinutes: 300,
                resetsAt: reset ? now.addingTimeInterval(300) : nil,
                resetDescription: nil),
            secondary: nil,
            updatedAt: now,
            identity: .init(providerID: .claude, accountEmail: email, accountOrganization: nil, loginMethod: nil))
    }
}

private struct NativeIdentityFixture {
    let root: URL
    let store: UsageStore
    let cache: ClaudeNativeUsageStore
}
