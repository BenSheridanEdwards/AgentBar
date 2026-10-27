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
        let view = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, remaining)])
        let result = AccountPolicyEngine(policy: AccountPolicy(switchFloorPercent: 25)).updatedLatches(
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
        RecoveryScenario(remaining: 30, hysteresis: 5, kept: true),
        RecoveryScenario(remaining: 30.5, hysteresis: 5, kept: true),
        RecoveryScenario(remaining: 25, hysteresis: 0, kept: true),
        RecoveryScenario(remaining: 25.01, hysteresis: 0, kept: true),
        RecoveryScenario(remaining: 100, hysteresis: 75, kept: true),
    ])
    func `headroom recovery never releases cooldown before reset`(_ scenario: RecoveryScenario) {
        var policy = AccountPolicy(switchFloorPercent: 25)
        policy.hysteresisPercent = scenario.hysteresis
        let view = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, scenario.remaining)])
        let previous = [key("codex-1"): Self.latch]
        let result = AccountPolicyEngine(policy: policy).updatedLatches(
            previous: previous, accounts: [view], now: Fixtures.now)
        #expect(result == (scenario.kept ? previous : [:]))
    }

    @Test(arguments: [0.0, 1.0])
    func `elapsed reset releases a latch without assuming refreshed usage`(_ secondsAfterReset: TimeInterval) {
        let view = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 22)])
        let result = AccountPolicyEngine(policy: AccountPolicy(switchFloorPercent: 25)).updatedLatches(
            previous: [key("codex-1"): Self.latch],
            accounts: [view],
            now: Self.reset.addingTimeInterval(secondsAfterReset))
        #expect(result.isEmpty)
    }

    @Test
    func `observed window rollover releases hysteresis even within the recovery band`() {
        let view = Fixtures.view("codex-1", windows: [
            Fixtures.sample(.session, 28, resetsAt: Self.reset.addingTimeInterval(5 * 3600)),
        ])
        let result = AccountPolicyEngine(policy: AccountPolicy(switchFloorPercent: 25)).updatedLatches(
            previous: [key("codex-1"): Self.latch], accounts: [view], now: Fixtures.now)
        #expect(result.isEmpty)
    }

    @Test
    func `rollover with another low observation creates a new latch`() throws {
        let nextReset = Self.reset.addingTimeInterval(5 * 3600)
        let view = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 22, resetsAt: nextReset)])
        let result = AccountPolicyEngine(policy: AccountPolicy(switchFloorPercent: 25)).updatedLatches(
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
        let engine = AccountPolicyEngine(policy: AccountPolicy(switchFloorPercent: 25))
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
        let engine = AccountPolicyEngine(policy: AccountPolicy(switchFloorPercent: 25))
        #expect(engine.updatedLatches(previous: previous, accounts: [view], now: Fixtures.now).isEmpty)
        #expect(engine.updatedLatches(previous: [:], accounts: [view], now: Fixtures.now).isEmpty)
    }

    @Test
    func `eligible time and binding kind persist separately when multiple windows are low`() throws {
        let weeklyReset = Fixtures.now.addingTimeInterval(3 * 86400)
        let view = Fixtures.view("codex-1", windows: [
            Fixtures.sample(.session, 10), Fixtures.sample(.weekly, 20, resetsAt: weeklyReset),
        ])
        let result = AccountPolicyEngine(policy: AccountPolicy(switchFloorPercent: 25)).updatedLatches(
            previous: [:], accounts: [view], now: Fixtures.now)
        let latch = try #require(result[key("codex-1")])
        #expect(latch.window == .session)
        #expect(latch.releaseAt == weeklyReset)
    }

    @Test
    func `unknown reset retains cooldown despite recovered headroom`() throws {
        let account = key("codex-1")
        let view = Fixtures.view("codex-1", windows: [
            WindowSample(kind: .session, usedPercent: 78, resetsAt: nil, windowMinutes: 300),
        ])
        let engine = AccountPolicyEngine(policy: AccountPolicy(switchFloorPercent: 25))
        let previous = engine.updatedLatches(previous: [:], accounts: [view], now: Fixtures.now)
        #expect(try #require(previous[account]).releaseAt == nil)
        let recovered = Fixtures.view("codex-1", windows: [
            WindowSample(kind: .session, usedPercent: 69, resetsAt: nil, windowMinutes: 300),
        ])
        #expect(engine.updatedLatches(previous: previous, accounts: [recovered], now: Fixtures.now) == previous)
    }

    @Test
    func `unknown reset learns a fresh reset and holds cooldown until it arrives`() throws {
        let engine = AccountPolicyEngine(policy: .default)
        let account = key("codex-1")
        let previous = [account: FloorLatch(
            accountKey: account, window: .session, releaseAt: nil, latchedAt: Fixtures.now)]
        let reset = Fixtures.now.addingTimeInterval(3600)
        let learnedAt = Fixtures.now.addingTimeInterval(60)
        let recovered = Fixtures.view(
            "codex-1",
            windows: [Fixtures.sample(.session, 90, resetsAt: reset)],
            measuredAt: learnedAt)
        let learned = engine.updatedLatches(previous: previous, accounts: [recovered], now: learnedAt)
        let latch = try #require(learned[account])
        #expect(latch.releaseAt == reset)
        #expect(latch.latchedAt == Fixtures.now)
        #expect(engine.updatedLatches(previous: learned, accounts: [recovered], now: reset.addingTimeInterval(-1))
            == learned)
        for now in [reset, reset.addingTimeInterval(1)] {
            #expect(engine.updatedLatches(previous: learned, accounts: [recovered], now: now).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func `run cooldown never learns an expired reset across refreshes`(fresh: Bool) throws {
        let engine = AccountPolicyEngine(policy: .default)
        let account = key("codex-1")
        let previous = [account: FloorLatch(
            accountKey: account,
            window: .session,
            releaseAt: nil,
            latchedAt: Fixtures.now,
            requiresReset: true)]
        let view = Fixtures.view(
            "codex-1",
            windows: [Fixtures.sample(.session, 90, resetsAt: Fixtures.now.addingTimeInterval(-86400))],
            measuredAt: Fixtures.now.addingTimeInterval(fresh ? 0 : -86400))
        let first = engine.updatedLatches(previous: previous, accounts: [view], now: Fixtures.now)
        let second = engine.updatedLatches(previous: first, accounts: [view], now: Fixtures.now)
        #expect(try #require(first[account]).releaseAt == nil)
        #expect(try #require(second[account]).requiresReset == true)
    }

    @Test
    func `unknown reset never learns a stale reading`() {
        let engine = AccountPolicyEngine(policy: .default)
        let account = key("codex-1")
        let previous = [account: FloorLatch(
            accountKey: account, window: .session, releaseAt: nil, latchedAt: Fixtures.now)]
        let stale = Fixtures.view(
            "codex-1",
            windows: [Fixtures.sample(.session, 90)],
            measuredAt: Fixtures.now.addingTimeInterval(-601))
        #expect(engine.updatedLatches(previous: previous, accounts: [stale], now: Fixtures.now) == previous)
    }

    @Test(arguments: [false, true])
    func `unknown reset cooldown expires after one window even without another reading`(_ missing: Bool) throws {
        let engine = AccountPolicyEngine(policy: .default)
        let account = key("codex-1")
        let low = Fixtures.view("codex-1", windows: [
            WindowSample(kind: .session, usedPercent: 90, resetsAt: nil, windowMinutes: 300),
        ])
        let created = engine.updatedLatches(previous: [:], accounts: [low], now: Fixtures.now)
        // A new CLI invocation reloads the persisted latch rather than sharing engine state.
        let persisted = try AgentBarJSON.decoder().decode(
            [AccountKey: FloorLatch].self,
            from: AgentBarJSON.encoder().encode(created))
        let recovered = Fixtures.view("codex-1", windows: missing ? [] : [
            WindowSample(kind: .session, usedPercent: 10, resetsAt: nil, windowMinutes: 300),
        ])
        let cap = Fixtures.now.addingTimeInterval(300 * 60)
        #expect(engine.updatedLatches(previous: persisted, accounts: [recovered], now: cap.addingTimeInterval(-1))
            == persisted)
        for now in [cap, cap.addingTimeInterval(1)] {
            #expect(engine.updatedLatches(previous: persisted, accounts: [recovered], now: now).isEmpty)
        }
        #expect(persisted[account] != nil)
    }

    @Test
    func `fresh reading after unknown reset cap releases cooldown instead of learning the next reset`() {
        let engine = AccountPolicyEngine(policy: .default)
        let account = key("codex-1")
        let previous = [account: FloorLatch(
            accountKey: account,
            window: .session,
            releaseAt: nil,
            latchedAt: Fixtures.now,
            windowMinutes: 300)]
        let now = Fixtures.now.addingTimeInterval(360 * 60)
        let recovered = Fixtures.view(
            "codex-1",
            windows: [Fixtures.sample(.session, 100, resetsAt: Fixtures.now.addingTimeInterval(600 * 60))],
            measuredAt: now)
        #expect(engine.updatedLatches(previous: previous, accounts: [recovered], now: now).isEmpty)
    }

    @Test
    func `fresh learned reset cannot extend an unknown reset cooldown beyond one window`() throws {
        let engine = AccountPolicyEngine(policy: .default)
        let account = key("codex-1")
        let previous = [account: FloorLatch(
            accountKey: account,
            window: .session,
            releaseAt: nil,
            latchedAt: Fixtures.now,
            windowMinutes: 300)]
        let now = Fixtures.now.addingTimeInterval(60)
        let recovered = Fixtures.view(
            "codex-1",
            windows: [Fixtures.sample(.session, 90, resetsAt: Fixtures.now.addingTimeInterval(600 * 60))],
            measuredAt: now)
        let learned = engine.updatedLatches(previous: previous, accounts: [recovered], now: now)
        let cap = Fixtures.now.addingTimeInterval(300 * 60)
        #expect(try #require(learned[account]).releaseAt == cap)
        #expect(engine.updatedLatches(previous: learned, accounts: [recovered], now: cap).isEmpty)
    }

    @Test(arguments: [nil, 0, -1, 300] as [Int?])
    func `cooldown with no reset warns only when its duration is unusable`(_ minutes: Int?) throws {
        let engine = AccountPolicyEngine(policy: .default)
        let account = key("codex-1")
        let latch = FloorLatch(
            accountKey: account, window: .session, releaseAt: nil, latchedAt: Fixtures.now, windowMinutes: minutes)
        let recovered = Fixtures.view("codex-1", windows: [
            WindowSample(kind: .session, usedPercent: 10, resetsAt: nil, windowMinutes: minutes),
        ])
        let outcome = engine.recommend(PolicyInput(
            accounts: [recovered], latches: [account: latch], now: Fixtures.now))
        let evaluated = try #require(outcome.evaluation.evaluation(for: account))
        #expect(!evaluated.allowedNow)
        #expect(evaluated.warnings.map(\.rawValue).contains("cooldown-reset-unknown") == ((minutes ?? 0) <= 0))
        #expect(outcome.warnings.map(\.rawValue).contains("cooldown-reset-unknown") == ((minutes ?? 0) <= 0))
    }

    @Test
    func `cooldown with a known reset needs no unknown reset warning`() throws {
        let engine = AccountPolicyEngine(policy: .default)
        let account = key("codex-1")
        let recovered = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 90)])
        let evaluation = engine.evaluate(PolicyInput(
            accounts: [recovered], latches: [account: Self.latch], now: Fixtures.now))
        let evaluated = try #require(evaluation.evaluation(for: account))
        #expect(!evaluated.allowedNow)
        #expect(!evaluated.warnings.map(\.rawValue).contains("cooldown-reset-unknown"))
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
        let result = AccountPolicyEngine(policy: AccountPolicy(switchFloorPercent: 25)).updatedLatches(
            previous: [key("codex-1"): Self.latch], accounts: [unnamed], now: Fixtures.now)
        #expect(result.isEmpty)
    }
}
