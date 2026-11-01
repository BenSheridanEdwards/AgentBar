import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite3
#endif

struct T3Run {
    let runId: String, ordinal: Int, provider: String?, instanceId: String?, requestedAt: Date?,
        nativeSessionId: String?
}

enum T3ReadResult { case runs([T3Run]), unavailable(String) }
enum T3InstanceSettings {
    static func load(_ url: URL) -> [String: [String: String]]? {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let instances = json["providerInstances"] as? [String: [String: Any]] else { return nil }
        return instances.mapValues { $0.compactMapValues { $0 as? String } }
    }
}

enum T3StateReader {
    static func read(_ url: URL, thread: String, immutable: Bool = false) -> T3ReadResult {
        guard FileManager.default.fileExists(atPath: url.path) else { return .unavailable("t3-db-missing") }
        var db: OpaquePointer?, stmt: OpaquePointer?
        // Avoid creating WAL sidecars when reading a checkpointed database.
        let immutable = immutable || !FileManager.default.fileExists(atPath: url.path + "-wal")
        let real = realpath(url.deletingLastPathComponent().path, nil); defer { free(real) } // NOFOLLOW rejects /var
        let file = real.map { URL(filePath: String(cString: $0)).appending(path: url.lastPathComponent) } ?? url
        let uri = file.absoluteString + "?mode=ro" + (immutable ? "&immutable=1" : "")
        let opened = sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOFOLLOW, nil)
        defer { sqlite3_finalize(stmt); sqlite3_close(db) }
        func failure(_ code: Int32, reason: String) -> T3ReadResult {
            if !immutable, [SQLITE_CANTOPEN, SQLITE_READONLY, SQLITE_BUSY].contains(code & 0xFF) {
                return self.read(url, thread: thread, immutable: true)
            }
            return .unavailable([SQLITE_NOTADB, SQLITE_CORRUPT].contains(code & 0xFF) ? "t3-db-unreadable" : reason)
        }
        guard opened == SQLITE_OK else { return failure(opened, reason: "t3-db-unreadable") }
        sqlite3_busy_timeout(db, 250)
        let sql = """
        SELECT r.run_id, r.ordinal, r.provider, r.provider_instance_id, r.requested_at, pt.payload_json
        FROM orchestration_v2_projection_runs r
        LEFT JOIN orchestration_v2_projection_provider_threads pt ON pt.provider_thread_id = r.provider_thread_id
        WHERE r.thread_id = ?1 ORDER BY r.ordinal LIMIT 1000
        """
        let prepared = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepared == SQLITE_OK else { return failure(prepared, reason: "t3-schema-unsupported") }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let bound = thread.withCString { sqlite3_bind_text(stmt, 1, $0, -1, transient) }
        guard bound == SQLITE_OK else { return .unavailable("t3-db-unreadable") }
        func column(_ index: Int32) -> String? { sqlite3_column_text(stmt, index).map { String(cString: $0) } }
        var runs: [T3Run] = [], step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            let json = column(5).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            let timestamp = column(4) ?? ""
            let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp))
                ?? (try? Date.ISO8601FormatStyle().parse(timestamp))
            let session = (json?["nativeThreadRef"] as? [String: Any])?["nativeId"] as? String
            runs.append(T3Run(
                runId: column(0) ?? "",
                ordinal: Int(sqlite3_column_int64(stmt, 1)),
                provider: column(2),
                instanceId: column(3),
                requestedAt: date,
                nativeSessionId: session))
            step = sqlite3_step(stmt)
        }
        guard step == SQLITE_DONE else { return failure(step, reason: "t3-db-unreadable") }
        return runs.isEmpty ? .unavailable("thread-not-found") : .runs(runs)
    }
}
