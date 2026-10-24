import AgentBarBridge
import AgentBarKit
import Commander
import Foundation

/// Only digest records are retained. All mutable reload state is protected by the lock.
final class CLIServeTokenSource: @unchecked Sendable {
    private let staticRecords: [APITokenRecord]
    private let store: FileAPITokenStore
    private let clock: any AgentBarClock
    private let warning: @Sendable (String) -> Void
    private let lock = NSLock()
    private var loaded = false
    private var cachedStamp: FileAPITokenStore.FileStamp?
    private var cachedRecords: [APITokenRecord] = []
    private var warnedUnavailable = false
    private var warnedDuplicate = false

    init(
        staticRecords: [APITokenRecord],
        store: FileAPITokenStore,
        clock: any AgentBarClock,
        warning: @escaping @Sendable (String) -> Void = { _ in })
    {
        self.staticRecords = staticRecords
        self.store = store
        self.clock = clock
        self.warning = warning
    }

    func records() -> [APITokenRecord] {
        var warnings: [String] = []
        let result = self.lock.withLock {
            do {
                let stamp = try self.store.stamp()
                if !self.loaded || stamp != self.cachedStamp {
                    let records = stamp == nil ? [] : try self.store.loadRecords()
                    // Do not associate old bytes with a newer stamp if a revoke raced this read.
                    guard try self.store.stamp() == stamp else { throw FileAPITokenStoreError.unavailable }
                    self.cachedRecords = records
                    self.cachedStamp = stamp
                    self.loaded = true
                }
            } catch {
                self.cachedRecords = []
                self.cachedStamp = nil
                self.loaded = false
                if !self.warnedUnavailable {
                    self.warnedUnavailable = true
                    warnings.append("Agent Bar token store is unavailable; store tokens are disabled.")
                }
            }
            return self.mergedRecords(warnings: &warnings)
        }
        for warning in warnings {
            self.warning(warning)
        }
        return result
    }

    func authorizer() -> APIAuthorizer {
        APIAuthorizer(records: self.records(), hasher: SwiftCryptoTokenHasher(), clock: self.clock)
    }

    /// Called only under the reload lock; a dropped record must not reserve either identifier.
    private func mergedRecords(warnings: inout [String]) -> [APITokenRecord] {
        var result = self.staticRecords
        var names = Set(result.map(\.name))
        var digests = Set(result.map(\.digest))
        for record in self.cachedRecords {
            guard !names.contains(record.name), !digests.contains(record.digest) else {
                if !self.warnedDuplicate {
                    self.warnedDuplicate = true
                    warnings.append("Agent Bar ignored token store records that duplicate a startup token.")
                }
                continue
            }
            names.insert(record.name)
            digests.insert(record.digest)
            result.append(record)
        }
        return result
    }
}

extension CodexBarCLI {
    static func resolveServeTokenSource(
        from values: ParsedValues,
        environment: [String: String],
        store: FileAPITokenStore,
        clock: any AgentBarClock = SystemClock(),
        warning: @escaping @Sendable (String) -> Void = { _ in }) throws -> CLIServeTokenSource
    {
        let records = try self.resolveServeTokens(
            from: values, environment: environment, clock: clock, store: store, allowsEmpty: true)
        let source = CLIServeTokenSource(staticRecords: records, store: store, clock: clock, warning: warning)
        guard !source.records().isEmpty else {
            let legacyPresent = CLIServeTokenError.legacyEnvironmentKey.map { environment.keys.contains($0) } ?? false
            throw CLIServeTokenError.noTokenConfigured(legacyEnvPresent: legacyPresent)
        }
        return source
    }
}
