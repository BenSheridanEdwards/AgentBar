import Foundation
import Testing
@testable import AgentBarKit

struct APITokenDocumentTests {
    @Test
    func `document round trips digests scopes dates and explicit null expiry`() throws {
        let record = Self.record()
        let data = try APITokenDocument(tokens: [record]).encode()
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["schemaVersion"] as? Int == 1)
        let tokens = try #require(object["tokens"] as? [[String: Any]])
        #expect(tokens.first?["expiresAt"] is NSNull)
        #expect(tokens.first?["digest"] as? String == "sha256:" + String(repeating: "a", count: 64))
        #expect(try APITokenDocument.decode(data, allowsEmpty: false).tokens == [record])
    }

    @Test
    func `empty store document is valid but empty explicit token file is refused`() throws {
        let data = Data(#"{"schemaVersion":1,"tokens":[]}"#.utf8)
        #expect(try APITokenDocument.decode(data, allowsEmpty: true).tokens.isEmpty)
        #expect(throws: APITokenDocumentError.malformed("expected schemaVersion 1 and non-empty tokens")) {
            try APITokenDocument.decode(data, allowsEmpty: false)
        }
    }

    @Test(arguments: [true, false])
    func `duplicate record names or digests are refused`(sameName: Bool) throws {
        let records = [Self.record(), Self.record(
            name: sameName ? "fleet" : "operator", hex: sameName ? "b" : "a")]
        struct Document: Encodable {
            let schemaVersion = 1
            let tokens: [APITokenRecord]
        }
        let data = try AgentBarJSON.encoder().encode(Document(tokens: records))
        #expect(throws: APITokenDocumentError.duplicateToken(name: records[1].name)) {
            try APITokenDocument.decode(data, allowsEmpty: false)
        }
    }

    @Test(arguments: ["", " ", "Bad Name", String(repeating: "a", count: 49)])
    func `document names are bounded and use the token name alphabet`(name: String) throws {
        #expect(!APITokenDocument.isValidName(name))
        #expect(APITokenDocument.isValidName("fleet.read-1_2"))
        #expect(throws: APITokenDocumentError.self) {
            try APITokenDocument(tokens: [Self.record(name: name)]).encode()
        }
    }

    @Test
    func `document rejects unknown scopes without accepting scope aliases`() throws {
        let data = Data("""
        {"schemaVersion":1,"tokens":[{"name":"fleet","digest":"sha256:\(String(repeating: "a", count: 64))",
        "scopes":["register"],"createdAt":"2026-10-24T09:00:00Z"}]}
        """.utf8)
        #expect(throws: APITokenDocumentError.unknownScope("register")) {
            try APITokenDocument.decode(data, allowsEmpty: false)
        }
    }

    @Test
    func `documents bound bytes and record count`() throws {
        let empty = Data(#"{"schemaVersion":1,"tokens":[]}"#.utf8)
        #expect(throws: APITokenDocumentError.self) {
            try APITokenDocument.decode(empty + Data(repeating: 32, count: 65537 - empty.count), allowsEmpty: true)
        }
        struct Document: Encodable {
            let schemaVersion = 1
            let tokens: [APITokenRecord]
        }
        let records = (0..<65).map { index in
            APITokenRecord(
                name: "token-\(index)",
                digest: APITokenDigest(bytes: Array(repeating: UInt8(index), count: 32))!,
                scopes: [.read],
                createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        }
        let data = try AgentBarJSON.encoder().encode(Document(tokens: records))
        #expect(throws: APITokenDocumentError.self) {
            try APITokenDocument.decode(data, allowsEmpty: true)
        }
        #expect(throws: APITokenDocumentError.self) {
            try APITokenDocument(tokens: records).encode()
        }
    }

    @Test(arguments: [
        ("read", APIScope.read), ("register", .agentsWrite), ("switch", .accountsSwitch),
        ("agents:write", .agentsWrite), ("accounts:switch", .accountsSwitch),
    ])
    func `CLI scope aliases resolve to public wire scopes`(raw: String, scope: APIScope) {
        #expect(APITokenScopeAlias.resolve(raw) == scope)
        #expect(APITokenScopeAlias.resolve("peer") == nil)
        #expect(APITokenScopeAlias.resolve("admin") == nil)
    }

    private static func record(name: String = "fleet", hex: String = "a") -> APITokenRecord {
        APITokenRecord(
            name: name,
            digest: APITokenDigest(hex: String(repeating: hex, count: 64))!,
            scopes: [.read, .agentsWrite],
            createdAt: Date(timeIntervalSince1970: 1_792_832_400))
    }
}
