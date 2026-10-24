import Foundation

public struct AgentDTO: Codable, Hashable, Sendable {
    public let id: AgentID
    public let avatar: String?
    public let name: String
    public let origin: String
    public let machine: MachineID
    public let role: AgentRole
    public let currentTask: String?
    public let planner: ModelSlot?
    public let executor: ModelSlot?
    public let current: CurrentAccount?
    public let tier: Tier
    public let plannerTier: Tier?
    public let preferenceRank: Int?
    public let registeredAt: Date
    public let lastHeartbeat: Date
    public let expiresAt: Date
    public let stale: Bool
    public let handoffFrom: String?

    public init(record: AgentRecord, policy: AccountPolicy, evaluation: PolicyEvaluation?, now: Date) {
        let tiers = AgentTierResolver.resolve(record: record, policy: policy, evaluation: evaluation)
        self.id = record.id
        self.avatar = record.avatar
        self.name = record.name
        self.origin = record.origin
        self.machine = record.machine
        self.role = record.role
        self.currentTask = record.currentTask
        self.planner = record.planner
        self.executor = record.executor
        self.current = record.current
        self.tier = tiers.tier
        self.plannerTier = tiers.plannerTier
        self.preferenceRank = tiers.preferenceRank
        self.registeredAt = record.registeredAt
        self.lastHeartbeat = record.lastHeartbeat
        self.expiresAt = record.expiresAt
        self.stale = record.isStale(at: now)
        self.handoffFrom = record.handoffFrom
    }

    private enum CodingKeys: String, CodingKey {
        case id, avatar, name, origin, machine, role, currentTask, planner, executor, current
        case tier, plannerTier, preferenceRank, registeredAt, lastHeartbeat, expiresAt, stale, handoffFrom
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.id, forKey: .id)
        try container.encodeNullable(self.avatar, forKey: .avatar)
        try container.encode(self.name, forKey: .name)
        try container.encode(self.origin, forKey: .origin)
        try container.encode(self.machine, forKey: .machine)
        try container.encode(self.role, forKey: .role)
        try container.encodeNullable(self.currentTask, forKey: .currentTask)
        try container.encodeNullable(self.planner, forKey: .planner)
        try container.encodeNullable(self.executor, forKey: .executor)
        try container.encodeNullable(self.current, forKey: .current)
        try container.encode(self.tier, forKey: .tier)
        try container.encodeNullable(self.plannerTier, forKey: .plannerTier)
        try container.encodeNullable(self.preferenceRank, forKey: .preferenceRank)
        try container.encode(self.registeredAt, forKey: .registeredAt)
        try container.encode(self.lastHeartbeat, forKey: .lastHeartbeat)
        try container.encode(self.expiresAt, forKey: .expiresAt)
        try container.encode(self.stale, forKey: .stale)
        try container.encodeNullable(self.handoffFrom, forKey: .handoffFrom)
    }
}

extension CurrentAccount {
    private enum WireCodingKeys: String, CodingKey {
        case provider, accountKey, accountId
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: WireCodingKeys.self)
        try container.encode(self.provider, forKey: .provider)
        try container.encodeNullable(self.accountKey, forKey: .accountKey)
        try container.encodeNullable(self.accountId, forKey: .accountId)
    }
}

public struct AgentsDocument: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let machine: MachineID
    public let agents: [AgentDTO]

    public init(machine: MachineID, agents: [AgentDTO]) {
        self.schemaVersion = AgentBarKit.schemaVersion
        self.machine = machine
        self.agents = agents
    }
}

public struct HeartbeatResult: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let ok: Bool
    public let expiresAt: Date
    public let tier: Tier
    public let preferenceRank: Int?
    public let shouldSwitch: Bool
    public let leaseConflict: Bool
    public let warnings: [PolicyWarning]?

    public init(
        agent: AgentDTO,
        shouldSwitch: Bool,
        leaseConflict: Bool = false,
        warnings: [PolicyWarning] = [])
    {
        self.schemaVersion = AgentBarKit.schemaVersion
        self.ok = true
        self.expiresAt = agent.expiresAt
        self.tier = agent.tier
        self.preferenceRank = agent.preferenceRank
        self.shouldSwitch = shouldSwitch
        self.leaseConflict = leaseConflict
        self.warnings = warnings.isEmpty ? nil : warnings
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, ok, expiresAt, tier, preferenceRank, shouldSwitch, leaseConflict, warnings
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.schemaVersion, forKey: .schemaVersion)
        try container.encode(self.ok, forKey: .ok)
        try container.encode(self.expiresAt, forKey: .expiresAt)
        try container.encode(self.tier, forKey: .tier)
        try container.encodeNullable(self.preferenceRank, forKey: .preferenceRank)
        try container.encode(self.shouldSwitch, forKey: .shouldSwitch)
        try container.encode(self.leaseConflict, forKey: .leaseConflict)
        try container.encodeIfPresent(self.warnings, forKey: .warnings)
    }
}

public struct UnregisterAgentResult: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let ok: Bool
    public let agentId: AgentID
    public let registered: Bool
    public let releasedLeases: [LeaseID]

    public init(agentId: AgentID, registered: Bool, releasedLeases: [LeaseID]) {
        self.schemaVersion = AgentBarKit.schemaVersion
        self.ok = true
        self.agentId = agentId
        self.registered = registered
        self.releasedLeases = releasedLeases
    }
}
