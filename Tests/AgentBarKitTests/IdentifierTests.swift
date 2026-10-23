import AgentBarKit
import Foundation
import Testing

struct IdentifierTests {
    @Test(arguments: ["codex-1", "a", "0", "a-", String(repeating: "a", count: 32)])
    func `account keys validate and encode as strings`(_ raw: String) throws {
        let value = try AccountKey(validating: raw)
        #expect(value.rawValue == raw)
        #expect(value.description == raw)
        #expect(AccountKey(rawValue: raw) == value)
        let encoded = try AgentBarJSON.encoder().encode(value)
        #expect(String(decoding: encoded, as: UTF8.self) == "\"\(raw)\"")
        #expect(try AgentBarJSON.decoder().decode(AccountKey.self, from: encoded) == value)
    }

    @Test(arguments: ["", "-x", "Codex-1", "codex_1", String(repeating: "a", count: 33), "codex 1", "ｃodex"])
    func `invalid account keys fail all entry points`(_ raw: String) throws {
        #expect(AccountKey(rawValue: raw) == nil)
        #expect(throws: IdentifierError.self) { try AccountKey(validating: raw) }
        let encoded = try AgentBarJSON.encoder().encode(raw)
        do {
            _ = try AgentBarJSON.decoder().decode(AccountKey.self, from: encoded)
            Issue.record("Expected invalid identifier decoding to fail")
        } catch DecodingError.dataCorrupted {
            // Invalid strings must report data corruption, rather than silently constructing an invalid key.
        }
    }

    @Test(arguments: ["mini", "studio", String(repeating: "x", count: 32)])
    func `machine identifiers share the validated string format`(_ raw: String) throws {
        let value = try MachineID(validating: raw)
        #expect(MachineID(rawValue: raw) == value)
        let encoded = try AgentBarJSON.encoder().encode(value)
        #expect(String(decoding: encoded, as: UTF8.self) == "\"\(raw)\"")
        #expect(try AgentBarJSON.decoder().decode(MachineID.self, from: encoded) == value)
    }

    @Test(arguments: ["", "-x", "Mini", "mini_studio", String(repeating: "x", count: 33), "mini studio", "ｍini"])
    func `invalid machine identifiers cannot decode`(_ raw: String) throws {
        #expect(MachineID(rawValue: raw) == nil)
        #expect(throws: IdentifierError.self) { try MachineID(validating: raw) }
        let encoded = try AgentBarJSON.encoder().encode(raw)
        do {
            _ = try AgentBarJSON.decoder().decode(MachineID.self, from: encoded)
            Issue.record("Expected invalid machine identifier decoding to fail")
        } catch DecodingError.dataCorrupted {}
    }

    @Test
    func `identifier validation reports stable errors`() {
        #expect(throws: IdentifierError.empty) { try AccountKey(validating: "") }
        #expect(throws: IdentifierError.tooLong(max: 32)) {
            try AccountKey(validating: String(repeating: "a", count: 33))
        }
        #expect(throws: IdentifierError.invalidCharacters) { try AccountKey(validating: "Bad") }
        #expect(throws: IdentifierError.empty) { try MachineID(validating: "") }
        #expect(throws: IdentifierError.tooLong(max: 32)) {
            try MachineID(validating: String(repeating: "a", count: 33))
        }
        #expect(throws: IdentifierError.invalidCharacters) { try MachineID(validating: "Bad") }
    }

    @Test
    func `account keys compare lexically and form JSON object keys`() throws {
        #expect([key("b"), key("a")].sorted() == [key("a"), key("b")])
        let dictionary = [key("codex-1"): 1, key("codex-2"): 2]
        let encoded = try AgentBarJSON.encoder().encode(dictionary)
        #expect(String(decoding: encoded, as: UTF8.self) == #"{"codex-1":1,"codex-2":2}"#)
        #expect(try AgentBarJSON.decoder().decode([AccountKey: Int].self, from: encoded) == dictionary)
        #expect(throws: DecodingError.self) {
            try AgentBarJSON.decoder().decode([AccountKey: Int].self, from: Data(#"{"Invalid":1}"#.utf8))
        }
    }
}
