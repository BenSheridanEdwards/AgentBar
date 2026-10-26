import AgentBarKit
import CodexBarCore
import Foundation
import SQLite3
import Testing
@testable import CodexBar

@Suite(.serialized, CodexCredentialFixtures())
struct AgentBarOpenCodeDatabaseTests {
    @Test(arguments: ["oauth", "multiple", "unsupported", "busy"])
    func `Go refuses unsafe SQLite state without modifying credentials`(state: String) throws {
        let fixture = try OpenCodeDatabaseFixture()
        defer { fixture.close() }
        try fixture.execute(state == "unsupported"
            ? "CREATE TABLE credential (id TEXT, value TEXT)" : OpenCodeDatabaseFixture.schema)
        if state != "unsupported" {
            try fixture.insert(id: "go", type: state == "oauth" ? "oauth" : "key")
        }
        if state == "multiple" { try fixture.insert(id: "other-go") }
        if state == "busy" { try fixture.execute("BEGIN IMMEDIATE") }
        let original = try Data(contentsOf: fixture.url)
        #expect(throws: (any Error).self) {
            try OpenCodeGoLiveCredentialDatabase(databaseURL: fixture.url).promote(key: "go_target")
        }
        #expect(try Data(contentsOf: fixture.url) == original)
    }

    @Test(arguments: [false, true])
    func `Go preserves existing metadata and initializes an active key row`(existing: Bool) throws {
        let fixture = try OpenCodeDatabaseFixture()
        defer { fixture.close() }
        try fixture.execute(OpenCodeDatabaseFixture.schema)
        if existing { try fixture.insert(id: "go") }
        #expect(try OpenCodeGoLiveCredentialDatabase(databaseURL: fixture.url).promote(key: "go_target"))
        let metadata = try fixture.metadata()
        #expect(metadata.active == 1)
        #expect(metadata.connector == (existing ? "fixture-connector" : nil))
        #expect(metadata.method == (existing ? "fixture-method" : nil))
        #expect(try OpenCodeGoLiveCredentialDatabase(databaseURL: fixture.url).currentKey() == "go_target")
    }

    @Test(arguments: [false, true])
    func `Go rejects a database path replaced after descriptor validation`(replaceDirectory: Bool) throws {
        let fixture = try OpenCodeDatabaseFixture()
        defer { fixture.close() }
        try fixture.execute(OpenCodeDatabaseFixture.schema)
        try fixture.insert(id: "go")
        let url = fixture.url
        let directory = url.deletingLastPathComponent()
        let replacement = directory.appendingPathExtension("replacement")
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: true)
        let replacementFile = replacement.appendingPathComponent(url.lastPathComponent)
        try Data(contentsOf: url).write(to: replacementFile)
        let replacementHook: @Sendable () throws -> Void = {
            if replaceDirectory {
                try FileManager.default.moveItem(at: directory, to: directory.appendingPathExtension("original"))
                try FileManager.default.moveItem(at: replacement, to: directory)
            } else {
                try FileManager.default.removeItem(at: url)
                try FileManager.default.moveItem(at: replacementFile, to: url)
            }
        }
        OpenCodeGoLiveCredentialDatabase.$beforeOpenForTesting.withValue(replacementHook) {
            #expect(throws: (any Error).self) {
                try OpenCodeGoLiveCredentialDatabase(databaseURL: url).promote(key: "go_target")
            }
        }
    }
}

extension AgentBarOpenCodeDatabaseTests {
    @Test(arguments: [false, true])
    func `Go accepts additive schema migrations while preserving extension data`(existing: Bool) throws {
        let fixture = try OpenCodeDatabaseFixture()
        defer { fixture.close() }
        try fixture.execute(OpenCodeDatabaseFixture.schema)
        if existing { try fixture.insert(id: "go") }
        try fixture.execute("ALTER TABLE credential ADD COLUMN future_metadata TEXT DEFAULT 'preserved'")
        let database = OpenCodeGoLiveCredentialDatabase(databaseURL: fixture.url)
        #expect(try database.currentKey() == (existing ? "go_fixture" : ""))
        #expect(try database.promote(key: "go_target"))
        #expect(try database.currentKey() == "go_target")
        var statement: OpaquePointer?
        #expect(sqlite3_prepare_v2(
            fixture.connection, "SELECT future_metadata FROM credential", -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        #expect(sqlite3_step(statement) == SQLITE_ROW)
        #expect(sqlite3_column_text(statement, 0).map { String(cString: $0) } == "preserved")
    }

    @Test
    func `Go detection reports a busy database without suggesting repair`() throws {
        let fixture = try OpenCodeDatabaseFixture()
        defer { fixture.close() }
        try fixture.execute(OpenCodeDatabaseFixture.schema)
        try fixture.insert(id: "go")
        try fixture.execute("BEGIN EXCLUSIVE")
        defer { try? fixture.execute("ROLLBACK") }
        do {
            _ = try OpenCodeGoLiveCredentialDatabase(databaseURL: fixture.url).currentKey()
            Issue.record("A locked database must report busy")
        } catch {
            #expect((error as? AppAccountPromotionError)?.refusal == .lockBusy)
            #expect(error.localizedDescription.contains("busy"))
        }
    }
}

private struct OpenCodeDatabaseFixture {
    let url: URL
    let connection: OpaquePointer
    static let schema = """
    CREATE TABLE credential (id TEXT PRIMARY KEY, integration_id TEXT, label TEXT NOT NULL,
    value TEXT NOT NULL, connector_id TEXT, method_id TEXT, active INTEGER,
    time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL);
    """

    init() throws {
        let directory = CodexCredentialFixtures.root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.url = directory.appendingPathComponent("opencode.db")
        var connection: OpaquePointer?
        guard sqlite3_open(self.url.path, &connection) == SQLITE_OK, let connection else { throw CancellationError() }
        self.connection = connection
    }

    func close() { sqlite3_close(self.connection) }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(self.connection, sql, nil, nil, nil) == SQLITE_OK else { throw CancellationError() }
    }

    func insert(id: String, type: String = "key") throws {
        try self.execute("""
        INSERT INTO credential VALUES ('\(id)', 'opencode-go', 'API key', '{"type":"\(type)","key":"go_fixture"}',
        'fixture-connector', 'fixture-method', 1, 1, 1)
        """)
    }

    func metadata() throws -> (active: Int64, connector: String?, method: String?) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            self.connection,
            "SELECT active, connector_id, method_id FROM credential",
            -1,
            &statement,
            nil) == SQLITE_OK else { throw CancellationError() }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw CancellationError() }
        return (
            sqlite3_column_int64(statement, 0),
            sqlite3_column_text(statement, 1).map { String(cString: $0) },
            sqlite3_column_text(statement, 2).map { String(cString: $0) })
    }
}
