import Foundation

/// Pure registry rules. Callers supply time, identities and optional process liveness.
public enum AgentRegistryLedger {
    public struct Context: Sendable {
        public let machine: MachineID
        public let policy: AgentsPolicy
        public let now: Date
        public let liveness: (any PIDLiveness)?

        public init(
            machine: MachineID,
            policy: AgentsPolicy,
            now: Date,
            liveness: (any PIDLiveness)? = nil)
        {
            self.machine = machine
            self.policy = policy
            self.now = now
            self.liveness = liveness
        }
    }

    public static func prune(_ records: [AgentRecord], now: Date) -> (kept: [AgentRecord], pruned: [AgentID]) {
        var kept: [AgentRecord] = []
        var pruned: [AgentID] = []
        for record in records {
            // Keep each record's original TTL, including records from a previous machine identity.
            let ttl = record.expiresAt.timeIntervalSince(record.lastHeartbeat)
            if now >= record.expiresAt.addingTimeInterval(ttl) {
                pruned.append(record.id)
            } else {
                kept.append(record)
            }
        }
        return (kept, pruned.sorted { $0.rawValue < $1.rawValue })
    }

    public static func register(
        _ registration: AgentRegistration,
        in records: [AgentRecord],
        context: Context,
        newID: () -> AgentID) throws(RegistryError) -> (records: [AgentRecord], record: AgentRecord)
    {
        let kept = self.prune(records, now: context.now).kept
        let local = kept.filter { $0.machine == context.machine }
        let previous = local.first { $0.id == registration.id }
        guard previous != nil || local.count < context.policy.maxAgents else {
            throw .registryFull(max: context.policy.maxAgents)
        }
        let id: AgentID = if let requestedID = registration.id {
            requestedID
        } else {
            try self.nextAvailableID(in: kept, maxAgents: context.policy.maxAgents, newID: newID)
        }
        let record = AgentRecord(
            id: id,
            registration: registration,
            machine: context.machine,
            now: context.now,
            ttlSeconds: context.policy.ttlSeconds,
            registeredAt: previous?.registeredAt)
        try self.checkSize(record)
        return (kept.filter { $0.machine != context.machine || $0.id != id } + [record], record)
    }

    public static func heartbeat(
        _ heartbeat: AgentHeartbeat,
        in records: [AgentRecord],
        context: Context) throws(RegistryError) -> (records: [AgentRecord], record: AgentRecord)
    {
        var kept = self.prune(records, now: context.now).kept
        guard let index = kept.firstIndex(where: {
            $0.machine == context.machine && $0.id == heartbeat.agentID
        }) else { throw .unknownAgent(heartbeat.agentID) }
        var record = kept[index]
        if let task = heartbeat.currentTask { record.currentTask = task }
        if let current = heartbeat.current { record.current = current }
        if let planner = heartbeat.planner { record.planner = planner }
        if let executor = heartbeat.executor { record.executor = executor }
        record.lastHeartbeat = context.now
        record.expiresAt = context.now.addingTimeInterval(TimeInterval(context.policy.ttlSeconds))
        record.processExited = false
        try self.checkSize(record)
        kept[index] = record
        return (kept, record)
    }

    public static func unregister(
        _ id: AgentID,
        in records: [AgentRecord],
        machine: MachineID) -> (records: [AgentRecord], removed: AgentRecord?)
    {
        let removed = records.first { $0.machine == machine && $0.id == id }
        return (records.filter { $0.machine != machine || $0.id != id }, removed)
    }

    public static func visible(_ records: [AgentRecord], context: Context, includeStale: Bool) -> [AgentRecord] {
        self.prune(records, now: context.now).kept.filter { $0.machine == context.machine }.map { stored in
            var record = stored
            record.processExited = record.pid.map { context.liveness?.isRunning($0) == false } ?? false
            return record
        }.filter { includeStale || !$0.isStale(at: context.now) }.sorted { $0.id.rawValue < $1.id.rawValue }
    }

    public static func encodedSize(_ record: AgentRecord) -> Int {
        (try? AgentBarJSON.encoder().encode(record).count) ?? Int.max
    }

    private static func checkSize(_ record: AgentRecord) throws(RegistryError) {
        // Wire inputs are validated first, but direct model initializers must also bound encoding work.
        let text: [String?] = [
            record.id.rawValue, record.machine.rawValue, record.avatar, record.name, record.origin,
            record.currentTask, record.planner?.model, record.planner?.accountKey?.rawValue,
            record.executor?.model, record.executor?.accountKey?.rawValue,
            record.current?.accountId, record.current?.accountKey?.rawValue, record.handoffFrom,
        ]
        var remaining = AgentRegistryLimits.maxRecordBytes
        for value in text.compactMap(\.self) {
            let count = value.utf8.prefix(remaining + 1).count
            guard count <= remaining else {
                throw .recordTooLarge(maxBytes: AgentRegistryLimits.maxRecordBytes)
            }
            remaining -= count
        }
        guard self.encodedSize(record) <= AgentRegistryLimits.maxRecordBytes else {
            throw .recordTooLarge(maxBytes: AgentRegistryLimits.maxRecordBytes)
        }
    }

    private static func nextAvailableID(
        in records: [AgentRecord],
        maxAgents: Int,
        newID: () -> AgentID) throws(RegistryError) -> AgentID
    {
        let used = Set(records.map(\.id))
        // Bound attempts so a faulty generator cannot occupy the store indefinitely.
        for _ in 0...records.count {
            let id = newID()
            if !used.contains(id) { return id }
        }
        throw .registryFull(max: maxAgents)
    }
}
