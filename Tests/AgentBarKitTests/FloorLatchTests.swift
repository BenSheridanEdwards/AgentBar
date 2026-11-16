import AgentBarKit
import Foundation
import Testing

struct FloorLatchTests {
    static let reset = utc("2026-10-23T16:40:00Z")
    static let latch = FloorLatch(
        accountKey: key("codex-1"),
        window: .session,
        releaseAt: Self.reset,
        latchedAt: Fixtures.now.addingTimeInterval(-60))

    @Test(arguments: [22.0, 25.0])
    func `observing at or below floor creates a latch with binding reset`(_ remaining: Double) throws {
        let view = Fixtures.view(
            "codex-1",
            windows: [Fixtures.sample(.session, remaining)])
        let result = AccountPolicyEngine(policy: Fixtures.workedPolicy).updatedLatches(
            previous: [:], accounts: [view], now: Fixtures.now)
        let latch = try #require(result[key("codex-1")])
        #expect(latch.accountKey == key("codex-1"))
        #expect(latch.window == .session)
        #expect(latch.releaseAt == Self.reset)
        #expect(latch.latchedAt == Fixtures.now)
    }

    struct RecoveryScenario: Sendable {
        let remaining: Double
        let hysteresis: Double
        let kept: Bool
    }

    @Test(arguments: [
        RecoveryScenario(remaining: 22, hysteresis: 5, kept: true),
        RecoveryScenario(remaining: 28, hysteresis: 5, kept: true),
        RecoveryScenario(remaining: 60, hysteresis: 5, kept: true),
        RecoveryScenario(remaining: 30, hysteresis: 5, kept: true),
        RecoveryScenario(remaining: 30.5, hysteresis: 5, kept: true),
        RecoveryScenario(remaining: 25, hysteresis: 0, kept: true),
        RecoveryScenario(remaining: 25.01, hysteresis: 0, kept: true),
        RecoveryScenario(remaining: 100, hysteresis: 75, kept: true),
    ])
    func `a cooldown with a known reset holds through any fresh headroom until that reset`(
        _ scenario: RecoveryScenario)
    {
        var policy = Fixtures.workedPolicy
        policy.hysteresisPercent = scenario.hysteresis
        let view = Fixtures.view(
            "codex-1",
            windows: [Fixtures.sample(.session, scenario.remaining)])
        let previous = [key("codex-1"): Self.latch]
        let result = AccountPolicyEngine(policy: policy).updatedLatches(
            previous: previous, accounts: [view], now: Fixtures.now)
        #expect(result == (scenario.kept ? previous : [:]))
    }

    @Test(arguments: [0.0, 1.0])
    func `elapsed reset releases a latch without assuming refreshed usage`(_ secondsAfterReset: TimeInterval) {
        let view = Fixtures.view(
            "codex-1",
            windows: [Fixtures.sample(.session, 22)])
        let result = AccountPolicyEngine(policy: Fixtures.workedPolicy).updatedLatches(
            previous: [key("codex-1"): Self.latch],
            accounts: [view],
            now: Self.reset.addingTimeInterval(secondsAfterReset))
        #expect(result.isEmpty)
    }

    @Test
    func `an observed window rollover ends the cooldown early`() {
        let view = Fixtures.view(
            "codex-1",
            windows: [
                Fixtures.sample(.session, 28, resetsAt: Self.reset.addingTimeInterval(5 * 3600)),
            ])
        let result = AccountPolicyEngine(policy: Fixtures.workedPolicy).updatedLatches(
            previous: [key("codex-1"): Self.latch], accounts: [view], now: Fixtures.now)
        #expect(result.isEmpty)
    }

    @Test
    func `rollover with another low observation creates a new latch`() throws {
        let nextReset = Self.reset.addingTimeInterval(5 * 3600)
        let view = Fixtures.view(
            "codex-1",
            windows: [Fixtures.sample(.session, 22, resetsAt: nextReset)])
        let result = AccountPolicyEngine(policy: Fixtures.workedPolicy).updatedLatches(
            previous: [key("codex-1"): Self.latch], accounts: [view], now: Fixtures.now)
        let latch = try #require(result[key("codex-1")])
        #expect(latch.releaseAt == nextReset)
        #expect(latch.latchedAt == Fixtures.now)
    }

    struct UnknownScenario: Sendable {
        let name: String
        let windows: [WindowSample]
        let measuredAt: Date?
        let confidence: UsageConfidence?
    }

    static let unknownScenarios: [UnknownScenario] = [
        UnknownScenario(name: "missing windows", windows: [], measuredAt: Fixtures.now, confidence: .exact),
        UnknownScenario(
            name: "unknown percentage",
            windows: [Fixtures.sample(.session, nil)],
            measuredAt: Fixtures.now,
            confidence: .exact),
        UnknownScenario(
            name: "synthetic",
            windows: [Fixtures.sample(.session, 10, synthetic: true)],
            measuredAt: Fixtures.now,
            confidence: .exact),
        UnknownScenario(
            name: "estimated",
            windows: [Fixtures.sample(.session, 10)],
            measuredAt: Fixtures.now,
            confidence: .estimated),
        UnknownScenario(
            name: "stale low",
            windows: [Fixtures.sample(.session, 10)],
            measuredAt: Fixtures.now.addingTimeInterval(-601),
            confidence: .exact),
        UnknownScenario(
            name: "stale high",
            windows: [Fixtures.sample(.session, 100)],
            measuredAt: Fixtures.now.addingTimeInterval(-601),
            confidence: .exact),
        UnknownScenario(
            name: "no timestamp",
            windows: [Fixtures.sample(.session, 10)],
            measuredAt: nil,
            confidence: .exact),
    ]

    @Test(arguments: Self.unknownScenarios)
    func `unknown usage preserves existing latch and cannot create one`(_ scenario: UnknownScenario) {
        let view = Fixtures.view(
            "codex-1",
            windows: scenario.windows,
            dataConfidence: scenario.confidence,
            measuredAt: scenario.measuredAt)
        let engine = AccountPolicyEngine(policy: Fixtures.workedPolicy)
        let previous = [key("codex-1"): Self.latch]
        #expect(
            engine.updatedLatches(previous: previous, accounts: [view], now: Fixtures.now) == previous,
            "\(scenario.name)")
        #expect(
            engine.updatedLatches(previous: [:], accounts: [view], now: Fixtures.now).isEmpty,
            "\(scenario.name)")
    }

    @Test
    func `accounts without a floor never retain or create latches`() {
        let account = key("opencodego")
        let view = Fixtures.view("opencodego", windows: [Fixtures.sample(.session, 0)])
        let previous = [account: FloorLatch(
            accountKey: account, window: .session, releaseAt: Self.reset, latchedAt: Fixtures.now)]
        let engine = AccountPolicyEngine(policy: Fixtures.workedPolicy)
        #expect(engine.updatedLatches(previous: previous, accounts: [view], now: Fixtures.now).isEmpty)
        #expect(engine.updatedLatches(previous: [:], accounts: [view], now: Fixtures.now).isEmpty)
    }

    @Test
    func `eligible time and binding kind persist separately when multiple windows are low`() throws {
        let weeklyReset = Fixtures.now.addingTimeInterval(3 * 86400)
        let view = Fixtures.view(
            "codex-1",
            windows: [
                Fixtures.sample(.session, 10), Fixtures.sample(.weekly, 20, resetsAt: weeklyReset),
            ])
        let result = AccountPolicyEngine(policy: Fixtures.workedPolicy).updatedLatches(
            previous: [:], accounts: [view], now: Fixtures.now)
        let latch = try #require(result[key("codex-1")])
        #expect(latch.window == .session)
        #expect(latch.releaseAt == weeklyReset)
    }

    @Test(arguments: [30.0, 30.01])
    func `a cooldown with no known end ends on a fresh reading above floor plus hysteresis`(
        _ remaining: Double) throws
    {
        let account = key("codex-1")
        let view = Fixtures.view(
            "codex-1",
            windows: [
                WindowSample(kind: .session, usedPercent: 78, resetsAt: nil, windowMinutes: 300),
            ])
        let engine = AccountPolicyEngine(policy: Fixtures.workedPolicy)
        let previous = engine.updatedLatches(previous: [:], accounts: [view], now: Fixtures.now)
        #expect(try #require(previous[account]).releaseAt == nil)
        let recovered = Fixtures.view(
            "codex-1",
            windows: [Fixtures.sample(.session, remaining)])
        #expect(engine.updatedLatches(previous: previous, accounts: [recovered], now: Fixtures.now)
            .isEmpty == (remaining > 30))
    }

    @Test
    func `unmapped and absent accounts cannot leave orphan latches`() {
        let unnamed = AccountUsageView(
            ref: AccountRef(provider: .codex, source: .codexSystem, opaqueID: "unmapped"),
            accountKey: nil,
            label: "Codex 3",
            credentialState: .ok,
            windows: [AccountWindowView(sample: Fixtures.sample(.session, 0))],
            measuredAt: Fixtures.now)
        let result = AccountPolicyEngine(policy: Fixtures.workedPolicy).updatedLatches(
            previous: [key("codex-1"): Self.latch], accounts: [unnamed], now: Fixtures.now)
        #expect(result.isEmpty)
    }

    @Test(arguments: [-1.0, 0.0, 1.0])
    func `a cooldown with no known end ends after one window length`(_ offset: Double) {
        let view = Fixtures.view(
            "codex-1",
            windows: [
                WindowSample(kind: .session, usedPercent: 0, resetsAt: nil, windowMinutes: 300),
            ], measuredAt: Fixtures.now.addingTimeInterval(-1000))
        let latch = FloorLatch(
            accountKey: key("codex-1"),
            window: .session,
            releaseAt: nil,
            latchedAt: Fixtures.now.addingTimeInterval(-18000))
        let result = AccountPolicyEngine(policy: Fixtures.workedPolicy).updatedLatches(
            previous: [key("codex-1"): latch], accounts: [view], now: Fixtures.now.addingTimeInterval(offset))
        #expect(result.isEmpty == (offset >= 0))
    }

    @Test
    func `a stale reading does not extend a cooldown`() {
        let view = Fixtures.view(
            "codex-1",
            windows: [
                Fixtures.sample(.session, 10, resetsAt: Self.reset),
            ], measuredAt: Fixtures.now.addingTimeInterval(-601))
        let previous = [key("codex-1"): Self.latch]
        #expect(AccountPolicyEngine(policy: Fixtures.workedPolicy).updatedLatches(
            previous: previous, accounts: [view], now: Fixtures.now) == previous)
    }

    @Test
    func `a fresh low reading with a reset already past starts a cooldown with no known end`() throws {
        let view = Fixtures.view(
            "codex-1",
            windows: [
                Fixtures.sample(.session, 10, resetsAt: Fixtures.now.addingTimeInterval(-1)),
            ])
        let result = AccountPolicyEngine(policy: Fixtures.workedPolicy).updatedLatches(
            previous: [:], accounts: [view], now: Fixtures.now)
        #expect(try #require(result[key("codex-1")]).releaseAt == nil)
    }

    @Test
    func `a stale reading never ends a cooldown with no known end through headroom`() {
        let view = Fixtures.view(
            "codex-1",
            windows: [Fixtures.sample(.session, 100)],
            measuredAt: Fixtures.now.addingTimeInterval(-1000))
        let latch = FloorLatch(
            accountKey: key("codex-1"),
            window: .session,
            releaseAt: nil,
            latchedAt: Fixtures.now)
        let previous = [key("codex-1"): latch]
        #expect(AccountPolicyEngine(policy: Fixtures.workedPolicy).updatedLatches(
            previous: previous, accounts: [view], now: Fixtures.now) == previous)
    }

    @Test(arguments: [0, 1, 2])
    func `a rollover of either low window releases cooldown even with stale or unknown usage`(_ reading: Int) throws {
        let engine = AccountPolicyEngine(policy: Fixtures.workedPolicy)
        let end = Fixtures.now.addingTimeInterval(3 * 86400)
        let low = Fixtures.view("codex-1", windows: [
            Fixtures.sample(.session, 10), Fixtures.sample(.weekly, 20, resetsAt: end),
        ])
        let previous = engine.updatedLatches(previous: [:], accounts: [low], now: Fixtures.now)
        #expect(try #require(previous[key("codex-1")]).releaseAt == end)
        let now = Fixtures.now.addingTimeInterval(3 * 3600)
        let recovered = Fixtures.view(
            "codex-1",
            windows: [
                Fixtures.sample(.session, reading == 2 ? nil : 100, resetsAt: now.addingTimeInterval(18000)),
                Fixtures.sample(.weekly, reading == 2 ? nil : 100, resetsAt: now.addingTimeInterval(7 * 86400)),
            ],
            measuredAt: reading == 1 ? Fixtures.now : now)
        let updated = engine.updatedLatches(previous: previous, accounts: [recovered], now: now)
        #expect(updated.isEmpty)
        #expect(engine.evaluate(PolicyInput(accounts: [recovered], latches: updated, now: now)).accounts[0].allowedNow)
    }

    @Test
    func `an old latch with no release time ends after one window length once a reading reports it`() {
        let engine = AccountPolicyEngine(policy: Fixtures.workedPolicy)
        let latch = FloorLatch(
            accountKey: key("codex-1"),
            window: .session,
            releaseAt: nil,
            latchedAt: Fixtures.now.addingTimeInterval(-18000))
        let view = Fixtures.view("codex-1", windows: [
            WindowSample(kind: .session, usedPercent: nil, resetsAt: nil, windowMinutes: 300),
        ])
        #expect(engine.updatedLatches(previous: [key("codex-1"): latch], accounts: [view], now: Fixtures.now).isEmpty)
    }

    @Test(arguments: [false, true])
    func `a session rollover cannot release a still low weekly cooldown`(_ stale: Bool) throws {
        let engine = AccountPolicyEngine(policy: Fixtures.workedPolicy)
        let end = Fixtures.now.addingTimeInterval(3 * 86400)
        let low = Fixtures.view("codex-1", windows: [
            Fixtures.sample(.session, 10), Fixtures.sample(.weekly, 20, resetsAt: end),
        ])
        let previous = engine.updatedLatches(previous: [:], accounts: [low], now: Fixtures.now)
        let now = end.addingTimeInterval(-40 * 60)
        let view = Fixtures.view(
            "codex-1",
            windows: [
                Fixtures.sample(.session, 100, resetsAt: now.addingTimeInterval(5 * 3600)),
                Fixtures.sample(.weekly, 20, resetsAt: end),
            ],
            measuredAt: stale ? now.addingTimeInterval(-20 * 60) : now)
        let updated = engine.updatedLatches(previous: previous, accounts: [view], now: now)
        #expect(try #require(updated[key("codex-1")]).releaseAt == end)
        let row = engine.evaluate(PolicyInput(accounts: [view], latches: updated, now: now)).accounts[0]
        #expect(!row.allowedNow)
        #expect(row.reason == (stale ? .hysteresis : .atFloor))
        let started = engine.updatedLatches(previous: [:], accounts: [view], now: now)
        #expect(started.isEmpty == stale)
        if !stale { #expect(started[key("codex-1")]?.releaseAt == end) }
    }

    @Test
    func `fresh exhaustion starts a latch that stale usage cannot release before reset`() throws {
        let engine = AccountPolicyEngine(policy: Fixtures.workedPolicy)
        let start = Fixtures.now
        let reset = start.addingTimeInterval(3600)
        let view = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 0, resetsAt: reset)])
        let fresh = engine.evaluate(PolicyInput(accounts: [view], now: start)).accounts[0]
        #expect(fresh.reason == .exhausted)
        #expect(fresh.atOrBelowFloor)
        let latches = engine.updatedLatches(previous: [:], accounts: [view], now: start)
        #expect(try #require(latches[key("codex-1")]).releaseAt == reset)
        let staleNow = start.addingTimeInterval(601)
        let retained = engine.updatedLatches(previous: latches, accounts: [view], now: staleNow)
        #expect(retained == latches)
        let stale = engine.recommend(PolicyInput(accounts: [view], latches: retained, now: staleNow))
        let row = try #require(stale.evaluation.accounts.first)
        #expect(!row.atOrBelowFloor)
        #expect(!row.exhausted)
        #expect(row.reason == .hysteresis)
        #expect(row.eligibleAt == reset)
        #expect(!row.allowedNow)
        #expect(stale.recommendation.action == .wait)
        let released = engine.updatedLatches(previous: retained, accounts: [view], now: reset)
        #expect(released.isEmpty)
        let afterReset = engine.recommend(PolicyInput(accounts: [view], latches: released, now: reset))
        #expect(afterReset.evaluation.accounts[0].allowedNow)
        #expect(afterReset.evaluation.accounts[0].warnings.contains(.usageUnknown))
        #expect(afterReset.recommendation.action != .wait)
    }
}
