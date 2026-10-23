import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing

struct AgentBarConfigFileTests {
    @Test
    func `load uses the same explicitly resolved config override as the upstream store`() throws {
        try Self.withFixture { root, _ in
            let url = CodexBarConfigStore.defaultURL(
                home: root,
                environment: ["AGENTBAR_CONFIG": root.appendingPathComponent("override.json").path])
            try Data(#"{"version":1,"providers":[],"machine":{"id":"fixture-mac"}}"#.utf8).write(to: url)
            let loaded = try AgentBarConfigFile.load(url: url)
            #expect(loaded.config.machine.id.rawValue == "fixture-mac")
            #expect(loaded.issues.isEmpty)
            #expect(try CodexBarConfigStore(fileURL: url).load() != nil)
        }
    }

    @Test
    func `missing and whitespace config files load defaults without writing`() throws {
        try Self.withFixture { _, url in
            let file = AgentBarConfigFile(url: url)
            #expect(try file.load().config.accountPolicy == .default)
            #expect(!FileManager.default.fileExists(atPath: url.path))
            let whitespace = Data(" \n\t\r".utf8)
            try whitespace.write(to: url)
            #expect(try file.load().config.accountPolicy == .default)
            #expect(try Data(contentsOf: url) == whitespace)
        }
    }

    @Test
    func `load repairs individual policy fields and reports their issues`() throws {
        try Self.withFixture { _, url in
            try Data(#"{"accountPolicy":{"switching":{"lockTimeoutMilliseconds":0}}}"#.utf8).write(to: url)
            let loaded = try AgentBarConfigFile.load(url: url)
            #expect(loaded.config.accountPolicy.switching.lockTimeoutMilliseconds == 25)
            #expect(loaded.issues.contains { $0.path == "accountPolicy.switching.lockTimeoutMilliseconds" })
        }
    }

    @Test(arguments: ["[]", "null", "{invalid", "true"])
    func `load refuses malformed JSON and non-object roots`(_ source: String) throws {
        try Self.withFixture { _, url in
            try Data(source.utf8).write(to: url)
            #expect(throws: (any Error).self) { try AgentBarConfigFile.load(url: url) }
        }
    }

    @Test
    func `preserving update merges only changed keys into the latest file`() throws {
        try Self.withFixture { _, url in
            let original = #"""
            {"version":1,"providers":[{"id":"future","number":1.000000000000000001}],
            "machine":{"id":"before"},"serve":{"port":8765},"peers":[null,true,9223372036854775808]}
            """#
            try Data(original.utf8).write(to: url)
            let file = AgentBarConfigFile(url: url)
            _ = try file.load()
            // A change after the read must survive the subsequent merge.
            try file.update { $0["concurrent"] = Data(#"{"kept":true}"#.utf8) }
            try file.update { values in
                values["machine"] = try JSONEncoder().encode(MachineConfig(id: MachineID(rawValue: "after")!))
                values["accounts"] = Data("[]".utf8)
            }
            let saved = try String(contentsOf: url, encoding: .utf8)
            #expect(saved.contains(#"[{"id":"future","number":1.000000000000000001}]"#))
            #expect(saved.contains("[null,true,9223372036854775808]"))
            #expect(saved.contains(#"{"port":8765}"#))
            #expect(saved.contains(#"{"kept":true}"#))
            #expect(try file.load().config.machine.id.rawValue == "after")
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        }
    }

    @Test
    func `raw update creates a missing config and supports removing a key`() throws {
        try Self.withFixture { _, url in
            let file = AgentBarConfigFile(url: url)
            try file.update { $0["machine"] = Data(#"{"id":"created"}"#.utf8) }
            #expect(try file.load().config.machine.id.rawValue == "created")
            try file.update { $0.removeValue(forKey: "machine") }
            #expect(try file.load().config.machine.id.rawValue == "local")
        }
    }

    @Test
    func `failed mutation or invalid JSON leaves the original config unchanged`() throws {
        try Self.withFixture { _, url in
            let original = Data(#"{"machine":{"id":"unchanged"}}"#.utf8)
            try original.write(to: url)
            let file = AgentBarConfigFile(url: url)
            #expect(throws: FixtureError.failed) {
                try file.update {
                    $0["machine"] = Data(#"{"id":"changed"}"#.utf8)
                    throw FixtureError.failed
                }
            }
            #expect(try Data(contentsOf: url) == original)
            #expect(throws: (any Error).self) {
                try file.update { $0["invalid"] = Data("not-json".utf8) }
            }
            #expect(try Data(contentsOf: url) == original)
        }
    }

    @Test
    func `concurrent raw updates keep every independent edit`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = AgentBarConfigFile(url: root.appendingPathComponent("config.json"))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<8 {
                group.addTask {
                    try file.update { $0["edit-\(index)"] = Data("\(index)".utf8) }
                }
            }
            try await group.waitForAll()
        }
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file.url)) as? [String: Any])
        #expect(saved.count == 10)
        #expect(saved["version"] as? Int == CodexBarConfig.currentVersion)
        #expect(saved["providers"] as? [String] == [])
        for index in 0..<8 {
            #expect(saved["edit-\(index)"] as? Int == index)
        }
    }

    private static func withFixture(_ body: (URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root, root.appendingPathComponent("config.json"))
    }
}

private enum FixtureError: Error { case failed }
