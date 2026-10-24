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
        let kind: AgentBarOperation.WriteKind
        switch route {
        case .v1AgentsRegister: kind = .register
        case .v1AgentsHeartbeat: kind = .heartbeat
        case .v1AgentsUnregister: kind = .unregister
        case .v1SwitchDryRun, .v1SwitchApply: kind = .switchAccount
        default:
            let error = AgentBarServiceError.invalidRequest(field: "route", code: "unsupported")
            return .json(error.dto, status: error.httpStatus)
        }
        let operation: AgentBarOperation
        do {
            operation = try AgentBarOperation.decodeWrite(kind, from: request.body)
        } catch {
            return .json(error.dto, status: error.httpStatus)
        }
        return await operation.execute(backend: self.backend, grants: principal.scopes, surface: .http).apiResponse
    }

    private static func acceptsJSON(_ contentType: String?) -> Bool {
        guard let contentType else { return false }
        let parts = contentType.lowercased().components(separatedBy: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.first == "application/json" else { return false }
        return parts.count == 1 || (parts.count == 2 && parts[1] == "charset=utf-8")
    }
}
