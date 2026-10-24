import Foundation

/// Shares successful observations and in-flight fetches across service instances.
public actor UsageObservationCache {
    private enum Entry {
        case fetching(Task<[AccountUsageObservation], any Error>)
        case ready([AccountUsageObservation], expiresAt: Date)
    }

    private let ttl: TimeInterval
    private let clock: any AgentBarClock
    private var entries: [Data: Entry] = [:]

    public init(ttl: TimeInterval, clock: any AgentBarClock) {
        self.ttl = ttl.isFinite ? max(0, ttl) : 0
        self.clock = clock
    }

    public func observations(
        key: Data,
        fetch: @escaping @Sendable () async throws -> [AccountUsageObservation]) async throws
        -> [AccountUsageObservation]
    {
        let now = self.clock.now()
        self.entries = self.entries.filter { _, entry in
            if case let .ready(_, expiresAt) = entry { return now < expiresAt }
            return true
        }
        if let entry = self.entries[key] {
            switch entry {
            case let .fetching(task): return try await task.value
            case let .ready(observations, _): return observations
            }
        }

        // An unstructured task outlives a cancelled waiter. Publish before resuming any waiters,
        // so an older waiter cannot remove or overwrite a newer fetch after actor reentrancy.
        let task = Task {
            do {
                let observations = try await fetch()
                self.entries[key] = .ready(observations, expiresAt: self.clock.now().addingTimeInterval(self.ttl))
                return observations
            } catch {
                self.entries.removeValue(forKey: key)
                throw error
            }
        }
        self.entries[key] = .fetching(task)
        return try await task.value
    }
}

public struct CachedUsageSource: UsageSource {
    private let cache: UsageObservationCache
    private let key: Data
    private let base: any UsageSource

    public init(cache: UsageObservationCache, key: Data, base: any UsageSource) {
        self.cache = cache
        self.key = key
        self.base = base
    }

    public func observations() async throws -> [AccountUsageObservation] {
        try await self.cache.observations(key: self.key) { try await self.base.observations() }
    }
}
