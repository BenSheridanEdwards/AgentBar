import AgentBarBridge
import CodexBarCore
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIGrokAccountsCommandTests {
    @Test
    func `grok account commands parse list add and remove`() throws {
        let program = Program(descriptors: CodexBarCLI.commandDescriptors())
        let list = try program.resolve(arguments: ["grok-accounts", "--json"])
        #expect(list.path == ["grok-accounts", "list"])
        let add = try program.resolve(arguments: ["grok-accounts", "add", "--grok-path", "/fixture/grok"])
        let request = try GrokAccountsCommandRequest(path: add.path, values: add.parsedValues)
        #expect(request.grokPath == "/fixture/grok")
        let remove = try program.resolve(arguments: ["grok-accounts", "remove", "grok2@example.com"])
        #expect(try GrokAccountsCommandRequest(path: remove.path, values: remove.parsedValues)
            .selector == "grok2@example.com")
    }

    @Test
    func `add runs injected login with isolated home and removes ambient token`() async throws {
        let fixture = try GrokCommandFixture()
        defer { fixture.cleanup() }
        let before = try Data(contentsOf: fixture.systemAuth)
        let row = try await fixture.runtime.add()
        #expect(row.email == "grok2@example.com")
        #expect(row.userID == "u-synthetic")
        let account = try #require(fixture.store.loadAccounts().accounts.first)
        #expect(account.id.uuidString == row.id)
        let environment = try String(contentsOf: fixture.userHome.appendingPathComponent("login-env"), encoding: .utf8)
        #expect(environment == "login\n\(account.managedHomePath)\nunset\n")
        #expect(try Data(contentsOf: fixture.systemAuth) == before)
        let attributes = try FileManager.default.attributesOfItem(
            atPath: URL(fileURLWithPath: account.managedHomePath).appendingPathComponent("auth.json").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try fixture.runtime.list() == [row])
    }

    @Test
    func `adding the same principal refuses duplicate and removes unused home`() async throws {
        let fixture = try GrokCommandFixture()
        defer { fixture.cleanup() }
        let original = try await fixture.runtime.add()
        await #expect(throws: GrokAccountsCommandError.duplicateOwner) { try await fixture.runtime.add() }
        #expect(try fixture.runtime.list() == [original])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.paths.managedGrokHomes.path).count == 1)
    }

    @Test
    func `remove deletes only the selected managed home and metadata`() async throws {
        let fixture = try GrokCommandFixture()
        defer { fixture.cleanup() }
        let row = try await fixture.runtime.add()
        let account = try #require(fixture.store.loadAccounts().accounts.first)
        #expect(try fixture.runtime.remove(selector: row.id) == row)
        #expect(try fixture.runtime.list().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: account.managedHomePath))
        #expect(FileManager.default.fileExists(atPath: fixture.systemAuth.path))
    }

    @Test
    func `remove refuses an account home outside the managed root`() throws {
        let fixture = try GrokCommandFixture()
        defer { fixture.cleanup() }
        let account = fixture.account(home: fixture.userHome)
        try fixture.store.storeAccounts(.init(version: 1, accounts: [account]))
        #expect(throws: GrokAccountsCommandError.unsafeHome) {
            try fixture.runtime.remove(selector: account.id.uuidString)
        }
        #expect(try fixture.store.loadAccounts().accounts == [account])
        #expect(FileManager.default.fileExists(atPath: fixture.systemAuth.path))
    }

    @Test
    func `remove refuses a symlinked managed home`() throws {
        let fixture = try GrokCommandFixture()
        defer { fixture.cleanup() }
        let home = fixture.paths.managedGrokHomes.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: fixture.paths.managedGrokHomes, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home, withDestinationURL: fixture.userHome)
        let account = fixture.account(home: home)
        try fixture.store.storeAccounts(.init(version: 1, accounts: [account]))
        #expect(throws: GrokAccountsCommandError.unsafeHome) {
            try fixture.runtime.remove(selector: account.id.uuidString)
        }
        #expect(FileManager.default.fileExists(atPath: fixture.systemAuth.path))
    }

    @Test
    func `remove unlinks nested symlinks without traversing their targets`() async throws {
        let fixture = try GrokCommandFixture()
        defer { fixture.cleanup() }
        let row = try await fixture.runtime.add()
        let account = try #require(fixture.store.loadAccounts().accounts.first)
        let home = URL(fileURLWithPath: account.managedHomePath)
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent("outside"), withDestinationURL: fixture.userHome)
        _ = try fixture.runtime.remove(selector: row.id)
        #expect(FileManager.default.fileExists(atPath: fixture.systemAuth.path))
    }

    @Test
    func `remove stays in the pinned root when its pathname is replaced`() async throws {
        let fixture = try GrokCommandFixture()
        defer { fixture.cleanup() }
        let row = try await fixture.runtime.add()
        let originalHome = try #require(fixture.store.loadAccounts().accounts.first).managedHomePath
        let outside = fixture.root.appendingPathComponent("outside", isDirectory: true)
        let target = outside.appendingPathComponent(URL(fileURLWithPath: originalHome).lastPathComponent)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let sentinel = target.appendingPathComponent("keep")
        try Data("preserved".utf8).write(to: sentinel)
        let parked = fixture.paths.root.appendingPathComponent("parked", isDirectory: true)
        let replaceRoot: @Sendable () throws -> Void = {
            try FileManager.default.moveItem(at: fixture.paths.managedGrokHomes, to: parked)
            try FileManager.default.createSymbolicLink(at: fixture.paths.managedGrokHomes, withDestinationURL: outside)
        }
        _ = try GrokManagedHomeFiles.$beforeQuarantineForTesting.withValue(replaceRoot) {
            try fixture.runtime.remove(selector: row.id)
        }
        #expect(try Data(contentsOf: sentinel) == Data("preserved".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: parked.path).isEmpty)
        #expect(try fixture.runtime.list().isEmpty)
    }

    @Test
    func `add refuses a symlinked managed root before invoking login`() async throws {
        let fixture = try GrokCommandFixture()
        defer { fixture.cleanup() }
        try FileManager.default.createDirectory(at: fixture.paths.root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: fixture.paths.managedGrokHomes,
            withDestinationURL: fixture.userHome)
        await #expect(throws: GrokAccountsCommandError.unsafeHome) { try await fixture.runtime.add() }
        #expect(!FileManager.default.fileExists(atPath: fixture.userHome.appendingPathComponent("login-env").path))
    }

    @Test
    func `failed login rolls back the new home without recording an account`() async throws {
        let fixture = try GrokCommandFixture(script: "#!/bin/sh\nexit 1\n")
        defer { fixture.cleanup() }
        await #expect(throws: GrokAccountsCommandError.loginFailed) { try await fixture.runtime.add() }
        #expect(try fixture.runtime.list().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.paths.managedGrokHomes.path).isEmpty)
    }

    @Test
    func `login without an owner is refused and rolled back`() async throws {
        let fixture = try GrokCommandFixture(script: "#!/bin/sh\nprintf '{}' > \"$GROK_HOME/auth.json\"\n")
        defer { fixture.cleanup() }
        await #expect(throws: GrokAccountsCommandError.missingOwner) { try await fixture.runtime.add() }
        #expect(try fixture.runtime.list().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.paths.managedGrokHomes.path).isEmpty)
    }

    @Test
    func `login writing the injected system home fails the preservation check`() async throws {
        let fixture = try GrokCommandFixture(script: "#!/bin/sh\nprintf 'changed' > \"$HOME/.grok/auth.json\"\n")
        defer { fixture.cleanup() }
        await #expect(throws: GrokAccountsCommandError.systemHomeChanged) { try await fixture.runtime.add() }
        #expect(try fixture.runtime.list().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.paths.managedGrokHomes.path).isEmpty)
    }

    @Test
    func `command JSON contains metadata without credentials or home paths`() async throws {
        let fixture = try GrokCommandFixture()
        defer { fixture.cleanup() }
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["grok-accounts", "add", "--json"])
        let output = try await CodexBarCLI.grokAccountsOutput(
            request: GrokAccountsCommandRequest(path: invocation.path, values: invocation.parsedValues),
            runtime: fixture.runtime,
            output: CLIOutputPreferences.from(values: invocation.parsedValues))
        #expect(!output.contains("fixture-token"))
        #expect(!output.contains(fixture.root.path))
        #expect(try JSONDecoder().decode([GrokAccountListRow].self, from: Data(output.utf8)).count == 1)
    }

    @Test
    func `executable resolution uses only the supplied PATH or override`() throws {
        let fixture = try GrokCommandFixture()
        defer { fixture.cleanup() }
        #expect(try GrokAccountsCommandRuntime.resolveExecutable(
            override: nil, environment: ["PATH": fixture.root.path]) == fixture.executable)
        #expect(try GrokAccountsCommandRuntime.resolveExecutable(
            override: fixture.executable.path, environment: [:]) == fixture.executable)
        #expect(throws: GrokAccountsCommandError.executableUnavailable) {
            try GrokAccountsCommandRuntime.resolveExecutable(override: "grok", environment: [:])
        }
    }
}

private struct GrokCommandFixture {
    let root: URL
    let userHome: URL
    let paths: AgentBarStatePaths
    let executable: URL

    var systemAuth: URL {
        self.userHome.appendingPathComponent(".grok/auth.json")
    }

    var store: FileManagedGrokAccountStore {
        .init(fileURL: self.paths.managedGrokAccounts)
    }

    var runtime: GrokAccountsCommandRuntime {
        .init(
            paths: self.paths,
            homes: .init(
                baseEnvironment: [
                    "HOME": self.userHome.path,
                    "GROK_OAUTH_TOKEN": "ambient-token",
                    "PATH": "/usr/bin:/bin",
                ],
                userHome: self.userHome),
            executable: self.executable,
            now: { Date(timeIntervalSince1970: 1_790_000_000) })
    }

    init(script: String? = nil) throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.userHome = self.root.appendingPathComponent("user", isDirectory: true)
        self.paths = AgentBarStatePaths(root: self.root.appendingPathComponent("state", isDirectory: true))
        self.executable = self.root.appendingPathComponent("grok")
        try FileManager.default.createDirectory(
            at: self.userHome.appendingPathComponent(".grok"), withIntermediateDirectories: true)
        try Data("system-fixture".utf8).write(to: self.systemAuth)
        let login = script ?? #"""
        #!/bin/sh
        [ "$1" = login ] || exit 11
        [ "${GROK_OAUTH_TOKEN+x}" != x ] || exit 12
        printf '%s\n%s\nunset\n' "$1" "$GROK_HOME" > "$HOME/login-env"
        /bin/cat > "$GROK_HOME/auth.json" <<'AUTH'
        {"https://auth.x.ai::fixture":{
          "user_id":"u-synthetic","email":"grok2@example.com","key":"fixture-token","auth_mode":"oidc"}}
        AUTH
        """#
        try Data((login + "\n").utf8).write(to: self.executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: self.executable.path)
    }

    func account(home: URL) -> ManagedGrokAccount {
        .init(
            id: UUID(),
            email: "grok2@example.com",
            userID: "u-synthetic",
            managedHomePath: home.path,
            createdAt: 0,
            updatedAt: 0,
            lastAuthenticatedAt: nil)
    }

    func cleanup() { try? FileManager.default.removeItem(at: self.root) }
}
