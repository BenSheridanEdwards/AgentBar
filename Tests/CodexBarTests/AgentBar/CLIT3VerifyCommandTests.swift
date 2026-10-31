import AgentBarBridge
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
        ("missing", "t3-db-missing"), ("schema", "t3-schema-unsupported"),
        ("unknown", "thread-not-found"), ("corrupt", "t3-db-unreadable"),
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
        ("unmapped", "instance-not-mapped"), ("rollout", "rollout-missing"), ("opencode", "label-only"),
        ("follows", "follows-login-pending"), ("claudeAgent", "provider-check-pending"),
        ("grok", "provider-check-pending"), ("system", "system-login-not-compared"),
        ("bad-session", "bad-session-id"), ("malformed", "rollout-unparseable"),
        ("settings", "instance-settings-missing"), ("driver", "driver-provider-mismatch"),
        ("account", "account-not-configured"), ("identity", "expected-identity-unknown"),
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
    }
}

private struct Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let environment: T3VerifyEnvironment
    let database: URL, rollout: URL, metadata: URL
    init(mode: String = "", creator: String = "workspace-one", archived: Bool = false, system: Bool = false) throws {
        let t3 = self.root.appendingPathComponent("t3"), home = self.root.appendingPathComponent("codexhome")
        self.environment = T3VerifyEnvironment(
            t3UserData: t3,
            configURL: self.root.appendingPathComponent("config.json"),
            paths: AgentBarStatePaths(root: self.root.appendingPathComponent("state")),
            homes: AgentBarHomes(baseEnvironment: ["CODEX_HOME": home.path], userHome: self.root))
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
        let call = try Program(descriptors: CodexBarCLI.commandDescriptors()).resolve(argv: ["t3", "verify"] + args)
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
