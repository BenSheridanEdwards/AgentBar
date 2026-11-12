import AgentBarKit
import Foundation
import Testing

struct FloorBreachDetectorTests {
    let reset = utc("2026-11-16T15:00:00Z")
    let start = utc("2026-11-12T15:40:00Z")
    var policy: AccountPolicy {
        var value = AccountPolicy.default; value.switchFloorPercent = 15; return value
    }

    func view(
        _ used: Double?,
        _ at: Date,
        reset: Date? = nil,
        variant: Int = 0,
        account: String = "claude-2") -> AccountUsageView
    {
        let base = Fixtures.view(account)
        return AccountUsageView(
            ref: base.ref,
            accountKey: variant == 6 ? nil : base.accountKey,
            label: base.label,
            windows: variant == 5 ? [] : [AccountWindowView(sample: WindowSample(
                kind: variant == 7 ? .credits : .weekly,
                usedPercent: used,
                resetsAt: reset ?? self.reset,
                windowMinutes: 10080,
                isSyntheticPlaceholder: variant == 4))],
            dataConfidence: variant == 3 ? .estimated : .exact,
            measuredAt: at,
            error: variant == 2 ? "fixture error" : nil)
    }

    func step(
        _ state: FloorBreachState,
        _ used: Double?,
        _ at: Date,
        reset: Date? = nil,
        variant: Int = 0,
        age: Double = 30,
        account: String = "claude-2") -> FloorBreachState
    {
        FloorBreachDetector.update(
            state: state,
            accounts: [self.view(used, at, reset: reset, variant: variant, account: account)],
            policy: self.policy,
            now: at.addingTimeInterval(age))
    }

    @Test func `replayed claude-2 weekly readings raise exactly one breach after the floor crossing`() throws {
        var state = FloorBreachState()
        let times = ["14:43:59", "15:40:00", "16:45:00", "18:30:00", "19:57:14"]
        var id: String?
        for (index, used) in [84.0, 86, 90, 95, 98].enumerated() {
            let at = utc("2026-11-12T\(times[index])Z")
            state = self.step(state, used, at)
            #expect(state.breaches.count == (index < 2 ? 0 : 1))
            if index < 2 { continue }
            let breach = try #require(state.breaches.first)
            #expect(breach.baseline.usedPercent == 86)
            #expect(breach.baseline.measuredAt == self.start)
            #expect(breach.latest.usedPercent == used)
            #expect(breach.latest.measuredAt == at)
            #expect(breach.detectedAt == utc("2026-11-12T16:45:30Z"))
            #expect(breach.accountKey == key("claude-2") && breach.provider == .claude)
            #expect(breach.window.kind == .weekly && breach.window.minutes == 10080)
            #expect(breach.window.resetsAt == self.reset && breach.floorPercent == 15)
            if let id { #expect(breach.id == id) }; id = breach.id
        }
    }

    @Test func `an account first seen past its floor only starts the latch`() {
        let first = self.step(.init(), 90, self.start)
        #expect(first.breaches.isEmpty)
        #expect(self.step(first, 91, self.start.addingTimeInterval(60)).breaches.count == 1)
    }

    @Test(arguments: [1, 2, 3, 4, 5])
    func `unknown readings never alarm and keep the last good baseline`(variant: Int) {
        let first = self.step(.init(), 86, self.start)
        let unknown = self.step(first, variant == 1 ? nil : 95, self.start.addingTimeInterval(60), variant: variant)
        #expect(unknown.breaches.isEmpty)
        #expect(self.step(unknown, 90, self.start.addingTimeInterval(120)).breaches.first?.baseline.usedPercent == 86)
    }

    @Test(arguments: [false, true])
    func `stale or re-read measurements never alarm and keep the last good baseline`(stale: Bool) {
        let first = self.step(.init(), 86, self.start)
        let ignored = self.step(first, 95, self.start, age: stale ? 601 : 30)
        #expect(ignored.breaches.isEmpty)
        #expect(self.step(ignored, 90, self.start.addingTimeInterval(120)).breaches.first?.baseline.usedPercent == 86)
    }

    @Test func `a window reset starts a fresh baseline without alarming`() {
        var state = self.step(self.step(.init(), 86, self.start), 90, self.start.addingTimeInterval(60))
        for (index, used) in [3.0, 5].enumerated() {
            state = self.step(
                state,
                used,
                self.start.addingTimeInterval(Double(120 + index * 60)),
                reset: self.reset.addingTimeInterval(604_800))
            #expect(state.breaches.isEmpty)
        }
    }

    @Test func `a lower reading in the same window rebases without alarming`() {
        let first = self.step(.init(), 86, self.start)
        let lower = self.step(first, 80, self.start.addingTimeInterval(60))
        #expect(self.step(lower, 82, self.start.addingTimeInterval(120)).breaches.isEmpty)
    }

    @Test func `resetsAt jitter within tolerance counts as the same window`() {
        let first = self.step(.init(), 86, self.start)
        #expect(self.step(
            first,
            90,
            self.start.addingTimeInterval(60),
            reset: self.reset.addingTimeInterval(45)).breaches.count == 1)
    }

    @Test(arguments: ["codex-1", "grok-1"])
    func `credit-only balance-only and missing credit data never alarm`(account: String) {
        let first = self.step(.init(), 86, self.start, variant: 7, account: account)
        #expect(self.step(first, 95, self.start.addingTimeInterval(60), variant: 7, account: account).baselines.isEmpty)
        #expect(self.step(first, nil, self.start.addingTimeInterval(120), variant: 5, account: account).breaches
            .isEmpty)
    }

    @Test(arguments: ["grok-1", "opencodego", "claude-2"])
    func `grok unmapped and floorless accounts are never checked`(account: String) {
        let variant = account == "claude-2" ? 6 : 0
        let first = self.step(.init(), 86, self.start, variant: variant, account: account)
        #expect(self.step(first, 95, self.start.addingTimeInterval(60), variant: variant, account: account).baselines
            .isEmpty)
    }
}
