import Foundation
import Testing
@testable import CodexBarCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

@Suite(.serialized, CodexCredentialFixtures())
@MainActor
struct ManagedCodexHomeSafetyTests {
    @Test
    func `fresh managed directories and private files use owner only modes`() async throws {
        let world = try SafetyWorld(permissiveManagedDirectories: true)
        let homeID = UUID()
        let marker = world.ancestor.appendingPathComponent("login-ran")
        let service = world.service(
            homeID: homeID,
            login: ScriptedLogin(marker: marker, result: .init(outcome: .success, output: "ok")) { home in
                let auth = URL(fileURLWithPath: home).appendingPathComponent("auth.json")
                try Data("synthetic-token".utf8).write(to: auth)
                try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: auth.path)
            },
            identity: FixedIdentity(email: "user@example.com"))

        let account = try await service.authenticateManagedAccount()

        #expect(account.managedHomePath == world.home(homeID).path)
        #expect(try world.mode(world.ancestor) == 0o755)
        #expect(try world.mode(world.managedRoot) == 0o700)
        #expect(try world.mode(world.home(homeID)) == 0o700)
        #expect(try world.mode(world.support) == 0o700)
        #expect(try world.mode(world.registry) == 0o600)
        #expect(try world.mode(#require(world.store.lockURL)) == 0o600)
        #expect(try world.mode(world.home(homeID).appendingPathComponent("auth.json")) == 0o600)
        #expect(try String(contentsOf: marker, encoding: .utf8) == "ran")
    }

    @Test
    func `home collision keeps the existing directory and does not sign in`() async throws {
        let world = try SafetyWorld()
        let homeID = UUID()
        let home = world.home(homeID)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let sentinel = home.appendingPathComponent("sentinel")
        try Data("keep".utf8).write(to: sentinel)
        let marker = world.ancestor.appendingPathComponent("login-ran")
        let service = world.service(
            homeID: homeID,
            login: ScriptedLogin(marker: marker, result: .init(outcome: .success, output: "ok")),
            identity: FixedIdentity(email: "user@example.com"))

        await #expect(throws: ManagedCodexAccountServiceError.self) {
            try await service.authenticateManagedAccount()
        }

        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "keep")
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(try world.store.loadAccountMetadata().accounts.isEmpty)
    }

    @Test
    func `removal refuses the managed root outside paths siblings traversal and non UUID children`() async throws {
        let world = try SafetyWorld()
        let outside = world.ancestor.appendingPathComponent("outside", isDirectory: true)
        let sibling = world.ancestor.appendingPathComponent("managed-codex-homes-evil", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        let outsideHome = sibling.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: outsideHome, withIntermediateDirectories: true)
        let traversal = URL(
            fileURLWithPath: world.managedRoot.path + "/../outside/" + UUID().uuidString,
            isDirectory: true)
        try FileManager.default.createDirectory(at: traversal.standardizedFileURL, withIntermediateDirectories: true)
        let nested = world.managedRoot.appendingPathComponent("not-a-uuid", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let targets = [
            world.managedRoot,
            outside,
            outsideHome,
            URL(
                fileURLWithPath: world.managedRoot.path + "/../outside/" + traversal.lastPathComponent,
                isDirectory: true),
            nested,
        ]
        for target in targets {
            let before = try world.persist(home: target)
            let service = world.service(
                login: ScriptedLogin(result: .init(outcome: .success, output: "ok")),
                identity: FixedIdentity(email: "user@example.com"),
                store: world.store)
            await #expect(throws: ManagedCodexAccountServiceError.self) {
                try await service.removeManagedAccount(id: before.id)
            }
            #expect(try world.store.loadAccountMetadata().accounts.map(\.id) == [before.id])
            #expect(FileManager.default.fileExists(atPath: target.standardizedFileURL.path))
            try world.store.storeAccounts(ManagedCodexAccountSet(version: 3, accounts: []))
        }
    }

    @Test
    func `symlink substitution of the root ancestor or home leaves the outside sentinel`() async throws {
        let world = try SafetyWorld()
        let outside = world.ancestor.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let sentinel = outside.appendingPathComponent("keep")
        try Data("preserved".utf8).write(to: sentinel)

        let rootLink = world.ancestor.appendingPathComponent("root-link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: rootLink, withDestinationURL: outside)
        let linkedHome = outside.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: linkedHome, withIntermediateDirectories: true)
        try await self.expectRefusal(
            world: world,
            root: rootLink,
            home: rootLink.appendingPathComponent(linkedHome.lastPathComponent, isDirectory: true))
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "preserved")
        #expect(FileManager.default.fileExists(atPath: linkedHome.path))

        let ancestorLink = world.ancestor.appendingPathComponent("ancestor-link")
        let realAncestor = world.ancestor.appendingPathComponent("real-ancestor", isDirectory: true)
        try FileManager.default.createDirectory(at: realAncestor, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: ancestorLink, withDestinationURL: realAncestor)
        let nestedRoot = ancestorLink.appendingPathComponent("managed", isDirectory: true)
        let nestedHome = realAncestor.appendingPathComponent("managed").appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: nestedHome, withIntermediateDirectories: true)
        try await self.expectRefusal(
            world: world,
            root: nestedRoot,
            home: ancestorLink.appendingPathComponent("managed/\(nestedHome.lastPathComponent)"))
        #expect(FileManager.default.fileExists(atPath: nestedHome.path))

        let homeLink = world.managedRoot.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: homeLink, withDestinationURL: outside)
        try await self.expectRefusal(world: world, root: world.managedRoot, home: homeLink)
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "preserved")
        #expect(FileManager.default.fileExists(atPath: homeLink.path))
    }

    @Test
    func `symlink and hardlinked credential files do not change the outside file`() async throws {
        let world = try SafetyWorld()
        let outside = world.ancestor.appendingPathComponent("outside-auth.json")
        try Data("synthetic-secret".utf8).write(to: outside)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: outside.path)
        let homeID = UUID()

        let symlinkService = world.service(
            homeID: homeID,
            login: ScriptedLogin(result: .init(outcome: .success, output: "ok")) { home in
                let auth = URL(fileURLWithPath: home).appendingPathComponent("auth.json")
                try FileManager.default.createSymbolicLink(at: auth, withDestinationURL: outside)
            },
            identity: FixedIdentity(email: "user@example.com"))
        await #expect(throws: ManagedCodexAccountServiceError.self) {
            try await symlinkService.authenticateManagedAccount()
        }
        #expect(try world.mode(outside) == 0o644)
        #expect(try String(contentsOf: outside, encoding: .utf8) == "synthetic-secret")
        #expect(try world.store.loadAccountMetadata().accounts.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: world.managedRoot.path).isEmpty)

        let hardLinkService = world.service(
            homeID: UUID(),
            login: ScriptedLogin(result: .init(outcome: .success, output: "ok")) { home in
                let auth = URL(fileURLWithPath: home).appendingPathComponent("auth.json")
                guard link(outside.path, auth.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            },
            identity: FixedIdentity(email: "user@example.com"))
        await #expect(throws: ManagedCodexAccountServiceError.self) {
            try await hardLinkService.authenticateManagedAccount()
        }
        #expect(try world.mode(outside) == 0o644)
        #expect(try String(contentsOf: outside, encoding: .utf8) == "synthetic-secret")
        #expect(try world.store.loadAccountMetadata().accounts.isEmpty)
    }

    @Test
    func `removing a home unlinks nested symlinks without deleting their targets`() async throws {
        let world = try SafetyWorld()
        let home = try world.makeHome()
        let outside = world.ancestor.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let sentinel = outside.appendingPathComponent("keep")
        try Data("preserved".utf8).write(to: sentinel)
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent("outside"), withDestinationURL: outside)
        let saved = try world.persist(home: home)
        let receipt = try await world.service(
            login: ScriptedLogin(result: .init(outcome: .success, output: "ok")),
            identity: FixedIdentity(email: "user@example.com")).removeManagedAccount(id: saved.id)

        #expect(receipt.cleanupWarning == nil)
        #expect(receipt.removedAccountID == saved.id)
        #expect(try world.store.loadAccountMetadata().accounts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: home.path))
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "preserved")
    }

    @Test
    func `removal refuses a managed UUID home protected by its exact path`() async throws {
        let world = try SafetyWorld()
        let home = try world.makeHome()
        let sentinel = home.appendingPathComponent("keep")
        try Data("live-managed".utf8).write(to: sentinel)
        let account = try world.persist(home: home, email: "live@example.com")
        let registry = try Data(contentsOf: world.registry)
        await #expect(throws: ManagedCodexAccountServiceError.self) {
            try await world.service(protected: [home]).removeManagedAccount(id: account.id)
        }
        #expect(try Data(contentsOf: world.registry) == registry)
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "live-managed")
        #expect(try world.store.loadAccountMetadata().accounts.map(\.id) == [account.id])
        #expect(try world.quarantines().isEmpty)
        #expect(FileManager.default.fileExists(atPath: home.path))
    }

    @Test
    func `removal refuses a managed UUID home protected only by a symlink`() async throws {
        let world = try SafetyWorld()
        let home = try world.makeHome()
        let sentinel = home.appendingPathComponent("keep")
        try Data("linked-live".utf8).write(to: sentinel)
        let alias = world.ancestor.appendingPathComponent("codex-home-alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home)
        let account = try world.persist(home: home, email: "linked@example.com")
        let registry = try Data(contentsOf: world.registry)
        await #expect(throws: ManagedCodexAccountServiceError.self) {
            try await world.service(protected: [alias]).removeManagedAccount(id: account.id)
        }
        #expect(try Data(contentsOf: world.registry) == registry)
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "linked-live")
        #expect(try world.store.loadAccountMetadata().accounts.map(\.id) == [account.id])
        #expect(try world.quarantines().isEmpty)
        #expect(FileManager.default.fileExists(atPath: home.path))
        #expect(FileManager.default.fileExists(atPath: alias.path))
    }

    @Test
    func `a home create that fails after mkdir leaves no directory and does not sign in`() async throws {
        let world = try SafetyWorld()
        let homeID = UUID()
        let marker = world.ancestor.appendingPathComponent("login-ran")
        let service = world.service(
            homeID: homeID,
            login: ScriptedLogin(marker: marker, result: .init(outcome: .success, output: "ok")),
            identity: FixedIdentity(email: "user@example.com"))
        await #expect(throws: ManagedCodexAccountServiceError.self) {
            try await ManagedCodexHomeFilesystem.$failAfterCreateForTesting.withValue(true) {
                try await service.authenticateManagedAccount()
            }
        }
        #expect(!FileManager.default.fileExists(atPath: world.home(homeID).path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: world.managedRoot.path).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(try world.store.loadAccountMetadata().accounts.isEmpty)
    }

    @Test
    func `default ambient and aliased live homes stay in place while a separate copy can be removed`() async throws {
        let world = try SafetyWorld()
        let live = world.ancestor.appendingPathComponent("live-codex", isDirectory: true)
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
        let sentinel = live.appendingPathComponent("keep")
        try Data("live".utf8).write(to: sentinel)
        let alias = world.ancestor.appendingPathComponent("live-alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: live)
        let protected = [live, alias]
        // Same email, distinct workspaces: the registry keeps one legacy row per email, and
        // protection is the live directory rather than email equality.
        let liveAccount = try world.persist(
            home: live,
            email: "same@example.com",
            workspaceAccountID: "workspace-live")
        await #expect(throws: ManagedCodexAccountServiceError.self) {
            try await world.service(protected: protected).removeManagedAccount(id: liveAccount.id)
        }
        let aliasAccount = try world.persist(
            home: alias,
            email: "same@example.com",
            id: UUID(),
            workspaceAccountID: "workspace-alias")
        await #expect(throws: ManagedCodexAccountServiceError.self) {
            try await world.service(protected: protected).removeManagedAccount(id: aliasAccount.id)
        }
        #expect(try world.store.loadAccountMetadata().accounts.map(\.id).count == 2)
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "live")
        #expect(FileManager.default.fileExists(atPath: alias.path))

        let copy = try world.makeHome()
        try Data("copy".utf8).write(to: copy.appendingPathComponent("auth.json"))
        let copyAccount = try world.persist(
            home: copy,
            email: "same@example.com",
            id: UUID(),
            workspaceAccountID: "workspace-copy")
        let receipt = try await world.service(protected: protected).removeManagedAccount(id: copyAccount.id)
        #expect(receipt.cleanupWarning == nil)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "live")
        #expect(try world.store.loadAccountMetadata().accounts.map(\.id) == [liveAccount.id, aliasAccount.id])
    }

    @Test
    func `a home referenced by another record is not deleted`() async throws {
        let world = try SafetyWorld()
        let home = try world.makeHome()
        let sentinel = home.appendingPathComponent("keep")
        try Data("shared".utf8).write(to: sentinel)
        let first = try world.persist(home: home, email: "first@example.com")
        let second = try world.persist(home: home, email: "second@example.com", id: UUID())
        let receipt = try await world.service().removeManagedAccount(id: first.id)
        #expect(receipt.cleanupWarning == nil)
        #expect(try world.store.loadAccountMetadata().accounts.map(\.id) == [second.id])
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "shared")
        _ = try await world.service().removeManagedAccount(id: second.id)
        #expect(!FileManager.default.fileExists(atPath: home.path))
        #expect(try world.store.loadAccountMetadata().accounts.isEmpty)
    }

    @Test
    func `missing home removal deletes only metadata`() async throws {
        let world = try SafetyWorld()
        let missing = world.home(UUID())
        let sibling = try world.makeHome()
        try Data("sibling".utf8).write(to: sibling.appendingPathComponent("keep"))
        let account = try world.persist(home: missing)
        let receipt = try await world.service().removeManagedAccount(id: account.id)
        #expect(receipt.cleanupWarning == nil)
        #expect(receipt.removedAccountID == account.id)
        #expect(try world.store.loadAccountMetadata().accounts.isEmpty)
        #expect(try String(contentsOf: sibling.appendingPathComponent("keep"), encoding: .utf8) == "sibling")
        #expect(try world.quarantines().isEmpty)
    }

    private func expectRefusal(world: SafetyWorld, root: URL, home: URL) async throws {
        let other = try SafetyWorld(registry: world.registry, ancestor: world.ancestor, managedRoot: root)
        let account = try world.persist(home: home)
        await #expect(throws: ManagedCodexAccountServiceError.self) {
            try await other.service().removeManagedAccount(id: account.id)
        }
        #expect(try world.store.loadAccountMetadata().accounts.map(\.id) == [account.id])
        try world.store.storeAccounts(ManagedCodexAccountSet(
            version: FileManagedCodexAccountStore.currentVersion,
            accounts: []))
    }
}

@Suite(.serialized, CodexCredentialFixtures())
@MainActor
struct ManagedCodexLifecycleFailureTests {
    @Test(arguments: [
        CLILoginRunner.Result(outcome: .failed(status: 7), output: "synthetic failure"),
        CLILoginRunner.Result(outcome: .timedOut, output: "synthetic timeout"),
        CLILoginRunner.Result(outcome: .cancelled, output: "synthetic cancel"),
    ])
    func `failed login leaves no registry row or staged home`(result: CLILoginRunner.Result) async throws {
        let world = try SafetyWorld()
        let homeID = UUID()
        let marker = world.ancestor.appendingPathComponent("login-ran")
        let service = world.service(
            homeID: homeID,
            login: ScriptedLogin(marker: marker, result: result),
            identity: FixedIdentity(email: "user@example.com"))
        await #expect(throws: ManagedCodexAccountServiceError.self) {
            try await service.authenticateManagedAccount()
        }
        #expect(try world.store.loadAccountMetadata().accounts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: world.home(homeID).path))
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }

    @Test
    func `missing auth and missing email leave no registry row or staged home`() async throws {
        let world = try SafetyWorld()
        let missingAuth = world.service(
            homeID: UUID(),
            login: ScriptedLogin(result: .init(outcome: .success, output: "ok")),
            identity: FixedIdentity(email: "user@example.com", fails: true))
        await #expect(throws: (any Error).self) {
            try await missingAuth.authenticateManagedAccount()
        }
        let missingEmailID = UUID()
        let missingEmail = world.service(
            homeID: missingEmailID,
            login: ScriptedLogin(result: .init(outcome: .success, output: "ok")),
            identity: FixedIdentity(email: nil))
        await #expect(throws: ManagedCodexAccountServiceError.missingEmail) {
            try await missingEmail.authenticateManagedAccount()
        }
        #expect(try world.store.loadAccountMetadata().accounts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: world.home(missingEmailID).path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: world.managedRoot.path).isEmpty)
    }

    @Test
    func `an unreadable registry prevents login and staging`() async throws {
        let world = try SafetyWorld()
        try Data("{".utf8).write(to: world.registry)
        let marker = world.ancestor.appendingPathComponent("login-ran")
        let homeID = UUID()
        let service = world.service(
            homeID: homeID,
            login: ScriptedLogin(marker: marker, result: .init(outcome: .success, output: "ok")),
            identity: FixedIdentity(email: "user@example.com"))
        await #expect(throws: (any Error).self) {
            try await service.authenticateManagedAccount()
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(!FileManager.default.fileExists(atPath: world.home(homeID).path))
        #expect(try Data(contentsOf: world.registry) == Data("{".utf8))
    }

    @Test
    func `registry contention leaves existing records intact`() async throws {
        let world = try SafetyWorld()
        let existing = try world.persist(home: world.makeHome(), email: "kept@example.com")
        let before = try Data(contentsOf: world.registry)
        let lock = try #require(world.store.lockURL)
        let descriptor = try world.openLock(lock)
        defer { _ = flock(descriptor, LOCK_UN); _ = close(descriptor) }
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        let homeID = UUID()
        let service = world.service(
            homeID: homeID,
            login: ScriptedLogin(result: .init(outcome: .success, output: "ok")),
            identity: FixedIdentity(email: "new@example.com"))
        await #expect(throws: ManagedCodexAccountLockError.busy) {
            try await service.authenticateManagedAccount()
        }
        #expect(try Data(contentsOf: world.registry) == before)
        #expect(try world.store.loadAccountMetadata().accounts.map(\.id) == [existing.id])
        #expect(!FileManager.default.fileExists(atPath: world.home(homeID).path))
    }

    @Test
    func `a record added during login survives the locked commit`() async throws {
        let world = try SafetyWorld()
        let homeID = UUID()
        let extraHome = try world.makeHome()
        let extra = ManagedCodexAccount(
            id: UUID(),
            email: "extra@example.com",
            managedHomePath: extraHome.path,
            createdAt: 1,
            updatedAt: 1,
            lastAuthenticatedAt: 1)
        let service = world.service(
            homeID: homeID,
            login: ScriptedLogin(result: .init(outcome: .success, output: "ok")) { _ in
                let current = try world.store.loadAccounts()
                try world.store.storeAccounts(ManagedCodexAccountSet(
                    version: current.version,
                    accounts: current.accounts + [extra]))
            },
            identity: FixedIdentity(email: "user@example.com"))
        let account = try await service.authenticateManagedAccount()
        let ids = try world.store.loadAccountMetadata().accounts.map(\.id)
        #expect(ids.contains(account.id))
        #expect(ids.contains(extra.id))
        #expect(try world.store.loadAccountMetadata().account(id: extra.id)?.managedHomePath == extraHome.path)
    }

    @Test
    func `registry write failure restores the quarantined home and keeps metadata`() async throws {
        let world = try SafetyWorld()
        let home = try world.makeHome()
        let sentinel = home.appendingPathComponent("keep")
        try Data("retained".utf8).write(to: sentinel)
        let account = try world.persist(home: home)
        let before = try Data(contentsOf: world.registry)
        let failing = FailingRemovalStore(base: world.store)
        let service = world.service(store: failing)
        await #expect(throws: SafetyStoreError.writeFailed) {
            try await service.removeManagedAccount(id: account.id)
        }
        #expect(try Data(contentsOf: world.registry) == before)
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "retained")
        #expect(try world.quarantines().isEmpty)
        #expect(try world.store.loadAccountMetadata().accounts.map(\.id) == [account.id])
    }

    @Test
    func `cleanup failure reports removal and leaves a recoverable quarantine`() async throws {
        let world = try SafetyWorld()
        let home = try world.makeHome()
        let stuck = home.appendingPathComponent("stuck")
        try Data("recover".utf8).write(to: stuck)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: stuck.path)
        defer { world.clearImmutable() }
        let account = try world.persist(home: home)
        let receipt = try await world.service().removeManagedAccount(id: account.id)
        let quarantines = try world.quarantines()
        #expect(receipt.removedAccountID == account.id)
        #expect(receipt.cleanupWarning == ManagedCodexRemovalReceipt.cleanupWarningMessage)
        #expect(receipt.cleanupWarning?.contains(home.path) == false)
        #expect(receipt.cleanupWarning?.contains("recover") == false)
        #expect(try world.store.loadAccountMetadata().accounts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: home.path))
        let quarantine = try #require(quarantines.first)
        #expect(try String(contentsOf: quarantine.appendingPathComponent("stuck"), encoding: .utf8) == "recover")
    }

    @Test
    func `failed login and replaced home cleanup refuse protected directories`() async throws {
        let world = try SafetyWorld()
        let liveID = UUID()
        let live = world.home(liveID)
        let failed = world.service(
            homeID: liveID,
            login: ScriptedLogin(result: .init(outcome: .failed(status: 9), output: "nope")) { home in
                let staged = URL(fileURLWithPath: home, isDirectory: true)
                try Data("protected".utf8).write(to: staged.appendingPathComponent("keep"))
            },
            identity: FixedIdentity(email: "user@example.com"),
            protected: [live])
        await #expect(throws: ManagedCodexAccountServiceError.self) {
            try await failed.authenticateManagedAccount()
        }
        let sentinel = live.appendingPathComponent("keep")
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "protected")

        let replacementID = UUID()
        let existing = try world.persist(home: live, email: "user@example.com")
        let service = world.service(
            homeID: replacementID,
            login: ScriptedLogin(result: .init(outcome: .success, output: "ok")),
            identity: FixedIdentity(email: "user@example.com"),
            protected: [live])
        let replacement = try await service.authenticateManagedAccount(existingAccountID: existing.id)
        #expect(replacement.managedHomePath == world.home(replacementID).path)
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "protected")
        #expect(FileManager.default.fileExists(atPath: live.path))
        #expect(try world.store.loadAccountMetadata().accounts.map(\.managedHomePath) == [replacement.managedHomePath])
    }
}

private struct SafetyWorld {
    let ancestor: URL
    let managedRoot: URL
    let support: URL
    let registry: URL

    var store: FileManagedCodexAccountStore {
        FileManagedCodexAccountStore(fileURL: self.registry)
    }

    init(permissiveManagedDirectories: Bool = false) throws {
        self.ancestor = CodexCredentialFixtures.root.appendingPathComponent("ancestor", isDirectory: true)
        self.managedRoot = self.ancestor.appendingPathComponent("managed-codex-homes", isDirectory: true)
        self.support = self.ancestor.appendingPathComponent("support", isDirectory: true)
        self.registry = self.support.appendingPathComponent("managed-codex-accounts.json")
        try FileManager.default.createDirectory(at: self.managedRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: self.support, withIntermediateDirectories: true)
        if permissiveManagedDirectories {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: self.ancestor.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: self.managedRoot.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: self.support.path)
        }
    }

    init(registry: URL, ancestor: URL, managedRoot: URL) throws {
        self.registry = registry
        self.ancestor = ancestor
        self.managedRoot = managedRoot
        self.support = registry.deletingLastPathComponent()
    }

    func home(_ id: UUID) -> URL {
        self.managedRoot.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func makeHome() throws -> URL {
        let home = self.home(UUID())
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? NSNumber).intValue & 0o777
    }

    func quarantines() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: self.managedRoot,
            includingPropertiesForKeys: [.isDirectoryKey])
            .filter { $0.lastPathComponent.hasPrefix(".removing-") }
    }

    func clearImmutable() {
        guard let enumerator = FileManager.default.enumerator(at: self.ancestor, includingPropertiesForKeys: nil)
        else { return }
        for case let url as URL in enumerator {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path)
        }
    }

    func persist(
        home: URL,
        email: String = "user@example.com",
        id: UUID = UUID(),
        workspaceAccountID: String? = nil) throws -> ManagedCodexAccount
    {
        let account = ManagedCodexAccount(
            id: id,
            email: email,
            workspaceAccountID: workspaceAccountID,
            managedHomePath: home.path,
            createdAt: 1,
            updatedAt: 1,
            lastAuthenticatedAt: 1)
        let current = (try? self.store.loadAccounts().accounts) ?? []
        try self.store.storeAccounts(ManagedCodexAccountSet(
            version: FileManagedCodexAccountStore.currentVersion,
            accounts: current + [account]))
        return account
    }

    @MainActor
    func service(
        homeID: UUID? = nil,
        login: any ManagedCodexLoginRunning = ScriptedLogin(result: .init(outcome: .success, output: "ok")),
        identity: any ManagedCodexIdentityReading = FixedIdentity(email: "user@example.com"),
        protected: [URL] = [],
        store: (any ManagedCodexAccountStoring)? = nil) -> ManagedCodexAccountService
    {
        let resolvedStore = store ?? self.store
        let root = self.managedRoot
        return ManagedCodexAccountService(
            store: resolvedStore,
            homeFactory: ManagedCodexHomeFactory(root: root, newID: { homeID ?? UUID() }),
            loginRunner: login,
            identityReader: identity,
            protectedHomes: { protected },
            fileManager: .default)
    }

    func openLock(_ url: URL) throws -> Int32 {
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return descriptor
    }
}

private struct ScriptedLogin: ManagedCodexLoginRunning {
    var marker: URL?
    var result: CLILoginRunner.Result
    var prepare: (@Sendable (String) throws -> Void)?

    init(
        marker: URL? = nil,
        result: CLILoginRunner.Result,
        prepare: (@Sendable (String) throws -> Void)? = nil)
    {
        self.marker = marker
        self.result = result
        self.prepare = prepare
    }

    func run(homePath: String, timeout _: TimeInterval) async -> CLILoginRunner.Result {
        if let marker {
            try? Data("ran".utf8).write(to: marker)
        }
        if let prepare {
            do { try prepare(homePath) } catch {
                return .init(outcome: .failed(status: 1), output: "fixture setup failed")
            }
        }
        return self.result
    }
}

private struct FixedIdentity: ManagedCodexIdentityReading {
    var email: String?
    var fails = false

    func loadAccountIdentity(homePath _: String) throws -> CodexAuthBackedAccount {
        if self.fails { throw CocoaError(.fileReadNoSuchFile) }
        return CodexAuthBackedAccount(
            identity: .providerAccount(id: "workspace"),
            email: self.email,
            plan: "Pro")
    }
}

private enum SafetyStoreError: Error, Equatable {
    case writeFailed
}

private struct FailingRemovalStore: ManagedCodexAccountStoring {
    let base: FileManagedCodexAccountStore

    var lockURL: URL? {
        self.base.lockURL
    }

    func loadAccounts() throws -> ManagedCodexAccountSet { try self.base.loadAccounts() }
    func ensureFileExists() throws -> URL { try self.base.ensureFileExists() }
    func storeAccounts(_ accounts: ManagedCodexAccountSet) throws {
        if try accounts.accounts.count < (self.base.loadAccounts().accounts.count) {
            throw SafetyStoreError.writeFailed
        }
        try self.base.storeAccounts(accounts)
    }
}
