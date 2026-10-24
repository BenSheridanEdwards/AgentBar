/// Data routes declare their scope before a handler can authorize access.
public enum APIRoute: String, CaseIterable, Sendable {
    case health
    case legacyAccounts
    case legacyUsage
    case legacyCost
    case dashboardSnapshot
    case v1Version
    case v1Accounts
    case v1Usage
    case v1Chain
    case v1Recommend
    case v1Agents
    case v1Peers
    case v1LeasesList
    case v1Events
    case v1AgentsRegister
    case v1AgentsHeartbeat
    case v1AgentsUnregister
    case v1SwitchDryRun
    case v1SwitchApply
    case v1LeaseClaim
    case v1PeerState

    public var requiredScope: APIScope {
        switch self {
        case .health, .legacyAccounts, .legacyUsage, .legacyCost, .dashboardSnapshot,
             .v1Version, .v1Accounts, .v1Usage, .v1Chain, .v1Recommend, .v1Agents, .v1Peers, .v1LeasesList,
             .v1Events:
            .read
        case .v1AgentsRegister, .v1AgentsHeartbeat, .v1AgentsUnregister:
            .agentsWrite
        case .v1SwitchDryRun, .v1SwitchApply, .v1LeaseClaim:
            .accountsSwitch
        case .v1PeerState:
            .peer
        }
    }
}
