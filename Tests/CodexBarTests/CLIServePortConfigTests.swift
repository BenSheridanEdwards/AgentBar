import AgentBarBridge
import AgentBarKit
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIServePortConfigTests {
    @Test(arguments: [
        PortCase(arguments: ["--port", "9000"], config: #"{"serve":{"port":8080}}"#, port: 9000, source: .flag),
        PortCase(arguments: [], config: #"{"serve":{"port":8080}}"#, port: 8080, source: .config),
        PortCase(arguments: [], config: #"{"serve":{"port":8765}}"#, port: 8765, source: .config),
        PortCase(arguments: [], config: "{}", port: 8765, source: .default),
        PortCase(arguments: [], config: nil, port: 8765, source: .default),
    ])
    func `serve resolves flag then config then default`(test: PortCase) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("config.json")
        if let config = test.config { try Data(config.utf8).write(to: file) }
        var warnings: [String] = []
        let result = try CodexBarCLI.resolveServePort(
            from: self.values(test.arguments),
            loadConfig: { try AgentBarConfigFile.load(url: file) },
            warning: { warnings.append($0) })
        #expect(result.port == test.port)
        #expect(result.source == test.source)
        #expect(warnings.isEmpty)
    }

    @Test(arguments: ["{}", #"{"serve":{}}"#, #"{"serve":{"bind":"tailscale","webUI":false}}"#])
    func `rewriting a config without a port keeps the default startup source`(json: String) throws {
        let decoded = try AgentBarConfigLoader.decode(Data(json.utf8))
        let encoded = try AgentBarJSON.encoder().encode(decoded.config)
        var warnings: [String] = []
        let result = try CodexBarCLI.resolveServePort(
            from: self.values([]),
            loadConfig: { try AgentBarConfigLoader.decode(encoded) },
            warning: { warnings.append($0) })
        #expect(result.port == 8765)
        #expect(result.source == .default)
        #expect(warnings.isEmpty)
    }

    @Test
    func `unreadable config warns and uses the default without exposing its error`() throws {
        var warnings: [String] = []
        let result = try CodexBarCLI.resolveServePort(
            from: self.values([]),
            loadConfig: { throw FixtureFailure.unreadable },
            warning: { warnings.append($0) })
        #expect(result.port == 8765)
        #expect(result.source == .default)
        #expect(warnings == ["Warning: Agent Bar config could not be read; using default serve port 8765."])
    }

    @Test
    func `explicit flag works when config cannot be read`() throws {
        var warnings: [String] = []
        let result = try CodexBarCLI.resolveServePort(
            from: self.values(["--port", "9000"]),
            loadConfig: { throw FixtureFailure.unreadable },
            warning: { warnings.append($0) })
        #expect(result.port == 9000)
        #expect(result.source == .flag)
        #expect(warnings.isEmpty)
    }

    @Test(arguments: ["0", "65536", "-1", "x"])
    func `invalid explicit ports do not fall back to config`(port: String) throws {
        let values = ParsedValues(positional: [], options: ["port": [port]], flags: [])
        #expect(throws: (any Error).self) {
            try CodexBarCLI.resolveServePort(
                from: values,
                loadConfig: { try AgentBarConfigLoader.decode(Data(#"{"serve":{"port":8080}}"#.utf8)) },
                warning: { _ in })
        }
    }

    @Test(arguments: ["0", #""x""#])
    func `invalid configured ports warn and use the default`(value: String) throws {
        var warnings: [String] = []
        let result = try CodexBarCLI.resolveServePort(
            from: self.values([]),
            loadConfig: { try AgentBarConfigLoader.decode(Data(#"{"serve":{"port":\#(value)}}"#.utf8)) },
            warning: { warnings.append($0) })
        #expect(result.port == 8765)
        #expect(result.source == .default)
        #expect(warnings == ["Warning: Invalid serve.port in Agent Bar config; using default port 8765."])
    }

    private func values(_ arguments: [String]) throws -> ParsedValues {
        try CommandParser(signature: CommandSignature.describe(ServeOptions())).parse(arguments: arguments)
    }

    struct PortCase: Sendable {
        let arguments: [String]
        let config: String?
        let port: UInt16
        let source: CLIServePortSource
    }

    private enum FixtureFailure: Error { case unreadable }
}
