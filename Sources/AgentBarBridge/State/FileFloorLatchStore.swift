import AgentBarKit
import CodexBarCore
import Foundation

/// Atomic snapshots; observation updates read and merge account state under the cross-process lock.
public struct FileFloorLatchStore: FloorLatchStoring {
    private struct Document: Codable {
        // Version 1 is additive: older writers drop credit baselines/flags; the next observed drop restores them.
        let schemaVersion: Int
        let latches: [FloorLatch]
        let creditBalances: [AccountCreditBalance]?
    }

    private let fileURL: URL
    private let lock: FileSwitchLock
    private let diagnostic: @Sendable (String) -> Void

    public init(
        fileURL: URL,
        diagnostic: @escaping @Sendable (String) -> Void = { _ in
            CodexBarLog.logger("switching").warning("Agent Bar floor latch state is unavailable")
        })
    {
        self.fileURL = fileURL
        self.lock = FileSwitchLock(fileURL: fileURL.appendingPathExtension("lock"))
        self.diagnostic = diagnostic
    }

    public func load() async -> [AccountKey: FloorLatch] { self.readState().latches }

    public func save(_ latches: [AccountKey: FloorLatch]) async {
        do {
            try await self.lock.withSwitchLock(timeout: .milliseconds(500)) { () throws(SwitchRefusal) in
                do {
                    var state = self.readState()
                    state.latches.merge(latches, uniquingKeysWith: { _, latest in latest })
                    try self.write(state)
                } catch {
                    self.diagnostic("floor-latch-store-unavailable")
                }
            }
        } catch {
            self.diagnostic("floor-latch-store-unavailable")
        }
    }

    public func update(
        previous: [AccountKey: FloorLatch],
        accounts: [AccountUsageView],
        engine: AccountPolicyEngine,
        now: Date) async -> [AccountKey: FloorLatch]
    {
        do {
            return try await self.lock.withSwitchLock(timeout: .milliseconds(500)) {
                () throws(SwitchRefusal) -> [AccountKey: FloorLatch] in
                var seed = self.readState()
                seed.latches.merge(previous, uniquingKeysWith: { stored, _ in stored })
                var updated = engine.updatedPolicyState(previous: seed, accounts: accounts, now: now)
                // Missing accounts may belong to another CLI process/configuration. Only replace observed keys.
                var merged = seed.latches
                for key in accounts.compactMap(\.accountKey) {
                    merged[key] = updated.latches[key]
                }
                updated.latches = merged
                do { try self.write(updated) } catch { self.diagnostic("floor-latch-store-unavailable") }
                return updated.latches
            }
        } catch {
            self.diagnostic("floor-latch-store-unavailable")
            var seed = self.readState()
            seed.latches.merge(previous, uniquingKeysWith: { stored, _ in stored })
            return engine.updatedPolicyState(previous: seed, accounts: accounts, now: now).latches
        }
    }

    private func readState() -> AccountPolicyState {
        do {
            guard let data = try PrivateFile.read(at: self.fileURL) else { return AccountPolicyState() }
            let document = try AgentBarJSON.decoder().decode(Document.self, from: data)
            guard document.schemaVersion == 1 else { return AccountPolicyState() }
            return AccountPolicyState(
                latches: Dictionary(
                    document.latches.map { ($0.accountKey, $0) },
                    uniquingKeysWith: { _, latest in latest }),
                creditBalances: Dictionary(
                    (document.creditBalances ?? []).map { ($0.accountKey, $0) },
                    uniquingKeysWith: { first, last in
                        first.measurementTime > last.measurementTime ? first : last
                    }))
        } catch {
            self.diagnostic("floor-latch-store-unavailable")
            return AccountPolicyState()
        }
    }

    private func write(_ state: AccountPolicyState) throws {
        let document = Document(
            schemaVersion: 1,
            latches: state.latches.values.sorted { $0.accountKey < $1.accountKey },
            creditBalances: state.creditBalances.values.sorted { $0.accountKey < $1.accountKey })
        try PrivateFile.write(AgentBarJSON.encoder().encode(document), to: self.fileURL)
    }
}
