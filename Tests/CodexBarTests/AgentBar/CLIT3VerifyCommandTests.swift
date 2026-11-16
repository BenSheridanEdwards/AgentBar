import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation
import SQLite3
import Testing
@testable import CodexBarCLI

struct CLIT3VerifyCommandTests {
    @Test(arguments: [false, true])
    func `codex run matches managed workspace id including archived rollout`(_ archived: Bool) throws {
        let f = try Fixture(archived: archived); defer { f.remove() }
        let row = try #require(f.document().runs.first)
        #expect(row.verdict == .match && row.expectedAccountKey?.rawValue == "codex-1")
        #expect(row.seenId == "workspace-one" && row.expectedVia == "map")
    }

    @Test(arguments: [false, true])
    func `different creator mismatches managed keys but never compares system login`(_ system: Bool) throws {
        let f = try Fixture(creator: "workspace-two", system: system); defer { f.remove() }
        let row = try #require(f.document().runs.first)
        #expect(row.verdict == (system ? .unverified : .mismatch))
        #expect(system ? row.reason == "system-login-not-compared" : row.seenAccountKey?.rawValue == "codex-2")
    }

    @Test(arguments: [
        ("missing", "t3-db-missing"),
        ("schema", "t3-schema-unsupported"),
        ("unknown", "thread-not-found"),
        ("corrupt", "t3-db-unreadable"),
    ])
    func `unavailable databases and unknown threads return normally`(_ mode: String, _ reason: String) throws {
        let f = try Fixture(); defer { f.remove() }
        if mode == "missing" { try FileManager.default.removeItem(at: f.database) }
        if mode == "schema" { try f.sql("DROP TABLE orchestration_v2_projection_runs") }
        if mode == "corrupt" { try Data("broken".utf8).write(to: f.database) }
        let doc = try f.document(thread: mode == "unknown" ? "other" : "thread")
        #expect(doc.unavailable == reason && doc.runs.isEmpty)
    }

    @Test(arguments: [
        ("unmapped", "instance-not-mapped"),
        ("rollout", "rollout-missing"),
        ("opencode", "label-only"),
        ("follows", "no-switch-before-run"),
        ("claudeAgent", "claude-login-missing"),
        ("system", "system-login-not-compared"),
        ("bad-session", "bad-session-id"),
        ("malformed", "rollout-unparseable"),
        ("settings", "instance-settings-missing"),
        ("driver", "driver-provider-mismatch"),
        ("account", "account-not-configured"),
        ("identity", "expected-identity-unknown"),
    ])
    func `unverified runs explain why`(_ mode: String, _ reason: String) throws {
        let f = try Fixture(mode: mode, system: mode == "system"); defer { f.remove() }
        if mode == "rollout" { try FileManager.default.removeItem(at: f.rollout) }
        if mode == "malformed" { try Data("{}\n".utf8).write(to: f.rollout) }
        if mode == "settings" { try f.write([:], to: f.environment.t3UserData.appendingPathComponent("settings.json")) }
        if mode == "identity" { try FileManager.default.removeItem(at: f.metadata) }
        let row = try #require(f.document().runs.first)
        #expect(row.verdict == .unverified && row.reason == reason)
    }

    @Test(arguments: [false, true])
    func `follows login resolves the account switched to before the run`(_ system: Bool) throws {
        let f = try Fixture(mode: "follows", system: system); defer { f.remove() }
        try f.audit([f.record(1), f.record(3, key: "codex-2"), f.record(5, result: .reverted)])
        for (second, key) in [(2, "codex-1"), (4, "codex-2"), (6, "codex-2")] {
            try f.sql("UPDATE orchestration_v2_projection_runs SET requested_at='2026-10-30T12:00:0\(second)Z'")
            let row = try #require(f.document().runs.first)
            #expect(row.expectedVia == "follows-login")
            if second == 6 { #expect(row.reason == "login-reverted"); continue }
            #expect(row.expectedAccountKey?.rawValue == key)
            #expect(row.verdict == (system && second == 2 ? .unverified : second == 2 ? .match : .mismatch))
            if system, second == 2 { #expect(row.reason == "system-login-not-compared") }
        }
        try f.sql("UPDATE orchestration_v2_projection_runs SET requested_at=NULL")
        #expect(try f.document().runs.first?.reason == "no-requested-at")
    }

    @Test func `SwitchAuditLogReader reads rotated archives oldest first`() throws {
        let f = try Fixture(); defer { f.remove() }
        let reader = SwitchAuditLogReader(fileURL: f.environment.auditURL, keepFiles: 2)
        let at = try #require(ISO8601DateFormatter().date(from: "2026-10-30T12:00:09Z"))
        #expect(reader.machineLogin(provider: .codex, at: at) == .unknown("no-switch-before-run"))
        #expect(!FileManager.default.fileExists(atPath: f.environment.auditURL.path))
        try f.audit([f.record(1)], archive: 2)
        try f.audit([f.record(1, key: "codex-2")], archive: 1)
        #expect(try reader
            .machineLogin(provider: .codex, at: at) == .account(#require(AccountKey(rawValue: "codex-2"))))
        #expect(SwitchAuditLogReader(fileURL: f.environment.auditURL, keepFiles: 0)
            .machineLogin(provider: .codex, at: at) == .unknown("no-switch-before-run"))
        try f.audit([f.record(1, result: .diverged), f.record(20)])
        #expect(reader.machineLogin(provider: .codex, at: at) == .unknown("login-diverged"))
        // Physical order differs from timestamp order; irrelevant records must not change the replay.
        try f.audit([
            f.record(8),
            f.record(2, result: .reverted),
            f.record(9, provider: .claude),
            f.record(9, scope: .agent),
            f.record(9, applied: false),
        ])
        #expect(try reader
            .machineLogin(provider: .codex, at: at) == .account(#require(AccountKey(rawValue: "codex-1"))))
    }

    @Test(arguments: ["match", "mismatch", "missing", "malformed", "unmapped", "bindings", "redaction"])
    func `claude home login resolves mapped keys and explains unavailable identity`(_ mode: String) throws {
        let f = try Fixture(); defer { f.remove() }
        let custom = mode == "match" ? "~/isolated-claude" : ""
        try f.provider("claudeAgent", source: "claude-code", sourceID: "1", home: custom)
        let store = ClaudeNativeUsageStore(root: f.environment.paths.root)
        for index in 1...2 {
            try store.bind(accountKey: "claude-\(index)", binding: .init(
                email: "person\(index)@example.com", source: "claude-code:\(index)"))
        }
        let secretMarker = String(repeating: "x", count: 40)
        let uuid = mode == "redaction" ? f.root.path + "/person@example.com/" + secretMarker : UUID().uuidString
        let home = custom.isEmpty ? f.root : f.root.appendingPathComponent("isolated-claude")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let login = home.appendingPathComponent(".claude.json")
        if mode != "missing" {
            try f.write(mode == "malformed" ? [:] : ["oauthAccount": [
                "emailAddress": "person\(mode == "mismatch" ? 2 : mode == "unmapped" ? 3 : 1)@example.com",
                "accountUuid": uuid,
            ]], to: login)
        }
        if mode == "bindings" { try Data("{}".utf8).write(to: store.fileURL) }
        let row = try #require(f.document().runs.first)
        if mode == "redaction" {
            #expect(row.verdict == .match && row.seenId == "~/[redacted-email][redacted-token]")
        } else if ["match", "mismatch"].contains(mode) {
            #expect(row.verdict == (mode == "match" ? .match : .mismatch) && row.reason == "current-login")
            #expect(row.seenId == uuid && row.seenAccountKey?.rawValue == "claude-\(mode == "match" ? 1 : 2)")
        } else {
            let reason = [
                "missing": "claude-login-missing",
                "malformed": "claude-login-unparseable",
                "unmapped": "claude-login-unmapped",
                "bindings": "claude-bindings-unavailable",
            ][mode]
            #expect(row.verdict == .unverified && row.reason == reason)
        }
        for args in [["--json"], []] {
            let output = try f.output(["--thread", "thread"] + args)
            #expect(!output.contains("@example.com") && !output.contains(f.root.path) && !output.contains(secretMarker))
        }
    }

    @Test(arguments: ["managed", "default", "system", "missing", "invalid", "outside", "home-link", "exact"])
    func `grok instance home compares managed and system homes safely`(_ mode: String) throws {
        let f = try Fixture(mode: mode); defer { f.remove() }
        let id = UUID(), home = mode == "outside" ? URL(fileURLWithPath: f.root.path + "jamin/managed")
            : mode == "exact" ? f.root : f.root.appendingPathComponent("managed")
        if mode != "outside" { try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true) }
        let link = f.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: home)
        let account = ManagedGrokAccount(
            id: id,
            email: "person@example.com",
            managedHomePath: home.path,
            createdAt: 0,
            updatedAt: 0,
            lastAuthenticatedAt: nil)
        try FileManagedGrokAccountStore(fileURL: f.environment.paths.managedGrokAccounts)
            .storeAccounts(.init(version: 1, accounts: [account]))
        try f.provider(
            "grok",
            source: mode == "system" ? "grok-system" : "grok-managed",
            sourceID: mode == "system" ? "live" : id.uuidString,
            home: mode == "invalid" ? "relative" : mode == "outside" ? home.path
                : ["default", "system", "missing"].contains(mode) ? "" : link.path)
        if mode == "missing" { try FileManager.default.removeItem(at: f.environment.paths.managedGrokAccounts) }
        let row = try #require(f.document().runs.first)
        #expect(row.verdict == (["missing", "invalid"].contains(mode) ? .unverified
                : mode == "default" ? .mismatch : .match))
        if mode == "missing" { #expect(row.reason == "expected-identity-unknown") }
        if mode == "invalid" { #expect(row.reason == "instance-home-invalid") }
        if row.verdict != .unverified { #expect(row.reason == "current-home") }
        if let seen = row.seenId {
            #expect(seen == (mode == "outside" ? "…/managed" : mode == "exact" ? "~"
                    : ["managed", "home-link"].contains(mode) ? "~/managed" : "~/.grok"))
        }
        #expect(try !f.output(["--thread", "thread"]).contains(f.root.path))
    }

    @Test func `verify never writes T3 files`() throws {
        let f = try Fixture(); defer { f.remove() }
        let urls = [f.database, f.environment.t3UserData.appendingPathComponent("settings.json")]
        let bytes = try urls.map { try Data(contentsOf: $0) }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let dates = try urls.map { try $0.resourceValues(forKeys: keys).contentModificationDate }
        let files = try FileManager.default.contentsOfDirectory(atPath: f.environment.t3UserData.path).sorted()
        #expect(try f.document().runs.first?.verdict == .match)
        #expect(try urls.map { try Data(contentsOf: $0) } == bytes)
        #expect(try urls.map { try $0.resourceValues(forKeys: keys).contentModificationDate } == dates)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.environment.t3UserData.path).sorted()
            == files)
    }

    @Test func `verify text and json pass redaction and validate thread arguments`() throws {
        let f = try Fixture(creator: "/home/fixture/private person@example.com"); defer { f.remove() }
        let output = try f.output(["--thread", "thread", "--json", "--pretty"])
        #expect(["person@example.com", "/home/fixture", f.root.path].allSatisfy { !output.contains($0) })
        #expect(try f.output(["--thread", "thread"])
            == "#1 run instance expected=codex-1 seen=~/private [redacted-email] MISMATCH")
        for args in [[], ["--thread", ""], ["--thread", " "], ["--thread", "thread", "extra"]] {
            #expect(throws: (any Error).self) { try f.output(args) }
        }
        for (value, seen) in [
            (f.root.path, "~"),
            (f.root.path + "/child", "~/child"),
            (f.root.path + "jamin/child", f.root.path + "jamin/child"),
            ("id:" + f.root.path, "id:" + f.root.path),
            (f.root.path + "/again" + f.root.path, "~/again" + f.root.path),
        ] {
            try f.write(["type": "session_meta", "payload": ["creator_account_id": value]], to: f.rollout)
            #expect(try f.document().runs.first?.seenId == AgentBarRedaction.scrub(seen))
        }
    }
}

private struct Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let environment: T3VerifyEnvironment
    let database: URL, rollout: URL, metadata: URL
    init(mode: String = "", creator: String = "workspace-one", archived: Bool = false, system: Bool = false) throws {
        let t3 = self.root.appendingPathComponent("t3"), home = self.root.appendingPathComponent("codexhome")
        let userHome = mode == "home-link" ? self.root.appendingPathComponent("user-home") : self.root
        if mode == "home-link" {
            try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: userHome, withDestinationURL: self.root)
        }
        self.environment = T3VerifyEnvironment(
            t3UserData: t3,
            configURL: self.root.appendingPathComponent("config.json"),
            paths: AgentBarStatePaths(root: self.root.appendingPathComponent("state")),
            homes: AgentBarHomes(baseEnvironment: ["CODEX_HOME": home.path], userHome: userHome),
            auditURL: self.root.appendingPathComponent("injected-audit.jsonl"))
        self.database = self.environment.t3UserData.appendingPathComponent("statev2.sqlite")
        self.metadata = self.environment.paths.root.appendingPathComponent("managed-codex-accounts.json")
        self.rollout = self.root.appendingPathComponent(
            "codexhome/\(archived ? "archived_sessions" : "sessions/2026/10/30")/rollout-fixture-session-one.jsonl")
        for url in [self.database, self.rollout] {
            let parent = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        let accounts = try (1...2).map { index in
            let json = #"{"id":"\#(UUID())","email":"person@example.com","providerAccountID":"personal","#
                + #""workspaceAccountID":"workspace-\#(index == 1 ? "one" : "two")","#
                + #""managedHomePath":"\#(self.root.path)","#
                + #""createdAt":0,"updatedAt":0}"#
            return try JSONDecoder().decode(ManagedCodexAccount.self, from: Data(json.utf8))
        }
        try FileManagedCodexAccountStore(fileURL: self.metadata).storeAccounts(.init(version: 3, accounts: accounts))
        let provider = ["opencode": "opencodego", "claudeAgent": "claude", "grok": "grok"][mode] ?? "codex"
        let mappings = accounts.enumerated().map { index, account in
            let kind = provider == "codex" ? (system && index == 0 ? "codex-system" : "codex-managed")
                : ["claude": "claude-code", "grok": "grok-system"][provider] ?? "opencodego-ambient"
            let id = system && index == 0 || provider != "codex" ? "live" : account.id.uuidString
            let source = ["kind": kind, "id": id]
            return ["accountKey": "codex-\(index + 1)", "provider": provider, "source": source] as [String: Any]
        }
        let target = mode == "follows" ? ["followsLogin": "codex"]
            : ["accountKey": mode == "account" ? "codex-9" : "codex-1"]
        try self.write(["accounts": mappings, "t3Instances": ["instance": target]], to: self.environment.configURL)
        let driver = mode == "driver" ? "opencode" : ["opencode", "claudeAgent", "grok"].contains(mode) ? mode : "codex"
        try self.write(
            ["providerInstances": ["instance": ["driver": driver]]],
            to: t3.appendingPathComponent("settings.json"))
        try self.write(["type": "session_meta", "payload": ["creator_account_id": creator]], to: self.rollout)
        try self.sql("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE orchestration_v2_projection_runs
        (run_id TEXT, ordinal INTEGER, provider TEXT, provider_instance_id TEXT, requested_at TEXT,
         provider_thread_id TEXT, thread_id TEXT);
        CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, payload_json TEXT);
        INSERT INTO orchestration_v2_projection_runs VALUES
        ('run',1,'\(provider)','\(mode == "unmapped" ? "other" : "instance")','2026-10-30T12:00:00.123Z','pt','thread');
        INSERT INTO orchestration_v2_projection_provider_threads VALUES
        ('pt','{"nativeThreadRef":{"nativeId":"\(mode == "bad-session" ? "../bad" : "session-one")"}}');
        """)
    }

    func record(
        _ second: Int,
        key: String = "codex-1",
        result: SwitchAuditResult = .ok,
        provider: AccountProvider = .codex,
        scope: SwitchScope = .machine,
        applied: Bool = true) -> SwitchAuditRecord
    {
        SwitchAuditRecord(
            ts: ISO8601DateFormatter().date(from: "2026-10-30T12:00:00Z")!.addingTimeInterval(Double(second)),
            machine: MachineID(rawValue: "fixture")!,
            actor: .init(kind: .cli),
            surface: .cli,
            action: result == .ok ? .switch : .postCheck,
            scope: scope,
            scopeSource: .default,
            applied: applied,
            provider: provider,
            to: AccountKey(rawValue: key),
            result: result)
    }

    func audit(_ records: [SwitchAuditRecord], archive: Int = 0) throws {
        let url = archive == 0 ? self.environment.auditURL
            : self.environment.auditURL.appendingPathExtension(String(archive))
        try records.reduce(into: Data("bad line\n".utf8)) {
            $0 += try AgentBarJSON.encoder().encode($1) + Data([10])
        }.write(to: url)
    }

    func provider(_ driver: String, source: String, sourceID: String, home: String = "") throws {
        let provider = driver == "claudeAgent" ? "claude" : "grok"
        let mappings = (1...2).map { index in
            [
                "accountKey": "\(provider)-\(index)",
                "provider": provider,
                "source": ["kind": source, "id": provider == "claude" ? String(index) : sourceID],
            ] as [String: Any]
        }
        try self.write(
            ["accounts": mappings, "t3Instances": ["instance": ["accountKey": "\(provider)-1"]]],
            to: self.environment.configURL)
        try self.write(
            ["providerInstances": ["instance": ["driver": driver, "homePath": home]]],
            to: self.environment.t3UserData.appendingPathComponent("settings.json"))
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }
    func write(_ json: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: json).write(to: url)
    }

    func sql(_ sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(self.database.path, &db) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
    }

    func output(_ args: [String]) throws -> String {
        let call = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["t3", "verify"] + args)
        let thread = try T3VerifyOptions.requestedThread(call.parsedValues)
        return CodexBarCLI.t3VerifyOutput(
            thread: thread,
            environment: self.environment,
            output: CLIOutputPreferences.from(argv: args))
    }

    func document(thread: String = "thread") throws -> T3VerifyDocument {
        try JSONDecoder().decode(T3VerifyDocument.self, from: Data(self.output(["--thread", thread, "--json"]).utf8))
    }
}
