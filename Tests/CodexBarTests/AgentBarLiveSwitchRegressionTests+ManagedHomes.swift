import AgentBarBridge
import Darwin
import Foundation
import Testing
@testable import AgentBarKit
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

extension AgentBarLiveSwitchRegressionTests {
    @Test
    func `unlinked bot home tolerates a public compatibility parent`() throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let realParent = fixture.root.appendingPathComponent("bot-layout/managed")
        let aliasParent = fixture.root.appendingPathComponent("compatibility")
        let home = realParent.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: realParent.path)
        try FileManager.default.createSymbolicLink(at: aliasParent, withDestinationURL: realParent)
        let link = ManagedLiveCredentialHome(
            home: aliasParent.appendingPathComponent(home.lastPathComponent),
            live: fixture.liveGrokAuth.deletingLastPathComponent())
        #expect(try !link.isLinked())
        #expect(try (FileManager.default.attributesOfItem(atPath: realParent.path)[.posixPermissions] as? NSNumber)?
            .intValue == 0o755)
    }

    @Test
    func `managed homes with the same basename keep separate parked configuration`() throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let auth = try fixture.grokAuth("first")
        let live = fixture.liveGrokAuth.deletingLastPathComponent()
        try fixture.write(auth, to: fixture.liveGrokAuth)
        let first = fixture.root.appendingPathComponent("a/home")
        let second = fixture.root.appendingPathComponent("b/home")
        for home in [first, second] {
            try fixture.write(auth, to: home.appendingPathComponent("auth.json"))
            try fixture.write(Data(home.path.utf8), to: home.appendingPathComponent("config.toml"))
            try ManagedLiveCredentialHome(home: home, live: live).attach(expectedAuth: auth)
        }
        for home in [first, second] {
            try ManagedLiveCredentialHome(home: home, live: live).detach(auth: auth)
            #expect(try Data(contentsOf: home.appendingPathComponent("config.toml")) == Data(home.path.utf8))
        }
    }

    @Test
    func `parked configuration survives a reset of the live home`() throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let auth = try fixture.grokAuth("first")
        let home = fixture.root.appendingPathComponent("managed/home")
        let live = fixture.liveGrokAuth.deletingLastPathComponent()
        try fixture.write(auth, to: home.appendingPathComponent("auth.json"))
        try fixture.write(Data("managed-config".utf8), to: home.appendingPathComponent("config.toml"))
        try fixture.write(auth, to: fixture.liveGrokAuth)
        let link = ManagedLiveCredentialHome(home: home, live: live)
        try link.attach(expectedAuth: auth)
        try FileManager.default.removeItem(at: live)
        #expect(try link.isLinked())
        try link.detach(auth: auth)
        #expect(try Data(contentsOf: home.appendingPathComponent("config.toml")) == Data("managed-config".utf8))
        #expect(try Data(contentsOf: home.appendingPathComponent("auth.json")) == auth)
    }

    @Test
    func `linked home accepts equivalent parent spelling without changing its marker`() throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let auth = try fixture.grokAuth("first")
        let home = fixture.root.appendingPathComponent("managed/home")
        let alias = fixture.root.appendingPathComponent("alias")
        let live = fixture.liveGrokAuth.deletingLastPathComponent()
        try fixture.write(auth, to: home.appendingPathComponent("auth.json"))
        try fixture.write(auth, to: fixture.liveGrokAuth)
        try ManagedLiveCredentialHome(home: home, live: live).attach(expectedAuth: auth)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home.deletingLastPathComponent())
        #expect(try ManagedLiveCredentialHome(home: alias.appendingPathComponent("home"), live: live).isLinked())
    }

    @Test
    func `deleting a linked Codex home removes its link and parked config only`() throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let root = fixture.root.appendingPathComponent("managed")
        let home = root.appendingPathComponent(UUID().uuidString)
        let live = fixture.liveGrokAuth.deletingLastPathComponent()
        let auth = try fixture.grokAuth("first")
        try fixture.write(auth, to: home.appendingPathComponent("auth.json"))
        try fixture.write(Data("managed-config".utf8), to: home.appendingPathComponent("config.toml"))
        try fixture.write(auth, to: fixture.liveGrokAuth)
        try ManagedLiveCredentialHome(home: home, live: live).attach(expectedAuth: auth)
        var committed = false
        let result = try ManagedCodexHomeFilesystem().commitRemoval(home: home, root: root, protected: [live]) {
            committed = true
        }
        #expect(committed)
        #expect(result == .removed)
        #expect(try Data(contentsOf: fixture.liveGrokAuth) == auth)
        #expect(!FileManager.default.fileExists(atPath: home.path))
        let children = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(children.isEmpty)
        let legacyParked = live.appendingPathComponent(".agentbar-managed-homes/\(home.lastPathComponent)")
        #expect(!FileManager.default.fileExists(atPath: legacyParked.path))
    }

    @Test
    func `Codex converged no op keeps managed directory layout unchanged`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "review-convergence-layout")
        defer { fixture.tearDown() }
        let account = try fixture.createManagedAccount(persistedEmail: "first@example.com", authAccountID: "first")
        try fixture.persistAccounts([account])
        let auth = try fixture.managedAuthData(for: account)
        try auth.write(to: fixture.liveHomeURL.appendingPathComponent("auth.json"))
        let result = try await fixture.makeService().promoteManagedAccount(id: account.id)
        #expect(result.outcome == .convergedNoOp)
        #expect(!result.didMutateLiveAuth)
        #expect(try !ManagedLiveCredentialHome(
            home: URL(fileURLWithPath: account.managedHomePath), live: fixture.liveHomeURL).isLinked())
    }
}

extension AgentBarLiveSwitchRegressionTests {
    @Test
    func `Grok bot dispatch accepts the owned 0755 bot layout without changing it`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let account = try fixture.grokAccount("managed")
        let parent = URL(fileURLWithPath: account.managedHomePath).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
        let store = FileManagedGrokAccountStore(fileURL: fixture.root.appendingPathComponent("accounts.json"))
        try store.storeAccounts(.init(version: 1, accounts: [account]))
        let plan = try SwitchPlan(
            agentID: #require(AgentID(rawValue: "fixture-bot")),
            from: nil,
            to: #require(AccountKey(rawValue: "fixture-account")),
            provider: .grok,
            targetRef: .init(provider: .grok, source: .grokManaged, opaqueID: account.id.uuidString),
            scope: .agent,
            scopeSource: .request,
            handoffRequired: false,
            allowInUse: false,
            overrideFloor: false,
            reason: nil,
            targetRemainingBinding: nil,
            floorPercent: nil,
            warnings: [])
        let result = try await GrokHomeSwitcher(
            store: store, homes: .init(baseEnvironment: [:], userHome: fixture.root)).perform(plan)
        #expect(result.env?.grokHome == account.managedHomePath)
        #expect(try (FileManager.default.attributesOfItem(atPath: parent.path)[.posixPermissions] as? NSNumber)?
            .intValue == 0o755)
    }

    @Test(arguments: ["afterExchange", "afterPark"])
    func `failed attach undo reports repair and does not redirect target to displaced owner`(
        failurePoint: String) async throws
    {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let first = try fixture.grokAccount("first")
        let second = try fixture.grokAccount("second")
        let store = FileManagedGrokAccountStore(fileURL: fixture.root.appendingPathComponent("accounts.json"))
        try store.storeAccounts(.init(version: 1, accounts: [first, second]))
        try fixture.write(fixture.grokAuth("first"), to: fixture.liveGrokAuth)
        let targetAuth = URL(fileURLWithPath: second.managedHomePath).appendingPathComponent("auth.json")
        let expected = try Data(contentsOf: targetAuth)
        let coordinator = GrokAccountPromotionCoordinator(
            store: store,
            homes: .init(baseEnvironment: [:], userHome: fixture.root),
            audit: .init(log: InMemorySwitchAuditLog()))
        let fault: @Sendable (String) throws -> Void = { point in
            if point == failurePoint || point == "beforeUndo" { throw CancellationError() }
        }
        var message: String?
        await ManagedLiveCredentialHome.$faultForTesting.withValue(fault) {
            do {
                try await coordinator.promote(managedAccountID: second.id)
            } catch {
                message = error.localizedDescription
            }
        }
        #expect(message?.localizedCaseInsensitiveContains("repair") == true)
        #expect(try Data(contentsOf: fixture.liveGrokAuth) == expected)
        #expect(try Data(contentsOf: targetAuth) == expected)
        #expect(throws: (any Error).self) {
            try ManagedLiveCredentialHome(
                home: URL(fileURLWithPath: second.managedHomePath),
                live: fixture.liveGrokAuth.deletingLastPathComponent()).isLinked()
        }
    }

    @Test(arguments: ["afterExchange", "afterPark"])
    func `attach failure after exchange restores the independent target home`(failurePoint: String) throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let home = fixture.root.appendingPathComponent("managed/home")
        let auth = try fixture.grokAuth("first")
        try fixture.write(auth, to: home.appendingPathComponent("auth.json"))
        try fixture.write(auth, to: fixture.liveGrokAuth)
        let link = ManagedLiveCredentialHome(home: home, live: fixture.liveGrokAuth.deletingLastPathComponent())
        let fault: @Sendable (String) throws -> Void = { point in
            if point == failurePoint { throw CancellationError() }
        }
        ManagedLiveCredentialHome.$faultForTesting.withValue(fault) {
            #expect(throws: (any Error).self) { try link.attach(expectedAuth: auth) }
        }
        #expect(try !link.isLinked())
        #expect(try Data(contentsOf: home.appendingPathComponent("auth.json")) == auth)
    }

    @Test
    func `cross volume exchange refusal explains how to recover`() throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let home = fixture.root.appendingPathComponent("managed/home")
        let auth = try fixture.grokAuth("first")
        try fixture.write(auth, to: home.appendingPathComponent("auth.json"))
        try fixture.write(auth, to: fixture.liveGrokAuth)
        let fault: @Sendable (String) throws -> Void = { point in
            if point == "beforeExchange" { throw POSIXError(.EXDEV) }
        }
        var message: String?
        ManagedLiveCredentialHome.$faultForTesting.withValue(fault) {
            do {
                try ManagedLiveCredentialHome(home: home, live: fixture.liveGrokAuth.deletingLastPathComponent())
                    .attach(expectedAuth: auth)
            } catch { message = error.localizedDescription }
        }
        #expect(message?.localizedCaseInsensitiveContains("volume") == true)
        #expect(message?.localizedCaseInsensitiveContains("re-authenticate") == true)
        #expect(try Data(contentsOf: home.appendingPathComponent("auth.json")) == auth)
        #expect(try !ManagedLiveCredentialHome(
            home: home, live: fixture.liveGrokAuth.deletingLastPathComponent()).isLinked())
    }

    @Test
    func `Grok rollback reunites a detached owners concurrent refresh with live`() async throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let first = try fixture.grokAccount("first")
        let second = try fixture.grokAccount("second")
        let store = FileManagedGrokAccountStore(fileURL: fixture.root.appendingPathComponent("accounts.json"))
        try store.storeAccounts(.init(version: 1, accounts: [first, second]))
        try fixture.write(fixture.grokAuth("first"), to: fixture.liveGrokAuth)
        let coordinator = GrokAccountPromotionCoordinator(
            store: store,
            homes: .init(baseEnvironment: [:], userHome: fixture.root),
            audit: .init(log: InMemorySwitchAuditLog()))
        try await coordinator.promote(managedAccountID: first.id)
        let ownerHome = URL(fileURLWithPath: first.managedHomePath)
        let ownerAuth = ownerHome.appendingPathComponent("auth.json")
        let live = fixture.liveGrokAuth
        let refreshed = try fixture.grokAuth("first", token: "refreshed-fixture", expires: 200)
        let hook: @Sendable (URL) throws -> Void = { url in
            if url == live { try refreshed.write(to: ownerAuth, options: .atomic) }
        }
        await AppLiveCredentialFile.$beforePublishForTesting.withValue(hook) {
            await #expect(throws: (any Error).self) { try await coordinator.promote(managedAccountID: second.id) }
        }
        #expect(try ManagedLiveCredentialHome(home: ownerHome, live: live.deletingLastPathComponent()).isLinked())
        #expect(try Data(contentsOf: live) == refreshed)
        #expect(try Data(contentsOf: ownerAuth) == refreshed)
    }
}

extension AgentBarLiveSwitchRegressionTests {
    @Test(arguments: [false, true])
    func `marked legacy links reject missing or tampered markers`(tamper: Bool) throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let home = fixture.root.appendingPathComponent("managed/home")
        let live = fixture.liveGrokAuth.deletingLastPathComponent()
        let parked = live.appendingPathComponent(".agentbar-managed-homes/home")
        let marker = parked.appendingPathComponent(".agentbar-live-home")
        try fixture.write(fixture.grokAuth("first"), to: fixture.liveGrokAuth)
        try FileManager.default.createDirectory(at: home.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fixture.write(Data(home.path.utf8), to: marker)
        try FileManager.default.createSymbolicLink(at: home, withDestinationURL: live)
        let link = ManagedLiveCredentialHome(home: home, live: live)
        #expect(try link.isLinked())
        if tamper {
            try Data("/unrelated/home".utf8).write(to: marker)
        } else {
            try FileManager.default.removeItem(at: parked)
        }
        #expect(throws: (any Error).self) { try link.isLinked() }
    }

    @Test
    func `Codex rollback reunites a detached owners concurrent refresh with live`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "review-linked-owner-refresh")
        defer { fixture.tearDown() }
        let owner = try fixture.createManagedAccount(persistedEmail: "owner@example.com", authAccountID: "owner")
        let target = try fixture.createManagedAccount(persistedEmail: "target@example.com", authAccountID: "target")
        try fixture.persistAccounts([owner, target])
        let auth = try fixture.managedAuthData(for: owner)
        let live = fixture.liveHomeURL.appendingPathComponent("auth.json")
        let ownerHome = URL(fileURLWithPath: owner.managedHomePath)
        let ownerAuth = ownerHome.appendingPathComponent("auth.json")
        try auth.write(to: live)
        try ManagedLiveCredentialHome(home: ownerHome, live: fixture.liveHomeURL).attach(expectedAuth: auth)
        var json = try #require(JSONSerialization.jsonObject(with: auth) as? [String: Any])
        json["last_refresh"] = "2026-10-25T00:00:00Z"
        let refreshed = try JSONSerialization.data(withJSONObject: json)
        let swapper = RecordingCodexLiveAuthSwapper { _, _ in
            try refreshed.write(to: ownerAuth, options: .atomic)
            throw CancellationError()
        }
        await #expect(throws: (any Error).self) {
            try await fixture.makeService(liveAuthSwapper: swapper).promoteManagedAccount(id: target.id)
        }
        #expect(try ManagedLiveCredentialHome(home: ownerHome, live: fixture.liveHomeURL).isLinked())
        #expect(try Data(contentsOf: live) == refreshed)
        #expect(try Data(contentsOf: ownerAuth) == refreshed)
    }
}

extension AgentBarLiveSwitchRegressionTests {
    @Test
    func `Codex absent original rollback preserves a replacement after its initial comparison`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "review-rollback-delete-race")
        defer { fixture.tearDown() }
        let target = try fixture.createManagedAccount(persistedEmail: "target@example.com", authAccountID: "target")
        try fixture.persistAccounts([target])
        let targetAuth = try fixture.managedAuthData(for: target)
        let replacement = Data("external-replacement-fixture".utf8)
        let reader = ReviewRemovalRaceReader(live: fixture.liveHomeURL, published: targetAuth, replacement: replacement)
        let transaction = CodexAccountPromotionTransaction(
            store: fixture.fileStore,
            homeFactory: fixture.homeFactory,
            authMaterialReader: reader,
            liveAuthSwapper: DefaultCodexLiveAuthSwapper(),
            baseEnvironment: fixture.baseEnvironment)
        let fault: @Sendable (String) throws -> Void = { point in
            if point == "afterExchange" { throw CancellationError() }
        }
        await ManagedLiveCredentialHome.$faultForTesting.withValue(fault) {
            await #expect(throws: (any Error).self) { try await transaction.promoteManagedAccount(id: target.id) }
        }
        #expect(try fixture.liveAuthData() == replacement)
    }
}

private struct ReviewRemovalRaceReader: CodexAuthMaterialReading {
    let live: URL
    let published: Data
    let replacement: Data

    func readAuthData(homeURL: URL) throws -> Data? {
        let value = try DefaultCodexAuthMaterialReader().readAuthData(homeURL: homeURL)
        if homeURL == self.live, value == self.published {
            try self.replacement.write(to: self.live.appendingPathComponent("auth.json"), options: .atomic)
        }
        return value
    }
}

extension AgentBarLiveSwitchRegressionTests {
    @Test
    func `Grok removal unlinks a marked account and deletes its parked config without touching live`() throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let paths = AgentBarStatePaths(root: fixture.root.appendingPathComponent("state"))
        let id = UUID()
        let home = paths.managedGrokHomes.appendingPathComponent(id.uuidString)
        let live = fixture.liveGrokAuth.deletingLastPathComponent()
        let auth = try fixture.grokAuth("first")
        try fixture.write(auth, to: home.appendingPathComponent("auth.json"))
        try fixture.write(Data("managed-config".utf8), to: home.appendingPathComponent("config.toml"))
        try fixture.write(auth, to: fixture.liveGrokAuth)
        let account = ManagedGrokAccount(
            id: id,
            email: "first@example.com",
            userID: "first",
            managedHomePath: home.path,
            createdAt: 0,
            updatedAt: 0,
            lastAuthenticatedAt: nil)
        let store = FileManagedGrokAccountStore(fileURL: paths.managedGrokAccounts)
        try store.storeAccounts(.init(version: 1, accounts: [account]))
        try ManagedLiveCredentialHome(home: home, live: live).attach(expectedAuth: auth)
        let runtime = GrokAccountsCommandRuntime(
            paths: paths, homes: .init(baseEnvironment: [:], userHome: fixture.root), executable: nil)
        let removed = try runtime.remove(selector: id.uuidString)
        #expect(removed.id == id.uuidString)
        #expect(try store.loadAccounts().accounts.isEmpty)
        #expect(try Data(contentsOf: fixture.liveGrokAuth) == auth)
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.managedGrokHomes.path).isEmpty)
        #expect(!FileManager.default.fileExists(
            atPath: live.appendingPathComponent(".agentbar-managed-homes/\(id.uuidString)").path))
    }
}

extension AgentBarLiveSwitchRegressionTests {
    @Test
    func `partial detach leaves a repair refusal for an otherwise regular bot home`() throws {
        let fixture = try LiveProviderFixture()
        defer { fixture.remove() }
        let home = fixture.root.appendingPathComponent("managed/home")
        let auth = try fixture.grokAuth("first")
        try fixture.write(auth, to: home.appendingPathComponent("auth.json"))
        try fixture.write(auth, to: fixture.liveGrokAuth)
        let link = ManagedLiveCredentialHome(home: home, live: fixture.liveGrokAuth.deletingLastPathComponent())
        try link.attach(expectedAuth: auth)
        let fault: @Sendable (String) throws -> Void = { point in
            if point == "beforeDetachUnlink" { throw CancellationError() }
        }
        var message: String?
        ManagedLiveCredentialHome.$faultForTesting.withValue(fault) {
            do {
                try link.detach(auth: auth)
            } catch {
                message = error.localizedDescription
            }
        }
        #expect(message?.localizedCaseInsensitiveContains("repair") == true)
        #expect(throws: (any Error).self) { try link.isLinked() }
        #expect(try Data(contentsOf: fixture.liveGrokAuth) == auth)
        #expect(try Data(contentsOf: home.appendingPathComponent("auth.json")) == auth)
    }

    @Test
    func `Codex bot and usage refuse a regular home left by partial detach`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "review-partial-detach-consumers")
        defer { fixture.tearDown() }
        let account = try fixture.createManagedAccount(persistedEmail: "first@example.com", authAccountID: "first")
        try fixture.persistAccounts([account])
        let home = URL(fileURLWithPath: account.managedHomePath)
        let auth = try fixture.managedAuthData(for: account)
        try auth.write(to: fixture.liveHomeURL.appendingPathComponent("auth.json"))
        let link = ManagedLiveCredentialHome(home: home, live: fixture.liveHomeURL)
        let retainedEnvironment = ManagedCodexLinkedHomeOwner.environment(
            base: fixture.baseEnvironment, account: account)
        try link.attach(expectedAuth: auth)
        let fault: @Sendable (String) throws -> Void = { point in
            if point == "beforeDetachUnlink" { throw CancellationError() }
        }
        ManagedLiveCredentialHome.$faultForTesting.withValue(fault) {
            #expect(throws: (any Error).self) { try link.detach(auth: auth) }
        }
        let plan = try SwitchPlan(
            agentID: #require(AgentID(rawValue: "fixture-bot")),
            from: nil,
            to: #require(AccountKey(rawValue: "fixture-account")),
            provider: .codex,
            targetRef: .init(provider: .codex, source: .codexManaged, opaqueID: account.id.uuidString),
            scope: .agent,
            scopeSource: .request,
            handoffRequired: false,
            allowInUse: false,
            overrideFloor: false,
            reason: nil,
            targetRemainingBinding: nil,
            floorPercent: nil,
            warnings: [])
        let switcher = CodexAccountSwitcher(
            store: fixture.fileStore,
            managedHomesRoot: fixture.managedHomesURL,
            homes: .init(baseEnvironment: fixture.baseEnvironment, userHome: fixture.rootURL))
        await #expect(throws: (any Error).self) { try await switcher.perform(plan) }
        let environment = ManagedCodexLinkedHomeOwner.environment(base: fixture.baseEnvironment, account: account)
        #expect(throws: (any Error).self) {
            try ManagedCodexLinkedHomeOwner.validateRead(auth, home: home, environment: environment)
        }
        #expect(throws: (any Error).self) { try CodexOAuthCredentialsStore.loadOAuthTokens(env: environment) }
        #expect(throws: (any Error).self) { try CodexOAuthCredentialsStore.loadOAuthTokens(env: retainedEnvironment) }
        #expect(try fixture.liveAuthData() == auth)
    }
}

extension AgentBarLiveSwitchRegressionTests {
    @Test
    func `Codex registry failure after detach retains its repair barrier without allocation`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "review-detached-owner-store-failure")
        defer { fixture.tearDown() }
        let owner = try fixture.createManagedAccount(persistedEmail: "owner@example.com", authAccountID: "owner")
        let target = try fixture.createManagedAccount(persistedEmail: "target@example.com", authAccountID: "target")
        try fixture.persistAccounts([owner, target])
        let original = try fixture.managedAuthData(for: owner)
        let targetData = try fixture.managedAuthData(for: target)
        let registry = try Data(contentsOf: fixture.managedStoreURL)
        try original.write(to: fixture.liveHomeURL.appendingPathComponent("auth.json"))
        let home = URL(fileURLWithPath: owner.managedHomePath)
        let link = ManagedLiveCredentialHome(home: home, live: fixture.liveHomeURL)
        try link.attach(expectedAuth: original)
        let environment = ManagedCodexLinkedHomeOwner.environment(base: fixture.baseEnvironment, account: owner)
        let store = RecordingManagedCodexAccountStore(base: fixture.fileStore, onStore: { _ in
            let attributes = try FileManager.default.attributesOfItem(atPath: home.path)
            #expect(attributes[.type] as? FileAttributeType == .typeDirectory)
            throw POSIXError(.ENOSPC)
        })
        let transaction = CodexAccountPromotionTransaction(
            store: store,
            homeFactory: fixture.homeFactory,
            authMaterialReader: DefaultCodexAuthMaterialReader(),
            liveAuthSwapper: DefaultCodexLiveAuthSwapper(),
            baseEnvironment: fixture.baseEnvironment)
        await #expect(throws: ManagedLiveCredentialHomeError.repairNeeded) {
            try await transaction.promoteManagedAccount(id: target.id)
        }
        #expect(store.storedSnapshots.count == 1)
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agentbar-live-home").path))
        #expect(throws: ManagedLiveCredentialHomeError.repairNeeded) { try link.isLinked() }
        #expect(throws: ManagedLiveCredentialHomeError.repairNeeded) {
            try CodexOAuthCredentialsStore.loadOAuthTokens(env: environment)
        }
        let plan = try SwitchPlan(
            agentID: #require(AgentID(rawValue: "fixture-bot")),
            from: nil,
            to: #require(AccountKey(rawValue: "fixture-account")),
            provider: .codex,
            targetRef: .init(provider: .codex, source: .codexManaged, opaqueID: owner.id.uuidString),
            scope: .agent,
            scopeSource: .request,
            handoffRequired: false,
            allowInUse: false,
            overrideFloor: false,
            reason: nil,
            targetRemainingBinding: nil,
            floorPercent: nil,
            warnings: [])
        let switcher = CodexAccountSwitcher(
            store: fixture.fileStore,
            managedHomesRoot: fixture.managedHomesURL,
            homes: .init(baseEnvironment: fixture.baseEnvironment, userHome: fixture.rootURL))
        await #expect(throws: SwitchRefusal.self) { try await switcher.perform(plan) }
        #expect(try fixture.liveAuthData() == original)
        #expect(try fixture.managedAuthData(for: target) == targetData)
        #expect(try Data(contentsOf: fixture.managedStoreURL) == registry)
    }
}
