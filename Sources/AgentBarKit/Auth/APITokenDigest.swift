import Foundation

/// A SHA-256 digest. Raw bearer tokens never belong in a persisted token record.
public struct APITokenDigest: Hashable, Sendable, Codable {
    public let bytes: [UInt8]

    public init?(bytes: [UInt8]) {
        guard bytes.count == 32 else { return nil }
        self.bytes = bytes
    }

    /// Accepts exactly 64 ASCII hex digits, without the wire format's `sha256:` prefix.
    public init?(hex: String) {
        let characters = Array(hex.utf8)
        guard characters.count == 64 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(32)
        for index in stride(from: 0, to: characters.count, by: 2) {
            guard let high = Self.nibble(characters[index]),
                  let low = Self.nibble(characters[index + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        self.bytes = bytes
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard value.hasPrefix("sha256:"),
              let digest = Self(hex: String(value.dropFirst(7)))
        else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "An Agent Bar token digest must be sha256: followed by 64 hex digits.")
        }
        self = digest
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        let alphabet = Array("0123456789abcdef")
        let hex = self.bytes.flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] }
        try container.encode("sha256:" + String(hex))
    }

    private static func nibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: byte - 48
        case 65...70: byte - 65 + 10
        case 97...102: byte - 97 + 10
        default: nil
        }
    }
}

/// Supplied by the host so AgentBarKit does not depend on a crypto framework.
public protocol APITokenHashing: Sendable {
    func digest(of token: String) -> APITokenDigest
}
