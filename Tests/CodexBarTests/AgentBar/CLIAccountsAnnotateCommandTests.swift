import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

/// `accounts annotate` previews by default, persists only with `--apply`, and never discovers providers.
@Suite(CodexCredentialFixtures())
struct CLIAccountsAnnotateCommandTests {
    @Test
    func `default annotate previews text and JSON without changing files`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let before = try Data(contentsOf: fixture.configURL)
        let modified = try fixture.modified()
        let entries = try fixture.entries()
        let note = "desk rotation"
        let text = try fixture.annotate([
            "annotate", "--key", "codex-1", "--status", "disabled", "--note", note,
        ])
        let json = try fixture.annotate([
            "annotate", "--key", "codex-1", "--status", "disabled", "--expires", "2026-12-31",
            "--note", note, "--json",
        ])
        let change = try AgentBarJSON.decoder().decode(AccountAnnotationChange.self, from: Data(json.stdout.utf8))

        #expect(text.exitCode == 0)
        #expect(text.stderr.isEmpty)
        #expect(text.stdout.hasPrefix("Would annotate codex-1:"))
        #expect(text.stdout.contains("status disabled"))
        #expect(text.stdout.contains("note \(note)"))
        #expect(json.exitCode == 0)
        #expect(json.stderr.isEmpty)
        #expect(!change.applied)
        #expect(change.changed)
        #expect(change.before.status == nil)
        #expect(change.before.note == nil)
        #expect(change.after.status == .disabled)
        #expect(change.after.expiresAt?.wireText == "2027-01-01T00:00:00Z")
        #expect(change.after.note == "[redacted]")
        #expect(!json.stdout.contains(note))
        #expect(!json.stdout.contains("fixture-secret"))
        #expect(try Data(contentsOf: fixture.configURL) == before)
        #expect(try fixture.modified() == modified)
        #expect(try fixture.entries() == entries)
        #expect(!FileManager.default.fileExists(atPath: fixture.lockURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.root.path))
    }

    @Test
    func `apply commits the requested annotation and reports the saved values`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let note = "desk rotation"
        let output = try fixture.annotate([
            "annotate", "--key", "codex-1", "--status", "disabled", "--expires", "2026-12-31",
            "--note", "  \(note)  ", "--apply", "--json",
        ])
        let change = try AgentBarJSON.decoder().decode(AccountAnnotationChange.self, from: Data(output.stdout.utf8))
        let saved = try fixture.text()

        #expect(output.exitCode == 0)
        #expect(output.stderr.isEmpty)
        #expect(change.applied)
        #expect(change.changed)
        #expect(change.after.status == .disabled)
        #expect(change.after.expiresAt?.wireText == "2027-01-01T00:00:00Z")
        #expect(output.stdout.contains("2027-01-01T00:00:00Z"))
        #expect(change.after.note == "[redacted]")
        #expect(!output.stdout.contains(note))
        #expect(saved.contains(#""status":"disabled""#))
        #expect(saved.contains(#""expiresAt":"2026-12-31""#))
        #expect(saved.contains(#""note":"desk rotation""#))
        #expect(saved.contains(#""desk":"keep-me""#))
        #expect(saved.contains(#""apiKey":"fixture-secret""#))
        #expect(saved.contains("00000000-0000-4000-8000-000000000002"))
        let repeated = try fixture.annotate([
            "annotate", "--key", "codex-1", "--status", "disabled", "--apply", "--json",
        ])
        let again = try AgentBarJSON.decoder().decode(AccountAnnotationChange.self, from: Data(repeated.stdout.utf8))
        #expect(repeated.exitCode == 0)
        #expect(again.applied)
        #expect(!again.changed)
        #expect(again.after.note == "[redacted]")
        #expect(try fixture.text().contains(#""expiresAt":"2026-12-31""#))
        let mode = try FileManager.default
            .attributesOfItem(atPath: fixture.configURL.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        #expect(FileManager.default.fileExists(atPath: fixture.lockURL.path))
    }

    @Test
    func `each setter clearer and a valid combination updates only the requested fields`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let status = try fixture.annotate(["annotate", "--key", "codex-1", "--status", "exhausted", "--apply"])
        #expect(status.exitCode == 0)
        #expect(status.stdout.hasPrefix("Annotated codex-1:"))
        #expect(status.stdout.contains("status exhausted"))
        let expiry = try fixture.annotate([
            "annotate", "--key", "codex-1", "--expires", "2026-10-23T23:00:00Z", "--apply", "--json",
        ])
        let expiryChange = try AgentBarJSON.decoder().decode(
            AccountAnnotationChange.self, from: Data(expiry.stdout.utf8))
        #expect(expiryChange.after.expiresAt?.wireText == "2026-10-23T23:00:00Z")
        #expect(expiryChange.after.status == .exhausted)
        let noted = try fixture.annotate(["annotate", "--key", "codex-1", "--note", "local only", "--apply"])
        #expect(noted.stdout.contains("note local only"))
        #expect(try fixture.text().contains(#""note":"local only""#))
        let cleared = try fixture.annotate([
            "annotate", "--key", "codex-1", "--status", "active", "--clear-expires", "--clear-note", "--apply",
        ])
        let clearedJSON = try fixture.annotate([
            "annotate", "--key", "codex-1", "--status", "active", "--clear-expires", "--clear-note",
            "--apply", "--json",
        ])
        let clearedChange = try AgentBarJSON.decoder().decode(
            AccountAnnotationChange.self, from: Data(clearedJSON.stdout.utf8))
        let saved = try fixture.text()
        #expect(cleared.exitCode == 0)
        #expect(clearedJSON.exitCode == 0)
        #expect(cleared.stdout.contains("status active"))
        #expect(cleared.stdout.contains("expires cleared"))
        #expect(cleared.stdout.contains("note cleared"))
        #expect(clearedChange.after.status == .active)
        #expect(clearedChange.after.expiresAt == nil)
        #expect(clearedChange.after.note == nil)
        #expect(saved.contains(#""status":"active""#))
        #expect(!saved.contains("expiresAt"))
        #expect(!saved.contains("local only"))
        #expect(saved.contains(#""desk":"keep-me""#))
        #expect(saved.contains(#""apiKey":"fixture-secret""#))
    }

    @Test(arguments: [
        ["annotate"],
        ["annotate", "--status", "disabled"],
        ["annotate", "--key", "codex-1"],
        ["annotate", "--key", "codex-1", "--apply"],
        ["annotate", "--key", "Bad Key", "--status", "disabled"],
        ["annotate", "--key", "codex-1", "--status", "paused"],
        ["annotate", "--key", "codex-1", "--status", "disabled", "--status", "active"],
        ["annotate", "--key", "codex-1", "--key", "codex-2", "--status", "disabled"],
        ["annotate", "--key", "codex-1", "--expires", "2026-02-30"],
        ["annotate", "--key", "codex-1", "--expires", "2026-12-31", "--clear-expires"],
        ["annotate", "--key", "codex-1", "--note", "keep", "--clear-note"],
        ["annotate", "--key", "codex-1", "--note", "   "],
        ["annotate", "--key", "codex-1", "--note", "zqx-secret-note\nmore"],
        ["annotate", "--key", "codex-1", "--note", "zqx-secret-note\u{202E}"],
        ["annotate", "--key", "codex-1", "--note", String(repeating: "n", count: 513)],
        ["annotate", "--key", "codex-1", "--expires", "tomorrow"],
        ["annotate", "--key", "codex-1", "--format", "sh", "--status", "disabled"],
    ])
    func `invalid annotate arguments exit 64 without reading or writing config`(_ arguments: [String]) throws {
        let fixture = try Fixture(secret: "zqx-secret-note")
        defer { fixture.remove() }
        try fixture.makeUnreadable()
        let before = try fixture.entries()
        let output = try fixture.annotate(arguments)
        #expect(output.exitCode == 64)
        #expect(output.stdout.isEmpty || !output.stdout.contains("zqx-secret-note"))
        #expect(!output.stderr.contains("zqx-secret-note"))
        #expect(!output.stdout.contains(fixture.configURL.path))
        #expect(!output.stderr.contains(fixture.configURL.path))
        #expect(try fixture.entries() == before)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.root.path))
    }

    @Test
    func `unknown and unrelated annotate arguments exit 64 before config access`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let before = try Data(contentsOf: fixture.configURL)
        for key in ["codex-9", "missing"] {
            let unknown = try fixture.annotate(["annotate", "--key", key, "--status", "disabled", "--apply"])
            #expect(unknown.exitCode == 64)
            #expect(unknown.stderr.contains("No mapped account has that key."))
        }
        #expect(try Data(contentsOf: fixture.configURL) == before)
        #expect(!FileManager.default.fileExists(atPath: fixture.lockURL.path))
        #expect(throws: (any Error).self) {
            try Program(descriptors: CodexBarCLI.commandDescriptors())
                .resolve(arguments: ["accounts", "annotate", "--key", "codex-1", "--status", "disabled", "--cached"])
        }
        #expect(throws: (any Error).self) {
            try Program(descriptors: CodexBarCLI.commandDescriptors())
                .resolve(arguments: ["accounts", "annotate", "--key", "codex-1", "--provider", "codex"])
        }
        #expect(CodexBarCLI.commandParserErrorExitCode(argv: ["accounts", "annotate", "--cached"]).rawValue == 64)
        #expect(try Data(contentsOf: fixture.configURL) == before)
        var refreshed: [String] = []
        CodexBarCLI.refreshProviderPlugins(path: ["accounts", "annotate"]) { refreshed.append("annotate") }
        CodexBarCLI.refreshProviderPlugins(path: ["accounts", "list"]) { refreshed.append("list") }
        #expect(refreshed == ["list"])
        let help = CodexBarCLI.accountsHelp(version: "fixture")
        #expect(help.contains("agentbar accounts annotate --key <key>"))
        #expect(help.contains("Preview or apply account status, expiry and a private note."))
        #expect(help.contains("Expiry date through the end of that UTC day, or an ISO-8601 timestamp."))
        #expect(help.contains("Save annotations; otherwise preview only."))
        #expect(help.contains("Annotate JSON reports [redacted]"))
        #expect(help.contains("identity redaction"))
        #expect(!help.contains("content is withheld from shared JSON output"))
        #expect(CodexBarCLI.rootHelp(version: "fixture").contains("annotate"))
    }

    @Test
    func `unreadable and malformed config exit 69 without leaking contents`() throws {
        let fixture = try Fixture(secret: "zqx-unreadable-secret")
        defer { fixture.remove() }
        try fixture.makeUnreadable()
        let hidden = try fixture.annotate([
            "annotate", "--key", "codex-1", "--note", "visible-request", "--apply", "--json",
        ])
        #expect(hidden.exitCode == 69)
        #expect(!hidden.stdout.contains("zqx-unreadable-secret"))
        #expect(!hidden.stderr.contains("zqx-unreadable-secret"))
        #expect(!hidden.stdout.contains("visible-request"))
        #expect(!hidden.stderr.contains("visible-request"))
        try fixture.makeReadable()
        let malformed = """
        {"version":1,"providers":[{"apiKey":"zqx-malformed-secret"}],"accounts":"not-an-array"}
        """
        try Data(malformed.utf8).write(to: fixture.configURL)
        let output = try fixture.annotate([
            "annotate", "--key", "codex-1", "--status", "disabled", "--apply", "--json",
        ])
        #expect(output.exitCode == 69)
        #expect(output.stderr.isEmpty)
        #expect(!output.stdout.contains("zqx-malformed-secret"))
        #expect(!output.stdout.contains("not-an-array"))
        #expect(try fixture.text() == malformed)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.root.path))
    }

    @Test
    func `config lock contention exits 75 and leaves the file unchanged`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let before = try Data(contentsOf: fixture.configURL)
        let held = try HeldConfigLock(url: fixture.lockURL)
        defer { held.release() }
        let output = try fixture.annotate([
            "annotate", "--key", "codex-1", "--note", "zqx-lock-note", "--apply", "--json",
        ])
        #expect(output.exitCode == 75)
        #expect(!output.stdout.contains("zqx-lock-note"))
        #expect(!output.stderr.contains("zqx-lock-note"))
        #expect(try Data(contentsOf: fixture.configURL) == before)
        let saved = try fixture.text()
        #expect(!saved.contains("zqx-lock-note"))
    }

    @Test
    func `applied annotations appear in list status and usage and block recommend and switch`() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let note = "rotation fixture.person@example.test /Users/fixture-user/codex abt_"
            + String(repeating: "x", count: 43)
        let saved = try fixture.annotate([
            "annotate", "--key", "codex-1", "--status", "disabled", "--expires", "2026-12-31",
            "--note", note, "--apply",
        ])
        #expect(saved.exitCode == 0)
        #expect(saved.stdout.contains("note \(note)"))
        let runtime = try fixture.runtime()
        let listText = try await CodexBarCLI.accountsOutput(
            request: Self.request(["list"]), runtime: runtime, output: .from(argv: []))
        #expect(listText.contains("status disabled"))
        #expect(listText.contains("expires 2027-01-01T00:00:00Z"))
        #expect(listText.contains("note \(note)"))
        let listJSON = try await CodexBarCLI.accountsOutput(
            request: Self.request(["list"]), runtime: runtime, output: .from(argv: ["--json"]))
        let account = try Self.account(Data(listJSON.utf8), key: "codex-1")
        #expect(account["status"] as? String == "disabled")
        #expect(account["expiresAt"] as? String == "2027-01-01T00:00:00Z")
        #expect(account["note"] as? String == "rotation [redacted-email] ~/codex [redacted-token]")
        #expect(!listJSON.contains("fixture.person@example.test"))
        #expect(!listJSON.contains("/Users/fixture-user"))
        #expect(!listJSON.contains("abt_"))
        let statusText = try await CodexBarCLI.accountsOutput(
            request: Self.request(["status"]), runtime: runtime, output: .from(argv: []))
        #expect(statusText.contains("codex-1:"))
        #expect(statusText.contains("account-disabled"))
        let recommend = try await AgentBarJSON.decoder().decode(
            RecommendationDocument.self,
            from: fixture.runAccounts(["recommend", "--current", "codex-1"]))
        #expect(recommend.recommendedNext.action == .switchAccount)
        #expect(recommend.recommendedNext.accountKey?.rawValue == "codex-2")
        #expect(recommend.recommendedNext.urgency == .now)
        #expect(recommend.recommendedNext.reason.rawValue == "current-account-disabled")
        #expect(recommend.recommendedNext.waitUntil == nil)
        let blocked = try #require(recommend.fallbackChain.first { $0.accountKey.rawValue == "codex-1" })
        #expect(!blocked.allowedNow)
        #expect(blocked.reason == .accountDisabled)
        let chainText = try await CodexBarCLI.accountsOutput(
            request: Self.request(["chain", "--role", "executor"]),
            runtime: runtime,
            output: .from(argv: []))
        #expect(chainText.contains("codex-1 (skipped: account-disabled)"))
        #expect(!chainText.contains("codex-1 →"))
        #expect(chainText.contains("→ codex-2"))
        #expect(!chainText.contains("codex-2 (skipped:"))
        let usage = try CodexBarCLI.usageAccountOutput(
            provider: .codex,
            codexAccount: Self.codexAccount(),
            mappings: fixture.file.load().config.accounts,
            usage: Self.usageSnapshot(at: fixture.now),
            status: ProviderStatusPayload(
                indicator: .none,
                description: "All systems go",
                updatedAt: nil,
                url: "https://status.example.test"),
            format: .json)
        let usageJSON = try Self.usageJSON(usage)
        let annotations = try #require(usageJSON["accountAnnotations"] as? [String: Any])
        #expect(annotations["accountKey"] as? String == "codex-1")
        #expect(annotations["status"] as? String == "disabled")
        #expect(annotations["note"] as? String == "[redacted]")
        #expect((usageJSON["status"] as? [String: Any])?["description"] as? String == "All systems go")
        #expect(!String(describing: usageJSON).contains(note))
        let textUsage = try CodexBarCLI.usageAccountOutput(
            provider: .codex,
            codexAccount: Self.codexAccount(),
            mappings: fixture.file.load().config.accounts,
            usage: Self.usageSnapshot(at: fixture.now),
            status: nil,
            format: .text)
        #expect(textUsage.sections.joined().contains("note \(note)"))
        let switched = try await fixture.switchAccount(to: "codex-1")
        let refusal = Self.object(switched.stdout)["refusal"] as? [String: Any]
        #expect(switched.exitCode == 1)
        #expect(refusal?["code"] as? String == "account-disabled")
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.leases.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.audit.path))
    }

    @Test
    func `clearing expiry and setting active restores eligibility`() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let blocked = try fixture.annotate([
            "annotate", "--key", "codex-2", "--status", "active", "--expires", "2026-10-23", "--apply",
        ])
        #expect(blocked.exitCode == 0)
        let before = try await CodexBarCLI.accountsOutput(
            request: Self.request(["status", "--provider", "codex"]),
            runtime: fixture.runtime(),
            output: .from(argv: []))
        #expect(before.contains("codex-2:"))
        #expect(before.contains("account-expired"))
        let restored = try fixture.annotate([
            "annotate", "--key", "codex-2", "--status", "active", "--clear-expires", "--apply", "--json",
        ])
        let change = try AgentBarJSON.decoder().decode(
            AccountAnnotationChange.self, from: Data(restored.stdout.utf8))
        #expect(change.applied)
        #expect(change.after.status == .active)
        #expect(change.after.expiresAt == nil)
        let runtime = try fixture.runtime()
        let statusJSON = try await CodexBarCLI.accountsOutput(
            request: Self.request(["status"]),
            runtime: runtime,
            output: .from(argv: ["--json"]))
        let status = try AgentBarJSON.decoder().decode(UsageDocument.self, from: Data(statusJSON.utf8))
        let account = try #require(status.accounts.first { $0.accountKey?.rawValue == "codex-2" })
        #expect(account.allowedNow)
        #expect(account.reason == nil)
        #expect(account.status == .active)
        #expect(account.expiresAt == nil)
        let recommendData = try await fixture.runAccounts(["recommend", "--current", "codex-2"], runtime: runtime)
        let recommend = try AgentBarJSON.decoder().decode(RecommendationDocument.self, from: recommendData)
        let restoredEntry = try #require(recommend.fallbackChain.first { $0.accountKey.rawValue == "codex-2" })
        #expect(restoredEntry.allowedNow)
        #expect(restoredEntry.reason == nil)
        #expect(recommend.recommendedNext.reason.rawValue != "current-account-expired")
        #expect(recommend.recommendedNext.action == .switchAccount)
        #expect(recommend.recommendedNext.accountKey?.rawValue == "codex-1")
        let switched = try await fixture.switchAccount(to: "codex-2", runtime: runtime)
        let switchedRefusal = Self.object(switched.stdout)["refusal"]
        #expect(switched.exitCode == 0)
        #expect(switchedRefusal == nil || switchedRefusal is NSNull)
        #expect(!switched.stdout.contains("credential-secret-do-not-leak"))
        #expect(!switched.stderr.contains("credential-secret-do-not-leak"))
    }

    @Test
    func `docs describe the Agent Bar account root CLI add and annotation limits`() throws {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let cli = try String(contentsOf: repo.appendingPathComponent("docs/cli.md"), encoding: .utf8)
        let architecture = try String(
            contentsOf: repo.appendingPathComponent("docs/MULTI_ACCOUNT_ARCHITECTURE.md"), encoding: .utf8)
        let mcp = try String(contentsOf: repo.appendingPathComponent("docs/mcp.md"), encoding: .utf8)
        let example = try String(
            contentsOf: repo.appendingPathComponent("docs/agentbar-config.example.json"), encoding: .utf8)
        #expect(cli.contains("agentbar codex-accounts add"))
        #expect(cli.contains("Ctrl-C cancels the login"))
        #expect(cli.contains("(skipped: reason)"))
        #expect(cli.contains("agentbar codex-accounts remove"))
        #expect(cli.contains("--confirm"))
        #expect(cli.contains("~/Library/Application Support/Agent Bar/managed-codex-accounts.json"))
        #expect(cli.contains("~/Library/Application Support/Agent Bar/managed-codex-homes/"))
        #expect(cli.contains("agentbar accounts annotate"))
        #expect(cli.contains("2026-10-24"))
        #expect(cli.contains("following midnight UTC"))
        #expect(!cli.contains("This command does not add accounts"))
        #expect(!cli.contains("Application Support/CodexBar/CLIUsageCache"))
        #expect(!cli.contains("Application Support/CodexBar/managed-codex-accounts.json"))
        #expect(architecture.contains("~/Library/Application Support/Agent Bar/managed-codex-homes/"))
        #expect(architecture.contains("account-disabled"))
        #expect(architecture.contains("account-expired"))
        #expect(architecture.contains("account-exhausted"))
        #expect(architecture.contains("ws/menubar"))
        #expect(mcp.contains("identity-redacted"))
        #expect(mcp.contains("account-disabled"))
        #expect(example.contains("\"status\""))
        #expect(example.contains("\"expiresAt\""))
        #expect(example.contains("\"note\""))
    }

    private static func request(_ arguments: [String]) throws -> AccountsCommandRequest {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["accounts"] + arguments)
        return try AccountsCommandRequest(path: invocation.path, values: invocation.parsedValues)
    }

    private static func account(_ data: Data, key: String) throws -> [String: Any] {
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(root["accounts"] as? [[String: Any]])
        return try #require(rows.first { $0["accountKey"] as? String == key })
    }

    private static func object(_ json: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]) ?? [:]
    }

    private static func usageJSON(_ output: UsageCommandOutput) throws -> [String: Any] {
        let encoded = try #require(CodexBarCLI.encodeJSON(output.payload, pretty: false))
        let rows = try #require(JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [[String: Any]])
        return try #require(rows.first)
    }

    private static func codexAccount() -> CodexVisibleAccount {
        let id = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
        return CodexVisibleAccount(
            id: id.uuidString,
            email: "fixture.person@example.test",
            workspaceLabel: "One",
            storedAccountID: id,
            selectionSource: .managedAccount(id: id),
            isActive: true,
            isLive: false,
            canReauthenticate: false,
            canRemove: false)
    }

    private static func usageSnapshot(at date: Date) -> UsageSnapshot {
        UsageSnapshot(
            primary: RateWindow(usedPercent: 10, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: date)
    }
}

private struct Fixture {
    let root: URL
    let configURL: URL
    let paths: AgentBarStatePaths
    let now = Date(timeIntervalSince1970: 1_792_842_000)
    var file: AgentBarConfigFile {
        AgentBarConfigFile(url: self.configURL)
    }

    var lockURL: URL {
        self.configURL.appendingPathExtension("lock")
    }

    init(secret: String? = nil) throws {
        self.root = CodexCredentialFixtures.root
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.configURL = self.root.appendingPathComponent("config.json")
        self.paths = AgentBarStatePaths(root: self.root.appendingPathComponent("state"))
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        let codex2 = #"{"accountKey":"codex-2","provider":"codex","label":"Two","desk":"keep-me""#
            + #","source":{"kind":"codex-managed","id":"00000000-0000-4000-8000-000000000002"}}"#
        let codex1 = #"{"accountKey":"codex-1","provider":"codex","label":"One""#
            + #","source":{"kind":"codex-managed","id":"00000000-0000-4000-8000-000000000001"}}"#
        let accounts = "[\(codex2),\(codex1)]"
        let providers = #"[{"id":"opencodego","apiKey":"fixture-secret","enabled":true}]"#
        let document = #"{"version":1,"machine":{"id":"fixture-mac"},"providers":"#
            + providers + #","accounts":"# + accounts + #","planted":""# + (secret ?? "unused") + "\"}"
        try Data(document.utf8).write(to: self.configURL)
        try Data("credential-secret-do-not-leak".utf8).write(to: self.root.appendingPathComponent("auth.json"))
    }

    func remove() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: self.configURL.path)
        try? FileManager.default.removeItem(at: self.root)
    }

    func text() throws -> String {
        try String(contentsOf: self.configURL, encoding: .utf8)
    }

    func modified() throws -> Date {
        let attributes = try FileManager.default.attributesOfItem(atPath: self.configURL.path)
        return try #require(attributes[.modificationDate] as? Date)
    }

    func entries() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: self.root.path).sorted()
    }

    func makeUnreadable() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: self.configURL.path)
    }

    func makeReadable() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: self.configURL.path)
    }

    func annotate(_ arguments: [String]) throws -> AccountManagementErrorOutput {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["accounts"] + arguments)
        return CodexBarCLI.accountsAnnotateResult(
            path: invocation.path,
            values: invocation.parsedValues,
            file: self.file,
            output: CLIOutputPreferences.from(values: invocation.parsedValues))
    }

    func runAccounts(_ arguments: [String], runtime: AgentBarCLIRuntime? = nil) async throws -> Data {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["accounts"] + arguments + ["--json"])
        let runtime = try runtime ?? self.runtime()
        let output = try await CodexBarCLI.accountsOutput(
            request: AccountsCommandRequest(path: invocation.path, values: invocation.parsedValues),
            runtime: runtime,
            output: CLIOutputPreferences.from(values: invocation.parsedValues))
        return Data(output.utf8)
    }

    func switchAccount(to key: String, runtime: AgentBarCLIRuntime? = nil) async throws -> AccountsSwitchOutput {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: [
                "accounts", "switch", "--agent", "fixture-agent", "--target", key,
                "--current", "codex-2", "--json",
            ])
        let request = try AccountsSwitchCommandRequest(path: invocation.path, values: invocation.parsedValues)
        return try await CodexBarCLI.accountsSwitchOutput(request: request, runtime: runtime ?? self.runtime())
    }

    func runtime() throws -> AgentBarCLIRuntime {
        // Annotate-only tests must leave runtime state absent; provision credentials only when it is requested.
        let accounts = try Self.refs.map { ref in
            let id = try #require(UUID(uuidString: ref.opaqueID))
            let home = self.paths.root.appendingPathComponent("managed-codex-homes/\(id.uuidString)")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            let auth = try JSONSerialization.data(withJSONObject: ["tokens": [
                "account_id": ref.opaqueID,
                "access_token": "credential-secret-do-not-leak",
                "refresh_token": "credential-secret-do-not-leak",
            ]])
            try auth.write(to: home.appendingPathComponent("auth.json"))
            return ManagedCodexAccount(
                id: id,
                email: "\(ref.opaqueID)@example.test",
                providerAccountID: ref.opaqueID,
                authFingerprint: CodexAuthFingerprint.fingerprint(data: auth),
                managedHomePath: home.path,
                createdAt: self.now.timeIntervalSince1970,
                updatedAt: self.now.timeIntervalSince1970,
                lastAuthenticatedAt: self.now.timeIntervalSince1970)
        }
        try FileManagedCodexAccountStore(fileURL: self.paths.root.appendingPathComponent("managed-codex-accounts.json"))
            .storeAccounts(ManagedCodexAccountSet(
                version: FileManagedCodexAccountStore.currentVersion,
                accounts: accounts))
        return try AgentBarCLIRuntime.make(
            paths: self.paths,
            homes: AgentBarHomes(baseEnvironment: ["HOME": self.root.path], userHome: self.root),
            configURL: self.configURL,
            usage: AnnotateUsage(rows: self.observations),
            clock: AnnotateClock(date: self.now),
            inUse: NoInUseProcesses())
    }

    private var observations: [AccountUsageObservation] {
        zip(Self.refs, [10.0, 20.0]).enumerated().map { index, entry in
            AccountUsageObservation(
                ref: entry.0,
                isActive: index == 0,
                canSwitchTo: true,
                credentialState: .ok,
                windows: [WindowSample(
                    kind: .session,
                    usedPercent: entry.1,
                    resetsAt: self.now.addingTimeInterval(3600),
                    windowMinutes: 300)],
                measuredAt: self.now)
        }
    }

    private static let refs = [
        AccountRef(provider: .codex, source: .codexManaged, opaqueID: "00000000-0000-4000-8000-000000000001"),
        AccountRef(provider: .codex, source: .codexManaged, opaqueID: "00000000-0000-4000-8000-000000000002"),
    ]
}

private struct AnnotateUsage: UsageSource {
    let rows: [AccountUsageObservation]
    func observations() async throws -> [AccountUsageObservation] { self.rows }
}

private struct AnnotateClock: AgentBarClock {
    let date: Date
    func now() -> Date { self.date }
}

private final class HeldConfigLock: @unchecked Sendable {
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
