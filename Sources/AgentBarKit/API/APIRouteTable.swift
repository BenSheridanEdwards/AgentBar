import Foundation

/// Only implemented reads and explicitly deferred operations are exposed here.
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
        Entry(method: "GET", path: "/api/v1/leases", route: .v1LeasesList, queryKeys: ["since"]),
        Entry(method: "POST", path: "/api/v1/leases", route: .v1LeaseClaim),
        Entry(method: "GET", path: "/api/v1/peers", route: .v1Peers),
        Entry(method: "GET", path: "/api/v1/events", route: .v1Events),
        Entry(method: "GET", path: "/api/v1/peer/state", route: .v1PeerState),
    ]
}
