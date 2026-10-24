import Foundation

public enum APITokenDocumentError: Error, Equatable, Sendable {
    case malformed(String)
    case unknownScope(String)
    case duplicateToken(name: String)
}

public struct APITokenDocument: Sendable {
    public let tokens: [APITokenRecord]

    public init(tokens: [APITokenRecord]) {
        self.tokens = tokens
    }

    public static func isValidName(_ name: String) -> Bool {
        let bytes = name.utf8
        guard (1...48).contains(bytes.count), let first = bytes.first,
              (97...122).contains(first) || (48...57).contains(first) else { return false }
        return bytes.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 46 || $0 == 95 || $0 == 45
        }
    }

    public static func decode(_ data: Data, allowsEmpty: Bool) throws -> Self {
        guard data.count <= 65536 else { throw APITokenDocumentError.malformed("token document exceeds 64 KiB") }
        let wire: WireDocument
        do {
            wire = try AgentBarJSON.decoder().decode(WireDocument.self, from: data)
        } catch {
            // Decoder diagnostics may contain source values. Never expose them to a caller.
            throw APITokenDocumentError.malformed("invalid token records, digests or dates")
        }
        guard wire.schemaVersion == 1, allowsEmpty || !wire.tokens.isEmpty else {
            throw APITokenDocumentError.malformed("expected schemaVersion 1 and non-empty tokens")
        }
        let records = try wire.tokens.map { record in
            guard record.scopes.count <= APIScope.allCases.count,
                  record.scopes.allSatisfy({ $0.utf8.count <= 64 })
            else { throw APITokenDocumentError.malformed("invalid token scopes") }
            let scopes = try record.scopes.map { raw in
                guard let scope = APIScope(rawValue: raw) else { throw APITokenDocumentError.unknownScope(raw) }
                return scope
            }
            return APITokenRecord(
                name: record.name,
                digest: record.digest,
                scopes: Set(scopes),
                createdAt: record.createdAt,
                expiresAt: record.expiresAt)
        }
        try Self.validate(records)
        return Self(tokens: records)
    }

    public func encode() throws -> Data {
        try Self.validate(self.tokens)
        return try AgentBarJSON.encoder().encode(WireDocument(
            schemaVersion: 1, tokens: self.tokens.map(WireRecord.init)))
    }

    private static func validate(_ records: [APITokenRecord]) throws {
        guard records.count <= 64 else { throw APITokenDocumentError.malformed("too many token records") }
        var names: Set<String> = []
        var digests: Set<APITokenDigest> = []
        for record in records {
            guard !record.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw APITokenDocumentError.malformed("token names must not be empty")
            }
            guard Self.isValidName(record.name) else {
                throw APITokenDocumentError.malformed("invalid token name")
            }
            guard names.insert(record.name).inserted, digests.insert(record.digest).inserted else {
                throw APITokenDocumentError.duplicateToken(name: record.name)
            }
        }
    }

    private struct WireDocument: Codable {
        let schemaVersion: Int
        let tokens: [WireRecord]
    }

    private struct WireRecord: Codable {
        let name: String
        let digest: APITokenDigest
        let scopes: [String]
        let createdAt: Date
        let expiresAt: Date?

        init(_ record: APITokenRecord) {
            self.name = record.name
            self.digest = record.digest
            self.scopes = record.scopes.sorted().map(\.rawValue)
            self.createdAt = record.createdAt
            self.expiresAt = record.expiresAt
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(self.name, forKey: .name)
            try container.encode(self.digest, forKey: .digest)
            try container.encode(self.scopes, forKey: .scopes)
            try container.encode(self.createdAt, forKey: .createdAt)
            try container.encodeNullable(self.expiresAt, forKey: .expiresAt)
        }
    }
}
