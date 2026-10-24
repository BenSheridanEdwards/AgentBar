import AgentBarKit
import Foundation
import Testing

struct APIRouteScopeTests {
    private static let scopes: [APIRoute: APIScope] = [
        .health: .read,
        .legacyAccounts: .read,
        .legacyUsage: .read,
        .legacyCost: .read,
        .dashboardSnapshot: .read,
        .v1Version: .read,
        .v1Accounts: .read,
        .v1Usage: .read,
        .v1Chain: .read,
        .v1Recommend: .read,
        .v1Agents: .read,
        .v1Peers: .read,
        .v1LeasesList: .read,
        .v1Events: .read,
        .v1AgentsRegister: .agentsWrite,
        .v1AgentsHeartbeat: .agentsWrite,
        .v1AgentsUnregister: .agentsWrite,
        .v1SwitchDryRun: .accountsSwitch,
        .v1SwitchApply: .accountsSwitch,
        .v1LeaseClaim: .accountsSwitch,
        .v1PeerState: .peer,
    ]

    @Test func `every route declares the expected required scope`() {
        #expect(Set(Self.scopes.keys) == Set(APIRoute.allCases))
        for route in APIRoute.allCases {
            #expect(route.requiredScope == Self.scopes[route], "Scope drift for \(route)")
        }
    }

    @Test(arguments: APIRoute.allCases)
    func `a read-only principal is forbidden from every non-read route`(_ route: APIRoute) throws {
        let digest = try #require(APITokenDigest(bytes: Array(repeating: 1, count: 32)))
        let record = APITokenRecord(
            name: "fleet",
            digest: digest,
            scopes: [.read],
            createdAt: Fixtures.now,
            expiresAt: nil)
        let authorizer = APIAuthorizer(records: [record], hasher: FixedHasher(value: digest), clock: ManualClock())
        let principal = APIPrincipal(name: "fleet", scopes: [.read])
        let expected: APIAuthDecision = route.requiredScope == .read
            ? .allowed(principal)
            : .forbidden(principal: principal, requiredScope: route.requiredScope)
        #expect(authorizer.authorize(authorizationHeader: "Bearer fixture", requiring: route.requiredScope) == expected)
    }

    @Test func `route scopes match every documented OpenAPI operation`() throws {
        let operations: [String: [APIRoute]] = [
            "GET /health": [.health],
            "GET /api/v1/version": [.v1Version],
            "GET /api/v1/accounts": [.v1Accounts],
            "GET /api/v1/usage": [.v1Usage],
            "GET /api/v1/chain": [.v1Chain],
            "GET /api/v1/recommend": [.v1Recommend],
            "GET /api/v1/agents": [.v1Agents],
            "GET /api/v1/peers": [.v1Peers],
            "GET /api/v1/leases": [.v1LeasesList],
            "GET /api/v1/events": [.v1Events],
            "POST /api/v1/agents/register": [.v1AgentsRegister],
            "POST /api/v1/agents/heartbeat": [.v1AgentsHeartbeat],
            "POST /api/v1/agents/unregister": [.v1AgentsUnregister],
            "POST /api/v1/accounts/switch": [.v1SwitchDryRun, .v1SwitchApply],
            "POST /api/v1/leases": [.v1LeaseClaim],
            "GET /api/v1/peer/state": [.v1PeerState],
        ]
        let expected = operations.mapValues { Set($0.map(\.requiredScope.rawValue)) }
        let documented = try OpenAPISchemaIndex.load().operationScopes()
        #expect(documented == expected)
        let documentedRoutes = Set(operations.values.flatMap(\.self))
        let legacyRoutes: Set<APIRoute> = [.legacyAccounts, .legacyUsage, .legacyCost, .dashboardSnapshot]
        #expect(documentedRoutes.union(legacyRoutes) == Set(APIRoute.allCases))
    }

    @Test(arguments: [APIRoute.v1SwitchDryRun, .v1SwitchApply], [APIScope.read, .agentsWrite, .accountsSwitch])
    func `both switch modes require an accounts switch token`(_ route: APIRoute, _ scope: APIScope) throws {
        let digest = try #require(APITokenDigest(bytes: Array(repeating: 2, count: 32)))
        let scopes: Set<APIScope> = [.read, scope]
        let record = APITokenRecord(
            name: "fixture",
            digest: digest,
            scopes: scopes,
            createdAt: Fixtures.now,
            expiresAt: nil)
        let authorizer = APIAuthorizer(records: [record], hasher: FixedHasher(value: digest), clock: ManualClock())
        let principal = APIPrincipal(name: "fixture", scopes: scopes)
        let expected: APIAuthDecision = scope == .accountsSwitch
            ? .allowed(principal)
            : .forbidden(principal: principal, requiredScope: .accountsSwitch)

        #expect(authorizer.authorize(authorizationHeader: "Bearer fixture", requiring: route.requiredScope) == expected)
    }

    @Test func `operation scope extraction ignores descriptions and preserves method distinctions`() throws {
        let yaml = """
        paths:
          /example:
            description: |
              get:
                security:
                  - bearerAuth: [decoy]
            get:
              security:
                - bearerAuth: [read]
            post:
              security:
                - bearerAuth: ['accounts:switch']
                - bearerAuth: [read]
        \(Self.schemaFixture)
        """
        let scopes = try OpenAPISchemaIndex(yaml: yaml).operationScopes()
        #expect(scopes == ["GET /example": ["read"], "POST /example": ["read", "accounts:switch"]])
    }

    @Test(arguments: [
        "summary: Missing security",
        "security: []",
        "security:\n        - bearerAuth: []",
        "security:\n        - bearerAuth: [read, read]",
        "security:\n        - bearerAuth: [read, peer]",
        "security:\n        - bearerAuth: [read",
        "security:\n        - bearerAuth:\n            - read",
        "security:\n        - otherAuth: [read]",
        "security:\n        - bearerAuth: [read]\n          otherAuth: [peer]",
    ])
    func `missing or unsupported operation security fails loudly`(_ declaration: String) {
        let yaml = "paths:\n  /example:\n    get:\n      \(declaration)\n\(Self.schemaFixture)"
        #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
            try OpenAPISchemaIndex(yaml: yaml).operationScopes()
        }
    }

    @Test(arguments: ["", "paths: {}\n", "paths:\n  /example:\n    summary: No operation\n"])
    func `missing or unsupported paths fail loudly`(_ declaration: String) {
        #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
            try OpenAPISchemaIndex(yaml: declaration + Self.schemaFixture).operationScopes()
        }
    }

    private static let schemaFixture = """
    components:
      schemas:
        Example:
          type: object
          properties:
            id: { type: string }
    """

    private struct FixedHasher: APITokenHashing {
        let value: APITokenDigest

        func digest(of token: String) -> APITokenDigest { self.value }
    }
}
