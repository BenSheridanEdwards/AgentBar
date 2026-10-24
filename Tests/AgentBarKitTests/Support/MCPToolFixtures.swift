import Foundation
import Testing
@testable import AgentBarKit

enum MCPToolFixtures {
    static func grant(readOnly: Bool = false) throws -> MCPGrant {
        try MCPGrant.resolve(allowSwitchFlag: nil, readOnly: readOnly, config: nil).get()
    }

    static func server(service: AgentBarService, readOnly: Bool = false) throws -> MCPServer {
        try AgentBarMCP.server(
            backend: APIFixtureBackend(value: service), grants: self.grant(readOnly: readOnly), appVersion: nil)
    }

    static func call(
        _ name: String,
        arguments: String? = nil,
        service: AgentBarService,
        readOnly: Bool = false,
        version: MCPProtocolVersion = .latest) async throws -> [String: Any]
    {
        let server = try self.server(service: service, readOnly: readOnly)
        let argumentsField = arguments.map { ",\"arguments\":\($0)" } ?? ""
        let replies = try await MCPFixtures.exchange([
            #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"\#(version.rawValue)"}}"#,
            #"{"jsonrpc":"2.0","id":"read-1","method":"tools/call","params":{"name":"\#(name)"\#(argumentsField)}}"#,
        ], server: server)
        #expect(replies.count == 2)
        let response = try #require(replies.last)
        #expect(response["id"] as? String == "read-1")
        return try MCPFixtures.object(response["result"])
    }

    static func body(_ result: [String: Any]) throws -> Data {
        let content = try #require(result["content"] as? [[String: Any]])
        #expect(content.count == 1)
        #expect(content.first?["type"] as? String == "text")
        return try Data(#require(content.first?["text"] as? String).utf8)
    }

    static func error(_ result: [String: Any]) throws -> ErrorDTO {
        #expect(result["isError"] as? Bool == true)
        #expect(result["structuredContent"] == nil)
        return try AgentBarJSON.decoder().decode(ErrorDTO.self, from: self.body(result))
    }
}
