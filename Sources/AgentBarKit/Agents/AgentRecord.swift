import Foundation

public struct ModelSlot: Codable, Hashable, Sendable {
    public let model: String
    public let provider: AccountProvider
    public let accountKey: AccountKey?

    public init(model: String, provider: AccountProvider, accountKey: AccountKey? = nil) {
        self.model = model
        self.provider = provider
        self.accountKey = accountKey
    }
}

public struct CurrentAccount: Codable, Hashable, Sendable {
    public let provider: AccountProvider
    public let accountKey: AccountKey?
    public let accountId: String?

    public init(provider: AccountProvider, accountKey: AccountKey? = nil, accountId: String? = nil) {
        self.provider = provider
        self.accountKey = accountKey
        self.accountId = accountId
    }
}

/// Validated, sanitized registration input. The receiving store supplies the machine and timestamps.
public struct AgentRegistration: Hashable, Sendable {
    public let id: AgentID?
    public let avatar: String?
    public let name: String
    public let origin: String
    public let role: AgentRole
    public let currentTask: String?
    public let planner: ModelSlot?
    public let executor: ModelSlot?
    public let current: CurrentAccount?
    public let pid: Int32?
    public let handoffFrom: String?

    public init(
        name: String,
        origin: String,
        role: AgentRole,
        id: AgentID? = nil,
        avatar: String? = nil,
        currentTask: String? = nil,
        planner: ModelSlot? = nil,
        executor: ModelSlot? = nil,
        current: CurrentAccount? = nil,
        pid: Int32? = nil,
        handoffFrom: String? = nil)
    {
        self.id = id
        self.avatar = avatar
        self.name = name
        self.origin = origin
        self.role = role
        self.currentTask = currentTask
        self.planner = planner
        self.executor = executor
        self.current = current
        self.pid = pid
        self.handoffFrom = handoffFrom
    }
}

public struct AgentHeartbeat: Hashable, Sendable {
    public let agentID: AgentID
    /// Outer nil leaves a field unchanged; an inner nil explicitly clears it.
    public let currentTask: String??
    public let current: CurrentAccount??
    public let planner: ModelSlot??
    public let executor: ModelSlot??

    public init(
        agentID: AgentID,
        currentTask: String?? = nil,
        current: CurrentAccount?? = nil,
        planner: ModelSlot?? = nil,
        executor: ModelSlot?? = nil)
    {
        self.agentID = agentID
        self.currentTask = currentTask
        self.current = current
        self.planner = planner
        self.executor = executor
    }
}

public struct AgentRecord: Codable, Hashable, Sendable {
    public let id: AgentID
    public var avatar: String?
    public var name: String
    public var origin: String
    public let machine: MachineID
    public var role: AgentRole
    public var currentTask: String?
    public var planner: ModelSlot?
    public var executor: ModelSlot?
    public var current: CurrentAccount?
    /// Local metadata only; never exposed by the wire Agent DTO.
    public var pid: Int32?
    public var handoffFrom: String?
    public let registeredAt: Date
    public var lastHeartbeat: Date
    public var expiresAt: Date
    /// Read-time process status only; never persisted or used to move the prune deadline.
    public internal(set) var processExited = false

    private enum CodingKeys: String, CodingKey {
        case id, avatar, name, origin, machine, role, currentTask, planner, executor, current
        case pid, handoffFrom, registeredAt, lastHeartbeat, expiresAt
    }

    public init(
        id: AgentID,
        registration: AgentRegistration,
        machine: MachineID,
        now: Date,
        ttlSeconds: Int,
        registeredAt: Date? = nil)
    {
        self.id = id
        self.avatar = registration.avatar
        self.name = registration.name
        self.origin = registration.origin
        self.machine = machine
        self.role = registration.role
        self.currentTask = registration.currentTask
        self.planner = registration.planner
        self.executor = registration.executor
        self.current = registration.current
        self.pid = registration.pid
        self.handoffFrom = registration.handoffFrom
        self.registeredAt = registeredAt ?? now
        self.lastHeartbeat = now
        self.expiresAt = now.addingTimeInterval(TimeInterval(ttlSeconds))
    }

    public func isStale(at now: Date) -> Bool {
        self.processExited || now >= self.expiresAt
    }

    /// Provider-only slots are descriptive; only slots with an account identify actual use.
    public var accountUses: [(provider: AccountProvider, accountKey: AccountKey?)] {
        var uses: [(provider: AccountProvider, accountKey: AccountKey?)] = []
        if let current = self.current { uses.append((current.provider, current.accountKey)) }
        for slot in [self.planner, self.executor].compactMap(\.self) {
            if let key = slot.accountKey { uses.append((slot.provider, key)) }
        }
        return uses
    }
}
