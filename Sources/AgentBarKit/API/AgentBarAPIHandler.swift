import Foundation

public enum APIServicePurpose: Sendable {
    case read, write, applySwitch
}

public protocol AgentBarAPIBackend: Sendable {
    var appVersion: String? { get }
    func service(for purpose: APIServicePurpose) async throws -> AgentBarService
}

public struct AgentBarAPIHandler: Sendable {
    let gate: APIGate
    let backend: any AgentBarAPIBackend
    let hasher: any APITokenHashing
    let requestTimeout: TimeInterval
    let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        tokens: @escaping @Sendable () -> [APITokenRecord],
        hasher: any APITokenHashing,
        limiters: APILimiters,
        backend: any AgentBarAPIBackend,
        clock: any AgentBarClock,
        requestTimeout: TimeInterval = 30,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) })
    {
        self.init(
            gate: APIGate(
                authorizer: { APIAuthorizer(records: tokens(), hasher: hasher, clock: clock) },
                limiters: limiters),
            backend: backend,
            hasher: hasher,
            requestTimeout: requestTimeout,
            sleep: sleep)
    }

    public init(
        gate: APIGate,
        backend: any AgentBarAPIBackend,
        hasher: any APITokenHashing,
        requestTimeout: TimeInterval = 30,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) })
    {
        self.sleep = sleep
        self.gate = gate
        self.backend = backend
        self.hasher = hasher
        self.requestTimeout = requestTimeout.isFinite ? min(86400, max(0, requestTimeout)) : 30
    }

    public func handle(_ request: APIRequest) async -> APIResponse {
        let paths = APIRouteTable.entries.filter { $0.path == request.path }
        guard !paths.isEmpty else { return .error(status: 404, code: "not-found") }
        guard let entry = paths.first(where: { $0.method == request.method }) else {
            return .error(
                status: 405,
                code: "method-not-allowed",
                headers: [("Allow", paths.map(\.method).joined(separator: ", "))])
        }
        let principal: APIPrincipal
        switch self.gate.authorize(request, requiring: entry.route.requiredScope) {
        case let .allowed(value): principal = value
        case let .rejected(response): return response
        }
        let query: APIQuery
        do {
            query = try APIQuery(request.query, allowed: entry.queryKeys)
        } catch {
            return .json(error.dto, status: error.httpStatus)
        }
        if query.hasCursor { return .error(status: 410, code: "cursor-expired") }
        let response: APIResponse = if request.method == "POST" {
            await self.write(entry.route, request: request, principal: principal)
        } else if self.requestTimeout > 0 {
            await OperationDeadline<APIResponse>().run(
                timeout: self.requestTimeout,
                sleep: self.sleep,
                timeoutValue: { .error(status: 504, code: "timeout") },
                operation: { await self.read(entry.route, query: query, principal: principal) })
        } else {
            await self.read(entry.route, query: query, principal: principal)
        }
        return APIETag.apply(to: response, request: request, hasher: self.hasher)
    }
}
