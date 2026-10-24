import Foundation
@testable import AgentBarKit

/// Wire credentials cover CLI-created principals and explicitly scoped token-file principals.
enum APIContractCredential: String, CaseIterable, Sendable {
    case missing, basic, short, invalid, expired, read, register, switcher, all, peer, writeOnly, switchOnly

    var scopes: Set<APIScope> {
        switch self {
        case .register: [.read, .agentsWrite]
        case .switcher: [.read, .accountsSwitch]
        case .all: [.read, .agentsWrite, .accountsSwitch, .peer]
        case .peer: [.peer]
        case .writeOnly: [.agentsWrite]
        case .switchOnly: [.accountsSwitch]
        default: [.read]
        }
    }

    var authenticated: Bool {
        switch self {
        case .missing, .basic, .short, .invalid, .expired: false
        default: true
        }
    }

    var authorization: String? {
        switch self {
        case .missing: nil
        case .basic: "Basic fixture"
        case .short: "Bearer " + String(repeating: "x", count: 31)
        case .invalid: "Bearer " + String(repeating: "i", count: 40)
        default: "Bearer " + APIFixtures.token
        }
    }
}

enum APIContractFixtures {
    private static let operationScopes = Result { try OpenAPISchemaIndex.load().operationScopes() }

    struct RouteCredential: Sendable {
        let entry: APIRouteTable.Entry
        let credential: APIContractCredential
    }

    static let authorizedEntries = Self.entries.flatMap { entry in
        APIContractCredential.allCases.filter {
            $0.authenticated && $0.scopes.contains(entry.route.requiredScope)
        }.map { RouteCredential(entry: entry, credential: $0) }
    }

    static let authorizedWrites = Self.authorizedEntries.filter {
        $0.entry.method == "POST" && !Self.isDeferred($0.entry)
    }

    static let authorizedReads = Self.authorizedEntries.filter {
        $0.entry.method == "GET" && !Self.isDeferred($0.entry)
    }

    static let authorizedServices = Self.authorizedEntries.filter {
        $0.entry.path != "/health" && !Self.isDeferred($0.entry)
    }

    static let entries = APIRouteTable.entries
    static let writeEntries = Self.entries.filter { $0.method == "POST" && $0.path != "/api/v1/leases" }
    static let readEntries = Self.entries.filter { $0.method == "GET" && !Self.isDeferred($0) }
    static let serviceEntries = Self.entries.filter { $0.path != "/health" && !Self.isDeferred($0) }

    static func isDeferred(_ entry: APIRouteTable.Entry) -> Bool {
        switch entry.route {
        case .v1Peers, .v1Events, .v1PeerState, .v1LeaseClaim: true
        default: false
        }
    }

    static func requiredScopes(_ entry: APIRouteTable.Entry) throws -> Set<String> {
        let operation = "\(entry.method) \(entry.path)"
        guard let scopes = try Self.operationScopes.get()[operation] else {
            throw OpenAPISchemaIndex.ExtractionError(description: "Missing operation scopes for \(operation)")
        }
        return scopes
    }

    static func expectedStatus(_ entry: APIRouteTable.Entry, credential: APIContractCredential) throws -> Int {
        let required = try self.requiredScopes(entry)
        guard credential.authenticated else { return 401 }
        guard !required.isDisjoint(with: credential.scopes.map(\.rawValue)) else { return 403 }
        return self.isDeferred(entry) ? 501 : 200
    }

    static func request(
        entry: APIRouteTable.Entry,
        credential: APIContractCredential = .all) throws -> APIRequest
    {
        let body: Data = switch entry.route {
        case .v1AgentsRegister: try AgentBarJSON.encoder().encode(ServiceFixture.request())
        case .v1AgentsHeartbeat:
            try AgentBarJSON.encoder().encode(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
        case .v1AgentsUnregister:
            try AgentBarJSON.encoder().encode(UnregisterAgentRequest(agentId: ServiceFixture.id.rawValue))
        case .v1SwitchApply, .v1SwitchDryRun:
            try AgentBarJSON.encoder().encode(SwitchRequest(
                agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent))
        default: Data()
        }
        var query: [(String, String?)] = []
        if entry.route == .v1Usage { query = [("include", "agents,chains,peers,leases")] }
        if entry.route == .v1Recommend { query = [("agent", ServiceFixture.id.rawValue)] }
        return APIRequest(
            method: entry.method,
            path: entry.path,
            query: query,
            authorization: credential.authorization,
            contentType: "application/json",
            host: "127.0.0.1:8765",
            body: body,
            remoteKey: "127.0.0.1")
    }

    static func handler(
        service: AgentBarService,
        clock: ManualClock,
        credential: APIContractCredential = .all) -> AgentBarAPIHandler
    {
        self.makeHandler(backend: APIFixtureBackend(value: service), clock: clock, credential: credential)
    }

    static func makeHandler(
        backend: any AgentBarAPIBackend,
        clock: ManualClock,
        credential: APIContractCredential = .all,
        timeout: TimeInterval = 0,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) })
        -> AgentBarAPIHandler
    {
        let records = [APITokenRecord(
            name: credential.rawValue,
            digest: APIFixtureHasher().digest(of: APIFixtures.token),
            scopes: credential.scopes,
            createdAt: clock.now().addingTimeInterval(-60),
            expiresAt: credential == .expired ? clock.now().addingTimeInterval(-1) : nil)]
        return AgentBarAPIHandler(
            tokens: { records },
            hasher: APIFixtureHasher(),
            limiters: APILimiters(clock: clock),
            backend: backend,
            clock: clock,
            requestTimeout: timeout,
            sleep: sleep)
    }
}
