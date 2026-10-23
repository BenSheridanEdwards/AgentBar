import Foundation
import Testing
@testable import AgentBarKit

struct APITokenRecordCodingTests {
    static let hex = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    @Test
    func `digest hex round trips as a canonical sha256 string`() throws {
        let digest = try #require(APITokenDigest(hex: Self.hex.uppercased()))
        #expect(digest.bytes.count == 32)
        #expect(digest.bytes.prefix(8) == [0x01, 0x23, 0x45, 0x67, 0x89, 0xAB, 0xCD, 0xEF])
        let encoded = try AgentBarJSON.encoder().encode(digest)
        #expect(String(bytes: encoded, encoding: .utf8) == "\"sha256:\(Self.hex)\"")
        #expect(try AgentBarJSON.decoder().decode(APITokenDigest.self, from: encoded) == digest)
        #expect(APITokenDigest(bytes: digest.bytes) == digest)
    }

    @Test(arguments: [0, 31, 33, 64])
    func `digest bytes require exactly thirty two bytes`(count: Int) {
        #expect(APITokenDigest(bytes: Array(repeating: 0, count: count)) == nil)
    }

    @Test(arguments: [
        "", String(repeating: "a", count: 63), String(repeating: "a", count: 65),
        String(repeating: "z", count: 64), String(repeating: "０", count: 64),
        "+1" + String(repeating: "a", count: 62), " " + String(repeating: "a", count: 63),
    ])
    func `malformed hex is rejected by initializers and decoding`(hex: String) throws {
        #expect(APITokenDigest(hex: hex) == nil)
        let data = try AgentBarJSON.encoder().encode("sha256:" + hex)
        #expect(throws: DecodingError.self) {
            try AgentBarJSON.decoder().decode(APITokenDigest.self, from: data)
        }
    }

    @Test(arguments: ["", "SHA256:", "sha512:"])
    func `digest decoding requires the sha256 wire prefix`(prefix: String) throws {
        let data = try AgentBarJSON.encoder().encode(prefix + Self.hex)
        #expect(throws: DecodingError.self) {
            try AgentBarJSON.decoder().decode(APITokenDigest.self, from: data)
        }
    }

    @Test(arguments: [false, true])
    func `records round trip names scopes and optional expiry`(expiring: Bool) throws {
        let digest = try #require(APITokenDigest(hex: Self.hex))
        let record = APITokenRecord(
            name: "fleet",
            digest: digest,
            scopes: [.read, .agentsWrite],
            createdAt: Fixtures.now,
            expiresAt: expiring ? Fixtures.now.addingTimeInterval(60) : nil)
        let data = try AgentBarJSON.encoder().encode(record)
        #expect(try AgentBarJSON.decoder().decode(APITokenRecord.self, from: data) == record)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["digest"] as? String == "sha256:" + Self.hex)
        #expect((object["expiresAt"] != nil) == expiring)
        let store: any APITokenStore = InMemoryAPITokenStore(records: [record])
        #expect(try store.loadRecords() == [record])
    }

    @Test
    func `unknown scopes fail token record decoding`() throws {
        let data = Data("""
        {"name":"fleet","digest":"sha256:\(Self.hex)","scopes":["read","administrator"],
         "createdAt":"2026-10-23T14:02:00Z"}
        """.utf8)
        #expect(throws: DecodingError.self) {
            try AgentBarJSON.decoder().decode(APITokenRecord.self, from: data)
        }
    }

    @Test
    func `API scopes sort by their stable wire names`() {
        #expect(APIScope.allCases.sorted().map(\.rawValue) == ["accounts:switch", "agents:write", "peer", "read"])
    }
}
