import AgentBarKit
import CodexBarCore
import Foundation

public struct RegistryRecovery: Sendable, Equatable {
    public let at: Date
    public let droppedRecords: Int
    public let wholeFile: Bool

    public init(at: Date, droppedRecords: Int, wholeFile: Bool) {
        self.at = at
        self.droppedRecords = droppedRecords
        self.wholeFile = wholeFile
    }
}

/// A process-shared registry. Transactions lock; read-only planning observes atomic publications without recovery.
public struct FileAgentRegistryStore: AgentRegistryStoring {
    private let fileURL: URL
    private let machine: MachineID
    private let policy: AgentsPolicy
    private let clock: any AgentBarClock
    private let idGenerator: any AgentIDGenerator
    private let liveness: any PIDLiveness
    private let lock: FileSwitchLock
    private let lockTimeout: Duration
    private let onRecovery: @Sendable (RegistryRecovery) async -> Void

    public init(
        fileURL: URL,
        machine: MachineID,
        policy: AgentsPolicy,
        clock: any AgentBarClock = SystemClock(),
        idGenerator: any AgentIDGenerator = RandomAgentIDGenerator(),
        liveness: any PIDLiveness = ProcessPIDLiveness(),
        lockTimeout: Duration = .milliseconds(500),
        onRecovery: @escaping @Sendable (RegistryRecovery) async -> Void = { _ in
            CodexBarLog.logger("agentbar-agents").warning("agent-registry-recovered")
        })
    {
        self.fileURL = fileURL
        self.machine = machine
        self.policy = policy
        self.clock = clock
        self.idGenerator = idGenerator
        self.liveness = liveness
        self.lock = FileSwitchLock(fileURL: fileURL.appendingPathExtension("lock"))
        self.lockTimeout = lockTimeout
        self.onRecovery = onRecovery
    }

    public func register(_ registration: AgentRegistration) async throws(RegistryError) -> AgentRecord {
        try await self.mutate { records, context throws(RegistryError) in
            try AgentRegistryLedger.register(registration, in: records, context: context, newID: self.idGenerator.next)
        }
    }

    public func heartbeat(_ heartbeat: AgentHeartbeat) async throws(RegistryError) -> AgentRecord {
        try await self.mutate { records, context throws(RegistryError) in
            try AgentRegistryLedger.heartbeat(heartbeat, in: records, context: context)
        }
    }

    public func unregister(_ id: AgentID) async throws(RegistryError) -> Bool {
        try await self.mutate { records, context in
            let result = AgentRegistryLedger.unregister(id, in: records, machine: context.machine)
            return (result.records, result.removed != nil)
        }
    }

    public func readOnlyAgent(_ id: AgentID) async throws(RegistryError) -> AgentRecord? {
        do {
            guard let data = try PrivateFile.read(
                at: self.fileURL, maxBytes: AgentRegistryLimits.maxDocumentBytes, strictPermissions: true)
            else { return nil }
            guard let metadata = try? AgentBarJSON.decoder().decode(Metadata.self, from: data),
                  metadata.schemaVersion == 1, metadata.kind == Document.kind, metadata.revision >= 0,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let entries = object["agents"] as? [Any] else { throw RegistryError.unavailable }
            var identities: Set<RecordIdentity> = []
            let records = entries.compactMap { entry -> AgentRecord? in
                guard let record = Self.decodeRecord(entry),
                      identities.insert(RecordIdentity(machine: record.machine, id: record.id)).inserted
                else { return nil }
                return record
            }
            let context = AgentRegistryLedger.Context(
                machine: self.machine, policy: self.policy, now: self.clock.now(), liveness: self.liveness)
            return AgentRegistryLedger.visible(records, context: context, includeStale: true).first { $0.id == id }
        } catch { throw .unavailable }
    }

    public func agent(_ id: AgentID) async throws(RegistryError) -> AgentRecord? {
        try await self.list(includeStale: true).first { $0.id == id }
    }

    public func list(includeStale: Bool) async throws(RegistryError) -> [AgentRecord] {
        try await self.withRegistryLock { loaded, context in
            AgentRegistryLedger.visible(loaded.document.agents, context: context, includeStale: includeStale)
        }
    }

    public func prune() async throws(RegistryError) -> [AgentID] {
        try await self.withRegistryLock { loaded, context throws(RegistryError) in
            let document = loaded.document
            let result = AgentRegistryLedger.prune(document.agents, now: context.now)
            // A no-op prune must not create a registry file or consume a revision.
            if !result.pruned.isEmpty { try self.save(result.kept, after: document.revision) }
            return (loaded.pruned + result.pruned).sorted { $0.rawValue < $1.rawValue }
        }
    }

    private func mutate<T: Sendable>(
        _ body: @Sendable ([AgentRecord], AgentRegistryLedger.Context) throws(RegistryError) -> ([AgentRecord], T))
        async throws(RegistryError) -> T
    {
        try await self.withRegistryLock { loaded, context throws(RegistryError) in
            let document = loaded.document
            let pruned = AgentRegistryLedger.prune(document.agents, now: context.now)
            let mutation: ([AgentRecord], T)
            do throws(RegistryError) {
                mutation = try body(pruned.kept, context)
            } catch {
                // Pruning is durable even when the requested mutation is refused (for example an expired heartbeat).
                if !pruned.pruned.isEmpty { try self.save(pruned.kept, after: document.revision) }
                throw error
            }
            try self.save(mutation.0, after: document.revision)
            return mutation.1
        }
    }

    private func withRegistryLock<T: Sendable>(
        _ body: @Sendable (Loaded, AgentRegistryLedger.Context) throws(RegistryError) -> T)
        async throws(RegistryError) -> T
    {
        let outcome: Outcome<T>
        do {
            outcome = try await self.lock.withLock(timeout: self.lockTimeout) {
                var recovery: RegistryRecovery?
                do throws(RegistryError) {
                    let loaded = try self.loadLocked()
                    recovery = loaded.recovery
                    let context = AgentRegistryLedger.Context(
                        machine: self.machine, policy: self.policy, now: self.clock.now(), liveness: self.liveness)
                    return try Outcome(result: .success(body(loaded, context)), recovery: recovery)
                } catch {
                    return Outcome(result: .failure(error), recovery: recovery)
                }
            }
        } catch {
            switch error {
            case .busy: throw .busy
            case .unavailable: throw .unavailable
            }
        }
        // Reporting may re-enter the store or acquire a different leaf lock, including after a refused mutation.
        if let recovery = outcome.recovery { await self.onRecovery(recovery) }
        return try outcome.result.get()
    }

    private func save(_ agents: [AgentRecord], after revision: Int) throws(RegistryError) {
        guard revision < Int.max - 1 else { throw .unavailable }
        do {
            let data = try AgentBarJSON.encoder().encode(Document(revision: revision + 1, agents: agents))
            guard data.count <= AgentRegistryLimits.maxDocumentBytes else { throw RegistryError.unavailable }
            try PrivateFile.write(data, to: self.fileURL)
        } catch { throw .unavailable }
    }

    private func loadLocked() throws(RegistryError) -> Loaded {
        let data: Data
        do {
            guard let stored = try PrivateFile.read(at: self.fileURL, maxBytes: AgentRegistryLimits.maxDocumentBytes)
            else { return Loaded(document: Document()) }
            data = stored
        } catch PrivateFile.Failure.tooLarge {
            return try self.recoverWholeFile()
        } catch { throw .unavailable }

        // Future schemas are not corruption. Refuse them without quarantine or publication.
        if let header = try? AgentBarJSON.decoder().decode(Header.self, from: data), header.schemaVersion != 1 {
            throw .unavailable
        }
        guard let metadata = try? AgentBarJSON.decoder().decode(Metadata.self, from: data),
              metadata.schemaVersion == 1, metadata.kind == Document.kind, metadata.revision >= 0,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = object["agents"] as? [Any]
        else { return try self.recoverWholeFile() }

        var identities: Set<RecordIdentity> = []
        let agents = entries.compactMap { entry -> AgentRecord? in
            guard let record = Self.decodeRecord(entry),
                  identities.insert(RecordIdentity(machine: record.machine, id: record.id)).inserted
            else { return nil }
            return record
        }
        let document = Document(revision: metadata.revision, agents: agents)
        let dropped = entries.count - agents.count
        guard dropped > 0 else { return Loaded(document: document) }
        guard document.revision < Int.max - 1 else { throw .unavailable }
        let now = self.clock.now()
        do {
            try PrivateFile.copy(
                from: self.fileURL, to: self.quarantineURL(at: now), maxBytes: AgentRegistryLimits.maxDocumentBytes)
        } catch { throw .unavailable }
        let pruned = AgentRegistryLedger.prune(agents, now: now)
        try self.save(pruned.kept, after: document.revision)
        return Loaded(
            document: Document(revision: document.revision + 1, agents: pruned.kept),
            recovery: RegistryRecovery(at: now, droppedRecords: dropped, wholeFile: false),
            pruned: pruned.pruned)
    }

    private func recoverWholeFile() throws(RegistryError) -> Loaded {
        let now = self.clock.now()
        do { try PrivateFile.move(from: self.fileURL, to: self.quarantineURL(at: now)) } catch { throw .unavailable }
        return Loaded(document: Document(), recovery: RegistryRecovery(at: now, droppedRecords: 0, wholeFile: true))
    }

    private func quarantineURL(at date: Date) -> URL {
        let stamp = String(format: "%.0f", date.timeIntervalSince1970 * 1000)
        return self.fileURL.appendingPathExtension("corrupt-\(stamp)-\(UUID().uuidString)")
    }

    private static func decodeRecord(_ entry: Any) -> AgentRecord? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: entry, options: [.fragmentsAllowed, .withoutEscapingSlashes]),
            data.count <= AgentRegistryLimits.maxRecordBytes,
            let record = try? AgentBarJSON.decoder().decode(AgentRecord.self, from: data),
            self.isValid(record)
        else { return nil }
        return record
    }

    private static func isValid(_ record: AgentRecord) -> Bool {
        let ttl = record.expiresAt.timeIntervalSince(record.lastHeartbeat)
        guard ttl > 0, ttl <= Double(AgentRegistryLimits.maxTTLSeconds),
              AgentRegistryLedger.encodedSize(record) <= AgentRegistryLimits.maxRecordBytes
        else { return false }
        let input = AgentRegistration(
            name: record.name,
            origin: record.origin,
            role: record.role,
            id: record.id,
            avatar: record.avatar,
            currentTask: record.currentTask,
            planner: record.planner,
            executor: record.executor,
            current: record.current,
            pid: record.pid,
            handoffFrom: record.handoffFrom)
        let request = RegisterAgentRequest(
            name: input.name,
            origin: input.origin,
            role: input.role,
            executor: self.slotRequest(input.executor),
            id: input.id?.rawValue,
            avatar: input.avatar,
            currentTask: input.currentTask,
            planner: self.slotRequest(input.planner),
            current: input.current.map {
                CurrentAccountRequest(
                    provider: $0.provider,
                    accountKey: $0.accountKey?.rawValue,
                    accountId: $0.accountId)
            },
            pid: input.pid,
            handoffFrom: input.handoffFrom)
        // Disk records must already be canonical: never silently truncate or sanitize corrupt stored fields.
        return (try? AgentRegistrationValidator.validate(request)) == input
    }

    private static func slotRequest(_ slot: ModelSlot?) -> ModelSlotRequest? {
        slot.map { ModelSlotRequest(model: $0.model, provider: $0.provider, accountKey: $0.accountKey?.rawValue) }
    }

    private struct RecordIdentity: Hashable {
        let machine: MachineID
        let id: AgentID
    }

    private struct Header: Decodable {
        let schemaVersion: Int
    }

    private struct Metadata: Decodable {
        let schemaVersion: Int
        let kind: String
        let revision: Int
    }

    private struct Document: Encodable, Sendable {
        static let kind = "agentbar.agent-registry"
        let schemaVersion = 1
        let kind = Self.kind
        var revision: Int = 0
        var agents: [AgentRecord] = []
    }

    private struct Loaded: Sendable {
        let document: Document
        var recovery: RegistryRecovery?
        var pruned: [AgentID] = []
    }

    private struct Outcome<T: Sendable>: Sendable {
        let result: Result<T, RegistryError>
        let recovery: RegistryRecovery?
    }
}
