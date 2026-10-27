import Foundation
import Testing
@testable import AgentBarKit

struct StepWatcherTests {
    private let start = Date(timeIntervalSince1970: 1000)

    @Test
    func `headroom continues and projected crossing hands off early`() {
        var watcher = StepWatcher(
            pollSeconds: 60,
            marginPercent: 3)
        #expect(watcher.observe(
            .init(remaining: 40),
            at: self.start).reason == nil)
        let decision = watcher.observe(
            .init(remaining: 28),
            at: self.start.addingTimeInterval(60))
        #expect(decision.reason == "projected-floor")
        #expect(decision.burnRate == 0.2)
        #expect(decision.shouldStop)
    }

    @Test(arguments: [18.0, 15.0, 0.0])
    func `floor plus margin stops without needing a burn estimate`(remaining: Double) {
        var watcher = StepWatcher(
            pollSeconds: 60,
            marginPercent: 3)
        #expect(watcher.observe(
            .init(remaining: remaining),
            at: self.start).shouldStop)
    }

    @Test
    func `credits and exhaustion trigger even without known remaining`() {
        var watcher = StepWatcher(
            pollSeconds: 60,
            marginPercent: 3)
        #expect(watcher.observe(
            .init(
                remaining: nil,
                spendingCredits: true),
            at: self.start).reason == "credits")
        #expect(watcher.observe(
            .init(remaining: 0),
            at: self.start).reason == "exhausted")
    }

    @Test
    func `three consecutive unknown polls stop and a known poll resets the count`() {
        var watcher = StepWatcher(
            pollSeconds: 60,
            marginPercent: 3)
        #expect(!watcher.observe(
            nil,
            at: self.start).shouldStop)
        #expect(!watcher.observe(
            nil,
            at: self.start).shouldStop)
        #expect(!watcher.observe(
            .init(remaining: 90),
            at: self.start).shouldStop)
        #expect(!watcher.observe(
            nil,
            at: self.start).shouldStop)
        #expect(!watcher.observe(
            nil,
            at: self.start).shouldStop)
        #expect(watcher.observe(
            nil,
            at: self.start).reason == "usage-unknown")
    }

    @Test
    func `override suppresses the stop and records the suppressed reason`() {
        var watcher = StepWatcher(
            pollSeconds: 60,
            marginPercent: 3,
            overrideFloor: true)
        let decision = watcher.observe(
            .init(remaining: 15),
            at: self.start)
        #expect(!decision.shouldStop)
        #expect(decision.overridden)
        #expect(decision.reason == "projected-floor")
    }

    @Test(arguments: ["credits", "exhausted", "usage-unknown"])
    func `override never suppresses used up or unknown usage`(reason: String) {
        var watcher = StepWatcher(pollSeconds: 60, marginPercent: 3, overrideFloor: true)
        let reading: StepUsageReading? = reason == "usage-unknown" ? nil : .init(
            remaining: reason == "exhausted" ? 0 : 80, spendingCredits: reason == "credits")
        _ = watcher.observe(reading, at: self.start)
        _ = watcher.observe(reading, at: self.start)
        let decision = watcher.observe(reading, at: self.start)
        #expect(decision.reason == reason)
        #expect(decision.shouldStop)
        #expect(!decision.overridden)
    }

    @Test
    func `cached measurements preserve burn timing and projection`() {
        var watcher = StepWatcher(pollSeconds: 60, marginPercent: 3)
        var reading = StepUsageReading(remaining: 50)
        reading.measuredAt = self.start
        _ = watcher.observe(reading, at: self.start)
        _ = watcher.observe(reading, at: self.start.addingTimeInterval(60))
        reading = StepUsageReading(remaining: 28)
        reading.measuredAt = self.start.addingTimeInterval(120)
        let drop = watcher.observe(reading, at: self.start.addingTimeInterval(240))
        #expect(abs(drop.burnRate - 22.0 / 120) < 0.00001)
        #expect(drop.shouldStop)
        let cached = watcher.observe(reading, at: self.start.addingTimeInterval(300))
        #expect(cached.burnRate == drop.burnRate)
        #expect(cached.shouldStop)
    }

    @Test
    func `cooldown without a known reset releases when a later observed reset passes`() {
        let account = key("codex-1")
        let reset = Fixtures.now.addingTimeInterval(60)
        let latch = FloorLatch(
            accountKey: account,
            window: .session,
            releaseAt: nil,
            latchedAt: Fixtures.now,
            requiresReset: true)
        let view = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 90, resetsAt: reset)])
        let engine = AccountPolicyEngine(policy: .default)
        let observed = engine.updatedLatches(previous: [account: latch], accounts: [view], now: Fixtures.now)
        #expect(observed[account]?.releaseAt == reset)
        let refreshed = Fixtures.view("codex-1", windows: [Fixtures.sample(
            .session, 90, resetsAt: reset.addingTimeInterval(3600))])
        #expect(engine.updatedLatches(previous: observed, accounts: [refreshed], now: reset).isEmpty)
    }

    @Test
    func `falling credit balance counts as spending but available credits alone do not`() {
        var watcher = StepWatcher(
            pollSeconds: 60,
            marginPercent: 3)
        #expect(!watcher.observe(
            .init(
                remaining: 90,
                creditBalance: 10),
            at: self.start).shouldStop)
        #expect(watcher.observe(
            .init(
                remaining: 90,
                creditBalance: 9),
            at: self.start.addingTimeInterval(60)).reason == "credits")
    }

    @Test(arguments: [0.0, 60.0])
    func `a run floor cooldown waits for reset even if a cached reading has headroom`(resetShift: TimeInterval) {
        let account = key("codex-1")
        let reset = Fixtures.now.addingTimeInterval(3600)
        let latch = FloorLatch(
            accountKey: account,
            window: .session,
            releaseAt: reset,
            latchedAt: Fixtures.now,
            requiresReset: true)
        let view = Fixtures.view(
            "codex-1",
            windows: [Fixtures.sample(
                .session,
                90,
                resetsAt: reset.addingTimeInterval(resetShift))])
        let engine = AccountPolicyEngine(policy: .default)
        #expect(engine.updatedLatches(
            previous: [account: latch],
            accounts: [view],
            now: Fixtures.now)[account] != nil)
        #expect(engine.updatedLatches(
            previous: [account: latch],
            accounts: [view],
            now: reset).isEmpty)
    }

    @Test
    func `reset replenishment never creates negative burn`() {
        var watcher = StepWatcher(
            pollSeconds: 60,
            marginPercent: 3)
        _ = watcher.observe(
            .init(remaining: 40),
            at: self.start)
        let decision = watcher.observe(
            .init(remaining: 90),
            at: self.start.addingTimeInterval(60))
        #expect(decision.burnRate == 0)
        #expect(!decision.shouldStop)
    }
}
