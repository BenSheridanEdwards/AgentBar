import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@Suite(CodexCredentialFixtures())
@MainActor
struct ManagedCodexLifecycleSharingTests {
    @Test
    func `coordinator and shared service persist equivalent accounts and remove their homes`() async throws {
        let fixture = LifecycleFixture()
        let direct = try await fixture.service().authenticateManagedAccount()
        let directSnapshot = try fixture.store.loadAccountMetadata()
        try await fixture.service().removeManagedAccount(id: direct.id)
        #expect(try fixture.store.loadAccountMetadata().accounts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: direct.managedHomePath))

        let coordinator = ManagedCodexAccountCoordinator(service: fixture.service())
        let coordinated = try await coordinator.authenticateManagedAccount()
        #expect(try self.encoded(coordinated) == self.encoded(direct))
        #expect(try self.encoded(fixture.store.loadAccountMetadata()) == self.encoded(directSnapshot))
        #expect(FileManager.default.fileExists(atPath: coordinated.managedHomePath))
        try await coordinator.removeManagedAccount(id: coordinated.id)
        #expect(try fixture.store.loadAccountMetadata().accounts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: coordinated.managedHomePath))
    }

    @Test
    func `repeated workspace authentication preserves identity and creation time`() async throws {
        let fixture = LifecycleFixture()
        let first = try await fixture.service().authenticateManagedAccount()
        let second = try await fixture.service(time: 200, homeID: LifecycleFixture.secondID)
            .authenticateManagedAccount()
        #expect(second.id == first.id)
        #expect(second.createdAt == first.createdAt)
        #expect(second.updatedAt == 200)
        #expect(second.lastAuthenticatedAt == 200)
        #expect(try self.encoded(fixture.store.loadAccountMetadata().accounts) == self.encoded([second]))
        #expect(!FileManager.default.fileExists(atPath: first.managedHomePath))
        #expect(FileManager.default.fileExists(atPath: second.managedHomePath))
    }

    @Test
    func `same email different workspaces remain separate`() async throws {
        let fixture = LifecycleFixture()
        let first = try await fixture.service().authenticateManagedAccount()
        let second = try await fixture.service(workspace: "team", homeID: LifecycleFixture.secondID)
            .authenticateManagedAccount()
        #expect(first.id != second.id)
        #expect(try fixture.store.loadAccountMetadata().accounts.count == 2)
        #expect(FileManager.default.fileExists(atPath: first.managedHomePath))
        #expect(FileManager.default.fileExists(atPath: second.managedHomePath))
    }

    @Test
    func `reauthentication into a different identity preserves the original`() async throws {
        let fixture = LifecycleFixture()
        let first = try await fixture.service().authenticateManagedAccount()
        let second = try await fixture.service(email: "other@example.com", homeID: LifecycleFixture.secondID)
            .authenticateManagedAccount(existingAccountID: first.id)
        #expect(first.id != second.id)
        #expect(try self.encoded(fixture.store.loadAccountMetadata().account(id: first.id)) == self.encoded(first))
        #expect(FileManager.default.fileExists(atPath: first.managedHomePath))
    }

    @Test
    func `workspace choice persists and cancellation leaves the registry unchanged`() async throws {
        let fixture = LifecycleFixture()
        let choices = [
            CodexOpenAIWorkspaceIdentity(workspaceAccountID: "personal", workspaceLabel: "Personal"),
            CodexOpenAIWorkspaceIdentity(workspaceAccountID: "team", workspaceLabel: "Team"),
        ]
        let selected = try await fixture.service(choices: choices, selection: "team").authenticateManagedAccount()
        #expect(selected.effectiveWorkspaceAccountID == "team")
        #expect(selected.workspaceLabel == "Team")
        let before = try Data(contentsOf: fixture.registry)
        await #expect(throws: ManagedCodexAccountServiceError.workspaceSelectionCancelled) {
            try await fixture.service(choices: choices, selection: nil, homeID: LifecycleFixture.secondID)
                .authenticateManagedAccount()
        }
        #expect(try Data(contentsOf: fixture.registry) == before)
        #expect(!FileManager.default.fileExists(atPath: fixture.home(LifecycleFixture.secondID).path))
        #expect(FileManager.default.fileExists(atPath: selected.managedHomePath))
    }

    @Test
    func `injected time and UUID determine the persisted account exactly`() async throws {
        let fixture = LifecycleFixture()
        let account = try await fixture.service(time: 123.5).authenticateManagedAccount()
        #expect(account.id == LifecycleFixture.firstID)
        #expect(account.createdAt == 123.5)
        #expect(account.updatedAt == 123.5)
        #expect(account.lastAuthenticatedAt == 123.5)
        #expect(account.managedHomePath == fixture.home(LifecycleFixture.firstID).path)
        #expect(try self.encoded(fixture.store.loadAccountMetadata().accounts) == self.encoded([account]))
    }

    @Test
    func `failed persistence keeps old home and removes only the staged home`() async throws {
        let fixture = LifecycleFixture()
        let first = try await fixture.service().authenticateManagedAccount()
        let marker = URL(fileURLWithPath: first.managedHomePath).appendingPathComponent("sentinel")
        try Data("retained".utf8).write(to: marker)
        let before = try Data(contentsOf: fixture.registry)
        await #expect(throws: LifecycleWriteFailure.failed) {
            try await fixture.service(homeID: LifecycleFixture.secondID, failWrites: true)
                .authenticateManagedAccount(existingAccountID: first.id)
        }
        #expect(try Data(contentsOf: fixture.registry) == before)
        #expect(try Data(contentsOf: marker) == Data("retained".utf8))
        #expect(!FileManager.default.fileExists(atPath: fixture.home(LifecycleFixture.secondID).path))
    }

    private func encoded(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(value)
    }

    @Test
    func `constructing explicit fixture dependencies creates no files`() {
        let fixture = LifecycleFixture()
        _ = fixture.service()
        #expect(!FileManager.default.fileExists(atPath: fixture.root.path))
    }
}

@MainActor
private struct LifecycleFixture {
    static let firstID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    static let secondID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    let root = CodexCredentialFixtures.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    var registry: URL {
        self.root.appendingPathComponent("accounts.json")
    }

    var store: FileManagedCodexAccountStore {
        FileManagedCodexAccountStore(fileURL: self.registry)
    }

    func home(_ id: UUID) -> URL {
        self.root.appendingPathComponent("managed-codex-homes").appendingPathComponent(id.uuidString)
    }

    func service(
        email: String = "user@example.com",
        workspace: String = "personal",
        time: TimeInterval = 100,
        choices: [CodexOpenAIWorkspaceIdentity] = [],
        selection: String? = nil,
        homeID: UUID = Self.firstID,
        failWrites: Bool = false) -> CodexBarCore.ManagedCodexAccountService
    {
        CodexBarCore.ManagedCodexAccountService(
            store: LifecycleStore(base: self.store, failWrites: failWrites),
            homeFactory: ManagedCodexHomeFactory(
                root: self.root.appendingPathComponent("managed-codex-homes"), newID: { homeID }),
            loginRunner: LifecycleLogin(),
            identityReader: LifecycleIdentity(email: email, workspace: workspace),
            workspaceResolver: LifecycleWorkspaces(choices: choices),
            workspaceSelector: LifecycleSelection(selectedID: selection),
            fileManager: .default,
            now: { Date(timeIntervalSince1970: time) },
            newID: { homeID })
    }
}

private struct LifecycleLogin: ManagedCodexLoginRunning {
    func run(homePath _: String, timeout _: TimeInterval) async -> CLILoginRunner.Result {
        .init(outcome: .success, output: "fixture login")
    }
}

private struct LifecycleIdentity: ManagedCodexIdentityReading {
    let email: String
    let workspace: String
    func loadAccountIdentity(homePath _: String) throws -> CodexAuthBackedAccount {
        .init(identity: .providerAccount(id: self.workspace), email: self.email, plan: "Pro")
    }
}

private struct LifecycleWorkspaces: ManagedCodexWorkspaceResolving {
    let choices: [CodexOpenAIWorkspaceIdentity]
    func resolveWorkspaceIdentity(homePath _: String, providerAccountID _: String) async
    -> CodexOpenAIWorkspaceIdentity? { nil }
    func availableWorkspaceIdentities(homePath _: String) async -> [CodexOpenAIWorkspaceIdentity] { self.choices }
}

private struct LifecycleSelection: ManagedCodexWorkspaceSelecting {
    let selectedID: String?
    func selectWorkspace(
        email _: String,
        currentWorkspaceID _: String?,
        workspaces: [CodexOpenAIWorkspaceIdentity]) async
        -> CodexOpenAIWorkspaceIdentity?
    {
        workspaces.first { $0.workspaceAccountID == self.selectedID }
    }
}

private enum LifecycleWriteFailure: Error { case failed }

private struct LifecycleStore: ManagedCodexAccountStoring {
    let base: FileManagedCodexAccountStore
    let failWrites: Bool
    var lockURL: URL? {
        self.base.lockURL
    }

    func loadAccounts() throws -> ManagedCodexAccountSet { try self.base.loadAccounts() }
    func ensureFileExists() throws -> URL { try self.base.ensureFileExists() }
    func storeAccounts(_ accounts: ManagedCodexAccountSet) throws {
        if self.failWrites { throw LifecycleWriteFailure.failed }
        try self.base.storeAccounts(accounts)
    }
}
