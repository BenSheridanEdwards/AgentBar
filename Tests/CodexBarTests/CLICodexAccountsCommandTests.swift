import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

@Suite(.serialized, CodexCredentialFixtures())
@MainActor
struct CLICodexAccountsCommandTests {
    @Test
    func `fake sign-in returns the account row and a private v3 home`() async throws {
        let fixture = try Fixture()
        let result = await fixture.run(["codex-accounts", "add", "--json"])
        let row = try Self.onlyRow(result)
        let saved = try #require(fixture.savedAccounts().first)
        #expect(result.exitCode == 0)
        #expect(result.stderr == Fixture.instructions)
        #expect(row.id == saved.id.uuidString)
        #expect(row.email == "ada@example.com")
        #expect(row.label == nil)
        #expect(row.isSystemAccount == false)
        #expect(saved.email == "ada@example.com")
        #expect(saved.createdAt == fixture.now.timeIntervalSince1970)
        #expect(saved.managedHomePath.hasPrefix("/"))
        #expect(saved.managedHomePath.hasPrefix(fixture.homes.standardizedFileURL.path + "/"))
        #expect(FileManager.default.fileExists(atPath: saved.managedHomePath))
        #expect(try fixture.mode(URL(fileURLWithPath: saved.managedHomePath)) == 0o700)
        #expect(try fixture.mode(fixture.registry) == 0o600)
        let registry = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture.registry)) as? [String: Any]
        #expect(registry?["version"] as? Int == 3)
        #expect(result.stdout.contains(saved.managedHomePath) == false)
        #expect(result.stdout.contains(Fixture.instructions) == false)
        #expect(result.stdout.contains(Fixture.providerDiagnostic) == false)
        #expect(result.stdout.contains("synthetic-live-token") == false)
    }

    @Test
    func `sign-in instructions stay on stderr and out of text stdout`() async throws {
        let fixture = try Fixture(label: "Desk")
        let result = await fixture.run(["codex-accounts", "add", "--label", "Desk"])
        let saved = try #require(fixture.savedAccounts().first)
        #expect(result.exitCode == 0)
        #expect(result.stdout == "Added \(saved.id.uuidString) \(saved.email) alias Desk")
        #expect(result.stderr == Fixture.instructions)
        #expect(result.stdout.contains(Fixture.instructions) == false)
        #expect(result.stdout.contains(Fixture.providerDiagnostic) == false)
    }

    @Test
    func `alias is stored separately from the workspace label`() async throws {
        let fixture = try Fixture(label: "  Desk  ", workspaceChoice: .authenticated)
        let result = await fixture.run(["codex-accounts", "add", "--label", "  Desk  ", "--json"])
        let row = try Self.onlyRow(result)
        let saved = try #require(fixture.savedAccounts().first)
        #expect(result.exitCode == 0)
        #expect(row.label == "Desk")
        #expect(row.isSystemAccount == false)
        #expect(saved.label == "Desk")
        #expect(saved.workspaceLabel == "From Selector")
        #expect(saved.workspaceAccountID == "workspace-personal")
        #expect(result.stdout.contains("From Selector") == false)
        #expect(result.stdout.contains("From Resolver") == false)
    }

    @Test
    func `omitted alias preserves the reconciled account alias`() async throws {
        let fixture = try Fixture(label: "Desk")
        let first = await fixture.run(["codex-accounts", "add", "--label", "Desk"])
        #expect(first.exitCode == 0)
        let original = try #require(fixture.savedAccounts().first)
        let preserved = await fixture.run(["codex-accounts", "add", "--json"])
        let preservedRow = try Self.onlyRow(preserved)
        let afterOmit = try #require(fixture.savedAccounts().first)
        #expect(preserved.exitCode == 0)
        #expect(try fixture.savedAccounts().count == 1)
        #expect(afterOmit.id == original.id)
        #expect(afterOmit.label == "Desk")
        #expect(preservedRow.label == "Desk")
        #expect(afterOmit.workspaceLabel == "Personal")
        #expect(afterOmit.createdAt == original.createdAt)
        let replaced = await fixture.run(["codex-accounts", "add", "--label", "Laptop", "--json"])
        let replacedRow = try Self.onlyRow(replaced)
        let afterReplace = try #require(fixture.savedAccounts().first)
        #expect(replaced.exitCode == 0)
        #expect(try fixture.savedAccounts().count == 1)
        #expect(afterReplace.id == original.id)
        #expect(afterReplace.label == "Laptop")
        #expect(replacedRow.label == "Laptop")
        #expect(afterReplace.workspaceLabel == "Personal")
    }

    @Test(arguments: Fixture.rejectedAliases)
    func `invalid aliases are refused before any account files are created`(_ alias: String) async throws {
        let fixture = try Fixture()
        let before = try fixture.relativeFiles()
        let text = await fixture.run(["codex-accounts", "add", "--label", alias])
        let json = await fixture.run(["codex-accounts", "add", "--label", alias, "--json"])
        #expect(text.exitCode == 64)
        #expect(json.exitCode == 64)
        #expect(text.stdout.isEmpty)
        #expect(try fixture.relativeFiles() == before)
        #expect(try fixture.savedAccounts().isEmpty)
        #expect(FileManager.default.fileExists(atPath: fixture.loginMarker.path) == false)
        if alias.isEmpty == false {
            #expect(text.stdout.contains(alias) == false)
            #expect(text.stderr.contains(alias) == false)
            #expect(json.stdout.contains(alias) == false)
            #expect(json.stderr.contains(alias) == false)
        }
    }

    @Test
    func `maximum length aliases are saved`() async throws {
        let letters = String(repeating: "b", count: 128)
        let emoji = String(repeating: "😀", count: 128)
        #expect(emoji.utf8.count == 512)
        let letterFixture = try Fixture(label: letters)
        let letterResult = await letterFixture.run(["codex-accounts", "add", "--label", letters])
        #expect(letterResult.exitCode == 0)
        #expect(try letterFixture.savedAccounts().first?.label == letters)
        let emojiFixture = try Fixture(label: emoji, email: "emoji@example.com")
        let emojiResult = await emojiFixture.run(["codex-accounts", "add", "--label", emoji, "--json"])
        #expect(emojiResult.exitCode == 0)
        #expect(try emojiFixture.savedAccounts().first?.label == emoji)
        #expect(try Self.onlyRow(emojiResult).label == emoji)
    }

    @Test(.timeLimit(.minutes(1)))
    func `interrupting sign-in removes the staged home and adds no account`() async throws {
        let fixture = try Fixture()
        let result = try await self.cancelledSignIn(fixture, interrupt: true)
        try self.expectCancelledSignIn(result, fixture: fixture)
    }

    @Test(.timeLimit(.minutes(1)))
    func `cancelling sign-in removes the staged home and adds no account`() async throws {
        let fixture = try Fixture()
        let result = try await self.cancelledSignIn(fixture, interrupt: false)
        try self.expectCancelledSignIn(result, fixture: fixture)
    }

    @Test(arguments: Fixture.signInFailures)
    func `documented sign-in failures leave no account`(_ failure: SignInFailure) async throws {
        let fixture = try Fixture(failure: failure)
        let before = try Data(contentsOf: fixture.liveAuth)
        let result = await fixture.run(["codex-accounts", "add", "--json"])
        #expect(result.exitCode == failure.exitCode)
        #expect(result.stdout.contains(Fixture.providerDiagnostic) == false)
        #expect(result.stdout.contains(Fixture.instructions) == false)
        #expect(result.stderr.contains(Fixture.providerDiagnostic) == false)
        #expect(try Data(contentsOf: fixture.liveAuth) == before)
        if failure.kind == .unreadableRegistry {
            #expect(throws: FileManagedCodexAccountStoreError.unavailable) { try fixture.savedAccounts() }
            #expect(FileManager.default.fileExists(atPath: fixture.loginMarker.path) == false)
            #expect(try String(contentsOf: fixture.sentinel, encoding: .utf8) == "sentinel")
        } else {
            #expect(try fixture.savedAccounts().isEmpty)
        }
    }

    @Test
    func `registry lock contention adds nothing`() async throws {
        let fixture = try Fixture()
        let existing = try fixture.persist(email: "kept@example.com")
        let before = try Data(contentsOf: fixture.registry)
        let held = try FixtureLock(url: #require(fixture.store.lockURL))
        defer { held.release() }
        let result = await fixture.run(["codex-accounts", "add", "--json"])
        #expect(result.exitCode == 75)
        #expect(try Data(contentsOf: fixture.registry) == before)
        #expect(try fixture.savedAccounts().map(\.id) == [existing.id])
        #expect(result.stdout.contains(Fixture.providerDiagnostic) == false)
    }

    @Test
    func `registry persistence failure adds nothing`() async throws {
        let fixture = try Fixture()
        let existing = try fixture.persist(email: "kept@example.com")
        let before = try Data(contentsOf: fixture.registry)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: fixture.registry.path)
        defer { fixture.clearImmutable() }
        let result = await fixture.run(["codex-accounts", "add"])
        fixture.clearImmutable()
        let keptHome = URL(fileURLWithPath: existing.managedHomePath).lastPathComponent
        let homes = try FileManager.default.contentsOfDirectory(at: fixture.homes, includingPropertiesForKeys: nil)
        #expect(result.exitCode == 69)
        #expect(result.stdout.isEmpty)
        #expect(result.stderr == Fixture.instructions + "Agent Bar could not save the managed Codex account registry.")
        #expect(result.stderr.contains(fixture.registry.path) == false)
        #expect(try Data(contentsOf: fixture.registry) == before)
        #expect(try fixture.savedAccounts().map(\.id) == [existing.id])
        #expect(homes.map(\.lastPathComponent) == [keptHome])
    }

    @Test
    func `remove without confirmation does not touch accounts`() async throws {
        let fixture = try Fixture()
        let account = try fixture.persist(email: "ada@example.com")
        let registry = try Data(contentsOf: fixture.registry)
        let home = URL(fileURLWithPath: account.managedHomePath)
        let sentinel = home.appendingPathComponent("keep")
        try Data("keep".utf8).write(to: sentinel)
        let missing = await fixture.run(["codex-accounts", "remove", account.id.uuidString])
        let json = await fixture.run(["codex-accounts", "remove", account.email, "--json"])
        #expect(missing.exitCode == 64)
        #expect(json.exitCode == 64)
        #expect(missing.stdout.isEmpty)
        #expect(try Data(contentsOf: fixture.registry) == registry)
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "keep")
        #expect(json.stdout.contains(account.email) == false)
        #expect(json.stderr.contains(account.managedHomePath) == false)
    }

    @Test
    func `uuid and unambiguous email remove only the selected account`() async throws {
        let fixture = try Fixture()
        let first = try fixture.persist(email: "first@example.com")
        let second = try fixture.persist(email: "second@example.com")
        let byID = await fixture.run(["codex-accounts", "remove", first.id.uuidString, "--confirm", "--json"])
        let receipt = try Self.removalReceipt(byID)
        #expect(byID.exitCode == 0)
        #expect(receipt.id == first.id.uuidString)
        #expect(receipt.cleanupWarning == nil)
        #expect(try fixture.savedAccounts().map(\.id) == [second.id])
        #expect(FileManager.default.fileExists(atPath: first.managedHomePath) == false)
        #expect(FileManager.default.fileExists(atPath: second.managedHomePath))
        let byEmail = await fixture.run(["codex-accounts", "remove", "--confirm", "SECOND@example.com"])
        #expect(byEmail.exitCode == 0)
        #expect(byEmail.stdout == "Removed \(second.id.uuidString)")
        #expect(try fixture.savedAccounts().isEmpty)
        #expect(FileManager.default.fileExists(atPath: second.managedHomePath) == false)
    }

    @Test
    func `ambiguous email and label selectors keep every account`() async throws {
        let fixture = try Fixture()
        let first = try fixture.persist(
            email: "same@example.com", label: "Desk", providerAccountID: "acct-desk")
        let second = try fixture.persist(
            email: "SAME@example.com", label: "Laptop", providerAccountID: "acct-laptop")
        let registry = try Data(contentsOf: fixture.registry)
        let ambiguous = await fixture.run(["codex-accounts", "remove", "same@example.com", "--confirm"])
        let byLabel = await fixture.run(["codex-accounts", "remove", "Desk", "--confirm", "--json"])
        let unknown = await fixture.run(["codex-accounts", "remove", UUID().uuidString, "--confirm"])
        #expect(ambiguous.exitCode == 64)
        #expect(byLabel.exitCode == 64)
        #expect(unknown.exitCode == 64)
        #expect(try Data(contentsOf: fixture.registry) == registry)
        #expect(try fixture.savedAccounts().map(\.id) == [first.id, second.id])
        #expect(FileManager.default.fileExists(atPath: first.managedHomePath))
        #expect(FileManager.default.fileExists(atPath: second.managedHomePath))
        #expect(byLabel.stdout.contains("Desk") == false)
    }

    @Test
    func `removal receipt reports cleanup success and a cleanup warning`() async throws {
        let fixture = try Fixture()
        let clean = try fixture.persist(email: "clean@example.com")
        let warned = try fixture.persist(email: "warned@example.com")
        let stuck = URL(fileURLWithPath: warned.managedHomePath).appendingPathComponent("stuck")
        try Data("recover".utf8).write(to: stuck)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: stuck.path)
        defer { fixture.clearImmutable() }
        let success = await fixture.run(["codex-accounts", "remove", clean.id.uuidString, "--confirm"])
        #expect(success.exitCode == 0)
        #expect(success.stdout == "Removed \(clean.id.uuidString)")
        let warning = await fixture.run(["codex-accounts", "remove", warned.email, "--confirm", "--json"])
        let receipt = try Self.removalReceipt(warning)
        #expect(warning.exitCode == 0)
        #expect(receipt.id == warned.id.uuidString)
        #expect(receipt.cleanupWarning == ManagedCodexRemovalReceipt.cleanupWarningMessage)
        #expect(warning.stdout.contains(warned.managedHomePath) == false)
        #expect(warning.stdout.contains("recover") == false)
        #expect(try fixture.savedAccounts().isEmpty)
        let quarantines = try fixture.quarantines()
        let quarantine = try #require(quarantines.first)
        #expect(try String(contentsOf: quarantine.appendingPathComponent("stuck"), encoding: .utf8) == "recover")
    }

    @Test
    func `confirmed removal refuses a protected managed home and a symlink to it`() async throws {
        let fixture = try Fixture()
        let home = fixture.homes.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let sentinel = home.appendingPathComponent("keep")
        try Data("managed-live".utf8).write(to: sentinel)
        let account = try fixture.persist(email: "ada@example.com", home: home)
        let registry = try Data(contentsOf: fixture.registry)

        fixture.protect(home)
        let byPath = await fixture.run(["codex-accounts", "remove", account.id.uuidString, "--confirm", "--json"])
        #expect(byPath.exitCode == 1)
        #expect(try Data(contentsOf: fixture.registry) == registry)
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "managed-live")
        #expect(try fixture.savedAccounts().map(\.id) == [account.id])
        #expect(try fixture.quarantines().isEmpty)
        #expect(!byPath.stdout.contains(home.path))
        #expect(!byPath.stderr.contains(home.path))

        let alias = fixture.root.appendingPathComponent("home-alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home)
        fixture.protect(alias)
        let byAlias = await fixture.run(["codex-accounts", "remove", account.email, "--confirm"])
        #expect(byAlias.exitCode == 1)
        #expect(try Data(contentsOf: fixture.registry) == registry)
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "managed-live")
        #expect(try fixture.savedAccounts().map(\.id) == [account.id])
        #expect(try fixture.quarantines().isEmpty)
        #expect(FileManager.default.fileExists(atPath: alias.path))
        #expect(!byAlias.stdout.contains(home.path))
        #expect(!byAlias.stderr.contains(home.path))
    }

    @Test
    func `unsafe removal is refused without deleting the live home`() async throws {
        let fixture = try Fixture()
        let account = try fixture.persist(email: "ada@example.com", home: fixture.liveHome)
        let before = try Data(contentsOf: fixture.liveAuth)
        let registry = try Data(contentsOf: fixture.registry)
        fixture.protect(fixture.liveHome)
        let result = await fixture.run(["codex-accounts", "remove", account.id.uuidString, "--confirm", "--json"])
        #expect(result.exitCode == 1)
        #expect(try Data(contentsOf: fixture.registry) == registry)
        #expect(try Data(contentsOf: fixture.liveAuth) == before)
        #expect(try fixture.savedAccounts().map(\.id) == [account.id])
        #expect(result.stdout.contains(account.managedHomePath) == false)
    }

    @Test
    func `add leaves config selection and live auth untouched`() async throws {
        let fixture = try Fixture()
        let config = try Data(contentsOf: fixture.config)
        let selection = try Data(contentsOf: fixture.selection)
        let live = try Data(contentsOf: fixture.liveAuth)
        let result = await fixture.run(["codex-accounts", "add", "--label", "Desk", "--json"])
        #expect(result.exitCode == 0)
        #expect(try Data(contentsOf: fixture.config) == config)
        #expect(try Data(contentsOf: fixture.selection) == selection)
        #expect(try Data(contentsOf: fixture.liveAuth) == live)
        #expect(try Self.onlyRow(result).isSystemAccount == false)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture.registry))
        let text = try #require(String(bytes: JSONSerialization.data(withJSONObject: saved), encoding: .utf8))
        #expect(text.contains("codex-1") == false)
        #expect(text.contains("previous-selection") == false)
    }

    @Test
    func `list and promote keep their existing output fields`() async throws {
        let fixture = try Fixture()
        let account = try fixture.persist(email: "ada@example.com", label: "Desk")
        try fixture.writeMatchingAuth(for: account, accountID: "acct-ada")
        let listJSON = await fixture.run(["codex-accounts", "list", "--json"], readAuth: true)
        let listed = try JSONSerialization.jsonObject(with: Data(listJSON.stdout.utf8)) as? [[String: Any]]
        let row = try #require(listed?.first)
        #expect(listJSON.exitCode == 0)
        #expect(listed?.count == 1)
        #expect(row["id"] as? String == account.id.uuidString)
        #expect(row["email"] as? String == account.email)
        #expect(row["isSystemAccount"] as? Bool == true)
        let listText = await fixture.run(["codex-accounts", "list"], readAuth: true)
        #expect(listText.stdout == "* \(account.id.uuidString) \(account.email)")
        let promoteJSON = await fixture.run(
            ["codex-accounts", "promote", account.id.uuidString, "--json"], readAuth: true)
        let receipt = try JSONDecoder().decode(PromotionReceipt.self, from: Data(promoteJSON.stdout.utf8))
        #expect(promoteJSON.exitCode == 0)
        #expect(receipt.id == account.id.uuidString)
        #expect(receipt.changedSystemAuth == false)
        let promoteText = await fixture.run(["codex-accounts", "promote", account.email], readAuth: true)
        #expect(promoteText.stdout == "Already system account: \(account.id.uuidString). "
            + "Existing Codex processes may retain their current account.")
        #expect(try fixture.savedAccounts().first?.label == "Desk")
        #expect(promoteJSON.stdout.contains("managedHomePath") == false)
        #expect(promoteJSON.stdout.contains("access-ada@example.com") == false)
    }

    @Test
    func `promotion refresh and registry migration keep the alias`() async throws {
        let migrated = try Self.migratedAccount()
        #expect(migrated.label == "Desk")
        #expect(migrated.workspaceLabel == "Personal")
        let container = try CodexAccountPromotionTestContainer(suiteName: "CLICodexAccounts-alias")
        defer { container.tearDown() }
        let target = try container.createManagedAccount(
            persistedEmail: "beta@example.com",
            authAccountID: "acct-beta")
        let existing = try container.createManagedAccount(
            persistedEmail: "alpha@example.com",
            authAccountID: "acct-alpha")
        try container.persistAccounts([target, Self.labeled(existing, "Desk")])
        _ = try container.writeLiveOAuthAuthFile(email: "alpha@example.com", accountID: "acct-alpha")
        let transaction = CodexAccountPromotionTransaction(
            store: container.fileStore,
            homeFactory: container.homeFactory,
            workspaceResolver: container.workspaceResolver,
            snapshotLoader: container.settings,
            authMaterialReader: DefaultCodexAuthMaterialReader(),
            liveAuthSwapper: DefaultCodexLiveAuthSwapper(),
            baseEnvironment: container.baseEnvironment)
        let runtime = Fixture.runtime(
            store: container.fileStore,
            service: Fixture.unusedService(store: container.fileStore, homes: container.managedHomesURL),
            liveHome: container.liveHomeURL,
            promotion: transaction)
        let result = await CodexBarCLI.codexAccountsResult(
            argv: ["codex-accounts", "promote", target.id.uuidString, "--json"],
            makeRuntime: { runtime })
        let receipt = try JSONDecoder().decode(PromotionReceipt.self, from: Data(result.stdout.utf8))
        let preserved = try #require(container.loadAccounts().account(id: existing.id))
        #expect(result.exitCode == 0)
        #expect(receipt.id == target.id.uuidString)
        #expect(receipt.changedSystemAuth)
        #expect(preserved.label == "Desk")
        #expect(preserved.workspaceLabel != "Desk")
        #expect(try container.loadAccounts().account(id: target.id)?.label == nil)
    }

    @Test
    func `repeated aliases and extra arguments are refused before sign-in`() async throws {
        let fixture = try Fixture()
        let before = try fixture.relativeFiles()
        let repeated = await fixture.run(["codex-accounts", "add", "--label", "Desk", "--label", "Laptop"])
        let extra = await fixture.run(["codex-accounts", "add", "extra"])
        #expect(repeated.exitCode == 64)
        #expect(extra.exitCode == 64)
        #expect(repeated.stdout.isEmpty)
        #expect(try fixture.relativeFiles() == before)
        #expect(FileManager.default.fileExists(atPath: fixture.loginMarker.path) == false)
    }

    @Test
    func `codex account help describes sign-in removal and confirmation`() {
        let help = CodexBarCLI.codexAccountsHelp(version: "synthetic")
        #expect(help.contains("macOS only"))
        #expect(help.contains("Sign in to a new Agent Bar-managed Codex home."))
        #expect(help.contains("Optional local alias for the managed account."))
        #expect(help.contains("Remove a managed Codex account and its private home."))
        #expect(help.contains("Confirm removal; required."))
        #expect(help.contains("Exact managed account UUID or unambiguous email."))
        #expect(help.contains("Ctrl-C cancels the login"))
        #expect(CodexBarCLI.rootHelp(version: "synthetic")
            .contains("agentbar codex-accounts <list|add|promote|remove>"))
    }

    private func cancelledSignIn(
        _ fixture: Fixture,
        interrupt: Bool) async throws -> CodexAccountsCommandResult
    {
        fixture.login.blocksUntilCancelled = true
        let task = Task { await fixture.run(["codex-accounts", "add", "--json"]) }
        let started = await fixture.waitForStagedCredential()
        if interrupt {
            CLITerminationSignalMonitor.simulateTerminationForTesting()
        } else {
            task.cancel()
        }
        let result = await self.nextResult(of: task)
        if result == nil || !started {
            task.cancel()
            _ = await task.value
        }
        #expect(started)
        return try #require(result)
    }

    private func expectCancelledSignIn(
        _ result: CodexAccountsCommandResult,
        fixture: Fixture) throws
    {
        let visible = result.stdout + result.stderr
        #expect(result.exitCode == 1)
        #expect(visible.contains("Codex sign-in was cancelled; Agent Bar did not add an account."))
        #expect(!visible.contains("synthetic-auth"))
        #expect(!visible.contains(fixture.homes.path))
        #expect(try fixture.savedAccounts().isEmpty)
        #expect(try fixture.quarantines().isEmpty)
        let children = try FileManager.default.contentsOfDirectory(
            at: fixture.homes, includingPropertiesForKeys: nil)
        #expect(children.isEmpty)
    }

    /// The sign-in task runs on the main actor. A task group created there never gets to its
    /// timeout child, so a login that ignores cancellation would stall the suite. Detached tasks
    /// record whichever happens first, and a timeout cancels the command before this returns.
    private func nextResult(of task: Task<CodexAccountsCommandResult, Never>) async -> CodexAccountsCommandResult? {
        let race = SignInRace()
        let watcher = Task.detached {
            let value = await task.value
            race.finish(value)
        }
        let timer = Task.detached {
            try? await Task.sleep(for: .seconds(5))
            race.finish(nil)
        }
        let result = await race.result()
        timer.cancel()
        watcher.cancel()
        if result == nil {
            task.cancel()
            _ = await task.value
        }
        return result
    }

    private static func onlyRow(_ result: CodexAccountsCommandResult) throws -> CommandAccountRow {
        let rows = try JSONDecoder().decode([CommandAccountRow].self, from: Data(result.stdout.utf8))
        #expect(rows.count == 1)
        return try #require(rows.first)
    }

    private static func removalReceipt(_ result: CodexAccountsCommandResult) throws -> RemovalReceipt {
        try JSONDecoder().decode(RemovalReceipt.self, from: Data(result.stdout.utf8))
    }

    private static func labeled(_ account: ManagedCodexAccount, _ label: String) -> ManagedCodexAccount {
        ManagedCodexAccount(
            id: account.id,
            email: account.email,
            providerAccountID: account.providerAccountID,
            workspaceLabel: account.workspaceLabel,
            workspaceAccountID: account.workspaceAccountID,
            authFingerprint: account.authFingerprint,
            managedHomePath: account.managedHomePath,
            createdAt: account.createdAt,
            updatedAt: account.updatedAt,
            lastAuthenticatedAt: account.lastAuthenticatedAt,
            label: label)
    }

    private static func migratedAccount() throws -> ManagedCodexAccount {
        let root = CodexCredentialFixtures.root.appendingPathComponent("migration", isDirectory: true)
        let registry = root.appendingPathComponent("managed-codex-accounts.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID()
        let json = """
        {
          "accounts": [{
            "createdAt": 10,
            "email": "user@example.com",
            "id": "\(id.uuidString)",
            "label": "Desk",
            "lastAuthenticatedAt": null,
            "managedHomePath": "\(root.appendingPathComponent("home").path)",
            "providerAccountID": "account-synthetic",
            "updatedAt": 20,
            "workspaceLabel": "Personal"
          }],
          "version": 1
        }
        """
        try json.write(to: registry, atomically: true, encoding: .utf8)
        let loaded = try FileManagedCodexAccountStore(fileURL: registry).loadAccounts()
        #expect(loaded.version == 3)
        return try #require(loaded.accounts.first)
    }
}

private struct CommandAccountRow: Decodable {
    let id: String
    let email: String
    let label: String?
    let isSystemAccount: Bool
}

private struct RemovalReceipt: Decodable {
    let id: String
    let cleanupWarning: String?
}

private struct PromotionReceipt: Decodable {
    let id: String
    let changedSystemAuth: Bool
}

struct SignInFailure: Sendable, CustomTestStringConvertible {
    enum Kind: Sendable {
        case failed
        case cancelled
        case timedOut
        case missingBinary
        case launchFailed
        case missingEmail
        case ambiguousWorkspace
        case unreadableRegistry
    }

    let kind: Kind
    let exitCode: Int32
    var testDescription: String {
        switch self.kind {
        case .failed: "login failure"
        case .cancelled: "cancellation"
        case .timedOut: "timeout"
        case .missingBinary: "missing executable"
        case .launchFailed: "launch failure"
        case .missingEmail: "missing identity"
        case .ambiguousWorkspace: "unresolved workspace"
        case .unreadableRegistry: "unreadable registry"
        }
    }
}

@MainActor
private final class Fixture {
    nonisolated static let instructions = "Enter code FIXTURE-CODE at https://fixture.example.test/device\n"
    nonisolated static let providerDiagnostic = "provider-diagnostic-secret"
    nonisolated static let rejectedAliases = [
        "",
        "   ",
        String(repeating: "a", count: 129),
        String(repeating: "😀", count: 129),
        "rejected-alias\u{0000}tail",
        "rejected-alias\u{0007}tail",
        "rejected-alias\ntail",
        "rejected-alias\u{2028}tail",
        "rejected-alias\u{2029}tail",
        "rejected-alias\u{202E}tail",
        "rejected-alias\u{2066}tail",
        "rejected-alias\u{200E}tail",
        "rejected-alias\u{061C}tail",
    ]
    nonisolated static let signInFailures = [
        SignInFailure(kind: .failed, exitCode: 1),
        SignInFailure(kind: .cancelled, exitCode: 1),
        SignInFailure(kind: .timedOut, exitCode: 4),
        SignInFailure(kind: .missingBinary, exitCode: 2),
        SignInFailure(kind: .launchFailed, exitCode: 1),
        SignInFailure(kind: .missingEmail, exitCode: 1),
        SignInFailure(kind: .ambiguousWorkspace, exitCode: 1),
        SignInFailure(kind: .unreadableRegistry, exitCode: 69),
    ]

    let root: URL
    let support: URL
    let homes: URL
    let registry: URL
    let config: URL
    let selection: URL
    let liveHome: URL
    let liveAuth: URL
    let sentinel: URL
    let loginMarker: URL
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let store: FileManagedCodexAccountStore
    let login = MarkerLogin()
    let identity: FixtureIdentity
    let workspaces: FixtureWorkspaces
    private var protected: [URL]
    private let accountLabel: String?

    init(
        label: String? = nil,
        email: String = "Ada@Example.com",
        workspaceChoice: WorkspaceChoice = .single,
        failure: SignInFailure? = nil) throws
    {
        self.root = CodexCredentialFixtures.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.support = self.root.appendingPathComponent("support", isDirectory: true)
        self.homes = self.root.appendingPathComponent("managed-codex-homes", isDirectory: true)
        self.registry = self.support.appendingPathComponent("managed-codex-accounts.json")
        self.config = self.root.appendingPathComponent("config.json")
        self.selection = self.root.appendingPathComponent("selection.json")
        self.liveHome = self.root.appendingPathComponent("live", isDirectory: true)
        self.liveAuth = self.liveHome.appendingPathComponent("auth.json")
        self.sentinel = self.root.appendingPathComponent("sentinel.txt")
        self.loginMarker = self.root.appendingPathComponent("login-ran")
        self.accountLabel = label
        self.protected = [self.liveHome]
        try FileManager.default.createDirectory(at: self.support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: self.homes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: self.liveHome, withIntermediateDirectories: true)
        try Data("synthetic-live-token".utf8).write(to: self.liveAuth)
        try Data(#"{"accounts":[{"accountKey":"codex-1"}]}"#.utf8).write(to: self.config)
        try Data(#"{"activeAccount":"previous-selection"}"#.utf8).write(to: self.selection)
        try Data("sentinel".utf8).write(to: self.sentinel)
        self.store = FileManagedCodexAccountStore(fileURL: self.registry)
        let missingEmail = failure?.kind == .missingEmail
        self.identity = FixtureIdentity(account: CodexAuthBackedAccount(
            identity: missingEmail ? .unresolved : .providerAccount(id: "workspace-personal"),
            email: missingEmail ? nil : email,
            plan: "Pro"))
        self.workspaces = FixtureWorkspaces()
        switch workspaceChoice {
        case .single:
            self.workspaces.resolved["workspace-personal"] = CodexOpenAIWorkspaceIdentity(
                workspaceAccountID: "workspace-personal",
                workspaceLabel: "Personal")
        case .authenticated:
            self.workspaces.available = [
                CodexOpenAIWorkspaceIdentity(
                    workspaceAccountID: "workspace-personal",
                    workspaceLabel: "From Selector"),
                CodexOpenAIWorkspaceIdentity(workspaceAccountID: "workspace-team", workspaceLabel: "Other"),
            ]
            self.workspaces.resolved["workspace-personal"] = CodexOpenAIWorkspaceIdentity(
                workspaceAccountID: "workspace-personal",
                workspaceLabel: "From Resolver")
        }
        if failure?.kind == .ambiguousWorkspace {
            self.workspaces.available = [
                CodexOpenAIWorkspaceIdentity(workspaceAccountID: "alpha", workspaceLabel: "Alpha"),
                CodexOpenAIWorkspaceIdentity(workspaceAccountID: "beta", workspaceLabel: "Beta"),
            ]
            self.workspaces.resolved = [:]
        }
        self.login.marker = self.loginMarker
        self.login.outcome = Self.outcome(for: failure?.kind)
        if failure?.kind == .unreadableRegistry {
            try FileManager.default.createSymbolicLink(at: self.registry, withDestinationURL: self.sentinel)
        }
    }

    func protect(_ url: URL) {
        self.protected = [url]
    }

    func run(_ argv: [String], readAuth: Bool = false) async -> CodexAccountsCommandResult {
        let runtime = self.runtime(readAuth: readAuth)
        return await CodexBarCLI.codexAccountsResult(argv: argv) { runtime }
    }

    func writeMatchingAuth(for account: ManagedCodexAccount, accountID: String) throws {
        let payload = try Self.authData(email: account.email, accountID: accountID)
        let managedHome = URL(fileURLWithPath: account.managedHomePath, isDirectory: true)
        try payload.write(to: managedHome.appendingPathComponent("auth.json"))
        try payload.write(to: self.liveAuth)
    }

    func runtime(readAuth: Bool = false) -> CodexAccountsCommandRuntime {
        let reader: any CodexAuthMaterialReading = readAuth ? DefaultCodexAuthMaterialReader() : EmptyAuthReader()
        let promotion = CodexAccountPromotionTransaction(
            store: self.store,
            homeFactory: ManagedCodexHomeFactory(root: self.homes, newID: { UUID() }),
            authMaterialReader: reader,
            liveAuthSwapper: readAuth ? DefaultCodexLiveAuthSwapper() : RefusingLiveSwapper(),
            baseEnvironment: ["CODEX_HOME": self.liveHome.path])
        return CodexAccountsCommandRuntime(
            store: self.store,
            service: self.service(),
            liveHome: self.liveHome,
            authReader: reader,
            promotion: promotion)
    }

    private static func authData(email: String, accountID: String) throws -> Data {
        func base64URL(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "=", with: "")
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
        }
        let header = base64URL(Data(#"{"alg":"none"}"#.utf8))
        let claims: [String: Any] = [
            "email": email,
            "https://api.openai.com/auth": [
                "chatgpt_plan_type": "Pro",
                "chatgpt_account_id": accountID,
            ],
        ]
        let payload = try base64URL(JSONSerialization.data(withJSONObject: claims))
        let token = "\(header).\(payload)."
        return try JSONSerialization.data(withJSONObject: [
            "last_refresh": "2026-04-05T00:00:00Z",
            "tokens": [
                "accessToken": "access-\(email)",
                "accountId": accountID,
                "idToken": token,
                "refreshToken": "refresh-\(email)",
            ],
        ])
    }

    func savedAccounts() throws -> [ManagedCodexAccount] {
        try self.store.loadAccounts().accounts
    }

    @discardableResult
    func persist(
        email: String,
        label: String? = nil,
        providerAccountID: String? = nil,
        home: URL? = nil) throws -> ManagedCodexAccount
    {
        let id = UUID()
        let homeURL = home ?? self.homes.appendingPathComponent(id.uuidString, isDirectory: true)
        if FileManager.default.fileExists(atPath: homeURL.path) == false {
            try FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
        }
        let account = ManagedCodexAccount(
            id: id,
            email: email,
            providerAccountID: providerAccountID,
            workspaceAccountID: providerAccountID,
            managedHomePath: homeURL.path,
            createdAt: 1,
            updatedAt: 1,
            lastAuthenticatedAt: 1,
            label: label)
        let current = (try? self.store.loadAccounts().accounts) ?? []
        try self.store.storeAccounts(ManagedCodexAccountSet(version: 3, accounts: current + [account]))
        return account
    }

    func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? NSNumber).intValue & 0o777
    }

    func relativeFiles() throws -> [String] {
        guard let enumerator = FileManager.default.enumerator(at: self.root, includingPropertiesForKeys: nil)
        else { return [] }
        return enumerator.compactMap { item in
            (item as? URL)?.path.replacingOccurrences(of: self.root.path + "/", with: "")
        }.sorted()
    }

    private func stagedCredentialExists() -> Bool {
        guard let homes = try? FileManager.default.contentsOfDirectory(
            at: self.homes, includingPropertiesForKeys: nil) else { return false }
        return homes.contains {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("auth.json").path)
        }
    }

    func quarantines() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: self.homes, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".removing-") }
    }

    func waitForStagedCredential() async -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if self.stagedCredentialExists() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return self.stagedCredentialExists()
    }

    func clearImmutable() {
        guard let enumerator = FileManager.default.enumerator(at: self.root, includingPropertiesForKeys: nil)
        else { return }
        for case let url as URL in enumerator {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path)
        }
    }

    private func service() -> ManagedCodexAccountService {
        let homes = self.homes
        let login = self.login
        let identity = self.identity
        let workspaces = self.workspaces
        let protected = self.protected
        let now = self.now
        return ManagedCodexAccountService(
            store: self.store,
            homeFactory: ManagedCodexHomeFactory(root: homes, newID: { UUID() }),
            loginRunner: login,
            identityReader: identity,
            workspaceResolver: workspaces,
            workspaceSelector: CLIAuthenticatedWorkspaceSelector(),
            protectedHomes: { protected },
            fileManager: .default,
            now: { now },
            newID: { UUID() })
    }

    static func runtime(
        store: any ManagedCodexAccountStoring,
        service: ManagedCodexAccountService,
        liveHome: URL,
        promotion: CodexAccountPromotionTransaction?) -> CodexAccountsCommandRuntime
    {
        CodexAccountsCommandRuntime(
            store: store,
            service: service,
            liveHome: liveHome,
            authReader: EmptyAuthReader(),
            promotion: promotion)
    }

    static func unusedService(store: any ManagedCodexAccountStoring, homes: URL) -> ManagedCodexAccountService {
        ManagedCodexAccountService(
            store: store,
            homeFactory: ManagedCodexHomeFactory(root: homes, newID: { UUID() }),
            loginRunner: MarkerLogin(),
            identityReader: FixtureIdentity(account: CodexAuthBackedAccount(
                identity: .unresolved, email: nil, plan: nil)),
            workspaceResolver: FixtureWorkspaces(),
            workspaceSelector: CLIAuthenticatedWorkspaceSelector(),
            protectedHomes: { [] },
            fileManager: .default,
            now: { Date(timeIntervalSince1970: 0) },
            newID: { UUID() })
    }

    private static func outcome(for kind: SignInFailure.Kind?) -> CLILoginRunner.Result.Outcome {
        switch kind {
        case .failed: .failed(status: 7)
        case .cancelled: .cancelled
        case .timedOut: .timedOut
        case .missingBinary: .missingBinary
        case .launchFailed: .launchFailed("fixture launch failed")
        case nil, .missingEmail, .ambiguousWorkspace, .unreadableRegistry: .success
        }
    }
}

private final class SignInRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<CodexAccountsCommandResult?, Never>?
    private var finished: CodexAccountsCommandResult??

    func result() async -> CodexAccountsCommandResult? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.lock.lock()
                if let finished = self.finished {
                    self.lock.unlock()
                    continuation.resume(returning: finished)
                } else {
                    self.continuation = continuation
                    self.lock.unlock()
                }
            }
        } onCancel: {
            self.finish(nil)
        }
    }

    func finish(_ value: CodexAccountsCommandResult?) {
        self.lock.lock()
        guard self.finished == nil else {
            self.lock.unlock()
            return
        }
        self.finished = .some(value)
        let continuation = self.continuation
        self.continuation = nil
        self.lock.unlock()
        continuation?.resume(returning: value)
    }
}

private enum WorkspaceChoice {
    case single
    case authenticated
}

private final class MarkerLogin: ManagedCodexLoginRunning, @unchecked Sendable {
    var marker: URL?
    var outcome: CLILoginRunner.Result.Outcome = .success

    var blocksUntilCancelled = false

    func run(homePath: String, timeout _: TimeInterval) async -> CLILoginRunner.Result {
        if self.blocksUntilCancelled {
            let auth = URL(fileURLWithPath: homePath, isDirectory: true).appendingPathComponent("auth.json")
            try? Data("synthetic-auth".utf8).write(to: auth)
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(20))
                } catch {
                    break
                }
            }
            return CLILoginRunner.Result(outcome: .cancelled, output: "")
        }
        if let marker { try? Data("ran".utf8).write(to: marker) }
        CodexBarCLI.writeStderr(Fixture.instructions)
        return CLILoginRunner.Result(outcome: self.outcome, output: Fixture.providerDiagnostic)
    }
}

private struct FixtureIdentity: ManagedCodexIdentityReading {
    let account: CodexAuthBackedAccount
    func loadAccountIdentity(homePath _: String) throws -> CodexAuthBackedAccount { self.account }
}

private final class FixtureWorkspaces: ManagedCodexWorkspaceResolving, @unchecked Sendable {
    var resolved: [String: CodexOpenAIWorkspaceIdentity] = [:]
    var available: [CodexOpenAIWorkspaceIdentity] = []

    func resolveWorkspaceIdentity(homePath _: String, providerAccountID: String) async
    -> CodexOpenAIWorkspaceIdentity? { self.resolved[providerAccountID] }

    func availableWorkspaceIdentities(homePath _: String) async -> [CodexOpenAIWorkspaceIdentity] {
        self.available
    }
}

private struct EmptyAuthReader: CodexAuthMaterialReading {
    func readAuthData(homeURL _: URL) throws -> Data? { nil }
}

private struct RefusingLiveSwapper: CodexLiveAuthSwapping {
    func swapLiveAuthData(_: Data, liveHomeURL _: URL) throws {}
}

private final class FixtureLock {
    private let process = Process()
    private let releaseInput = Pipe()

    init(url: URL) throws {
        let ready = Pipe()
        self.process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        self.process.arguments = [
            "-c",
            "import fcntl,sys; f=open(sys.argv[1],'a'); fcntl.flock(f,fcntl.LOCK_EX); "
                + "print('ready',flush=True); sys.stdin.read(1)",
            url.path,
        ]
        self.process.environment = ["PATH": "/usr/bin:/bin"]
        self.process.standardOutput = ready
        self.process.standardInput = self.releaseInput
        try self.process.run()
        // read(upToCount:) waits until this many bytes arrive. "ready\n" is exactly six.
        let signal = try ready.fileHandleForReading.read(upToCount: 6) ?? Data()
        if String(bytes: signal, encoding: .utf8)?.contains("ready") != true {
            self.release()
            throw CocoaError(.fileReadUnknown)
        }
    }

    func release() {
        guard self.process.isRunning else { return }
        try? self.releaseInput.fileHandleForWriting.close()
        self.process.waitUntilExit()
    }
}
