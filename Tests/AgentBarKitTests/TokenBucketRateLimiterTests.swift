import AgentBarKit
import Foundation
import Testing

struct TokenBucketRateLimiterTests {
    @Test
    func `checking a budget does not consume tokens and observes refill`() {
        let clock = ManualClock()
        let limiter = TokenBucketRateLimiter(capacity: 1, refillPerSecond: 0.5, clock: clock)
        for _ in 0..<3 {
            #expect(limiter.check(key: "fleet") == .allowed)
        }
        #expect(limiter.take(key: "fleet") == .allowed)
        #expect(limiter.check(key: "fleet") == .limited(retryAfterSeconds: 2))
        clock.advance(by: 1)
        #expect(limiter.check(key: "fleet") == .limited(retryAfterSeconds: 1))
        clock.advance(by: 1)
        #expect(limiter.check(key: "fleet") == .allowed)
        #expect(limiter.take(key: "fleet") == .allowed)
    }

    @Test
    func `a burst consumes capacity then refuses further requests`() {
        let limiter = TokenBucketRateLimiter(capacity: 3, refillPerSecond: 1, clock: ManualClock())
        for _ in 0..<3 {
            #expect(limiter.take(key: "fleet") == .allowed)
        }
        #expect(limiter.take(key: "fleet") == .limited(retryAfterSeconds: 1))
        #expect(limiter.take(key: "fleet") == .limited(retryAfterSeconds: 1))
    }

    @Test
    func `refill preserves fractional tokens between requests`() {
        let clock = ManualClock()
        let limiter = TokenBucketRateLimiter(capacity: 1, refillPerSecond: 2, clock: clock)
        #expect(limiter.take(key: "fleet") == .allowed)
        clock.advance(by: 0.25)
        #expect(limiter.take(key: "fleet") == .limited(retryAfterSeconds: 1))
        clock.advance(by: 0.25)
        #expect(limiter.take(key: "fleet") == .allowed)
        #expect(limiter.take(key: "fleet") == .limited(retryAfterSeconds: 1))
    }

    @Test(arguments: [0.0, 0.25, 1.0, 1.25])
    func `retry after rounds remaining delay up to whole seconds`(_ elapsed: Double) {
        let clock = ManualClock()
        let limiter = TokenBucketRateLimiter(capacity: 1, refillPerSecond: 0.5, clock: clock)
        #expect(limiter.take(key: "fleet") == .allowed)
        clock.advance(by: elapsed)
        let expectedDelay = elapsed < 1 ? 2 : 1
        #expect(limiter.take(key: "fleet") == .limited(retryAfterSeconds: expectedDelay))
    }

    @Test
    func `idle refill cannot exceed burst capacity`() {
        let clock = ManualClock()
        let limiter = TokenBucketRateLimiter(capacity: 2, refillPerSecond: 1, clock: clock)
        #expect(limiter.take(key: "fleet") == .allowed)
        clock.advance(by: 1000)
        #expect(limiter.take(key: "fleet") == .allowed)
        #expect(limiter.take(key: "fleet") == .allowed)
        #expect(limiter.take(key: "fleet") == .limited(retryAfterSeconds: 1))
    }

    @Test
    func `keys have independent token budgets`() {
        let limiter = TokenBucketRateLimiter(capacity: 1, refillPerSecond: 1, clock: ManualClock())
        #expect(limiter.take(key: "fleet") == .allowed)
        #expect(limiter.take(key: "fleet") == .limited(retryAfterSeconds: 1))
        #expect(limiter.take(key: "dashboard") == .allowed)
        #expect(limiter.take(key: "dashboard") == .limited(retryAfterSeconds: 1))
    }

    @Test
    func `least recently used keys are evicted even when recent access was refused`() {
        let limiter = TokenBucketRateLimiter(capacity: 1, refillPerSecond: 1, maxKeys: 2, clock: ManualClock())
        #expect(limiter.take(key: "first") == .allowed)
        #expect(limiter.take(key: "second") == .allowed)
        #expect(limiter.take(key: "first") == .limited(retryAfterSeconds: 1))
        #expect(limiter.take(key: "third") == .allowed)
        #expect(limiter.take(key: "first") == .limited(retryAfterSeconds: 1))
        #expect(limiter.take(key: "second") == .allowed)
        #expect(limiter.take(key: "first") == .limited(retryAfterSeconds: 1))
        #expect(limiter.take(key: "third") == .allowed)
    }

    @Test
    func `the default key limit retains only the latest 256 keys`() {
        let limiter = TokenBucketRateLimiter(capacity: 1, refillPerSecond: 1, clock: ManualClock())
        for key in 0..<256 {
            #expect(limiter.take(key: String(key)) == .allowed)
        }
        #expect(limiter.take(key: "0") == .limited(retryAfterSeconds: 1))
        #expect(limiter.take(key: "256") == .allowed)
        #expect(limiter.take(key: "0") == .limited(retryAfterSeconds: 1))
        #expect(limiter.take(key: "1") == .allowed)
    }

    @Test
    func `a backwards clock cannot grant tokens or refill the same interval twice`() {
        let clock = ManualClock()
        let limiter = TokenBucketRateLimiter(capacity: 1, refillPerSecond: 1, clock: clock)
        #expect(limiter.take(key: "fleet") == .allowed)
        clock.advance(by: 0.5)
        #expect(limiter.take(key: "fleet") == .limited(retryAfterSeconds: 1))
        clock.advance(by: -1)
        #expect(limiter.take(key: "fleet") == .limited(retryAfterSeconds: 1))
        clock.advance(by: 1)
        #expect(limiter.take(key: "fleet") == .limited(retryAfterSeconds: 1))
        clock.advance(by: 0.5)
        #expect(limiter.take(key: "fleet") == .allowed)
    }

    @Test
    func `very slow refill saturates retry after without overflowing`() {
        let limiter = TokenBucketRateLimiter(
            capacity: 1,
            refillPerSecond: Double.leastNonzeroMagnitude,
            clock: ManualClock())
        #expect(limiter.take(key: "fleet") == .allowed)
        #expect(limiter.take(key: "fleet") == .limited(retryAfterSeconds: Int.max))
    }

    @Test
    func `concurrent requests cannot overdraw the burst budget`() async {
        let limiter = TokenBucketRateLimiter(capacity: 20, refillPerSecond: 1, clock: ManualClock())
        let allowedCount = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<100 {
                group.addTask { limiter.take(key: "fleet") == .allowed }
            }
            var count = 0
            for await allowed in group where allowed {
                count += 1
            }
            return count
        }
        #expect(allowedCount == 20)
        #expect(limiter.take(key: "fleet") == .limited(retryAfterSeconds: 1))
    }
}
