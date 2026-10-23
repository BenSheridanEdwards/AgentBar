import Foundation

public enum IdentifierError: Error, Equatable, Sendable {
    case empty
    case tooLong(max: Int)
    case invalidCharacters
}

/// Validates the shared account and machine identifier pattern: `^[a-z0-9][a-z0-9-]{0,31}$`.
enum IdentifierPattern {
    static func validate(_ raw: String) throws(IdentifierError) {
        guard !raw.isEmpty else { throw .empty }
        guard raw.unicodeScalars.count <= 32 else { throw .tooLong(max: 32) }
        let bytes = Array(raw.utf8)
        guard let first = bytes.first, Self.isAlphanumeric(first),
              bytes.dropFirst().allSatisfy({ Self.isAlphanumeric($0) || $0 == 45 })
        else { throw .invalidCharacters }
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (97...122).contains(byte) || (48...57).contains(byte)
    }
}

public struct AccountKey: RawRepresentable, Hashable, Comparable, Codable, CodingKeyRepresentable, Sendable,
    CustomStringConvertible
{
    public let rawValue: String

    public init?(rawValue: String) {
        guard (try? IdentifierPattern.validate(rawValue)) != nil else { return nil }
        self.rawValue = rawValue
    }

    public init(validating raw: String) throws(IdentifierError) {
        try IdentifierPattern.validate(raw)
        self.rawValue = raw
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = Self(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid account key")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self.rawValue)
    }

    public var description: String {
        self.rawValue
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct MachineID: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String

    public init?(rawValue: String) {
        guard (try? IdentifierPattern.validate(rawValue)) != nil else { return nil }
        self.rawValue = rawValue
    }

    public init(validating raw: String) throws(IdentifierError) {
        try IdentifierPattern.validate(raw)
        self.rawValue = raw
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = Self(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid machine ID")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self.rawValue)
    }
}
