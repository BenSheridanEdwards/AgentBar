import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCLI

struct SwitchShellFormatterTests {
    @Test
    func `shell quoting preserves spaces quotes expansions and newlines without executing them`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appendingPathComponent("unexpected-command")
        let codexHome = root.path + "/a'b $(/usr/bin/touch \(marker.path)) `false`\nnext; & done"
        let grokHome = root.path + "/中文 $HOME \"quoted\""
        let dto = SwitchEnvDTO(outcome: SwitchOutcome(env: SwitchEnvironment(
            codexHome: codexHome, grokHome: grokHome, unset: ["OPENAI_API_KEY", "GROK_OAUTH_TOKEN"])))
        let script = try SwitchShellFormatter.format(dto)
        #expect(script.contains("'\\''"))
        let bytes = try Self.evaluate(script: script, root: root)
        let fields = try bytes.split(separator: 0, omittingEmptySubsequences: false).map {
            try #require(String(bytes: $0, encoding: .utf8))
        }
        #expect(fields == [codexHome, grokHome, "unset", "unset", ""])
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test
    func `unset only shell output removes inherited homes and tokens`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dto = SwitchEnvDTO(outcome: SwitchOutcome(env: SwitchEnvironment(
            unset: ["CODEX_HOME", "GROK_HOME", "OPENAI_API_KEY", "GROK_OAUTH_TOKEN"])))
        let script = try SwitchShellFormatter.format(dto)
        #expect(script == "unset CODEX_HOME\nunset GROK_HOME\nunset OPENAI_API_KEY\nunset GROK_OAUTH_TOKEN")
        #expect(try Self.evaluate(script: script, root: root) == Data("\0\0unset\0unset\0".utf8))
    }

    @Test(arguments: ["BAD; false", "$(false)", "HOME", "-f", "", "CODEX_HOME\nfalse"])
    func `invalid or unrelated unset names are refused before output`(_ name: String) {
        let dto = SwitchEnvDTO(outcome: SwitchOutcome(env: SwitchEnvironment(codexHome: "/fixture", unset: [name])))
        #expect(throws: SwitchShellFormatterError.self) { try SwitchShellFormatter.format(dto) }
    }

    @Test
    func `NUL in home paths is rejected and empty values remain representable`() throws {
        let invalid = SwitchEnvDTO(outcome: SwitchOutcome(env: SwitchEnvironment(codexHome: "invalid\0path")))
        #expect(throws: SwitchShellFormatterError.self) { try SwitchShellFormatter.format(invalid) }
        let empty = SwitchEnvDTO(outcome: SwitchOutcome(env: SwitchEnvironment(codexHome: "")))
        #expect(try SwitchShellFormatter.format(empty) == "export CODEX_HOME=''")
        #expect(try SwitchShellFormatter.format(SwitchEnvDTO(outcome: SwitchOutcome())).isEmpty)
    }

    @Test
    func `parser error format detection honors explicit shell format over JSON shortcuts`() {
        #expect(AccountsSwitchFormat.isShell(argv: ["accounts", "switch", "--format", "sh", "--json"]))
        #expect(AccountsSwitchFormat.isShell(argv: ["accounts", "switch", "--format=sh", "--json-only"]))
        #expect(!AccountsSwitchFormat.isShell(argv: ["accounts", "list", "--format", "sh"]))
        #expect(!AccountsSwitchFormat.isShell(argv: ["accounts", "switch", "--format=sh", "--format", "json"]))
    }

    private static func evaluate(script: String, root: URL) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", script + "\n/usr/bin/printf '%s\\0%s\\0%s\\0%s\\0' "
                + "\"$CODEX_HOME\" \"$GROK_HOME\" \"${OPENAI_API_KEY-unset}\" \"${GROK_OAUTH_TOKEN-unset}\"",
        ]
        process.environment = [
            "HOME": root.path, "PATH": "/usr/bin:/bin", "CODEX_HOME": root.path, "GROK_HOME": root.path,
            "OPENAI_API_KEY": "fixture-key", "GROK_OAUTH_TOKEN": "fixture-token",
        ]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return bytes
    }
}
