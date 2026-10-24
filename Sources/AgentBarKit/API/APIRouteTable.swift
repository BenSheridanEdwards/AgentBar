import Foundation

/// Each exposed operation declares its scope before request decoding or service access.
enum APIRouteTable {
    struct Entry: Sendable {
        let method: String
        let path: String
        let route: APIRoute
        var queryKeys: Set<String> = []
    }

    static let entries: [Entry] = [
        Entry(method: "GET", path: "/health", route: .health),
        Entry(method: "GET", path: "/api/v1/version", route: .v1Version),
        Entry(method: "GET", path: "/api/v1/accounts", route: .v1Accounts, queryKeys: ["provider"]),
        Entry(
            method: "GET",
            path: "/api/v1/usage",
            route: .v1Usage,
            queryKeys: ["role", "agent", "provider", "include"]),
        Entry(method: "GET", path: "/api/v1/chain", route: .v1Chain, queryKeys: ["role"]),
        Entry(method: "GET", path: "/api/v1/recommend", route: .v1Recommend, queryKeys: ["role", "agent", "current"]),
        Entry(method: "GET", path: "/api/v1/agents", route: .v1Agents, queryKeys: ["includeStale", "since"]),
        Entry(method: "POST", path: "/api/v1/agents/register", route: .v1AgentsRegister),
        Entry(method: "POST", path: "/api/v1/agents/heartbeat", route: .v1AgentsHeartbeat),
        Entry(method: "POST", path: "/api/v1/agents/unregister", route: .v1AgentsUnregister),
        Entry(method: "POST", path: "/api/v1/accounts/switch", route: .v1SwitchApply),
        Entry(method: "GET", path: "/api/v1/leases", route: .v1LeasesList, queryKeys: ["since"]),
        Entry(method: "POST", path: "/api/v1/leases", route: .v1LeaseClaim),
        Entry(method: "GET", path: "/api/v1/peers", route: .v1Peers),
        Entry(method: "GET", path: "/api/v1/events", route: .v1Events),
        Entry(method: "GET", path: "/api/v1/peer/state", route: .v1PeerState),
    ]
}
