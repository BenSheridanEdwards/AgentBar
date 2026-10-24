import AgentBarKit
import Foundation
import Testing

struct CachedUsageSourceTests {
    @Test
    func `concurrent callers share one in flight fetch and its cached result`() async throws {
        let clock = ObservedCacheClock()
        let base = SuspendedCacheUsage()
        let source = CachedUsageSource(
            cache: UsageObservationCache(ttl: 60, clock: clock), key: Data("config".utf8), base: base)
        let first = Task { try await source.observations() }
        await base.waitUntilSuspended()
        let second = Task { try await source.observations() }
        await clock.waitForReads(2)
        await base.release()
        let firstValues = try await first.value
        let secondValues = try await second.value
        #expect(firstValues.map(\.ref) == Fixtures.observations.map(\.ref))
        #expect(secondValues.map(\.ref) == firstValues.map(\.ref))
        _ = try await source.observations()
        #expect(await base.calls == 1)
    }

    @Test
    func `successful observations expire using the injected clock`() async throws {
        let clock = ManualClock()
        let base = StubUsageSource()
        let source = CachedUsageSource(
            cache: UsageObservationCache(ttl: 60, clock: clock), key: Data("config".utf8), base: base)
        _ = try await source.observations()
        await base.replace([])
        clock.advance(by: 59)
        #expect(try await !source.observations().isEmpty)
        #expect(await base.calls == 1)
        clock.advance(by: 2)
        #expect(try await source.observations().isEmpty)
        #expect(await base.calls == 2)
    }

    @Test
    func `each configuration key has independent observations`() async throws {
        let cache = UsageObservationCache(ttl: 60, clock: ManualClock())
        let first = StubUsageSource()
        let second = StubUsageSource([])
        let firstSource = CachedUsageSource(cache: cache, key: Data("first".utf8), base: first)
        let secondSource = CachedUsageSource(cache: cache, key: Data("second".utf8), base: second)
        #expect(try await !firstSource.observations().isEmpty)
        #expect(try await secondSource.observations().isEmpty)
        _ = try await firstSource.observations()
        _ = try await secondSource.observations()
        #expect(await first.calls == 1)
        #expect(await second.calls == 1)
    }

    @Test
    func `failed fetches are not cached`() async throws {
        let base = StubUsageSource()
        let source = CachedUsageSource(
            cache: UsageObservationCache(ttl: 60, clock: ManualClock()), key: Data("config".utf8), base: base)
        await base.setFailing(true)
        await #expect(throws: StubUsageSource.Failure.unavailable) { try await source.observations() }
        await base.setFailing(false)
        #expect(try await !source.observations().isEmpty)
        _ = try await source.observations()
        #expect(await base.calls == 2)
    }

    @Test
    func `cancelling a caller leaves the shared fetch available to another waiter`() async throws {
        let clock = ObservedCacheClock()
        let base = SuspendedCacheUsage()
        let source = CachedUsageSource(
            cache: UsageObservationCache(ttl: 60, clock: clock), key: Data("config".utf8), base: base)
        let cancelled = Task { try await source.observations() }
        await base.waitUntilSuspended()
        cancelled.cancel()
        let other = Task { try await source.observations() }
        await clock.waitForReads(2)
        await base.release()
        let values = try await other.value
        _ = try await cancelled.value
        #expect(values.map(\.ref) == Fixtures.observations.map(\.ref))
        #expect(await base.calls == 1)
        #expect(await base.wasCancelled == false)
        _ = try await source.observations()
        #expect(await base.calls == 1)
    }

    @Test
    func `the cache lifetime starts when the fetch completes`() async throws {
        let clock = ManualClock()
        let base = SuspendedCacheUsage()
        let source = CachedUsageSource(
            cache: UsageObservationCache(ttl: 60, clock: clock), key: Data("config".utf8), base: base)
        let fetch = Task { try await source.observations() }
        await base.waitUntilSuspended()
        clock.advance(by: 120)
        await base.release()
        _ = try await fetch.value
        clock.advance(by: 59)
        _ = try await source.observations()
        #expect(await base.calls == 1)
    }

    @Test
    func `zero TTL disables reuse of completed observations`() async throws {
        let base = StubUsageSource()
        let source = CachedUsageSource(
            cache: UsageObservationCache(ttl: 0, clock: ManualClock()), key: Data(), base: base)
        _ = try await source.observations()
        _ = try await source.observations()
        #expect(await base.calls == 2)
    }
}

/// Observes clock reads so both callers reach the cache before the fixture fetch is released.
private final class ObservedCacheClock: AgentBarClock, @unchecked Sendable {
    private let clock = ManualClock()
    private let lock = NSLock()
    private var reads = 0
    private var waiting: (count: Int, continuation: CheckedContinuation<Void, Never>)?

    func now() -> Date {
        self.lock.withLock {
            self.reads += 1
            if let waiting, self.reads >= waiting.count {
                self.waiting = nil
                waiting.continuation.resume()
            }
        }
        return self.clock.now()
    }

    func waitForReads(_ count: Int) async {
        await withCheckedContinuation { continuation in
            self.lock.withLock {
                if self.reads >= count {
                    continuation.resume()
                } else {
                    self.waiting = (count, continuation)
                }
            }
        }
    }
}

private actor SuspendedCacheUsage: UsageSource {
    private(set) var calls = 0
    private(set) var wasCancelled = false
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var waiting: CheckedContinuation<Void, Never>?
    private var released = false

    func observations() async throws -> [AccountUsageObservation] {
        self.calls += 1
        if !self.released {
            await withCheckedContinuation { continuation in
                self.continuations.append(continuation)
                self.waiting?.resume()
                self.waiting = nil
            }
        }
        self.wasCancelled = Task.isCancelled
        try Task.checkCancellation()
        return Fixtures.observations
    }

    func waitUntilSuspended() async {
        guard self.continuations.isEmpty else { return }
        await withCheckedContinuation { self.waiting = $0 }
    }

    func release() {
        self.released = true
        for continuation in self.continuations {
            continuation.resume()
        }
        self.continuations.removeAll()
    }
}
