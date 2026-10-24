import Foundation

extension AgentBarAPIHandler {
    func read(_ route: APIRoute, query: APIQuery, principal: APIPrincipal) async -> APIResponse {
        if route == .health { return .json(HealthDocument(version: self.backend.appVersion)) }
        let operation: AgentBarOperation
        switch route {
        case .v1Version:
            operation = .version
        case .v1Accounts:
            operation = .accounts(provider: query.provider)
        case .v1Usage:
            operation = .usage(role: query.role, agentID: query.agent, provider: query.provider, include: query.include)
        case .v1Chain:
            operation = .chain(role: query.role)
        case .v1Recommend:
            operation = .recommend(role: query.role, agentID: query.agent, current: query.current)
        case .v1Agents:
            operation = .agents(includeStale: query.includeStale)
        case .v1LeasesList:
            operation = .leases
        default:
            return .error(status: 501, code: "not-implemented")
        }
        return await operation.execute(backend: self.backend, grants: principal.scopes, surface: .http).apiResponse
    }
}
