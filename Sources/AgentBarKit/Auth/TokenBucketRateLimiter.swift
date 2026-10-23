import Foundation

public enum RateLimitDecision: Equatable, Sendable {
    case allowed
    case limited(retryAfterSeconds: Int)
}

/// All mutable bucket and recency state is protected by the lock.
public final class TokenBucketRateLimiter: @unchecked Sendable {
    private struct Bucket {
        var tokens: Double
        var updatedAt: Date
    }

    private let capacity: Double
    private let refillPerSecond: Double
    private let maxKeys: Int
    private let clock: any AgentBarClock
    private let lock = NSLock()
    private var buckets: [String: Bucket] = [:]
    private var leastToMostRecent: [String] = []

    /// Each new key starts with a full bucket. All limits must be positive,
    /// and the refill rate must be finite. Evicted keys start fresh on reuse.
    public init(
        capacity: Int,
        refillPerSecond: Double,
        maxKeys: Int = 256,
        clock: any AgentBarClock = SystemClock())
    {
        precondition(capacity > 0, "Token bucket capacity must be positive")
        precondition(refillPerSecond.isFinite && refillPerSecond > 0, "Token bucket refill must be finite and positive")
        precondition(maxKeys > 0, "Token bucket key limit must be positive")
        self.capacity = Double(capacity)
        self.refillPerSecond = refillPerSecond
        self.maxKeys = maxKeys
        self.clock = clock
    }

    public func take(key: String) -> RateLimitDecision {
        self.evaluate(key: key, consuming: true)
    }

    /// Checks the refilled budget without consuming it, for pre-authorization failure throttling.
    public func check(key: String) -> RateLimitDecision {
        self.evaluate(key: key, consuming: false)
    }

    private func evaluate(key: String, consuming: Bool) -> RateLimitDecision {
        self.lock.withLock {
            let now = self.clock.now()
            var bucket = self.buckets[key] ?? Bucket(tokens: self.capacity, updatedAt: now)
            // Retain the latest instant so a clock rollback cannot refill the same interval twice.
            let updatedAt = max(now, bucket.updatedAt)
            let elapsed = updatedAt.timeIntervalSince(bucket.updatedAt)
            bucket.tokens = min(self.capacity, bucket.tokens + elapsed * self.refillPerSecond)
            bucket.updatedAt = updatedAt

            let decision: RateLimitDecision
            if bucket.tokens >= 1 {
                if consuming { bucket.tokens -= 1 }
                decision = .allowed
            } else {
                let seconds = ((1 - bucket.tokens) / self.refillPerSecond).rounded(.up)
                let retryAfter = seconds >= Double(Int.max) ? Int.max : max(1, Int(seconds))
                decision = .limited(retryAfterSeconds: retryAfter)
            }

            self.recordAccess(key: key)
            self.buckets[key] = bucket
            return decision
        }
    }

    /// Called only while holding the lock, including for refused requests.
    private func recordAccess(key: String) {
        if let index = self.leastToMostRecent.firstIndex(of: key) {
            self.leastToMostRecent.remove(at: index)
        } else if self.leastToMostRecent.count == self.maxKeys {
            let evicted = self.leastToMostRecent.removeFirst()
            self.buckets.removeValue(forKey: evicted)
        }
        self.leastToMostRecent.append(key)
    }
}
