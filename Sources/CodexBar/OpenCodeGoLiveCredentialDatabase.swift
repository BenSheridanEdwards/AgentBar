import CodexBarCore
import Darwin
import Foundation
import SQLite3

/// OpenCode 2.x imports auth.json once, then reads credential.value in opencode.db.
/// SQLite's own transaction is the atomic replacement boundary; never rename a running CLI's database.
struct OpenCodeGoLiveCredentialDatabase {
    let databaseURL: URL
    #if DEBUG
    @TaskLocal static var beforeOpenForTesting: (@Sendable () throws -> Void)?
    #endif

    func currentKey() throws -> String? {
        try self.withDatabase(writable: false) { database in
            let rows = try self.rows(database)
            guard rows.count <= 1 else { throw self.ambiguous }
            guard let row = rows.first else { return "" }
            let value = try JSONSerialization.jsonObject(with: Data(row.value.utf8)) as? [String: Any]
            guard value?["type"] as? String == "key" else { throw self.nonKey }
            return value?["key"] as? String ?? ""
        }
    }

    /// False means a legacy installation, whose auth.json remains authoritative.
    func promote(key: String, onCurrentKey: (String?) -> Void = { _ in }) throws -> Bool {
        try self.withDatabase(writable: true) { database in
            try self.execute(database, sql: "BEGIN IMMEDIATE")
            defer { try? self.execute(database, sql: "ROLLBACK") }
            let rows = try self.rows(database)
            guard rows.count <= 1 else { throw self.ambiguous }
            var currentKey: String?
            if let row = rows.first {
                let value = try JSONSerialization.jsonObject(with: Data(row.value.utf8)) as? [String: Any]
                guard value?["type"] as? String == "key" else { throw self.nonKey }
                currentKey = value?["key"] as? String
            }
            onCurrentKey(currentKey)
            // Preserve every displaced Go row before mutation. Unrelated integrations are never written.
            let backup = try JSONEncoder().encode(rows)
            try AppLiveCredentialFile.backup(backup, beside: self.databaseURL)
            let data = try JSONSerialization.data(
                withJSONObject: ["type": "key", "key": key],
                options: [.sortedKeys, .withoutEscapingSlashes])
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
                    INSERT INTO credential
                        (id, integration_id, label, value, connector_id, method_id, active, time_created, time_updated)
                    VALUES (?, 'opencode-go', 'API key', ?, NULL, NULL, 1, ?, ?)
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
        let active: Int64?
        let connectorID: String?
        let methodID: String?
    }

    private func rows(_ database: OpaquePointer) throws -> [Row] {
        let statement = try self.prepare(database, sql: """
        SELECT id, value, label, time_created, time_updated, active, connector_id, method_id
        FROM credential WHERE integration_id='opencode-go'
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
                    4),
                active: sqlite3_column_type(statement, 5) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, 5),
                connectorID: sqlite3_column_text(statement, 6).map { String(cString: $0) },
                methodID: sqlite3_column_text(statement, 7).map { String(cString: $0) }))
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw self.error(for: status) }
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
        #if DEBUG
        try Self.beforeOpenForTesting?()
        #endif
        guard sqlite3_open_v2(databasePath, &database, flags, nil) == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw self.unavailable
        }
        defer { sqlite3_close(database) }
        // sqlite3_open does not read credential rows. Validate the opened SQLite handle before
        // any schema/data I/O: its inode must still be the owned file we pinned with openat.
        var pinned = stat()
        var current = stat()
        var named = stat()
        var moved: Int32 = 1
        guard fstat(descriptor, &pinned) == 0,
              fstatat(directory, self.databaseURL.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0,
              pinned.st_dev == current.st_dev, pinned.st_ino == current.st_ino,
              lstat(databasePath, &named) == 0,
              pinned.st_dev == named.st_dev, pinned.st_ino == named.st_ino,
              sqlite3_file_control(database, "main", SQLITE_FCNTL_HAS_MOVED, &moved) == SQLITE_OK, moved == 0
        else {
            throw self.unavailable
        }
        sqlite3_busy_timeout(database, 500)
        let statement = try self.prepare(
            database,
            sql: "SELECT 1 FROM sqlite_master WHERE type='table' AND name='credential'")
        defer { sqlite3_finalize(statement) }
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw self.error(for: status) }
        try self.validateSchema(database)
        return try body(database)
    }

    private func validateSchema(_ database: OpaquePointer) throws {
        let statement = try self.prepare(database, sql: "PRAGMA table_info(credential)")
        defer { sqlite3_finalize(statement) }
        let expected = [
            "id": "TEXT",
            "integration_id": "TEXT",
            "label": "TEXT",
            "value": "TEXT",
            "connector_id": "TEXT",
            "method_id": "TEXT",
            "active": "INTEGER",
            "time_created": "INTEGER",
            "time_updated": "INTEGER",
        ]
        var columns: [String: String] = [:]
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            guard let name = sqlite3_column_text(statement, 1), let type = sqlite3_column_text(statement, 2) else {
                throw self.unavailable
            }
            columns[String(cString: name)] = String(cString: type).uppercased()
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw self.error(for: status) }
        guard expected.allSatisfy({ columns[$0.key] == $0.value }) else { throw self.unavailable }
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
        let status = sqlite3_step(statement)
        guard status == SQLITE_DONE else { throw self.error(for: status) }
    }

    private func prepare(_ database: OpaquePointer, sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        guard status == SQLITE_OK, let statement else {
            if let statement { sqlite3_finalize(statement) }
            throw self.error(for: status)
        }
        return statement
    }

    private func error(for status: Int32) -> AppAccountPromotionError {
        if status & 0xFF == SQLITE_BUSY || status & 0xFF == SQLITE_LOCKED {
            return .init(
                message: "OpenCode credential storage is busy. Try again after the CLI finishes writing.",
                refusal: .lockBusy)
        }
        return self.unavailable
    }

    private var unavailable: AppAccountPromotionError {
        .init(message: "OpenCode CLI credential storage is unavailable or has an unsupported schema.")
    }

    private var nonKey: AppAccountPromotionError {
        .init(message: "The live Go credential is not a key. Select a key login in OpenCode first.")
    }

    private var ambiguous: AppAccountPromotionError {
        .init(message: "OpenCode has multiple Go CLI credentials. Select a single Go credential in OpenCode first.")
    }
}
