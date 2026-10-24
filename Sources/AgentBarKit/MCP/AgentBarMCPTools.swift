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
            guard let decoded = try Self.decode(name, from: body) else { return .unknownTool }
            operation = decoded
        } catch {
            return self.render(AgentBarOperationResult(.json(error.dto, status: error.httpStatus)), version: version)
        }
        // Decode first so apply is normalized, then authorize before any backend or state access.
        if let refusal = self.scopeRefusal(for: operation, name: name) {
            return self.render(refusal, version: version)
        }
        let result: AgentBarOperationResult = if operation.isRead, self.requestTimeout > 0 {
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

    private static func decode(_ name: String, from body: Data) throws(AgentBarServiceError) -> AgentBarOperation? {
        switch name {
        case "register_agent": try AgentBarOperation.decodeWrite(.register, from: body)
        case "heartbeat": try AgentBarOperation.decodeWrite(.heartbeat, from: body)
        case "unregister_agent": try AgentBarOperation.decodeWrite(.unregister, from: body)
        case "switch_account": try AgentBarOperation.decodeWrite(.switchAccount, from: body)
        default: try MCPToolArguments.decodeRead(name, from: body)
        }
    }

    private func scopeRefusal(for operation: AgentBarOperation, name: String) -> AgentBarOperationResult? {
        let required: APIScope = switch operation {
        case .register, .heartbeat, .unregister: .agentsWrite
        case let .switchAccount(request): request.apply == true ? .accountsSwitch : .read
        default: .read
        }
        guard !self.grants.scopes.contains(required) else { return nil }
        let detail = required == .accountsSwitch
            ? "switch_account apply requires the accounts:switch grant " +
            "(agentbar mcp --allow-switch or mcp.allowSwitch)"
            : "\(name) requires the \(required.rawValue) grant"
        return AgentBarOperationResult(.error(
            status: 403, code: "insufficient-scope", detail: detail, requiredScope: required.rawValue))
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
