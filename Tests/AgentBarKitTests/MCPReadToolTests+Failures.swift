import Foundation
import Testing
@testable import AgentBarKit

extension MCPReadToolTests {
    @Test(arguments: [
        ("list_accounts", #"{"role":"executor"}"#, "role: unknown-key"),
        ("recommend_account", #"{"current":"Bad Key"}"#, "current: invalid-value"),
        ("guard", "{}", "body: invalid-json"),
        ("guard", #"{"agentId":"Bad Id"}"#, "agentId: invalid-value"),
        ("guard", #"{"agentId":"valid","current":"Bad Key"}"#, "current: invalid-value"),
        ("get_usage", #"{"role":null}"#, "body: invalid-json"),
        ("get_usage", #"{"agentId":null}"#, "body: invalid-json"),
        ("get_usage", #"{"include":null}"#, "body: invalid-json"),
        ("list_accounts", #"{"provider":null}"#, "body: invalid-json"),
        ("recommend_account", #"{"current":null}"#, "body: invalid-json"),
        ("guard", #"{"agentId":"valid","role":null}"#, "body: invalid-json"),
    ])
    func `each read tool enforces its own strict argument shape`(
        tool: String, arguments: String, detail: String) async throws
    {
        let result = try await MCPToolFixtures.call(tool, arguments: arguments, service: ServiceFixture().service)
        let error = try MCPToolFixtures.error(result)
        #expect(error.error == "invalid-request")
        #expect(error.detail == detail)
    }

    @Test
    func `configuration failure is a tool error and the next ping still answers`() async throws {
        let server = try AgentBarMCP.server(
            backend: MCPUnavailableBackend(), grants: MCPToolFixtures.grant(), appVersion: nil)
        let responses = try await MCPFixtures.exchange([
            MCPFixtures.initialize,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_usage"}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#,
        ], server: server)
        #expect(responses.count == 3)
        let result = try MCPFixtures.object(responses[1]["result"])
        #expect(try MCPToolFixtures.error(result).error == "config-unavailable")
        #expect(responses[2]["id"] as? Int == 2)
        #expect(try MCPFixtures.object(responses[2]["result"]).isEmpty)
    }

    @Test
    func `read deadline returns the API timeout error and keeps the session usable`() async throws {
        let server = try AgentBarMCP.server(
            backend: MCPDelayedBackend(value: ServiceFixture().service),
            grants: MCPToolFixtures.grant(),
            appVersion: nil,
            sleep: { _ in })
        let responses = try await MCPFixtures.exchange([
            MCPFixtures.initialize,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_usage"}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#,
        ], server: server)
        #expect(responses.count == 3)
        let result = try MCPFixtures.object(responses[1]["result"])
        #expect(try MCPToolFixtures.error(result).error == "timeout")
        #expect(try MCPToolFixtures.body(result) == APIResponse.error(status: 504, code: "timeout").body)
        #expect(try MCPFixtures.object(responses[2]["result"]).isEmpty)
    }
}

private struct MCPUnavailableBackend: AgentBarAPIBackend {
    struct Unavailable: Error {}
    let appVersion: String? = nil
    func service(for _: APIServicePurpose) async throws -> AgentBarService { throw Unavailable() }
}

private struct MCPDelayedBackend: AgentBarAPIBackend {
    let value: AgentBarService
    let appVersion: String? = nil
    func service(for _: APIServicePurpose) async throws -> AgentBarService {
        try await Task.sleep(for: .seconds(60))
        return self.value
    }
}
