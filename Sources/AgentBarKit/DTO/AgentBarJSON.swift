import Foundation

public enum AgentBarJSON: Sendable {
    public static func encodeRedacted(
        _ value: some Encodable,
        policy: AgentBarRedaction.Policy = .standard,
        pretty: Bool = false) throws -> Data
    {
        let data = try AgentBarRedaction.redact(json: self.encoder().encode(value), policy: policy)
        guard pretty else { return data }
        let encoder = self.encoder()
        encoder.outputFormatting.insert(.prettyPrinted)
        return try encoder.encode(self.decoder().decode(ConfigJSON.self, from: data))
    }

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.formatOptions = [.withInternetDateTime]
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: string) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: string) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected an ISO-8601 date")
        }
        return decoder
    }
}

extension KeyedDecodingContainer {
    /// An optional schema property may be omitted without accepting an explicit JSON null.
    func decodeNonNullIfPresent<Value: Decodable>(_ type: Value.Type, forKey key: Key) throws -> Value? {
        guard self.contains(key) else { return nil }
        return try self.decode(type, forKey: key)
    }
}

extension KeyedEncodingContainer {
    mutating func encodeNullable(_ value: (some Encodable)?, forKey key: Key) throws {
        if let value {
            try self.encode(value, forKey: key)
        } else {
            try self.encodeNil(forKey: key)
        }
    }
}
