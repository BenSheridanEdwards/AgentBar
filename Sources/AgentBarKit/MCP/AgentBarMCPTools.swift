import Foundation

struct AgentBarMCPTools: MCPToolHandling {
    let backend: any AgentBarAPIBackend
    let grants: MCPGrant
    let requestTimeout: TimeInterval
    let sleep: @Sendable (TimeInterval) async throws -> Void

    init(
        backend: any AgentBarAPIBackend,
        grants: MCPGrant,
        requestTimeout: TimeInterval,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void)
    {
        self.backend = backend
        self.grants = grants
        self.requestTimeout = requestTimeout.isFinite ? min(86400, max(0, requestTimeout)) : 30
        self.sleep = sleep
    }

    func list(version: MCPProtocolVersion) -> [ConfigJSON] {
        MCPToolCatalog.tools(version: version, grants: self.grants)
    }

    func call(name: String, arguments: ConfigJSON?, version: MCPProtocolVersion) async -> MCPCallOutcome {
        let body: Data
        do {
            body = try AgentBarJSON.encoder().encode(arguments ?? .object([:]))
        } catch {
            return .failure(.internalError)
        }
        let operation: AgentBarOperation
        do {
            guard let decoded = try MCPToolArguments.decodeRead(name, from: body) else { return .unknownTool }
            operation = decoded
        } catch {
            return self.render(AgentBarOperationResult(.json(error.dto, status: error.httpStatus)), version: version)
        }
        // Every resolved MCP grant includes read.
        let result: AgentBarOperationResult = if self.requestTimeout > 0 {
            await OperationDeadline<AgentBarOperationResult>().run(
                timeout: self.requestTimeout,
                sleep: self.sleep,
                timeoutValue: { AgentBarOperationResult(.error(status: 504, code: "timeout")) },
                operation: { await operation.execute(backend: self.backend, grants: self.grants.scopes, surface: .mcp)
                })
        } else {
            await operation.execute(backend: self.backend, grants: self.grants.scopes, surface: .mcp)
        }
        return self.render(result, version: version)
    }

    private func render(_ result: AgentBarOperationResult, version: MCPProtocolVersion) -> MCPCallOutcome {
        guard let text = String(data: result.body, encoding: .utf8) else { return .failure(.internalError) }
        var fields: [String: ConfigJSON] = [
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
            "isError": .bool(result.status != 200),
        ]
        if version.hasStructuredContent, result.status == 200 || result.isSwitchRefusal {
            guard let content = try? AgentBarJSON.decoder().decode(ConfigJSON.self, from: result.body),
                  case .object = content
            else { return .failure(.internalError) }
            fields["structuredContent"] = content
        }
        return .result(.object(fields))
    }
}
