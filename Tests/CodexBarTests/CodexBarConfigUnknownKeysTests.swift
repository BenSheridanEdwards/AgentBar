import Foundation
import Testing
@testable import CodexBarCore

struct CodexBarConfigUnknownKeysTests {
    @Test
    func `load save and reload preserve fork keys and providers`() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"))
        let config = CodexBarConfig(providers: UsageProvider.allCases.map {
            ProviderConfig(id: $0.instanceID, enabled: false)
        })
        var fields = try OpaqueConfigJSON.objectValues(in: store.encodedData(for: config))
        let forkFields = try OpaqueConfigJSON.objectValues(in: Self.forkFixture)
        fields.merge(forkFields) { _, new in new }
        let original = try OpaqueConfigJSON.objectData(fields)
        try store.saveEncodedData(original)

        let loaded = try #require(try store.load())
        try store.save(loaded)
        let saved = try Data(contentsOf: store.fileURL)
        #expect(try JSONSerialization.jsonObject(with: saved) as? NSDictionary
            == JSONSerialization.jsonObject(with: original) as? NSDictionary)
        let reloaded = try #require(try store.load())
        let reencoded = try OpaqueConfigJSON.objectValues(in: reloaded.encodedData())
        for (key, value) in forkFields {
            #expect(reencoded[key] == value)
        }
    }

    @Test
    func `opaque top level values retain exact numeric tokens and nulls`() throws {
        let raw = Data(#"""
        {"version":1,"providers":[],"future":{"values":[null,true,false,
        9223372036854775807,18446744073709551615,1e400,1e-400,-0,1.0000000000000000001,
        0.123456789012345678901234567890123456789],"text":"escaped \" } ] \\ slash"},"null":null}
        """#.utf8)
        let original = try OpaqueConfigJSON.objectValues(in: raw)
        let future = try #require(original["future"])
        #expect(!OpaqueConfigJSON.hasExactIntegerTokens(in: future))
        #expect(OpaqueConfigJSON.hasExactIntegerTokens(in: Data("[9223372036854775807]".utf8)))

        let config = try CodexBarConfig.decode(from: raw).normalized()
        let encoded = try config.encodedData()
        let saved = try OpaqueConfigJSON.objectValues(in: encoded)
        #expect(saved["future"] == future)
        #expect(saved["null"] == Data("null".utf8))
        #expect(try OpaqueConfigJSON.objectValues(in: CodexBarConfig.decode(from: encoded).encodedData())["future"]
            == future)
        #expect(throws: (any Error).self) { try JSONEncoder().encode(config) }
    }

    @Test
    func `generic Codable preserves nonnumeric unknown fields and refuses numeric coercion`() throws {
        let raw = Data(#"{"version":1,"providers":[],"future":{"value":[true,null,"text"]}}"#.utf8)
        let config = try JSONDecoder().decode(CodexBarConfig.self, from: raw)
        #expect(try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? NSDictionary
            == JSONSerialization.jsonObject(with: raw) as? NSDictionary)
        let numeric = Data(#"{"version":1,"providers":[],"future":1.0000000000000000001}"#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(CodexBarConfig.self, from: numeric) }
        let exact = try CodexBarConfig.decode(from: numeric)
        #expect(try OpaqueConfigJSON.objectValues(in: exact.encodedData())["future"]
            == Data("1.0000000000000000001".utf8))
    }

    @Test(arguments: [nil, "file", "keychain", "invalid"] as [String?])
    func `secret storage defaults safely and only persists keychain`(_ rawValue: String?) throws {
        var fields = ["version": Data("1".utf8), "providers": Data("[]".utf8)]
        if let rawValue { fields["secretStorage"] = try JSONEncoder().encode(rawValue) }
        let config = try CodexBarConfig.decode(from: OpaqueConfigJSON.objectData(fields))
        #expect(config.secretStorage == (rawValue == "keychain" ? .keychain : .file))
        #expect(config.loadIssues.isEmpty == (rawValue != "invalid"))
        let encoded = try OpaqueConfigJSON.objectValues(in: config.encodedData())
        #expect(encoded["secretStorage"] == (rawValue == "keychain" ? Data(#""keychain""#.utf8) : nil))
    }

    @Test(arguments: ["null", "12", "false", "{}", "[]"])
    func `malformed secret storage values become file with a load issue`(_ rawValue: String) throws {
        let data = Data("{\"version\":1,\"providers\":[],\"secretStorage\":\(rawValue)}".utf8)
        let config = try CodexBarConfig.decode(from: data)
        #expect(config.secretStorage == .file)
        #expect(config.loadIssues.count == 1)
        #expect(config.loadIssues[0].contains("secretStorage"))
    }

    @Test
    func `file secret storage leaves legacy config bytes unchanged`() throws {
        let config = CodexBarConfig(providers: [])
        let expected = Data(#"{"providers":[],"version":1}"#.utf8)
        #expect(try config.encodedData(pretty: false) == expected)
        #expect(try CodexBarConfig(providers: [], secretStorage: .file).encodedData(pretty: false) == expected)
    }

    @Test
    func `config dumps redact opaque top level values without changing persistence`() throws {
        let raw = Data(#"""
        {"version":1,"providers":[],"future":{"secret":"fixture-secret","number":1e400},
        "machine":{"id":"fixture-machine"}}
        """#.utf8)
        let config = try CodexBarConfig.decode(from: raw)
        let redacted = try #require(String(data: config.sanitizedForDump().encodedData(), encoding: .utf8))
        #expect(!redacted.contains("fixture-secret"))
        #expect(!redacted.contains("fixture-machine"))
        #expect(!redacted.contains("1e400"))
        #expect(redacted.contains("[REDACTED]"))
        #expect(try OpaqueConfigJSON
            .objectValues(in: config.sanitizedForDump(showSecrets: true).encodedData(pretty: false))
            == OpaqueConfigJSON.objectValues(in: raw))
        #expect(try OpaqueConfigJSON.objectValues(in: config.encodedData(pretty: false))
            == OpaqueConfigJSON.objectValues(in: raw))
    }

    @Test
    func `raw config update reloads under the shared lock and preserves untouched values`() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"))
        let original = Data(
            #"{"providers":[{"id":"future","number":1e400}],"version":1,"future":1.0000000000000000001}"#
                .utf8)
        try store.saveEncodedData(original)
        try store.updateRawJSON { $0["machine"] = Data(#"{"id":"fixture-machine"}"#.utf8) }
        try store.updateRawJSON { $0["accounts"] = Data("[]".utf8) }
        let saved = try OpaqueConfigJSON.objectValues(in: Data(contentsOf: store.fileURL))
        for (key, value) in try OpaqueConfigJSON.objectValues(in: original) {
            #expect(saved[key] == value)
        }
        #expect(saved["machine"] == Data(#"{"id":"fixture-machine"}"#.utf8))
        #expect(saved["accounts"] == Data("[]".utf8))
        let permissions = try FileManager.default
            .attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
    }

    @Test(arguments: ["1,\"injected\":true", "{", "undefined"])
    func `raw config update rejects invalid values without publishing`(_ invalid: String) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"))
        let original = Data(#"{"version":1,"providers":[]}"#.utf8)
        try store.saveEncodedData(original)
        #expect(throws: (any Error).self) {
            try store.updateRawJSON { $0["future"] = Data(invalid.utf8) }
        }
        #expect(try Data(contentsOf: store.fileURL) == original)
    }

    @Test(arguments: [nil, " \n\t"] as [String?])
    func `raw config update initializes missing and blank files as shared config`(_ initial: String?) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"))
        if let initial { try store.saveEncodedData(Data(initial.utf8)) }

        try store.updateRawJSON { $0["machine"] = Data(#"{"id":"fixture-machine"}"#.utf8) }

        let saved = try OpaqueConfigJSON.objectValues(in: Data(contentsOf: store.fileURL))
        #expect(saved["version"] == Data("1".utf8))
        #expect(saved["providers"] == Data("[]".utf8))
        #expect(saved["machine"] == Data(#"{"id":"fixture-machine"}"#.utf8))
        let loaded = try #require(try store.load())
        #expect(loaded.version == CodexBarConfig.currentVersion)
        #expect(try OpaqueConfigJSON.objectValues(in: loaded.encodedData())["machine"] == saved["machine"])
    }

    private static let forkFixture = Data(#"""
    {
      "machine":{"id":"fixture-machine","displayName":"Fixture machine"},
      "accounts":[{"accountKey":"codex-1","provider":"codex","label":"Codex 1",
        "source":{"kind":"codex-managed","id":"00000000-0000-4000-8000-000000000001"}}],
      "accountPolicy":{"switchFloorPercent":25,"switching":{"defaultScope":{"codex":"agent"}}},
      "serve":{"bind":"tailscale","port":8765,"webUI":false},
      "peers":[{"machine":"fixture-peer","baseURL":"http://100.101.102.103:8765"}]
    }
    """#.utf8)
}
