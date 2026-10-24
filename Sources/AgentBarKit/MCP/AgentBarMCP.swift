import Foundation

public enum AgentBarMCP {
    public static func server(
        backend: any AgentBarAPIBackend,
        grants: MCPGrant,
        appVersion: String?,
        requestTimeout: TimeInterval = 30,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) })
        -> MCPServer
    {
        MCPServer(
            tools: AgentBarMCPTools(
                backend: backend, grants: grants, requestTimeout: requestTimeout, sleep: sleep),
            serverInfo: MCPServerInfo(appVersion: appVersion),
            instructions: "Agent Bar account usage and policy tools.")
    }
}
