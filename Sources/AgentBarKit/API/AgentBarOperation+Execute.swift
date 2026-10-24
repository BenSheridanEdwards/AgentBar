import Foundation

/// The redacted JSON bytes and outcome metadata shared by all transport adapters.
public struct AgentBarOperationResult: Sendable {
    public let status: Int
    public let body: Data
    public let retryable: Bool
    public let isSwitchRefusal: Bool

    init(_ response: APIResponse, retryable: Bool = false, isSwitchRefusal: Bool = false) {
        self.status = response.status
        self.body = response.body
        self.retryable = retryable
        self.isSwitchRefusal = isSwitchRefusal
    }

    var apiResponse: APIResponse {
        APIResponse(status: self.status, body: self.body, headers: self.retryable ? [("Retry-After", "1")] : [])
    }
}

extension AgentBarOperation {
    /// Authorization belongs to the adapter; grants here control optional writes and identity redaction.
    public func execute(
        backend: any AgentBarAPIBackend, grants: Set<APIScope>, surface: SwitchSurface) async -> AgentBarOperationResult
    {
        let service: AgentBarService
        do {
            service = try await backend.service(for: self.purpose)
        } catch {
            return AgentBarOperationResult(.error(status: 503, code: "config-unavailable"))
        }
        do {
            return try await self.perform(
                service: service,
                appVersion: backend.appVersion,
                grants: grants,
                surface: surface)
        } catch {
            return AgentBarOperationResult(.json(error.dto, status: error.httpStatus), retryable: error.retryable)
        }
    }

    private func perform(
        service: AgentBarService,
        appVersion: String?,
        grants: Set<APIScope>,
        surface: SwitchSurface) async throws(AgentBarServiceError) -> AgentBarOperationResult
    {
        let writesAgents = grants.contains(.agentsWrite)
        switch self {
        case .version:
            return await AgentBarOperationResult(.json(VersionDocument(
                machine: service.config.machine.id,
                version: appVersion)))
        case let .accounts(provider):
            return try await AgentBarOperationResult(.json(service.accounts(provider: provider)))
        case let .usage(role, agentID, provider, include):
            return try await AgentBarOperationResult(.json(service.usage(
                role: role, agentID: agentID, provider: provider, include: include)))
        case let .chain(role):
            return try await AgentBarOperationResult(.json(service.chain(role: role)))
        case let .recommend(role, agentID, current):
            return try await AgentBarOperationResult(.json(service.recommend(
                role: role, agentID: agentID, current: current, impliedHeartbeat: writesAgents)))
        case let .guardCheck(agentID, role, current):
            return try await AgentBarOperationResult(.json(service.guardCheck(
                agentID: agentID, role: role, current: current, impliedHeartbeat: writesAgents)))
        case let .agents(includeStale):
            return try await AgentBarOperationResult(.json(service.agents(includeStale: includeStale)))
        case .leases:
            return try await AgentBarOperationResult(.json(service.leases()))
        case let .register(request):
            return try await AgentBarOperationResult(.json(service.register(request)))
        case let .heartbeat(request):
            return try await AgentBarOperationResult(.json(service.heartbeat(request)))
        case let .unregister(request):
            return try await AgentBarOperationResult(.json(service.unregister(request, surface: surface)))
        case let .switchAccount(request):
            let result = try await service.switchAccount(
                Self.explicitApply(request),
                surface: surface,
                impliedHeartbeat: writesAgents,
                auditsDryRun: writesAgents)
            let response = APIResponse.json(
                result,
                status: result.refusal?.code.httpStatus ?? 200,
                policy: .init(preservesSwitchEnvironment:
                    result.applied && result.refusal == nil && grants.contains(.accountsSwitch)))
            return AgentBarOperationResult(
                response,
                retryable: result.refusal?.code.retryable == true && response.status != 500,
                isSwitchRefusal: result.refusal != nil && response.status != 500)
        }
    }
}
