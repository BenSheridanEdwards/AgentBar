import AgentBarKit
import Commander
import Foundation
import Testing
@testable import CodexBarCLI
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct CLIServeTokenFileTests {
    @Test(arguments: [UInt32(0o600), UInt32(0o400)])
    func `private raw files use the first nonempty trimmed line`(mode: UInt32) throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        let token = String(repeating: "f", count: 32)
        try fixture.write(" \n\t\n \(token) \t\nignored-line", mode: mode)
        let records = try CodexBarCLI.resolveServeTokens(
            from: fixture.values, environment: [:], clock: ServeTokenTestClock())
        #expect(records == [APITokenRecord(
            name: "token-file",
            digest: SwiftCryptoTokenHasher().digest(of: token),
            scopes: [.read],
            createdAt: ServeTokenTestClock().now())])
    }

    @Test(arguments: [UInt32(0o644), UInt32(0o640), UInt32(0o604), UInt32(0o660)])
    func `group or other permissions are rejected with a chmod fix`(mode: UInt32) throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        try fixture.write(String(repeating: "f", count: 32), mode: mode)
        #expect {
            try CLIServeTokenFileReader().read(path: fixture.file.path)
        } throws: { error in
            guard error as? CLIServeTokenError == .tokenFilePermissions(path: fixture.file.path, mode: mode)
            else { return false }
            let message = error.localizedDescription
            return message.contains(String(format: "%04o", mode)) && message.contains("chmod 600")
                && message.contains("[redacted-token]")
                && !message.contains(fixture.file.path)
        }
    }

    @Test
    func `a symlink to a private regular file is rejected`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        try fixture.write(String(repeating: "f", count: 32))
        let link = fixture.directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.file)
        #expect(throws: CLIServeTokenError.tokenFileSymlink(path: link.path)) {
            try CLIServeTokenFileReader().read(path: link.path)
        }
    }

    @Test
    func `hardlinked token files are refused without changing either link`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        let contents = String(repeating: "f", count: 32)
        try fixture.write(contents)
        let other = fixture.directory.appendingPathComponent("other-token")
        try FileManager.default.linkItem(at: fixture.file, to: other)
        #expect(throws: CLIServeTokenError.tokenFileUnreadable(path: fixture.file.path)) {
            try CLIServeTokenFileReader().read(path: fixture.file.path)
        }
        #expect(try Data(contentsOf: fixture.file) == Data(contents.utf8))
        #expect(try Data(contentsOf: other) == Data(contents.utf8))
    }

    @Test
    func `token files beneath an intermediate symlink are refused without changing the target`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        let contents = String(repeating: "f", count: 32)
        try fixture.write(contents)
        let alias = fixture.directory.appendingPathComponent("directory-link")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.directory)
        let linkedFile = alias.appendingPathComponent(fixture.file.lastPathComponent)
        #expect(throws: CLIServeTokenError.tokenFileUnreadable(path: linkedFile.path)) {
            try CLIServeTokenFileReader().read(path: linkedFile.path)
        }
        #expect(try Data(contentsOf: fixture.file) == Data(contents.utf8))
    }

    @Test
    func `directories are rejected before reading`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        #expect(throws: CLIServeTokenError.tokenFileNotRegular(path: fixture.directory.path)) {
            try CLIServeTokenFileReader().read(path: fixture.directory.path)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `FIFOs are rejected without opening or blocking`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        try #require(mkfifo(fixture.file.path, 0o600) == 0)
        try #require(chmod(fixture.file.path, 0o600) == 0)
        #expect(throws: CLIServeTokenError.tokenFileNotRegular(path: fixture.file.path)) {
            try CLIServeTokenFileReader().read(path: fixture.file.path)
        }
    }

    @Test
    func `a token file owned by a different user is rejected`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        try fixture.write(String(repeating: "f", count: 32))
        #expect(throws: CLIServeTokenError.tokenFileWrongOwner(path: fixture.file.path)) {
            try CLIServeTokenFileReader(currentUID: geteuid() + 1).read(path: fixture.file.path)
        }
    }

    @Test
    func `files above 64 KiB are rejected`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        try fixture.write(String(repeating: "f", count: 64 * 1024 + 1))
        #expect(throws: CLIServeTokenError.tokenFileTooLarge(path: fixture.file.path)) {
            try CLIServeTokenFileReader().read(path: fixture.file.path)
        }
    }

    @Test
    func `a file at the 64 KiB limit is accepted`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        let contents = String(repeating: "f", count: 64 * 1024)
        try fixture.write(contents)
        #expect(try CLIServeTokenFileReader().read(path: fixture.file.path) == Data(contents.utf8))
    }

    @Test
    func `missing token files report their path without falling back`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        #expect(throws: CLIServeTokenError.tokenFileUnreadable(path: fixture.file.path)) {
            try CLIServeTokenFileReader().read(path: fixture.file.path)
        }
    }

    @Test(arguments: ["", " \n\t", String(repeating: "f", count: 31)])
    func `empty or short raw token files fail closed`(contents: String) throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        try fixture.write(contents)
        #expect {
            try CodexBarCLI.resolveServeTokens(from: fixture.values, environment: [:])
        } throws: { error in
            guard case CLIServeTokenError.tokenTooShort = error else { return false }
            let message = error.localizedDescription
            return message.contains("[redacted-token]") && !message.contains(fixture.file.path)
        }
    }

    @Test
    func `invalid UTF8 is rejected without including file contents in the error`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        try fixture.write(Data([0xFF, 0xFE]))
        #expect {
            try CodexBarCLI.resolveServeTokens(from: fixture.values, environment: [:])
        } throws: { error in
            guard case let CLIServeTokenError.tokenFileMalformed(path, _) = error else { return false }
            return path == fixture.file.path
        }
    }

    @Test
    func `JSON records retain names scopes creation dates and expiry`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        let clock = ServeTokenTestClock()
        let records = [
            APITokenRecord(
                name: "fleet",
                digest: SwiftCryptoTokenHasher().digest(of: String(repeating: "f", count: 32)),
                scopes: [.read],
                createdAt: clock.now()),
            APITokenRecord(
                name: "operator",
                digest: SwiftCryptoTokenHasher().digest(of: String(repeating: "s", count: 32)),
                scopes: [.read, .accountsSwitch, .agentsWrite, .peer],
                createdAt: clock.now(),
                expiresAt: clock.now().addingTimeInterval(3600)),
        ]
        try fixture.writeRecords(records, leadingWhitespace: " \n\t")
        #expect(try CodexBarCLI.resolveServeTokens(from: fixture.values, environment: [:]) == records)
    }

    @Test(arguments: [true, false])
    func `duplicate names or digests within JSON are rejected`(sameName: Bool) throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        let first = APITokenRecord(
            name: "fleet",
            digest: SwiftCryptoTokenHasher().digest(of: String(repeating: "f", count: 32)),
            scopes: [.read],
            createdAt: ServeTokenTestClock().now())
        let second = APITokenRecord(
            name: sameName ? first.name : "operator",
            digest: sameName ? SwiftCryptoTokenHasher().digest(of: String(repeating: "s", count: 32)) : first.digest,
            scopes: [.peer],
            createdAt: first.createdAt)
        try fixture.writeRecords([first, second])
        #expect(throws: CLIServeTokenError.duplicateToken(name: second.name)) {
            try CodexBarCLI.resolveServeTokens(from: fixture.values, environment: [:])
        }
    }

    @Test(arguments: ["sha256:" + String(repeating: "a", count: 63), "sha256:" + String(repeating: "z", count: 64)])
    func `invalid JSON token digests fail closed`(digest: String) throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        try fixture.write(Self.recordJSON(digest: digest))
        #expect {
            try CodexBarCLI.resolveServeTokens(from: fixture.values, environment: [:])
        } throws: { error in
            guard case let CLIServeTokenError.tokenFileMalformed(path, _) = error else { return false }
            return path == fixture.file.path
        }
    }

    @Test
    func `an unknown JSON scope fails closed`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        try fixture.write(Self.recordJSON(scope: "admin"))
        #expect(throws: CLIServeTokenError.unknownScope("admin")) {
            try CodexBarCLI.resolveServeTokens(from: fixture.values, environment: [:])
        }
    }

    @Test
    func `token shaped unknown scope diagnostics never echo the secret`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        let secret = "abt_" + String(repeating: "a", count: 43)
        try fixture.write(Self.recordJSON(scope: secret))
        #expect {
            try CodexBarCLI.resolveServeTokens(from: fixture.values, environment: [:])
        } throws: { error in
            error as? CLIServeTokenError == .unknownScope(secret)
                && !error.localizedDescription.contains(secret)
        }
    }

    @Test
    func `token shaped duplicate name diagnostics never echo the secret`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        let secret = "abt_" + String(repeating: "a", count: 43)
        let records = ["f", "s"].map { value in
            APITokenRecord(
                name: secret,
                digest: SwiftCryptoTokenHasher().digest(of: String(repeating: value, count: 32)),
                scopes: [.read],
                createdAt: ServeTokenTestClock().now())
        }
        try fixture.writeRecords(records)
        #expect {
            try CodexBarCLI.resolveServeTokens(from: fixture.values, environment: [:])
        } throws: { error in
            error as? CLIServeTokenError == .duplicateToken(name: secret)
                && !error.localizedDescription.contains(secret)
        }
    }

    @Test(arguments: [
        #"{"schemaVersion":1,"tokens":[]}"#,
        CLIServeTokenFileTests.recordJSON(schemaVersion: 2),
        #"{"tokens":[]}"#,
        "{malformed-synthetic-secret",
    ])
    func `empty token arrays unsupported schemas and malformed JSON fail closed`(contents: String) throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        try fixture.write(contents)
        #expect {
            try CodexBarCLI.resolveServeTokens(from: fixture.values, environment: [:])
        } throws: { error in
            guard case let CLIServeTokenError.tokenFileMalformed(path, _) = error else { return false }
            return path == fixture.file.path && !error.localizedDescription.contains(contents)
        }
    }

    @Test(arguments: ["", " \t\n"])
    func `JSON token names must not be blank`(name: String) throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        try fixture.writeRecords([APITokenRecord(
            name: name,
            digest: SwiftCryptoTokenHasher().digest(of: String(repeating: "f", count: 32)),
            scopes: [.read],
            createdAt: ServeTokenTestClock().now())])
        #expect {
            try CodexBarCLI.resolveServeTokens(from: fixture.values, environment: [:])
        } throws: { error in
            guard case let CLIServeTokenError.tokenFileMalformed(path, _) = error else { return false }
            return path == fixture.file.path
        }
    }

    private static func recordJSON(
        digest: String = "sha256:" + String(repeating: "a", count: 64),
        scope: String = "read",
        schemaVersion: Int = 1) -> String
    {
        """
        {"schemaVersion":\(schemaVersion),"tokens":[{"name":"fleet","digest":"\(digest)","scopes":["\(scope)"],
        "createdAt":"2023-11-14T22:13:20Z","expiresAt":null}]}
        """
    }
}

struct ServeTokenFileFixture {
    let directory: URL
    let file: URL

    var values: ParsedValues {
        ParsedValues(positional: [], options: ["tokenFile": [self.file.path]], flags: [])
    }

    init() throws {
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        self.file = self.directory.appendingPathComponent("tokens")
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        try #require(chmod(self.directory.path, 0o700) == 0)
    }

    func write(_ contents: String, mode: UInt32 = 0o600) throws {
        try self.write(Data(contents.utf8), mode: mode)
    }

    func write(_ contents: Data, mode: UInt32 = 0o600) throws {
        try contents.write(to: self.file)
        try #require(chmod(self.file.path, mode_t(mode)) == 0)
    }

    func writeRecords(_ records: [APITokenRecord], leadingWhitespace: String = "") throws {
        struct TokenFile: Encodable {
            let schemaVersion = 1
            let tokens: [APITokenRecord]
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(TokenFile(tokens: records))
        try self.write(Data(leadingWhitespace.utf8) + data)
    }

    func remove() {
        try? FileManager.default.removeItem(at: self.directory)
    }
}
