import AgentBarBridge
import AppKit
import Foundation
import SQLite3
import Testing
@testable import AgentBarKit
@testable import CodexBar
@testable import CodexBarCore

@Suite(.serialized, CodexCredentialFixtures())
@MainActor
struct AgentBarLiveSwitchRegressionTests {
    @Test(arguments: [false, true])
    func `Grok preserves the newer credential and makes the target home canonical`(managedNewer: Bool) async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let store = FileManagedGrokAccountStore(fileURL: fixture.root.appendingPathComponent("accounts.json"))
        let first = try fixture.grokAccount("first")
        let second = try fixture.grokAccount("second")
        try store.storeAccounts(.init(version: 1, accounts: [first, second]))
        let live = try fixture.grokAuth("first", token: "live-fixture", expires: managedNewer ? 100 : 200)
        let managed = try fixture.grokAuth("first", token: "managed-fixture", expires: managedNewer ? 200 : 100)
        let firstAuth = URL(fileURLWithPath: first.managedHomePath).appendingPathComponent("auth.json")
        try fixture.write(live, to: fixture.liveGrokAuth)
        try fixture.write(managed, to: firstAuth)
        let homes = AgentBarHomes(baseEnvironment: [:], userHome: fixture.root)
        let botSwitcher = GrokHomeSwitcher(store: store, homes: homes)
        let plan = Self.botPlan(provider: .grok, id: second.id)
        let beforeBot = try await botSwitcher.perform(plan)
        #expect(beforeBot.env?.grokHome == second.managedHomePath)
        let coordinator = GrokAccountPromotionCoordinator(
            store: store,
            homes: homes,
            audit: .init(log: InMemorySwitchAuditLog()))
        try await coordinator.promote(managedAccountID: second.id)
        let afterBot = try await botSwitcher.perform(plan)
        let defaultHome = try homes.grokLiveHome()
        let afterHome = afterBot.env?.grokHome.map { URL(fileURLWithPath: $0) } ?? defaultHome
        let afterCredentials = try GrokCredentialsStore
            .parse(data: Data(contentsOf: afterHome.appendingPathComponent("auth.json")))
        #expect(afterCredentials.userId == second.userID)
        #expect(try Data(contentsOf: firstAuth) == (managedNewer ? managed : live))
        #expect(try fixture.backups(in: firstAuth.deletingLastPathComponent()).contains(managed))
        #expect(try fixture.backups(in: fixture.liveGrokAuth.deletingLastPathComponent()).contains(live))
        let secondAuth = URL(fileURLWithPath: second.managedHomePath).appendingPathComponent("auth.json")
        #expect(secondAuth.resolvingSymlinksInPath() == fixture.liveGrokAuth.resolvingSymlinksInPath())
        let refreshed = try fixture.grokAuth("second", token: "refreshed-fixture", expires: 300)
        // Model a CLI's atomic rename through a previously handed-out GROK_HOME.
        try refreshed.write(to: secondAuth, options: .atomic)
        #expect(try Data(contentsOf: fixture.liveGrokAuth) == refreshed)
        try await coordinator.promote(managedAccountID: first.id)
        #expect(try Data(contentsOf: secondAuth) == refreshed)
        #expect(try coordinator.liveManagedAccountID() == first.id)
    }

    @Test(arguments: [false, true])
    func `Grok rolls back the owner write on failure and preserves concurrent live writes`(
        concurrent: Bool) async throws
    {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let store = FileManagedGrokAccountStore(fileURL: fixture.root.appendingPathComponent("accounts.json"))
        let first = try fixture.grokAccount("first")
        let second = try fixture.grokAccount("second")
        try store.storeAccounts(.init(version: 1, accounts: [first, second]))
        let live = try fixture.grokAuth("first", token: "live-fixture", expires: 200)
        let managedURL = URL(fileURLWithPath: first.managedHomePath).appendingPathComponent("auth.json")
        let managed = try Data(contentsOf: managedURL)
        try fixture.write(live, to: fixture.liveGrokAuth)
        let changed = try fixture.grokAuth("first", token: "concurrent-fixture", expires: 300)
        let liveURL = fixture.liveGrokAuth
        let coordinator = GrokAccountPromotionCoordinator(
            store: store,
            homes: .init(baseEnvironment: [:], userHome: fixture.root),
            audit: .init(log: InMemorySwitchAuditLog()))
        let publicationHook: @Sendable (URL) throws -> Void = { url in
            if url == liveURL {
                if concurrent {
                    try changed.write(to: liveURL, options: .atomic)
                } else { throw CancellationError() }
            }
        }
        await AppLiveCredentialFile.$beforePublishForTesting.withValue(publicationHook) {
            await #expect(throws: (any Error).self) { try await coordinator.promote(managedAccountID: second.id) }
        }
        #expect(try Data(contentsOf: managedURL) == managed)
        #expect(try Data(contentsOf: liveURL) == (concurrent ? changed : live))
        #expect(try fixture.backups(in: managedURL.deletingLastPathComponent()).contains(managed))
    }

    @Test
    func `Grok matcher failure cannot poison another managed account usage home`() throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let account = try fixture.grokAccount("first")
        try fixture.write(Data("broken-fixture".utf8), to: fixture.liveGrokAuth)
        #expect(try AgentBarGrokAccountUsage.home(
            for: account, homes: .init(baseEnvironment: [:], userHome: fixture.root)).path == account.managedHomePath)
    }

    @Test
    func `Grok inherited home is shared by detection promotion and usage`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let first = try fixture.grokAccount("first")
        let second = try fixture.grokAccount("second")
        let store = FileManagedGrokAccountStore(fileURL: fixture.root.appendingPathComponent("accounts.json"))
        try store.storeAccounts(.init(version: 1, accounts: [first, second]))
        let custom = fixture.root.appendingPathComponent("inherited/auth.json")
        try fixture.write(fixture.grokAuth("first"), to: custom)
        let homes = AgentBarHomes(
            baseEnvironment: ["GROK_HOME": custom.deletingLastPathComponent().path],
            userHome: fixture.root)
        let coordinator = GrokAccountPromotionCoordinator(
            store: store,
            homes: homes,
            audit: .init(log: InMemorySwitchAuditLog()))
        #expect(try coordinator.liveManagedAccountID() == first.id)
        try await coordinator.promote(managedAccountID: second.id)
        #expect(try coordinator.liveManagedAccountID() == second.id)
        #expect(!FileManager.default.fileExists(atPath: fixture.liveGrokAuth.path))
        #expect(try AgentBarGrokAccountUsage.home(for: second, homes: homes) == custom.deletingLastPathComponent())
    }

    @Test
    func `Go detects a concurrent JSON publication and keeps its bytes`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let auth = fixture.root.appendingPathComponent("auth.json")
        let original = Data(#"{"opencode-go":{"type":"api","key":"go_first"}}"#.utf8)
        let changed = Data(#"{"opencode-go":{"type":"api","key":"go_concurrent"}}"#.utf8)
        try fixture.write(original, to: auth)
        let coordinator = OpenCodeGoAccountPromotionCoordinator(
            authURL: auth,
            databaseURL: fixture.root
                .appendingPathComponent("absent.db"),
            audit: .init(log: InMemorySwitchAuditLog()))
        let publicationHook: @Sendable (URL) throws -> Void = { url in
            if url == auth { try changed.write(to: auth, options: .atomic) }
        }
        await AppLiveCredentialFile.$beforePublishForTesting.withValue(publicationHook) {
            await #expect(throws: (any Error).self) {
                try await coordinator.promote(account: .init(
                    id: UUID(),
                    label: "Go",
                    token: "go_second",
                    addedAt: 0,
                    lastUsed: nil))
            }
        }
        #expect(try Data(contentsOf: auth) == changed)
    }

    @Test
    func `credential backups retain only three private copies per file`() throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let auth = fixture.root.appendingPathComponent("auth.json")
        for number in 0..<6 {
            try AppLiveCredentialFile.backup(Data("fixture-\(number)".utf8), beside: auth)
        }
        let backups = try FileManager.default.contentsOfDirectory(at: fixture.root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("auth.json.agentbar-backup-") }
        #expect(backups.count == 3)
        #expect(try backups.allSatisfy {
            try (FileManager.default.attributesOfItem(atPath: $0.path)[.posixPermissions] as? NSNumber)?
                .intValue == 0o600
        })
        #expect(try backups.map { try Data(contentsOf: $0) }.contains(Data("fixture-5".utf8)))
    }

    @Test
    func `Codex managed bot path follows one live credential across atomic refresh and switch back`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "canonical-bot-home")
        defer { fixture.tearDown() }
        let first = try fixture.createManagedAccount(persistedEmail: "first@example.com", authAccountID: "first")
        let second = try fixture.createManagedAccount(persistedEmail: "second@example.com", authAccountID: "second")
        try fixture.persistAccounts([first, second])
        _ = try fixture.writeLiveOAuthAuthFile(email: "first@example.com", accountID: "first")
        let service = fixture.makeService()
        let nativeHome = fixture.rootURL.appendingPathComponent("native-user")
        try FileManager.default.createDirectory(at: nativeHome, withIntermediateDirectories: true)
        let nativeCodexHome = nativeHome.appendingPathComponent(".codex")
        try FileManager.default.createSymbolicLink(at: nativeCodexHome, withDestinationURL: fixture.liveHomeURL)
        let botSwitcher = CodexAccountSwitcher(
            store: fixture.fileStore,
            managedHomesRoot: fixture.managedHomesURL,
            homes: .init(
                baseEnvironment: fixture.baseEnvironment,
                userHome: nativeHome))
        let plan = Self.botPlan(provider: .codex, id: second.id)
        let beforeBot = try await botSwitcher.perform(plan)
        #expect(beforeBot.env?.codexHome == second.managedHomePath)
        _ = try await service.promoteManagedAccount(id: second.id)
        let afterBot = try await botSwitcher.perform(plan)
        let afterHome = afterBot.env?.codexHome.map { URL(fileURLWithPath: $0) } ?? nativeCodexHome
        let identity = try PreparedPromotionContextBuilder
            .runtimeAccount(from: Data(contentsOf: afterHome.appendingPathComponent("auth.json")))
        #expect(identity.email == second.email)
        let managedAuth = URL(fileURLWithPath: second.managedHomePath).appendingPathComponent("auth.json")
        let liveAuth = fixture.liveHomeURL.appendingPathComponent("auth.json")
        #expect(managedAuth.resolvingSymlinksInPath() == liveAuth.resolvingSymlinksInPath())
        let refreshed = try fixture.writeLiveOAuthAuthFile(
            email: "second@example.com",
            plan: "Plus",
            accountID: "second")
        #expect(try Data(contentsOf: managedAuth) == refreshed)
        _ = try await service.promoteManagedAccount(id: first.id)
        #expect(try Data(contentsOf: managedAuth) == refreshed)
        #expect(try fixture.managedAuthData(for: first) == fixture.liveAuthData())
    }

    @Test
    func `Claude audit failure remains a completed switch warning`() async throws {
        let coordinator = ClaudeAccountPromotionCoordinator(audit: .init(log: FailedAppSwitchAudit()))
        var activated = false
        let warning = try await coordinator.promote(accountID: "2", fromID: "1") { activated = true }
        #expect(activated)
        #expect(warning?.contains("audit") == true)
    }
}

extension AgentBarLiveSwitchRegressionTests {
    @Test
    func `Claude UsageStore retains audit warning outside switch error state`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "claude-audit-warning")
        defer { fixture.tearDown() }
        let executable = fixture.rootURL.appendingPathComponent("fixture-switch")
        try """
        #!/bin/sh
        echo '{"schemaVersion":1,"switched":true,"from":{"number":1},"to":{"number":2},"reason":"switched"}'
        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let metadata = try #require(ProviderRegistry.shared.metadata[.claude])
        fixture.settings.setProviderEnabled(provider: .claude, metadata: metadata, enabled: true)
        fixture.settings.claudeSwapEnabled = true
        fixture.settings.claudeSwapExecutablePath = executable.path
        fixture.usageStore._test_providerRefreshOverride = { _ in }
        defer { fixture.usageStore._test_providerRefreshOverride = nil }
        let id = ProviderAccountIdentity(source: "claude-swap", opaqueID: "2")
        fixture.usageStore.claudeSwapAccountSnapshots = [.init(
            id: id,
            provider: .claude,
            displayLabel: "Fixture",
            isActive: false,
            canActivate: true,
            snapshot: nil,
            error: nil,
            sourceLabel: "Fixture")]
        fixture.usageStore.switchClaudeSwapAccount(id, audit: .init(log: FailedAppSwitchAudit()))
        await fixture.usageStore.claudeSwapTransientState.task?.value
        #expect(fixture.usageStore.claudeSwapTransientState.lastError == nil)
        #expect(fixture.usageStore.claudeSwapTransientState.lastWarning?.contains("audit") == true)
    }

    @Test
    func `existing Codex managed mapping consumes the displaced system mapping without duplicates`() throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "codex-mapping-duplicate")
        defer { fixture.tearDown() }
        let id = UUID()
        let mappings: [[String: Any]] = [
            [
                "accountKey": "system",
                "provider": "codex",
                "label": "System",
                "source": ["kind": "codex-system", "id": "live"],
            ],
            [
                "accountKey": "managed",
                "provider": "codex",
                "label": "Managed",
                "source": ["kind": "codex-managed", "id": id.uuidString],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: mappings)
        fixture.settings.updateConfig(reason: "fixture", affectsBackgroundWork: false) { $0.setOpaqueSection(
            "accounts",
            data: data) }
        fixture.settings.preserveCodexSystemAccountMapping(managedAccountID: id)
        let accounts = try AgentBarConfigLoader.decode(fixture.settings.configSnapshot.encodedData()).config.accounts
        #expect(accounts.count == 1)
        #expect(accounts.first?.source.id.lowercased() == id.uuidString.lowercased())
        #expect(accounts.first?.label == "Managed")
    }
}

extension AgentBarLiveSwitchRegressionTests {
    @Test(arguments: [false, true], [false, true])
    func `Codex preservation chooses the newer refresh and rolls back a failed live swap`(
        managedNewer: Bool, failSwap: Bool) async throws
    {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "codex-newer-managed")
        defer { fixture.tearDown() }
        let owner = try fixture.createManagedAccount(persistedEmail: "owner@example.com", authAccountID: "owner")
        let target = try fixture.createManagedAccount(persistedEmail: "target@example.com", authAccountID: "target")
        try fixture.persistAccounts([owner, target])
        let old = try fixture.managedAuthData(for: owner)
        var root = try #require(JSONSerialization.jsonObject(with: old) as? [String: Any])
        root["last_refresh"] = "2026-10-25T10:00:00Z"
        var tokens = try #require(root["tokens"] as? [String: Any])
        tokens["refreshToken"] = "rotated-managed-fixture"
        root["tokens"] = tokens
        let newer = try JSONSerialization.data(withJSONObject: root)
        let originalLive = managedNewer ? old : newer
        let originalManaged = managedNewer ? newer : old
        try originalLive.write(to: fixture.liveHomeURL.appendingPathComponent("auth.json"))
        try originalManaged.write(to: URL(fileURLWithPath: owner.managedHomePath).appendingPathComponent("auth.json"))
        let swapper = RecordingCodexLiveAuthSwapper(onSwap: { _, _ in if failSwap { throw CancellationError() } })
        if failSwap {
            await #expect(throws: (any Error).self) {
                try await fixture.makeService(liveAuthSwapper: swapper).promoteManagedAccount(id: target.id)
            }
            #expect(try fixture.liveAuthData() == originalLive)
        } else {
            _ = try await fixture.makeService().promoteManagedAccount(id: target.id)
        }
        #expect(try fixture.managedAuthData(for: owner) == (failSwap ? originalManaged : newer))
    }
}

extension AgentBarLiveSwitchRegressionTests {
    @Test
    func `audit records the displaced account and distinguishes refusal categories`() async {
        let log = InMemorySwitchAuditLog()
        let audit = AppAccountSwitchAudit(log: log)
        await audit.record(provider: .claude, targetID: "2", fromID: "1", succeeded: true)
        #expect(await log.records.last?.from?.rawValue == "1")
        #expect(AppAccountSwitchAudit
            .refusal(for: CodexAccountPromotionError.targetManagedAccountNotFound) == .unknownTarget)
        #expect(AppAccountSwitchAudit
            .refusal(for: CodexAccountPromotionError.liveAuthChangedDuringPromotion) == .liveAccountInUse)
        #expect(AppAccountSwitchAudit
            .refusal(for: CodexAccountPromotionError.targetManagedAccountAuthMissing) == .credential)
        let warning = AppAccountSwitchAudit.restartWarning(
            provider: "codex",
            audited: false,
            daemonNote: "fixture daemon restart note")
        #expect(warning.contains("fixture daemon restart note"))
        #expect(warning.contains("Restart any running codex CLI sessions"))
        #expect(warning.contains("audit"))
    }
}

extension AgentBarLiveSwitchRegressionTests {
    @Test
    func `Grok rejects managed directory aliases that share another account home`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let first = try fixture.grokAccount("first")
        let second = try fixture.grokAccount("second")
        let alias = fixture.root.appendingPathComponent("directory-alias")
        try FileManager.default.createSymbolicLink(
            at: alias,
            withDestinationURL: URL(fileURLWithPath: second.managedHomePath))
        let duplicate = ManagedGrokAccount(
            id: UUID(),
            email: second.email,
            userID: second.userID,
            managedHomePath: alias.path,
            createdAt: 0,
            updatedAt: 0,
            lastAuthenticatedAt: nil)
        let store = FileManagedGrokAccountStore(fileURL: fixture.root.appendingPathComponent("accounts.json"))
        try store.storeAccounts(.init(version: 1, accounts: [first, second, duplicate]))
        let original = try fixture.grokAuth("first")
        try fixture.write(original, to: fixture.liveGrokAuth)
        let coordinator = GrokAccountPromotionCoordinator(
            store: store,
            homes: .init(baseEnvironment: [:], userHome: fixture.root),
            audit: .init(log: InMemorySwitchAuditLog()))
        await #expect(throws: (any Error).self) { try await coordinator.promote(managedAccountID: second.id) }
        #expect(try Data(contentsOf: fixture.liveGrokAuth) == original)
    }
}

extension AgentBarLiveSwitchRegressionTests {
    private static func botPlan(provider: AccountProvider, id: UUID) -> SwitchPlan {
        SwitchPlan(
            agentID: AgentID(rawValue: "fixture-bot")!,
            from: nil,
            to: AccountKey(rawValue: "fixture-target")!,
            provider: provider,
            targetRef: .init(
                provider: provider,
                source: provider == .grok ? .grokManaged : .codexManaged,
                opaqueID: id.uuidString),
            scope: .agent,
            scopeSource: .request,
            handoffRequired: false,
            allowInUse: false,
            overrideFloor: false,
            reason: nil,
            targetRemainingBinding: nil,
            floorPercent: nil,
            warnings: [])
    }
}

extension AgentBarLiveSwitchRegressionTests {
    @Test
    func `unknown refresh rotation order refuses rather than discarding either credential`() throws {
        let codex = try CodexAccountPromotionTestContainer(suiteName: "ambiguous-refresh-order")
        defer { codex.tearDown() }
        let account = try codex.createManagedAccount(persistedEmail: "fixture@example.com", authAccountID: "fixture")
        let original = try codex.managedAuthData(for: account)
        var root = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var tokens = try #require(root["tokens"] as? [String: Any])
        tokens["refreshToken"] = "different-rotation-fixture"
        root["tokens"] = tokens
        let changed = try JSONSerialization.data(withJSONObject: root)
        #expect(throws: ManagedPrivateDirectoryError.unsafe) {
            try CredentialFreshness.newest(live: original, managed: changed, format: .codex)
        }
        let grok = try LiveProviderFixture()
        defer { grok.remove() }
        let grokOriginal = try grok.grokAuth("fixture")
        var grokRoot = try #require(JSONSerialization.jsonObject(with: grokOriginal) as? [String: [String: String]])
        grokRoot["https://auth.x.ai::fixture"]?["refresh_token"] = "different-rotation-fixture"
        #expect(throws: ManagedPrivateDirectoryError.unsafe) {
            try CredentialFreshness.newest(
                live: grokOriginal,
                managed: JSONSerialization.data(withJSONObject: grokRoot),
                format: .grok)
        }
    }
}

extension AgentBarLiveSwitchRegressionTests {
    @Test
    func `Grok rollback never overwrites a concurrent owner refresh`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let first = try fixture.grokAccount("first")
        let second = try fixture.grokAccount("second")
        let store = FileManagedGrokAccountStore(fileURL: fixture.root.appendingPathComponent("accounts.json"))
        try store.storeAccounts(.init(version: 1, accounts: [first, second]))
        let live = try fixture.grokAuth("first", expires: 200)
        let concurrent = try fixture.grokAuth("first", expires: 300)
        try fixture.write(live, to: fixture.liveGrokAuth)
        let liveURL = fixture.liveGrokAuth
        let ownerURL = URL(fileURLWithPath: first.managedHomePath).appendingPathComponent("auth.json")
        let hook: @Sendable (URL) throws -> Void = { url in
            if url == liveURL { throw CancellationError() }
            if url == ownerURL, try Data(contentsOf: ownerURL) == live {
                try concurrent.write(to: ownerURL, options: .atomic)
            }
        }
        let coordinator = GrokAccountPromotionCoordinator(
            store: store,
            homes: .init(baseEnvironment: [:], userHome: fixture.root),
            audit: .init(log: InMemorySwitchAuditLog()))
        await AppLiveCredentialFile.$beforePublishForTesting.withValue(hook) {
            await #expect(throws: (any Error).self) { try await coordinator.promote(managedAccountID: second.id) }
        }
        #expect(try Data(contentsOf: ownerURL) == concurrent)
        #expect(try Data(contentsOf: liveURL) == live)
    }

    @Test
    func `Codex rollback never overwrites a concurrent owner refresh`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "rollback-concurrent-owner")
        defer { fixture.tearDown() }
        let owner = try fixture.createManagedAccount(persistedEmail: "owner@example.com", authAccountID: "owner")
        let target = try fixture.createManagedAccount(persistedEmail: "target@example.com", authAccountID: "target")
        try fixture.persistAccounts([owner, target])
        let original = try fixture.managedAuthData(for: owner)
        var root = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        root["last_refresh"] = "2026-10-24T00:00:00Z"
        let live = try JSONSerialization.data(withJSONObject: root)
        root["last_refresh"] = "2026-10-25T00:00:00Z"
        let concurrent = try JSONSerialization.data(withJSONObject: root)
        try live.write(to: fixture.liveHomeURL.appendingPathComponent("auth.json"))
        let ownerHome = URL(fileURLWithPath: owner.managedHomePath)
        let ownerURL = ownerHome.appendingPathComponent("auth.json")
        let hook: @Sendable (URL) throws -> Void = { staged in
            if staged.deletingLastPathComponent().deletingLastPathComponent().path == ownerHome.path,
               try Data(contentsOf: ownerURL) == live
            {
                try concurrent.write(to: ownerURL, options: .atomic)
            }
        }
        let swapper = RecordingCodexLiveAuthSwapper(onSwap: { _, _ in throw CancellationError() })
        await CredentialFileWriter.$beforeWriteForTesting.withValue(hook) {
            await #expect(throws: (any Error).self) {
                try await fixture.makeService(liveAuthSwapper: swapper).promoteManagedAccount(id: target.id)
            }
        }
        #expect(try Data(contentsOf: ownerURL) == concurrent)
        #expect(try fixture.liveAuthData() == live)
    }
}
