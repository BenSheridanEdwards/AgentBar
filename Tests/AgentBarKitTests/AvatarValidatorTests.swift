import AgentBarKit
import Foundation
import Testing

struct AvatarValidatorTests {
    static let signatures: [(String, [UInt8])] = [
        ("image/png", [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
        ("image/jpeg", [0xFF, 0xD8, 0xFF]),
        ("image/webp", [0x52, 0x49, 0x46, 0x46, 0x04, 0, 0, 0, 0x57, 0x45, 0x42, 0x50]),
    ]

    @Test(arguments: [
        "https://avatars.githubusercontent.com/u/9919?s=64", "https://example.invalid",
        "https://example.invalid:443/a%20b.png?size=64#avatar", "https://[::1]/avatar.png",
        "https://example.invalid/user@avatar.png", "https://example.invalid/" + String(repeating: "a", count: 2024),
    ])
    func `valid HTTPS avatars are accepted without fetching`(_ value: String) throws {
        #expect(try AvatarValidator.validate(value) == .https)
    }

    @Test(arguments: [
        "http://example.invalid/avatar.png", "ftp://example.invalid/avatar.png", "//example.invalid/avatar.png",
        "HTTPS://example.invalid/avatar.png", "https://", "https:///avatar.png", "https://?avatar.png",
        "https://user:pw@host/x", "https://user@host/x", "https://@host/x", "https://:pw@host/x",
        "https://a b", "https://example.invalid/a b", "https://example.invalid/\nimage",
        "https://example.invalid/\timage",
        "https://example.invalid/\u{0000}image", "https://example.invalid/\u{00A0}image", "https://a%20b/image",
        "https://example.invalid\\avatar.png", "https://example.invalid/%", "https://example.invalid/%0G",
        "/Users/x/a.png", "~/a.png", "./a.png", "file:///etc/passwd", "http://x", "https://u@h/", "ab", "#",
    ])
    func `malformed or unsafe HTTPS syntax is rejected`(_ value: String) {
        #expect(throws: RegistrationIssue.invalid(field: "avatar", code: "avatar-url")) {
            try AvatarValidator.validate(value)
        }
    }

    @Test(arguments: [
        "https://" + String(repeating: "a", count: 2049),
        "https://example.invalid/" + String(repeating: "a", count: 2025),
        String(repeating: "a", count: 43801),
        String(repeating: "é", count: 21900) + "a",
        "data:image/png;base64," + String(repeating: "A", count: 43780),
    ])
    func `avatar representation lengths are bounded`(_ value: String) {
        #expect(throws: RegistrationIssue.invalid(field: "avatar", code: "avatar-too-long")) {
            try AvatarValidator.validate(value)
        }
    }

    @Test(arguments: [
        "🤖", "👩‍💻", "🇬🇧", "👍🏽", "❤️",
        "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}",
    ])
    func `one emoji grapheme is accepted`(_ value: String) throws {
        #expect(try AvatarValidator.validate(value) == .emoji)
    }

    @Test(arguments: [
        "", "🤖🤖", "❤", "é", "🤖\u{0301}",
        "🤖" + String(repeating: "\u{FE0F}", count: 16),
        String(repeating: "é", count: 21900),
    ])
    func `emoji avatars require one bounded emoji grapheme with presentation`(_ value: String) {
        #expect(throws: RegistrationIssue.invalid(field: "avatar", code: "avatar-emoji")) {
            try AvatarValidator.validate(value)
        }
    }

    @Test(arguments: Self.signatures, [0, 32768])
    func `allowed data types accept their magic bytes through the decoded limit`(
        signature: (String, [UInt8]), size: Int) throws
    {
        let (mime, magic) = signature
        var bytes = Data(magic)
        bytes.append(Data(repeating: 0, count: max(0, size - bytes.count)))
        let value = Self.uri(mime: mime, bytes: bytes)
        #expect(try AvatarValidator.validate(value) == .dataURI(mime: mime, byteCount: bytes.count))
    }

    @Test(arguments: Self.signatures)
    func `one byte above the decoded limit is rejected`(_ signature: (String, [UInt8])) {
        let (mime, magic) = signature
        var bytes = Data(magic)
        bytes.append(Data(repeating: 0, count: 32769 - bytes.count))
        #expect(throws: RegistrationIssue.invalid(field: "avatar", code: "avatar-too-large")) {
            try AvatarValidator.validate(Self.uri(mime: mime, bytes: bytes))
        }
    }

    @Test(arguments: [
        "data:image/svg+xml;base64,PHN2Zz4=", "data:image/gif;base64,R0lGODlh", "data:image/heic;base64,AAAA",
        "data:image/jpg;base64,/9j/", "data:text/plain;base64,AAAA", "data:image/png,AAAA",
        "data:image/png;charset=utf-8;base64,AAAA", "data:image/PNG;base64,AAAA", "data:image/png;base64",
    ])
    func `only exact supported MIME headers are accepted`(_ value: String) {
        #expect(throws: RegistrationIssue.invalid(field: "avatar", code: "avatar-type")) {
            try AvatarValidator.validate(value)
        }
    }

    @Test(arguments: ["", "!AAA", "AAAA\n", "AAAA ", "AAAA-___", "=AAA", "AA=A", "AAAA=", "A===", "AAA", "AB=="])
    func `base64 must be nonempty canonical and strictly encoded`(_ payload: String) {
        #expect(throws: RegistrationIssue.invalid(field: "avatar", code: "avatar-base64")) {
            try AvatarValidator.validate("data:image/png;base64," + payload)
        }
    }

    @Test(arguments: Self.signatures, Self.signatures)
    func `magic bytes must match the declared MIME type`(
        declared: (String, [UInt8]), actual: (String, [UInt8])) throws
    {
        let value = Self.uri(mime: declared.0, bytes: Data(actual.1))
        if declared.0 == actual.0 {
            #expect(try AvatarValidator.validate(value) == .dataURI(mime: declared.0, byteCount: actual.1.count))
        } else {
            #expect(throws: RegistrationIssue.invalid(field: "avatar", code: "avatar-magic")) {
                try AvatarValidator.validate(value)
            }
        }
    }

    @Test(arguments: Self.signatures)
    func `every truncated magic prefix is rejected`(_ signature: (String, [UInt8])) {
        let (mime, magic) = signature
        for length in 1..<magic.count {
            #expect(throws: RegistrationIssue.invalid(field: "avatar", code: "avatar-magic")) {
                try AvatarValidator.validate(Self.uri(mime: mime, bytes: Data(magic.prefix(length))))
            }
        }
    }

    @Test(arguments: [
        [0x52, 0x49, 0x46, 0x46, 0x04, 0, 0, 0, 0x41, 0x56, 0x49, 0x20],
        [0x52, 0x49, 0x46, 0x58, 0x04, 0, 0, 0, 0x57, 0x45, 0x42, 0x50],
    ] as [[UInt8]])
    func `WebP requires both RIFF and WEBP signatures`(_ bytes: [UInt8]) {
        #expect(throws: RegistrationIssue.invalid(field: "avatar", code: "avatar-magic")) {
            try AvatarValidator.validate(Self.uri(mime: "image/webp", bytes: Data(bytes)))
        }
    }

    private static func uri(mime: String, bytes: Data) -> String {
        "data:\(mime);base64,\(bytes.base64EncodedString())"
    }
}
