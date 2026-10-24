import Foundation

extension AgentBarAPIHandler {
    func read(_ route: APIRoute, query: APIQuery, principal: APIPrincipal) async -> APIResponse {
        if route == .health { return .json(HealthDocument(version: self.backend.appVersion)) }
        switch route {
        case .v1Peers, .v1Events, .v1PeerState, .v1LeaseClaim:
            return .error(status: 501, code: "not-implemented")
        default: break
        }
        let service: AgentBarService
        do {
            service = try await self.backend.service(for: .read)
        } catch {
            return .error(status: 503, code: "config-unavailable")
        }
        do {
            switch route {
            case .v1Version:
                return await .json(VersionDocument(
                    machine: service.config.machine.id,
                    version: self.backend.appVersion))
            case .v1Accounts:
                return try await .json(service.accounts(provider: query.provider))
            case .v1Usage:
                return try await .json(service.usage(
                    role: query.role,
                    agentID: query.agent,
                    provider: query.provider,
                    include: query.include))
            case .v1Chain:
                return try await .json(service.chain(role: query.role))
            case .v1Recommend:
                return try await .json(service.recommend(
                    role: query.role,
                    agentID: query.agent,
                    current: query.current,
                    impliedHeartbeat: principal.scopes.contains(.agentsWrite)))
            case .v1Agents:
                return try await .json(service.agents(includeStale: query.includeStale))
            case .v1LeasesList:
                return try await .json(service.leases())
            default:
                return .error(status: 501, code: "not-implemented")
            }
        } catch {
            return .json(error.dto, status: error.httpStatus, headers: error.retryable ? [("Retry-After", "1")] : [])
        }
    }
}

/// Unstructured work lets the response deadline finish even when shared usage ignores waiter cancellation.
/// The cache owns the fetch lifetime; cancelling a waiter must not cancel that fetch.
actor APIReadDeadline {
    private var continuation: CheckedContinuation<APIResponse, Never>?
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    func run(
        timeout: TimeInterval,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void,
        operation: @escaping @Sendable () async -> APIResponse) async -> APIResponse
    {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.work = Task { await self.finish(operation()) }
            self.timer = Task {
                do {
                    try await sleep(timeout)
                    self.finish(.error(status: 504, code: "timeout"))
                } catch {
                    // The response arrived before its deadline.
                }
            }
        }
    }

    private func finish(_ response: APIResponse) {
        guard let continuation else { return }
        self.continuation = nil
        self.timer?.cancel()
        self.timer = nil
        self.work?.cancel()
        self.work = nil
        continuation.resume(returning: response)
    }
}
