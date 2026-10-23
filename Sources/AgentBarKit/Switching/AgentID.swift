import Foundation

/// Shared switch and registry identity: `^[a-z0-9][a-z0-9._-]{0,47}$`.
public struct AgentID: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String

    public init?(rawValue: String) {
        guard (try? Self.validate(rawValue)) != nil else { return nil }
        self.rawValue = rawValue
    }

    public init(validating raw: String) throws(IdentifierError) {
        try Self.validate(raw)
        self.rawValue = raw
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = Self(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid agent ID")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self.rawValue)
    }

    private static func validate(_ raw: String) throws(IdentifierError) {
        guard !raw.isEmpty else { throw .empty }
        guard raw.unicodeScalars.count <= 48 else { throw .tooLong(max: 48) }
        let bytes = Array(raw.utf8)
        guard let first = bytes.first, Self.isAlphanumeric(first),
              bytes.dropFirst().allSatisfy({ Self.isAlphanumeric($0) || $0 == 45 || $0 == 46 || $0 == 95 })
        else { throw .invalidCharacters }
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (97...122).contains(byte) || (48...57).contains(byte)
    }
}
