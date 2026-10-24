import AgentBarBridge
import Foundation
import Testing
@testable import CodexBarCLI

extension CLIMCPCommandTests {
    @Test
    func `diagnostics reach their file handle and a closed diagnostic sink leaves protocol exit intact`() async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let diagnosticURL = world.root.appendingPathComponent("diagnostics")
        try Data().write(to: diagnosticURL)
        let diagnostics = try FileHandle(forWritingTo: diagnosticURL)
        CLIMCPStdio.writeDiagnostic("Agent Bar fixture diagnostic\n", to: diagnostics)
        #expect(try String(contentsOf: diagnosticURL, encoding: .utf8) == "Agent Bar fixture diagnostic\n")
        try diagnostics.close()
        let output = CLIMCPCapture()
        let code = await CLIMCPCommand.serve(
            values: ["mcp"],
            input: CLIMCPFixtures.input([CLIMCPFixtures.initialize]),
            write: { await output.write($0) },
            stderr: { CLIMCPStdio.writeDiagnostic($0, to: diagnostics) },
            dependencies: .init(
                makeBackend: { CLIMCPFixtures.backend(world, interval: $0) },
                loadConfig: { try AgentBarConfigFile.load(url: world.configURL) }))
        #expect(code == 0)
        #expect(try await output.transcript(code: code).responses().count == 1)
    }

    @Test
    func `interactive stdin answers initialize before the client closes input`() async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let pipe = Pipe()
        let client = CLIMCPInteractiveClient(input: pipe.fileHandleForWriting)
        defer { try? pipe.fileHandleForReading.close() }
        try pipe.fileHandleForWriting.write(contentsOf: Data((CLIMCPFixtures.initialize + "\n").utf8))
        let deadline = Task {
            do {
                try await Task.sleep(for: .seconds(10))
                await client.closeInput()
            } catch {}
        }
        defer { deadline.cancel() }
        let code = await CLIMCPCommand.serve(
            values: ["mcp"],
            input: CLIMCPStdio.input(handle: pipe.fileHandleForReading),
            write: { await client.receive($0) },
            stderr: { _ in },
            dependencies: .init(
                makeBackend: { CLIMCPFixtures.backend(world, interval: $0) },
                loadConfig: { try AgentBarConfigFile.load(url: world.configURL) }))
        await client.closeInput()
        #expect(code == 0)
        #expect(await client.respondedBeforeEOF)
        let replies = try await CLIMCPTranscript(code: code, stdout: client.stdout, stderr: "").responses()
        #expect(replies.count == 1)
        #expect(try CLIMCPFixtures.result(#require(replies.first))["protocolVersion"] as? String == "2025-11-25")
    }

    @Test
    func `file handle transport preserves every response across read chunks and trailing EOF`() async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let inputURL = world.root.appendingPathComponent("input.jsonl")
        let outputURL = world.root.appendingPathComponent("output.jsonl")
        let requests = (0..<1600).map { #"{"jsonrpc":"2.0","id":\#($0),"method":"ping"}"# }
        // Deliberately exceeds the 64 KiB read size and has no final newline.
        let bytes = Data(requests.joined(separator: "\n").utf8)
        #expect(bytes.count > 65536)
        try bytes.write(to: inputURL)
        try Data().write(to: outputURL)
        let input = try FileHandle(forReadingFrom: inputURL)
        let output = try FileHandle(forWritingTo: outputURL)
        defer { try? input.close(); try? output.close() }
        let diagnostics = CLIMCPCapture()
        let write = CLIMCPStdio.writer(handle: output)
        let code = await CLIMCPCommand.serve(
            values: ["mcp"],
            input: CLIMCPStdio.input(handle: input),
            write: { data in
                await Task.yield()
                try await write(data)
            },
            stderr: { await diagnostics.diagnose($0) },
            dependencies: .init(
                makeBackend: { CLIMCPFixtures.backend(world, interval: $0) },
                loadConfig: { try AgentBarConfigFile.load(url: world.configURL) }))
        #expect(code == 0)
        let stdout = try Data(contentsOf: outputURL)
        #expect(stdout.filter { $0 == 0x0A }.count == requests.count)
        let replies = try CLIMCPTranscript(code: code, stdout: stdout, stderr: "").responses()
        #expect(replies.compactMap { $0["id"] as? Int } == Array(0..<1600))
        #expect(try replies.allSatisfy { try CLIMCPFixtures.result($0).isEmpty })
    }

    @Test
    func `closed file handle output exits IO error without crashing`() async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let outputURL = world.root.appendingPathComponent("closed-output")
        try Data().write(to: outputURL)
        let handle = try FileHandle(forWritingTo: outputURL)
        try handle.close()
        let diagnostics = CLIMCPCapture()
        let code = await CLIMCPCommand.serve(
            values: ["mcp"],
            input: CLIMCPFixtures.input([CLIMCPFixtures.initialize]),
            write: CLIMCPStdio.writer(handle: handle),
            stderr: { await diagnostics.diagnose($0) },
            dependencies: .init(
                makeBackend: { CLIMCPFixtures.backend(world, interval: $0) },
                loadConfig: { try AgentBarConfigFile.load(url: world.configURL) }))
        #expect(code == 74)
        #expect(try Data(contentsOf: outputURL).isEmpty)
        #expect(await diagnostics.transcript(code: code).stderr.split(separator: "\n").count == 2)
    }
}

private actor CLIMCPInteractiveClient {
    let input: FileHandle
    private var closed = false
    private(set) var respondedBeforeEOF = false
    private(set) var stdout = Data()

    init(input: FileHandle) { self.input = input }

    func receive(_ data: Data) {
        self.respondedBeforeEOF = !self.closed
        self.stdout.append(data)
        self.closeInput()
    }

    func closeInput() {
        guard !self.closed else { return }
        self.closed = true
        try? self.input.close()
    }
}
