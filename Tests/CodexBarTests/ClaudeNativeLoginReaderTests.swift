import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeNativeLoginReaderTests {
    @Test func `default profile reads the symlinked home account config`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("account.json")
        try Data(#"{"oauthAccount":{"emailAddress":" First@Gmail.com ","accountUuid":"one"}}"#.utf8)
            .write(to: target)
        let link = root.appendingPathComponent(".claude.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let reader = ClaudeNativeLoginReader()
        #expect(try reader.readIdentity(environment: ["HOME": root.path]).email == "first@gmail.com")
        try Data(#"{"oauthAccount":{"emailAddress":"second@codewalnut.com"}}"#.utf8).write(to: target)
        #expect(try reader.readIdentity(environment: ["HOME": root.path]).email == "second@codewalnut.com")
        let other = root.appendingPathComponent("other.json")
        try Data(#"{"oauthAccount":{"emailAddress":"third@gmail.com"}}"#.utf8).write(to: other)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        #expect(try reader.readIdentity(environment: ["HOME": root.path]).email == "third@gmail.com")
    }

    @Test func `explicit config root remains scoped`() throws {
        let reader = ClaudeNativeLoginReader { url in
            #expect(url.path == "/fixture/profile/.claude.json")
            return Data(#"{"oauthAccount":{"emailAddress":"fixture@example.com"}}"#.utf8)
        }
        #expect(try reader.readIdentity(environment: ["HOME": "/fixture", "CLAUDE_CONFIG_DIR": "/fixture/profile"])
            .email == "fixture@example.com")
        #expect(ClaudeConfigPaths.credentialsURL(environment: [
            "HOME": "/fixture", "CLAUDE_SECURESTORAGE_CONFIG_DIR": "/fixture/secure",
        ]).path == "/fixture/secure/.credentials.json")
    }

    @Test func `missing malformed and unreadable config remain distinct`() {
        #expect(throws: ClaudeNativeReadError.missing) {
            try ClaudeNativeLoginReader { _ in throw CocoaError(.fileReadNoSuchFile) }
                .readIdentity(environment: ["HOME": "/fixture"])
        }
        #expect(throws: ClaudeNativeReadError.unreadable) {
            try ClaudeNativeLoginReader { _ in throw CocoaError(.fileReadNoPermission) }
                .readIdentity(environment: ["HOME": "/fixture"])
        }
        #expect(throws: ClaudeNativeReadError.malformed) {
            try ClaudeNativeLoginReader { _ in Data("{}".utf8) }.readIdentity(environment: ["HOME": "/fixture"])
        }
    }

    @Test func `credential decoding excludes refresh tokens and redacts access tokens`() throws {
        let data = Data(
            #"""
            {"claudeAiOauth":{"accessToken":"access-sentinel","refreshToken":"refresh-sentinel",
            "expiresAt":1900000000000,"scopes":["user:profile"]}}
            """#
                .utf8)
        let credential = try ClaudeNativeAccessCredential.decode(data)
        #expect(credential.expiresAt == Date(timeIntervalSince1970: 1_900_000_000))
        #expect(!String(reflecting: credential).contains("sentinel"))
        #expect(!Mirror(reflecting: credential).children.contains { $0.label == "refreshToken" })
    }
}

struct ClaudeNativeKeychainReaderTests {
    @Test func `service and macOS username are pinned to a read only security command`() throws {
        let reader = ClaudeNativeKeychainReader { request in
            #expect(request.executable == "/usr/bin/security")
            #expect(request.arguments == [
                "find-generic-password",
                "-s",
                "Claude Code-credentials",
                "-a",
                "fixture-user",
                "-w",
            ])
            #expect(request.timeout <= 2)
            return Data("fixture".utf8)
        }
        #expect(try reader.read(username: "fixture-user", disabled: false) == Data("fixture".utf8))
    }

    @Test func `disabled Keychain never calls the runner`() {
        let reader = ClaudeNativeKeychainReader { _ in
            Issue.record("disabled reader called its runner")
            return Data()
        }
        #expect(throws: ClaudeNativeReadError.disabled) { try reader.read(username: "fixture", disabled: true) }
    }

    @Test func `denied and locked reads preserve typed failures without fallback`() {
        for error in [ClaudeNativeReadError.denied, .timedOut, .missing] {
            let reader = ClaudeNativeKeychainReader { _ in throw error }
            #expect(throws: error) { try reader.read(username: "fixture", disabled: false) }
        }
    }
}

extension ClaudeNativeLoginReaderTests {
    @Test func `credentials file metadata invalidates an attested generation without changing identity`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".claude"),
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"oauthAccount":{"emailAddress":"fixture@gmail.com"}}"#.utf8)
            .write(to: root.appendingPathComponent(".claude.json"))
        let reader = ClaudeNativeLoginReader()
        let first = try reader.signature(environment: ["HOME": root.path])
        try Data("fixture-metadata".utf8).write(to: root.appendingPathComponent(".claude/.credentials.json"))
        #expect(try reader.signature(environment: ["HOME": root.path]) != first)
    }

    @Test func `selected credential fallback is scoped read only and skips a disabled keychain reader`() throws {
        let original = ClaudeNativeUsageServiceTests.credential()
        let loader = ClaudeNativeCredentialLoader(keychainReader: {
            Issue.record("Disabled Keychain cannot call any reader")
            throw ClaudeNativeReadError.disabled
        }, readFile: { url in
            #expect(url.path == "/fixture/secure/.credentials.json")
            return original
        })
        let result = try loader.read(
            environment: [
                "HOME": "/fixture",
                "CLAUDE_CONFIG_DIR": "/fixture/profile",
                "CLAUDE_SECURESTORAGE_CONFIG_DIR": "/fixture/secure",
            ],
            keychainDisabled: true)
        let credential = try ClaudeNativeAccessCredential.decode(result)
        #expect(credential.expiresAt != nil)
        #expect(!String(reflecting: credential).contains("must-never-be-used"))
    }
}

extension ClaudeNativeLoginReaderTests {
    @Test func `relative profile paths use the injected working directory`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cwd = root.appendingPathComponent("cwd")
        try ClaudeStatusProbe.$dedicatedProbeDirectoryOverrideForTesting
            .withValue(root.appendingPathComponent("probe")) {
                let reader = ClaudeNativeLoginReader(readFile: { url in
                    #expect(url.path == cwd.appendingPathComponent("profile/.claude.json").path)
                    return Data(#"{"oauthAccount":{"emailAddress":"fixture@gmail.com"}}"#.utf8)
                }, workingDirectory: cwd)
                let identity = try reader.readIdentity(environment: ["HOME": root.path, "CLAUDE_CONFIG_DIR": "profile"])
                #expect(identity.email == "fixture@gmail.com")
            }
    }
}

extension ClaudeNativeLoginReaderTests {
    @Test func `default test reader rejects an external profile root before loading it`() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(throws: ClaudeNativeReadError.disabled) {
            try ClaudeNativeLoginReader().readIdentity(environment: [
                "HOME": root.path,
                "CLAUDE_CONFIG_DIR": "/not-a-native-fixture-" +
                    UUID().uuidString,
            ])
        }
    }
}

extension ClaudeNativeLoginReaderTests {
    @Test func `login signature ignores config metadata and counters but includes account UUID`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent(".claude.json")
        let environment = ["HOME": root.path]
        let reader = ClaudeNativeLoginReader()
        try Data(#"{"oauthAccount":{"emailAddress":"fixture@gmail.com","accountUuid":"one"}}"#.utf8).write(to: url)
        let first = try reader.signature(environment: environment)
        try Data(#"{"startupCount":12345,"oauthAccount":{"accountUuid":"one","emailAddress":"fixture@gmail.com"}}"#
            .utf8)
            .write(to: url, options: .atomic)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1000)],
            ofItemAtPath: url.path)
        #expect(try reader.signature(environment: environment) == first)
        try Data(#"{"oauthAccount":{"emailAddress":"fixture@gmail.com","accountUuid":"two"}}"#.utf8).write(to: url)
        #expect(try reader.signature(environment: environment) != first)
    }
}
