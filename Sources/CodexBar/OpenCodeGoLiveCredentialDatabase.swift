import CodexBarCore
import Darwin
import Foundation
import SQLite3

/// OpenCode 2.x imports auth.json once, then reads credential.value in opencode.db.
/// SQLite's own transaction is the atomic replacement boundary; never rename a running CLI's database.
struct OpenCodeGoLiveCredentialDatabase {
    let databaseURL: URL

    func currentKey() throws -> String? {
        try self.withDatabase(writable: false) { database in
            let rows = try self.rows(database)
            guard rows.count <= 1 else { throw self.ambiguous }
            guard let row = rows.first else { return "" }
            let value = try JSONSerialization.jsonObject(with: Data(row.value.utf8)) as? [String: Any]
            return value?["type"] as? String == "key" ? value?["key"] as? String ?? "" : ""
        }
    }

    /// False means a legacy installation, whose auth.json remains authoritative.
    func promote(key: String) throws -> Bool {
        try self.withDatabase(writable: true) { database in
            try self.execute(database, sql: "BEGIN IMMEDIATE")
            defer { try? self.execute(database, sql: "ROLLBACK") }
            let rows = try self.rows(database)
            guard rows.count <= 1 else { throw self.ambiguous }
            // Preserve every displaced Go row before mutation. Unrelated integrations are never written.
            let backup = try JSONEncoder().encode(rows)
            try AppLiveCredentialFile.backup(backup, beside: self.databaseURL)
            let data = try JSONSerialization.data(withJSONObject: ["type": "key", "key": key], options: [.sortedKeys])
            guard let value = String(data: data, encoding: .utf8) else { throw self.unavailable }
            let now = String(Int64(Date().timeIntervalSince1970 * 1000))
            if let row = rows.first {
                try self.execute(
                    database,
                    sql: "UPDATE credential SET value=?, time_updated=? WHERE id=? AND integration_id='opencode-go'",
                    bindings: [value, now, row.id])
            } else {
                try self.execute(
                    database,
                    sql: """
                    INSERT INTO credential (id, integration_id, label, value, time_created, time_updated)
                    VALUES (?, 'opencode-go', 'API key', ?, ?, ?)
                    """,
                    bindings: ["cred_" + UUID().uuidString.replacingOccurrences(of: "-", with: ""), value, now, now])
            }
            try self.execute(database, sql: "COMMIT")
            return true
        } ?? false
    }

    private struct Row: Codable {
        let id: String
        let value: String
        let label: String
        let timeCreated: Int64
        let timeUpdated: Int64
    }

    private func rows(_ database: OpaquePointer) throws -> [Row] {
        let statement = try self.prepare(database, sql: """
        SELECT id, value, label, time_created, time_updated FROM credential WHERE integration_id='opencode-go'
        """)
        defer { sqlite3_finalize(statement) }
        var rows: [Row] = []
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            guard let id = sqlite3_column_text(statement, 0), let value = sqlite3_column_text(statement, 1),
                  let label = sqlite3_column_text(statement, 2) else { throw self.unavailable }
            rows.append(Row(
                id: String(cString: id),
                value: String(cString: value),
                label: String(cString: label),
                timeCreated: sqlite3_column_int64(statement, 3),
                timeUpdated: sqlite3_column_int64(
                    statement,
                    4)))
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw self.unavailable }
        return rows
    }

    private func withDatabase<T>(writable: Bool, _ body: (OpaquePointer) throws -> T) throws -> T? {
        guard let directory = try ManagedPrivateDirectory.open(
            self.databaseURL.deletingLastPathComponent(),
            create: false)
        else { return nil }
        defer { _ = close(directory) }
        let descriptor = openat(directory, self.databaseURL.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw self.unavailable
        }
        defer { _ = close(descriptor) }
        try ManagedPrivateDirectory.validateOwnedRegularFile(descriptor)
        var database: OpaquePointer?
        let flags = (writable ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) | SQLITE_OPEN_NOFOLLOW
        // Foundation normalizes /private/var back to /var, which SQLite NOFOLLOW rejects.
        // Use the POSIX directory path while keeping the database file itself protected by NOFOLLOW.
        guard let resolvedDirectory = realpath(self.databaseURL.deletingLastPathComponent().path, nil) else {
            throw self.unavailable
        }
        defer { free(resolvedDirectory) }
        let databasePath = String(cString: resolvedDirectory) + "/" + self.databaseURL.lastPathComponent
        guard sqlite3_open_v2(databasePath, &database, flags, nil) == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw self.unavailable
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 500)
        let statement = try self.prepare(
            database,
            sql: "SELECT 1 FROM sqlite_master WHERE type='table' AND name='credential'")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return try body(database)
    }

    private func execute(_ database: OpaquePointer, sql: String, bindings: [String] = []) throws {
        let statement = try self.prepare(database, sql: sql)
        defer { sqlite3_finalize(statement) }
        for (index, binding) in bindings.enumerated() {
            let status = binding.withCString { value in
                sqlite3_bind_text(
                    statement,
                    Int32(index + 1),
                    value,
                    -1,
                    unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            guard status == SQLITE_OK else { throw self.unavailable }
        }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw self.unavailable }
    }

    private func prepare(_ database: OpaquePointer, sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw self.unavailable
        }
        return statement
    }

    private var unavailable: AppAccountPromotionError {
        .init(message: "OpenCode CLI credential storage is unavailable or has an unsupported schema.")
    }

    private var ambiguous: AppAccountPromotionError {
        .init(message: "OpenCode has multiple Go CLI credentials. Select a single Go credential in OpenCode first.")
    }
}
