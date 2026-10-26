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
    case recordTooLarge(maxBytes: Int)
    case busy
    case unavailable
}

public protocol AgentRegistryStoring: Sendable {
    func register(_ registration: AgentRegistration) async throws(RegistryError) -> AgentRecord
    func heartbeat(_ heartbeat: AgentHeartbeat) async throws(RegistryError) -> AgentRecord
    func unregister(_ id: AgentID) async throws(RegistryError) -> Bool
    func agent(_ id: AgentID) async throws(RegistryError) -> AgentRecord?
    func readOnlyAgent(_ id: AgentID) async throws(RegistryError) -> AgentRecord?
    func list(includeStale: Bool) async throws(RegistryError) -> [AgentRecord]
    func prune() async throws(RegistryError) -> [AgentID]
}

extension AgentRegistryStoring {
    public func readOnlyAgent(_ id: AgentID) async throws(RegistryError) -> AgentRecord? {
        try await self.agent(id)
    }
}

/// A single machine's registry, using only injected time, identity and process inputs.
public actor InMemoryAgentRegistryStore: AgentRegistryStoring {
    private let machine: MachineID
    private let policy: AgentsPolicy
    private let clock: any AgentBarClock
    private let idGenerator: any AgentIDGenerator
    private let liveness: (any PIDLiveness)?
    private var records: [AgentRecord] = []

    public init(
        machine: MachineID,
        policy: AgentsPolicy,
        clock: any AgentBarClock,
        idGenerator: any AgentIDGenerator = RandomAgentIDGenerator(),
        liveness: (any PIDLiveness)? = nil)
    {
        self.machine = machine
        self.policy = policy
        self.clock = clock
        self.idGenerator = idGenerator
        self.liveness = liveness
    }

    public func register(_ registration: AgentRegistration) throws(RegistryError) -> AgentRecord {
        let context = self.context()
        self.records = AgentRegistryLedger.prune(self.records, now: context.now).kept
        let result = try AgentRegistryLedger.register(
            registration, in: self.records, context: context, newID: self.idGenerator.next)
        self.records = result.records
        return result.record
    }

    public func heartbeat(_ heartbeat: AgentHeartbeat) throws(RegistryError) -> AgentRecord {
        let context = self.context()
        self.records = AgentRegistryLedger.prune(self.records, now: context.now).kept
        let result = try AgentRegistryLedger.heartbeat(heartbeat, in: self.records, context: context)
        self.records = result.records
        return result.record
    }

    public func unregister(_ id: AgentID) -> Bool {
        self.records = AgentRegistryLedger.prune(self.records, now: self.clock.now()).kept
        let result = AgentRegistryLedger.unregister(id, in: self.records, machine: self.machine)
        self.records = result.records
        return result.removed != nil
    }

    /// Stale records remain addressable until their prune deadline, allowing a heartbeat to revive them.
    public func agent(_ id: AgentID) -> AgentRecord? {
        AgentRegistryLedger.visible(self.records, context: self.context(), includeStale: true).first { $0.id == id }
    }

    public func list(includeStale: Bool) -> [AgentRecord] {
        AgentRegistryLedger.visible(self.records, context: self.context(), includeStale: includeStale)
    }

    public func prune() -> [AgentID] {
        let result = AgentRegistryLedger.prune(self.records, now: self.clock.now())
        self.records = result.kept
        return result.pruned
    }

    private func context() -> AgentRegistryLedger.Context {
        AgentRegistryLedger.Context(
            machine: self.machine, policy: self.policy, now: self.clock.now(), liveness: self.liveness)
    }
}
