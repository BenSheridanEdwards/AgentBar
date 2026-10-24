import Foundation
import Testing
@testable import AgentBarKit

enum MCPFixtures {
    static let initialize = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#

    static func server(
        appVersion: String? = "1.2.3-fixture",
        tools: any MCPToolHandling = MCPFixtureTools()) -> MCPServer
    {
        MCPServer(tools: tools, serverInfo: MCPServerInfo(appVersion: appVersion), instructions: "Agent Bar fixture.")
    }

    static func transcript(_ chunks: [Data], server: MCPServer? = nil) async -> (MCPExit, [Data]) {
        let input = AsyncStream<Data> { continuation in
            for chunk in chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
        let output = MCPFixtureOutput()
        let exit = await (server ?? self.server()).run(input: input) { await output.append($0) }
        return await (exit, output.lines)
    }

    static func exchange(_ messages: [String], server: MCPServer? = nil) async throws -> [[String: Any]] {
        let (exit, lines) = await self.transcript(messages.map { Data(($0 + "\n").utf8) }, server: server)
        #expect(exit == .eof)
        return try lines.map(self.response)
    }

    static func response(_ line: Data) throws -> [String: Any] {
        #expect(line.last == 0x0A)
        #expect(!line.dropLast().contains(0x0A))
        #expect(!line.contains(0x0D))
        let object = try self.object(JSONSerialization.jsonObject(with: line))
        #expect(object["jsonrpc"] as? String == "2.0")
        #expect((object["result"] != nil) != (object["error"] != nil))
        return object
    }

    static func object(_ value: Any?) throws -> [String: Any] {
        try #require(value as? [String: Any])
    }

    static func expectError(_ response: [String: Any], code: Int, id: String = "1") throws {
        let error = try self.object(response["error"])
        #expect(error["code"] as? Int == code)
        #expect(error["message"] is String)
        #expect(response["result"] == nil)
        let expectedID = try JSONSerialization.jsonObject(with: Data(id.utf8), options: .fragmentsAllowed)
        #expect(try NSDictionary(dictionary: ["id": #require(response["id"])]) ==
            NSDictionary(dictionary: ["id": expectedID]))
    }
}

struct MCPFixtureTools: MCPToolHandling {
    func list(version: MCPProtocolVersion) -> [ConfigJSON] {
        [.object([
            "name": .string("fixture_tool"),
            "description": .string(version.rawValue),
            "inputSchema": .object(["type": .string("object"), "additionalProperties": .bool(false)]),
        ])]
    }

    func call(name: String, arguments: ConfigJSON?, version: MCPProtocolVersion) async -> MCPCallOutcome {
        if name == "fixture_error" {
            return .result(.object([
                "content": .array([.object([
                    "type": .string("text"), "text": .string(#"{"error":"unknown-agent","schemaVersion":1}"#),
                ])]),
                "isError": .bool(true),
            ]))
        }
        guard name == "fixture_tool" else { return .unknownTool }
        let payload = ConfigJSON.object(["version": .string(version.rawValue), "arguments": arguments ?? .object([:])])
        guard let data = try? AgentBarJSON.encoder().encode(payload),
              let text = String(data: data, encoding: .utf8)
        else {
            return .result(.number(.infinity))
        }
        return .result(.object([
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
            "isError": .bool(false),
        ]))
    }
}

struct MCPUnencodableTools: MCPToolHandling {
    func list(version: MCPProtocolVersion) -> [ConfigJSON] { [.number(.infinity)] }
    func call(name: String, arguments: ConfigJSON?, version: MCPProtocolVersion) async -> MCPCallOutcome {
        .result(.number(.infinity))
    }
}

actor MCPFixtureOutput {
    private(set) var lines: [Data] = []
    func append(_ line: Data) { self.lines.append(line) }
}
