import Foundation

/// Validates the representation only; remote URLs are never fetched and images are never decoded here.
public enum AvatarValidator {
    public enum Kind: Equatable, Sendable {
        case https
        case dataURI(mime: String, byteCount: Int)
        case emoji
    }

    public static func validate(_ value: String) throws(RegistrationIssue) -> Kind {
        guard value.utf8.prefix(AgentRegistryLimits.rawAvatarBytes + 1).count <= AgentRegistryLimits.rawAvatarBytes
        else { throw self.issue("avatar-too-long") }
        if value.hasPrefix("data:") {
            return try self.validateDataURI(value)
        }
        if value.unicodeScalars.contains(where: \.isASCII) {
            return try self.validateHTTPS(value)
        }
        return try self.validateEmoji(value)
    }

    private static func validateEmoji(_ value: String) throws(RegistrationIssue) -> Kind {
        let scalars = Array(value.unicodeScalars.prefix(AgentRegistryLimits.emojiMaxScalars + 1))
        guard scalars.count <= AgentRegistryLimits.emojiMaxScalars,
              value.count == 1,
              let first = scalars.first
        else { throw self.issue("avatar-emoji") }
        let hasEmojiPresentation = first.properties.isEmojiPresentation ||
            (first.properties.isEmoji && scalars.dropFirst().first?.value == 0xFE0F)
        let isRegionalPair = scalars.count == 2 && scalars.allSatisfy { (0x1F1E6...0x1F1FF).contains($0.value) }
        guard hasEmojiPresentation || isRegionalPair,
              scalars.allSatisfy({ scalar in
                  scalar.properties.isEmoji || scalar.value == 0x200D || scalar.value == 0xFE0F ||
                      (0xE0020...0xE007F).contains(scalar.value)
              })
        else { throw self.issue("avatar-emoji") }
        return .emoji
    }

    private static func validateHTTPS(_ value: String) throws(RegistrationIssue) -> Kind {
        guard value.unicodeScalars.count <= 2048 else { throw self.issue("avatar-too-long") }
        guard value.hasPrefix("https://"),
              !value.unicodeScalars.contains(where: self.isWhitespaceOrControl),
              !value.contains("\\"),
              self.hasValidPercentEscapes(value),
              let components = URLComponents(string: value),
              components.scheme == "https",
              components.user == nil,
              components.password == nil,
              let host = components.host,
              !host.isEmpty,
              !host.unicodeScalars.contains(where: Self.isWhitespaceOrControl),
              !host.contains(where: { "/\\@".contains($0) }),
              components.url != nil
        else { throw self.issue("avatar-url") }
        return .https
    }

    private static func validateDataURI(_ value: String) throws(RegistrationIssue) -> Kind {
        guard let comma = value.firstIndex(of: ",") else { throw self.issue("avatar-type") }
        let header = String(value[..<comma])
        let mime: String
        switch header {
        case "data:image/png;base64": mime = "image/png"
        case "data:image/jpeg;base64": mime = "image/jpeg"
        case "data:image/webp;base64": mime = "image/webp"
        default: throw Self.issue("avatar-type")
        }
        let payload = String(value[value.index(after: comma)...])
        guard !payload.isEmpty,
              let bytes = Data(base64Encoded: payload),
              bytes.base64EncodedString() == payload
        else { throw Self.issue("avatar-base64") }
        guard bytes.count <= 32768 else { throw Self.issue("avatar-too-large") }
        guard Self.matchesMagic(bytes, mime: mime) else { throw Self.issue("avatar-magic") }
        return .dataURI(mime: mime, byteCount: bytes.count)
    }

    private static func matchesMagic(_ bytes: Data, mime: String) -> Bool {
        switch mime {
        case "image/png":
            bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        case "image/jpeg":
            bytes.starts(with: [0xFF, 0xD8, 0xFF])
        case "image/webp":
            bytes.count >= 12 && bytes.starts(with: [0x52, 0x49, 0x46, 0x46]) &&
                bytes.dropFirst(8).starts(with: [0x57, 0x45, 0x42, 0x50])
        default:
            false
        }
    }

    private static func isWhitespaceOrControl(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.whitespacesAndNewlines.contains(scalar) || scalar.properties.generalCategory == .control
    }

    private static func hasValidPercentEscapes(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        for index in bytes.indices where bytes[index] == 0x25 {
            guard index + 2 < bytes.count,
                  Self.isHex(bytes[index + 1]), Self.isHex(bytes[index + 2])
            else { return false }
        }
        return true
    }

    private static func isHex(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }

    private static func issue(_ code: String) -> RegistrationIssue {
        .invalid(field: "avatar", code: code)
    }
}
