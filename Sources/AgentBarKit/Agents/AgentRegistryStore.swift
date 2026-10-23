import Foundation

public protocol AgentIDGenerator: Sendable {
    func next() -> AgentID
}

public struct RandomAgentIDGenerator: AgentIDGenerator {
    public init() {}

    public func next() -> AgentID {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        var random = SystemRandomNumberGenerator()
        let suffix = String((0..<12).map { _ in alphabet[Int.random(in: alphabet.indices, using: &random)] })
        return AgentID(rawValue: "agt-\(suffix)")!
    }
}

public enum RegistryError: Error, Equatable, Sendable {
    case unknownAgent(AgentID)
    case registryFull(max: Int)
}

public protocol AgentRegistryStoring: Sendable {
    func register(_ registration: AgentRegistration) async throws(RegistryError) -> AgentRecord
    func heartbeat(_ heartbeat: AgentHeartbeat) async throws(RegistryError) -> AgentRecord
    func unregister(_ id: AgentID) async -> Bool
    func agent(_ id: AgentID) async -> AgentRecord?
    func list(includeStale: Bool) async -> [AgentRecord]
    func prune() async -> [AgentID]
}

/// A single machine's registry. The clock and ID generator are the only external inputs.
public actor InMemoryAgentRegistryStore: AgentRegistryStoring {
    private let machine: MachineID
    private let policy: AgentsPolicy
    private let clock: any AgentBarClock
    private let idGenerator: any AgentIDGenerator
    private var records: [AgentID: AgentRecord] = [:]

    public init(
        machine: MachineID,
        policy: AgentsPolicy,
        clock: any AgentBarClock,
        idGenerator: any AgentIDGenerator = RandomAgentIDGenerator())
    {
        self.machine = machine
        self.policy = policy
        self.clock = clock
        self.idGenerator = idGenerator
    }

    public func register(_ registration: AgentRegistration) throws(RegistryError) -> AgentRecord {
        let now = self.clock.now()
        self.prune(at: now)
        let previous = registration.id.flatMap { self.records[$0] }
        guard previous != nil || self.records.count < self.policy.maxAgents else {
            throw .registryFull(max: self.policy.maxAgents)
        }
        let id: AgentID = if let requestedID = registration.id {
            requestedID
        } else {
            try self.nextAvailableID()
        }
        let record = AgentRecord(
            id: id,
            registration: registration,
            machine: self.machine,
            now: now,
            ttlSeconds: self.policy.ttlSeconds,
            registeredAt: previous?.registeredAt)
        self.records[id] = record
        return record
    }

    public func heartbeat(_ heartbeat: AgentHeartbeat) throws(RegistryError) -> AgentRecord {
        let now = self.clock.now()
        guard var record = self.records[heartbeat.agentID], !self.isPruneEligible(record, at: now) else {
            throw .unknownAgent(heartbeat.agentID)
        }
        if let task = heartbeat.currentTask { record.currentTask = task }
        if let current = heartbeat.current { record.current = current }
        if let planner = heartbeat.planner { record.planner = planner }
        if let executor = heartbeat.executor { record.executor = executor }
        record.lastHeartbeat = now
        record.expiresAt = now.addingTimeInterval(TimeInterval(self.policy.ttlSeconds))
        self.records[record.id] = record
        return record
    }

    public func unregister(_ id: AgentID) -> Bool {
        self.records.removeValue(forKey: id) != nil
    }

    /// Stale records remain addressable until their prune deadline, allowing a heartbeat to revive them.
    public func agent(_ id: AgentID) -> AgentRecord? {
        guard let record = self.records[id], !self.isPruneEligible(record, at: self.clock.now()) else { return nil }
        return record
    }

    public func list(includeStale: Bool) -> [AgentRecord] {
        let now = self.clock.now()
        return self.records.values.filter {
            !self.isPruneEligible($0, at: now) && (includeStale || !$0.isStale(at: now))
        }.sorted { $0.id.rawValue < $1.id.rawValue }
    }

    public func prune() -> [AgentID] {
        self.prune(at: self.clock.now())
    }

    @discardableResult
    private func prune(at now: Date) -> [AgentID] {
        let ids = self.records.values.filter { self.isPruneEligible($0, at: now) }
            .map(\.id).sorted { $0.rawValue < $1.rawValue }
        for id in ids {
            self.records.removeValue(forKey: id)
        }
        return ids
    }

    private func isPruneEligible(_ record: AgentRecord, at now: Date) -> Bool {
        now >= record.lastHeartbeat.addingTimeInterval(2 * TimeInterval(self.policy.ttlSeconds))
    }

    private func nextAvailableID() throws(RegistryError) -> AgentID {
        // Bound attempts so a faulty injected generator cannot keep the actor occupied indefinitely.
        for _ in 0...self.records.count {
            let id = self.idGenerator.next()
            if self.records[id] == nil { return id }
        }
        throw .registryFull(max: self.policy.maxAgents)
    }
}
