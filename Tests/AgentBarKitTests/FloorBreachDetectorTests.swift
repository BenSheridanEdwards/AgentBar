import AgentBarKit
import Foundation
import Testing

struct FloorBreachDetectorTests {
    typealias State = FloorBreachState
    let reset = utc("2026-11-16T15:00:00Z")
    let start = utc("2026-11-12T15:40:00Z")
    func step(_ s: State, _ u: Double?, _ t: Double = 0, v: Int = 0, who: String = "claude-2") -> State {
        let sample = WindowSample(
            kind: v == 7 ? .credits : .weekly,
            usedPercent: u,
            resetsAt: self.reset
                .addingTimeInterval(v == 8 ? 604_800 : v == 9 ? 45 : 0),
            windowMinutes: 10080,
            isSyntheticPlaceholder: v == 4)
        let at = self.start.addingTimeInterval(t)
        let observation = Fixtures.observation(
            who,
            windows: v == 5 ? [] : [sample],
            dataConfidence: v == 3 ? .estimated : .exact,
            measuredAt: at,
            error: v == 2 ? "fixture error" : nil)
        let mappings = v == 6 ? [] : Fixtures.standardConfig.accounts
        let views = AccountInventoryBuilder.build(mappings: mappings, observations: [observation])
        let now = at.addingTimeInterval(v == 10 ? 601 : 30)
        return FloorBreachDetector.update(
            state: s,
            accounts: views,
            policy: .init(switchFloorPercent: 15),
            now: now)
    }

    @Test func `replayed claude-2 weekly readings raise exactly one breach after the floor crossing`() throws {
        var state = FloorBreachState(); var id: String?
        for (index, used) in [84.0, 86, 90, 95, 98].enumerated() {
            let offsets = [-3361.0, 0, 3900, 10200, 15434]
            state = self.step(state, used, offsets[index])
            #expect(state.breaches.count == (index < 2 ? 0 : 1))
            if index < 2 { continue }
            let b = try #require(state.breaches.first)
            #expect(b.baseline.usedPercent == 86 && b.baseline.measuredAt == self.start)
            #expect(b.latest.usedPercent == used && b.latest.measuredAt == self.start
                .addingTimeInterval(offsets[index]))
            #expect(b.detectedAt == utc("2026-11-12T16:45:30Z"))
            #expect(b.accountKey == key("claude-2") && b.provider == .claude)
            #expect(b.window.kind == .weekly && b.window.minutes == 10080)
            #expect(b.window.resetsAt == self.reset && b.floorPercent == 15)
            if let id { #expect(b.id == id) }; id = b.id
        }
    }

    @Test(arguments: [1, 2, 3, 4, 5, 10, 11])
    func `unknown stale or re-read measurements keep the last good baseline`(v: Int) {
        let first = self.step(.init(), 86)
        let ignored = self.step(first, v == 1 ? nil : 95, v == 11 ? 0 : 60, v: v)
        #expect(ignored.breaches.isEmpty)
        #expect(self.step(ignored, 90, 120).breaches.first?.baseline.usedPercent == 86)
    }

    @Test(arguments: ["first seen", "reset", "lower", "jitter"])
    func `first sight resets lower readings and reset jitter respect the latch`(scenario: String) {
        let first = self.step(.init(), scenario == "first seen" ? 90 : 86)
        #expect(first.breaches.isEmpty)
        let second = self.step(first, scenario == "lower" ? 80 : 91, 60, v: scenario == "jitter" ? 9 : 0)
        #expect(second.breaches.count == (scenario == "lower" ? 0 : 1))
        let final = self.step(second, scenario == "reset" ? 3 : 82, 120, v: scenario == "reset" ? 8 : 0)
        if scenario == "reset" { #expect(self.step(final, 5, 180, v: 8).breaches.isEmpty) }
        if scenario == "lower" { #expect(final.breaches.isEmpty) }
    }

    @Test(arguments: ["codex-1", "grok-1", "opencodego", "claude-2"])
    func `credits excluded providers floorless and unmapped accounts are never checked`(account: String) {
        let v = account == "claude-2" ? 6 : account == "codex-1" ? 7 : 0
        let first = self.step(.init(), 86, v: v, who: account)
        #expect(self.step(first, 95, 60, v: v, who: account).baselines.isEmpty)
        #expect(self.step(first, nil, 120, v: 5, who: account).breaches.isEmpty)
    }
}

extension FloorBreachDetectorTests {
    @Test(arguments: ["fresh", "stale", "replayed", "estimated", "credential", "signed out", "legacy", "other error"])
    func `native usage backoff preserves fresh floor breach evidence only`(scenario: String) throws {
        let mapping = try #require(Fixtures.standardConfig.accounts.first { $0.accountKey == key("claude-2") })
        let baseline = self.step(.init(), 86)
        let measuredAt = self.start.addingTimeInterval(scenario == "replayed" ? 0 : 60)
        let now = measuredAt.addingTimeInterval(scenario == "stale" ? 601 : 30)
        let account = AccountUsageView(
            ref: mapping.ref,
            accountKey: mapping.accountKey,
            label: "Fixture",
            credentialState: scenario == "credential" ? .needsReauth : .ok,
            windows: [.init(kind: .weekly, remainingPercent: 10, resetsAt: self.reset, windowMinutes: 10080)],
            dataConfidence: scenario == "estimated" ? .estimated : .unknown,
            measuredAt: measuredAt,
            error: scenario == "other error" ? "credential-needs-reauth" : "usage-unavailable",
            usageRetryAt: now.addingTimeInterval(300),
            localLoginState: scenario == "legacy" ? nil : scenario == "signed out" ? .notSignedInHere : .signedIn)
        let state = FloorBreachDetector.update(
            state: baseline,
            accounts: [account],
            policy: .init(switchFloorPercent: 15),
            now: now)
        #expect(state.breaches.count == (scenario == "fresh" ? 1 : 0))
        if scenario == "fresh" {
            let breach = try #require(state.breaches.first)
            #expect(breach.baseline.usedPercent == 86)
            #expect(breach.latest.usedPercent == 90)
            #expect(breach.latest.measuredAt == measuredAt)
            #expect(breach.detectedAt == now)
            let replay = FloorBreachDetector.update(
                state: state, accounts: [account], policy: .init(switchFloorPercent: 15), now: now)
            #expect(replay.breaches.count == 1)
            #expect(replay.breaches.first?.id == breach.id)
        }
    }

    @Test func `a saved breach without notifiedAt still decodes`() throws {
        let state = self.step(self.step(.init(), 86), 90, 60)
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(FloorBreachState.self, from: data)
        #expect(decoded.breaches.first?.notifiedAt == nil)
    }

    @Test func `updating a breach latest keeps notifiedAt`() {
        var state = self.step(self.step(.init(), 86), 90, 60)
        state.breaches[0].notifiedAt = self.start
        #expect(self.step(state, 95, 120).breaches.first?.notifiedAt == self.start)
    }
}
