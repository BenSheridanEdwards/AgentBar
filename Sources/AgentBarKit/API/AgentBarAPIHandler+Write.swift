import Foundation

extension AgentBarAPIHandler {
    /// The fixed route scope has already been checked, including both forms of account switching.
    /// Writes run to completion; a read deadline must never cancel a lease or account transaction.
    func write(_ route: APIRoute, request: APIRequest, principal: APIPrincipal) async -> APIResponse {
        if route == .v1LeaseClaim { return .error(status: 501, code: "not-implemented") }
        guard Self.acceptsJSON(request.contentType) else {
            return .error(status: 415, code: "unsupported-media-type")
        }
        if let origin = request.origin {
            guard let host = request.host, origin == "http://\(host)" else {
                return .error(status: 403, code: "origin-forbidden")
            }
        }
        let operation: APIWriteOperation
        do {
            operation = try APIWriteOperation(route: route, body: request.body)
        } catch {
            return .json(error.dto, status: error.httpStatus)
        }
        let service: AgentBarService
        do {
            service = try await self.backend.service(for: operation.purpose)
        } catch {
            return .error(status: 503, code: "config-unavailable")
        }
        do {
            return try await operation.perform(service: service, principal: principal)
        } catch {
            return .json(error.dto, status: error.httpStatus, headers: error.retryable ? [("Retry-After", "1")] : [])
        }
    }

    private static func acceptsJSON(_ contentType: String?) -> Bool {
        guard let contentType else { return false }
        let parts = contentType.lowercased().components(separatedBy: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.first == "application/json" else { return false }
        return parts.count == 1 || (parts.count == 2 && parts[1] == "charset=utf-8")
    }
}

/// Strictly decoded operations keep validation ahead of any configuration or state access.
private enum APIWriteOperation {
    case register(RegisterAgentRequest)
    case heartbeat(HeartbeatRequest)
    case unregister(UnregisterAgentRequest)
    case switchAccount(SwitchRequest)

    init(route: APIRoute, body: Data) throws(AgentBarServiceError) {
        switch route {
        case .v1AgentsRegister:
            self = try .register(APIRequestDecoder.decode(
                RegisterAgentRequest.self, from: body, maxBytes: APIRequestLimits.maxBodyBytes))
        case .v1AgentsHeartbeat:
            self = try .heartbeat(APIRequestDecoder.decode(
                HeartbeatRequest.self, from: body, maxBytes: APIRequestLimits.maxBodyBytes))
        case .v1AgentsUnregister:
            self = try .unregister(APIRequestDecoder.decode(
                UnregisterAgentRequest.self, from: body, maxBytes: 16 * 1024))
        case .v1SwitchDryRun, .v1SwitchApply:
            var request = try APIRequestDecoder.decode(SwitchRequest.self, from: body, maxBytes: 16 * 1024)
            // HTTP always requires explicit apply, independent of the CLI's configured default.
            request.apply = request.apply ?? false
            self = .switchAccount(request)
        default:
            throw .invalidRequest(field: "route", code: "unsupported")
        }
    }

    var purpose: APIServicePurpose {
        if case let .switchAccount(request) = self, request.apply == true { return .applySwitch }
        return .write
    }

    func perform(service: AgentBarService, principal: APIPrincipal) async throws(AgentBarServiceError) -> APIResponse {
        switch self {
        case let .register(request):
            return try await .json(service.register(request))
        case let .heartbeat(request):
            return try await .json(service.heartbeat(request))
        case let .unregister(request):
            return try await .json(service.unregister(request, surface: .http))
        case let .switchAccount(request):
            let writesAgents = principal.scopes.contains(.agentsWrite)
            let result = try await service.switchAccount(
                request, surface: .http, impliedHeartbeat: writesAgents, auditsDryRun: writesAgents)
            return .json(
                result,
                status: result.refusal?.code.httpStatus ?? 200,
                headers: result.refusal?.code.retryable == true ? [("Retry-After", "1")] : [],
                policy: .init(preservesSwitchEnvironment:
                    result.applied && result.refusal == nil && principal.scopes.contains(.accountsSwitch)))
        }
    }
}
