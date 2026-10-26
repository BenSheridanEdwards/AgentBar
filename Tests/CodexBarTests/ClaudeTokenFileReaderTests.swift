import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeTokenFileReaderTests {
    /// A synthetic sentinel, never a real credential. Assertions deliberately do not print its value.
    static let sentinel = "sk-ant-oat01-fixture-must-never-escape-9b2a"

    @Test func `locator uses the final label suffix and expands explicit paths inside injected home`() {
        let home = URL(fileURLWithPath: "/fixture-home")
        #expect(ClaudeTokenFileReader.locate(
            label: "Claude (Gmail)",
            home: home)?.path ==
            "/fixture-home/.config/agentbar/claude-tokens/claude-gmail.token")
        #expect(ClaudeTokenFileReader.locate(
            label: "Claude (CodeWalnut)",
            home: home)?.lastPathComponent ==
            "claude-codewalnut.token")
        #expect(ClaudeTokenFileReader.locate(
            label: "Claude (Old) (Work-2!)",
            home: home)?.lastPathComponent ==
            "claude-work2.token")
        #expect(ClaudeTokenFileReader.locate(
            label: "Claude",
            explicitPath: "~/private/token",
            home: home)?.path ==
            "/fixture-home/private/token")
        #expect(ClaudeTokenFileReader.locate(
            label: "Claude",
            explicitPath: "/fixture/token",
            home: home)?.path ==
            "/fixture/token")
        #expect(ClaudeTokenFileReader.locate(
            label: "Claude",
            home: home) == nil)
    }

    @Test func `private regular token is trimmed and all descriptions redact the sentinel`() throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let credential = try ClaudeTokenFileReader.read(at: fixture.token)
        let matchesSentinel = credential.value == Self.sentinel
        #expect(matchesSentinel) // Only synthetic data in this fixture.
        let text = String(describing: credential) + String(reflecting: credential)
        #expect(!text.contains(Self.sentinel))
        #expect(try Data(contentsOf: fixture.token) == Data((" \n" + Self.sentinel + "\n").utf8))
    }

    @Test(arguments: [0o644, 0o640, 0o604, 0o666, 0o700, 0o400])
    func `non 0600 modes are rejected with a neutral fixed message`(_ mode: Int) throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        try FileManager.default.setAttributes(
            [.posixPermissions: mode],
            ofItemAtPath: fixture.token.path)
        do {
            _ = try ClaudeTokenFileReader.read(at: fixture.token)
            Issue.record("Unsafe mode was accepted")
        } catch {
            #expect((error as? ClaudeTokenFileIssue) == .permissions)
            #expect(error.localizedDescription.contains(Self.sentinel) == false)
            #expect(ClaudeTokenFileIssue.permissions.message == "Saved token ignored: file permissions must be 0600")
        }
    }

    @Test func `symlink accepts an owned private regular target but directories and oversized content fail`() throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let link = fixture.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: fixture.token)
        #expect(throws: Never.self) { _ = try ClaudeTokenFileReader.read(at: link) }
        #expect(throws: ClaudeTokenFileIssue.self) { _ = try ClaudeTokenFileReader.read(at: fixture.root) }
        try Data(
            repeating: 65,
            count: 4096).write(to: fixture.token)
        #expect(throws: ClaudeTokenFileIssue.self) { _ = try ClaudeTokenFileReader.read(at: link) }
        try Data("{\"accessToken\":\"invalid\"}".utf8).write(to: fixture.token)
        #expect(throws: ClaudeTokenFileIssue.self) { _ = try ClaudeTokenFileReader.read(at: fixture.token) }
    }
}

struct ClaudeTokenFileFixture {
    let root: URL
    let token: URL
    init() throws {
        self.root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClaudeTokenFile-" + UUID().uuidString)
        self.token = self.root.appendingPathComponent("saved.token")
        try FileManager.default.createDirectory(
            at: self.root,
            withIntermediateDirectories: true)
        try Data((" \n" + ClaudeTokenFileReaderTests.sentinel + "\n").utf8).write(to: self.token)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: self.token.path)
    }

    func clean() { try? FileManager.default.removeItem(at: self.root) }
}

extension ClaudeTokenFileReaderTests {
    @Test func `foreign ownership rejects an otherwise private regular target before returning credentials`() throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        #expect(throws: ClaudeTokenFileIssue.unreadable) {
            _ = try ClaudeTokenFileReader.read(
                at: fixture.token,
                ownerUID: .max)
        }
    }
}
