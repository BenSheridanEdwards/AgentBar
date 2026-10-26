import AgentBarKit
import CodexBarCore
import Foundation

/// A process-shared lease ledger. Transactions use the adjacent lock; planning reads atomic publications only.
public struct FileLeaseStore: LeaseStoring {
    private let fileURL: URL
    private let lock: FileSwitchLock
    private let clock: any AgentBarClock
    private let lockTimeout: Duration
    private let onRecovery: @Sendable (Date) async -> Void

    public init(
        fileURL: URL,
        clock: any AgentBarClock = SystemClock(),
        lockTimeout: Duration = .milliseconds(500),
        onRecovery: @escaping @Sendable (Date) async -> Void = { _ in
            CodexBarLog.logger("agentbar-leases").warning("lease-store-recovered")
        })
    {
        self.fileURL = fileURL
        self.lock = FileSwitchLock(fileURL: fileURL.appendingPathExtension("lock"))
        self.clock = clock
        self.lockTimeout = lockTimeout
        self.onRecovery = onRecovery
    }

    public func leases(now: Date) async throws -> [Lease] {
        let loaded = try await self.lock.withSwitchLock(timeout: self.lockTimeout) { () throws(SwitchRefusal) in
            try self.loadLocked()
        }
        if let recoveredAt = loaded.recoveredAt { await self.onRecovery(recoveredAt) }
        return LeaseLedger.live(loaded.document.leases, now: now)
    }

    public func readOnlyLeases(now: Date) async throws -> [Lease] {
        // Strict reads never chmod, create parent/lock files, quarantine data, or call recovery hooks.
        guard let data = try PrivateFile.read(at: self.fileURL, maxBytes: 8 * 1024 * 1024, strictPermissions: true)
        else { return [] }
        guard let document = try? AgentBarJSON.decoder().decode(Document.self, from: data),
              document.schemaVersion == 1, document.revision >= 0 else { throw Self.unavailable }
        return LeaseLedger.live(document.leases, now: now)
    }

    public func mutate<T: Sendable>(
        _ body: @Sendable ([Lease]) throws(SwitchRefusal) -> ([Lease], T)) async throws(SwitchRefusal) -> T
    {
        let mutation = try await self.lock.withSwitchLock(timeout: self.lockTimeout) {
            () throws(SwitchRefusal) -> Mutation<T> in
            let loaded = try self.loadLocked()
            do {
                let document = loaded.document
                guard document.revision < Int.max else { throw Self.unavailable }
                let now = self.clock.now()
                let (leases, result) = try body(LeaseLedger.live(document.leases, now: now))
                let next = Document(revision: document.revision + 1, leases: LeaseLedger.live(leases, now: now))
                try PrivateFile.write(AgentBarJSON.encoder().encode(next), to: self.fileURL)
                return Mutation(result: .success(result), recoveredAt: loaded.recoveredAt)
            } catch let refusal as SwitchRefusal {
                return Mutation(result: .failure(refusal), recoveredAt: loaded.recoveredAt)
            } catch {
                return Mutation(result: .failure(Self.unavailable), recoveredAt: loaded.recoveredAt)
            }
        }
        // Callbacks may acquire their own state locks. Deliver recovery even if the mutation was refused,
        // but only after publication and lock release so callback re-entry cannot overwrite this update.
        if let recoveredAt = mutation.recoveredAt { await self.onRecovery(recoveredAt) }
        return try mutation.result.get()
    }

    private func loadLocked() throws(SwitchRefusal) -> Loaded {
        let data: Data
        do {
            guard let stored = try PrivateFile.read(at: self.fileURL) else { return Loaded(document: Document()) }
            data = stored
        } catch {
            throw Self.unavailable
        }
        // Newer schemas are not corruption. Preserve them and refuse writes from an older binary.
        if let header = try? AgentBarJSON.decoder().decode(Header.self, from: data), header.schemaVersion != 1 {
            throw Self.unavailable
        }
        if let document = try? AgentBarJSON.decoder().decode(Document.self, from: data), document.revision >= 0 {
            return Loaded(document: document)
        }
        let now = self.clock.now()
        let stamp = String(Int64(now.timeIntervalSince1970 * 1000))
        let quarantine = self.fileURL.appendingPathExtension("corrupt-\(stamp)-\(UUID().uuidString)")
        do {
            try PrivateFile.move(from: self.fileURL, to: quarantine)
        } catch {
            throw Self.unavailable
        }
        return Loaded(document: Document(), recoveredAt: now)
    }

    private static var unavailable: SwitchRefusal {
        SwitchRefusal(code: .adapterFailed, detail: "Agent Bar lease state is unavailable")
    }

    private struct Header: Decodable {
        let schemaVersion: Int
    }

    private struct Loaded: Sendable {
        let document: Document
        var recoveredAt: Date?
    }

    private struct Mutation<T: Sendable>: Sendable {
        let result: Result<T, SwitchRefusal>
        let recoveredAt: Date?
    }

    private struct Document: Codable, Sendable {
        let schemaVersion: Int
        let revision: Int
        let leases: [Lease]

        init(revision: Int = 0, leases: [Lease] = []) {
            self.schemaVersion = 1
            self.revision = revision
            self.leases = leases
        }
    }
}
