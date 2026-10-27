import AgentBarBridge
import AgentBarKit
import Foundation
import Testing

struct SwitchAuditLogTests {
    @Test
    func `rotation retains exactly three complete private archives`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("audit.jsonl")
        let records = (0..<10).map { Self.record(index: $0) }
        let maxBytes = try AgentBarJSON.encoder().encode(records[0]).count + 1
        let log = JSONLSwitchAuditLog(fileURL: url, maxBytes: maxBytes)
        for record in records {
            #expect(await log.appendReportingFailure(record))
        }

        for index in 0...3 {
            let archive = index == 0 ? url : url.appendingPathExtension(String(index))
            #expect(try Self.records(at: archive) == [records[9 - index]])
            #expect(try Self.permissions(at: archive) == 0o600)
            let text = try String(contentsOf: archive, encoding: .utf8)
            for marker in ["@", "/Users/", "sk-"] {
                #expect(!text.contains(marker))
            }
            #expect(text.hasSuffix("\n"))
        }
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("4").path))
        #expect(try Self.permissions(at: root) == 0o700)
        #expect(try Self.permissions(at: url.appendingPathExtension("lock")) == 0o600)
    }

    @Test
    func `an exact byte limit rotates only before the next append`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("audit.jsonl")
        let record = Self.record()
        let lineBytes = try AgentBarJSON.encoder().encode(record).count + 1
        let log = JSONLSwitchAuditLog(fileURL: url, maxBytes: lineBytes * 2)
        await log.append(record)
        await log.append(record)
        #expect(try Data(contentsOf: url).count == lineBytes * 2)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
        await log.append(record)
        #expect(try Self.records(at: url) == [record])
        #expect(try Self.records(at: url.appendingPathExtension("1")) == [record, record])
    }

    @Test
    func `independent concurrent writers preserve every complete line`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("audit.jsonl")
        let successes = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
            for index in 0..<8 {
                group.addTask {
                    // Eight writers serialize on one lock; a loaded CI host can exceed the production default.
                    let log = JSONLSwitchAuditLog(fileURL: url, lockTimeout: .seconds(30))
                    for offset in 0..<10 {
                        guard await log.appendReportingFailure(Self.record(index: index * 10 + offset)) else {
                            return false
                        }
                    }
                    return true
                }
            }
            var results: [Bool] = []
            for await result in group {
                results.append(result)
            }
            return results
        }
        #expect(successes.count == 8)
        #expect(!successes.contains(false))
        let records = try Self.records(at: url)
        #expect(records.count == 80)
        #expect(Set(records) == Set((0..<80).map { Self.record(index: $0) }))
    }

    @Test
    func `unsafe audit destination is refused without changing its target`() async throws {
        let root = Self.root()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("audit.jsonl")
        let target = root.appendingPathComponent("untouched")
        let original = Data("synthetic private content".utf8)
        try original.write(to: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        let failures = AuditFailureCounter()
        let log = JSONLSwitchAuditLog(fileURL: url, onFailure: { failures.increment() })
        #expect(await !log.appendReportingFailure(Self.record()))
        await log.append(Self.record())
        #expect(failures.count == 2)
        #expect(try Data(contentsOf: target) == original)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: url.path) == target.path)
    }

    @Test
    func `unsafe rotation destination preserves the current log and older history`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("audit.jsonl")
        let log = JSONLSwitchAuditLog(fileURL: url, maxBytes: 1, onFailure: {})
        await log.append(Self.record(index: 0))
        await log.append(Self.record(index: 1))
        await log.append(Self.record(index: 2))
        let target = root.appendingPathComponent("untouched")
        try Data("unchanged".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: url.appendingPathExtension("3"), withDestinationURL: target)

        #expect(await !log.appendReportingFailure(Self.record(index: 3)))
        #expect(try Self.records(at: url) == [Self.record(index: 2)])
        #expect(try Self.records(at: url.appendingPathExtension("1")) == [Self.record(index: 1)])
        #expect(try Self.records(at: url.appendingPathExtension("2")) == [Self.record(index: 0)])
        #expect(try String(contentsOf: target, encoding: .utf8) == "unchanged")
    }

    @Test
    func `encoding failure is reported without creating an audit file`() async {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("audit.jsonl")
        let failures = AuditFailureCounter()
        let log = JSONLSwitchAuditLog(fileURL: url, onFailure: { failures.increment() })
        let record = Self.record(policy: .init(toBinding: .infinity))
        #expect(await !log.appendReportingFailure(record))
        #expect(failures.count == 1)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test
    func `audit persists opaque fields and removes private warning text`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("audit.jsonl")
        let record = Self.record(warnings: [
            "uses-default-home", "person@example.invalid", "/Users/synthetic", "sk-synthetic-secret",
        ])
        await JSONLSwitchAuditLog(fileURL: url).append(record)
        #expect(try Self.records(at: url) == [record])
        let text = try String(contentsOf: url, encoding: .utf8)
        for marker in ["@", "/Users/", "sk-"] {
            #expect(!text.contains(marker))
        }
        #expect(record.warnings == ["uses-default-home"])
        #expect(text.contains("2026-10-24T00:00:00Z"))
        let expectedLine = try AgentBarJSON.encoder().encode(record) + Data([0x0A])
        #expect(try Data(contentsOf: url) == expectedLine)
    }

    @Test
    func `decoded audit warnings are validated again before persistence`() async throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("audit.jsonl")
        let recordData = try AgentBarJSON.encoder().encode(Self.record())
        var json = try #require(JSONSerialization.jsonObject(with: recordData) as? [String: Any])
        json["warnings"] = ["uses-default-home", "private@example.invalid", "/Users/synthetic", "sk-private"]
        let decoded = try AgentBarJSON.decoder().decode(
            SwitchAuditRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.warnings.count == 4)

        #expect(await JSONLSwitchAuditLog(fileURL: url).appendReportingFailure(decoded))
        #expect(try Self.records(at: url) == [Self.record(warnings: ["uses-default-home"])])
        let text = try String(contentsOf: url, encoding: .utf8)
        for marker in ["@", "/Users/", "sk-"] {
            #expect(!text.contains(marker))
        }
    }

    private static func root() -> URL {
        FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private static func records(at url: URL) throws -> [SwitchAuditRecord] {
        try Data(contentsOf: url).split(separator: 0x0A).map {
            try AgentBarJSON.decoder().decode(SwitchAuditRecord.self, from: Data($0))
        }
    }

    private static func permissions(at url: URL) throws -> Int? {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue
    }

    private static func record(
        index: Int = 0,
        policy: SwitchAuditRecord.Policy = .init(fromBinding: 22, toBinding: 40, floor: 25),
        warnings: [String] = []) -> SwitchAuditRecord
    {
        SwitchAuditRecord(
            ts: Date(timeIntervalSince1970: 1_792_800_000 + Double(index)),
            machine: MachineID(rawValue: "fixture-mac")!,
            actor: .init(kind: .agent, agentId: AgentID(rawValue: "executor")!, role: .executor),
            surface: .cli,
            action: .switch,
            scope: .agent,
            scopeSource: .default,
            applied: true,
            provider: .codex,
            from: AccountKey(rawValue: "codex-1"),
            to: AccountKey(rawValue: "codex-2"),
            policy: policy,
            lease: LeaseID(rawValue: "lse_000001"),
            result: .ok,
            warnings: warnings)
    }
}

private final class AuditFailureCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0

    var count: Int {
        self.lock.withLock { self.stored }
    }

    func increment() {
        self.lock.withLock { self.stored += 1 }
    }
}
