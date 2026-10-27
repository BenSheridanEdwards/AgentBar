import AgentBarKit
import Foundation
import Testing

struct FloorBreachDetectorTests {
    private let key = AccountKey(rawValue: "codex-1")!
    private let now = Date(timeIntervalSince1970: 10000)

    private func snapshot(
        _ used: Double?,
        reset: Double = 20000,
        balance: Double? = nil,
        spending: Bool = false,
        provider: AccountProvider = .codex) -> FloorUsageSnapshot
    {
        FloorUsageSnapshot(
            ref: AccountRef(
                provider: provider,
                source: provider == .codex ? .codexSystem : .claudeSwap,
                opaqueID: "live"),
            accountKey: self.key,
            windows: [WindowSample(
                kind: .session,
                usedPercent: used,
                resetsAt: Date(timeIntervalSince1970: reset),
                windowMinutes: 300)],
            creditBalance: balance,
            spendingCredits: spending,
            measuredAt: self.now)
    }

    @Test func `below floor rising usage reports account window measurements and time`() {
        let result = FloorBreachDetector.detect(
            previous: [self.snapshot(80)],
            current: [self.snapshot(81)],
            policy: AccountPolicy(switchFloorPercent: 25),
            latches: [:],
            now: self.now)
        #expect(result.count == 1)
        #expect(result.first?.accountKey == self.key)
        #expect(result.first?.window == .session)
        #expect(result.first?.before == 80)
        #expect(result.first?.after == 81)
        #expect(result.first?.time == self.now)
    }

    @Test func `an exhausted binding window alarms use in another window`() {
        let ref = AccountRef(provider: .codex, source: .codexSystem, opaqueID: "live")
        func sample(_ session: Double) -> FloorUsageSnapshot {
            FloorUsageSnapshot(
                ref: ref,
                accountKey: self.key,
                windows: [
                    WindowSample(
                        kind: .session,
                        usedPercent: session,
                        resetsAt: self.now.addingTimeInterval(600),
                        windowMinutes: 300),
                    WindowSample(
                        kind: .weekly,
                        usedPercent: 90,
                        resetsAt: self.now.addingTimeInterval(6000),
                        windowMinutes: 10080),
                ],
                measuredAt: self.now)
        }
        #expect(FloorBreachDetector.detect(
            previous: [sample(10)],
            current: [sample(11)],
            policy: AccountPolicy(switchFloorPercent: 25),
            latches: [:],
            now: self.now).first?.window == .session)
    }

    @Test func `above floor rising usage is clean`() {
        #expect(FloorBreachDetector.detect(
            previous: [self.snapshot(10)],
            current: [self.snapshot(20)],
            policy: AccountPolicy(switchFloorPercent: 25),
            latches: [:],
            now: self.now)
            .isEmpty)
    }

    @Test(arguments: [0.0, 1.0])
    func `crossing the floor is clean even when this refresh just latched cooldown`(latchDelay: TimeInterval) {
        let latch = FloorLatch(
            accountKey: self.key,
            window: .session,
            releaseAt: self.now.addingTimeInterval(600),
            latchedAt: self.now.addingTimeInterval(latchDelay),
            requiresReset: true)
        for latches in [[:], [self.key: latch]] {
            #expect(FloorBreachDetector.detect(
                previous: [self.snapshot(74)],
                current: [self.snapshot(75)],
                policy: AccountPolicy(switchFloorPercent: 25),
                latches: latches,
                now: self.now).isEmpty)
        }
    }

    @Test func `usage past one hundred alarms`() {
        #expect(FloorBreachDetector.detect(
            previous: [self.snapshot(100)],
            current: [self.snapshot(101)],
            policy: AccountPolicy(switchFloorPercent: 25),
            latches: [:],
            now: self.now).count == 1)
    }

    @Test func `errored observations never become alarm snapshots`() {
        let observation = AccountUsageObservation(
            ref: self.snapshot(90).ref,
            windows: self.snapshot(90).windows,
            measuredAt: self.now,
            error: "usage-unavailable",
            creditBalance: 10,
            spendingCredits: true)
        #expect(FloorUsageSnapshot.from(
            observations: [observation],
            mappings: []).isEmpty)
    }

    @Test func `changed reset ignores a rise`() {
        #expect(FloorBreachDetector.detect(
            previous: [self.snapshot(80)],
            current: [self.snapshot(90, reset: 30000)],
            policy: AccountPolicy(switchFloorPercent: 25),
            latches: [:],
            now: self.now).isEmpty)
    }

    @Test func `cooldown catches rising Claude use despite headroom`() {
        let latch = FloorLatch(
            accountKey: self.key,
            window: .session,
            releaseAt: self.now.addingTimeInterval(600),
            latchedAt: self.now.addingTimeInterval(-60),
            requiresReset: true)
        #expect(FloorBreachDetector.detect(
            previous: [self.snapshot(10, provider: .claude)],
            current: [self.snapshot(11, provider: .claude)],
            policy: AccountPolicy(switchFloorPercent: 25),
            latches: [self.key: latch],
            now: self.now).count == 1)
    }

    @Test func `falling credit balance alarms even with quota headroom`() {
        let result = FloorBreachDetector.detect(
            previous: [self.snapshot(10, balance: 100, spending: true)],
            current: [self.snapshot(10, balance: 90, spending: true)],
            policy: AccountPolicy(switchFloorPercent: 25),
            latches: [:],
            now: self.now)
        #expect(result.first?.window == .credits)
        #expect(result.first?.creditsBefore == 100)
        #expect(result.first?.creditsAfter == 90)
    }

    @Test(arguments: [5.0, 6.0])
    func `reported credit spending only repeats an alarm when the total rises`(used: Double) {
        func reading(used: Double, measuredAt: Date) -> FloorUsageSnapshot {
            FloorUsageSnapshot(
                ref: self.snapshot(10).ref,
                accountKey: self.key,
                windows: self.snapshot(10).windows,
                creditUsed: used,
                creditResetsAt: self.now.addingTimeInterval(30000),
                spendingCredits: true,
                measuredAt: measuredAt)
        }
        let result = FloorBreachDetector.detect(
            previous: [reading(used: 5, measuredAt: self.now)],
            current: [reading(used: used, measuredAt: self.now.addingTimeInterval(60))],
            policy: AccountPolicy(switchFloorPercent: 25),
            latches: [:],
            now: self.now.addingTimeInterval(60))
        #expect(result.count == (used > 5 ? 1 : 0))
        if used > 5 {
            #expect(result.first?.window == .credits)
            #expect(result.first?.before == 5)
            #expect(result.first?.after == used)
        }
    }

    @Test func `spending in a new credit window alarms without a reported balance`() {
        func reading(used: Double, reset: Date, at: Date) -> FloorUsageSnapshot {
            FloorUsageSnapshot(
                ref: self.snapshot(10).ref,
                accountKey: self.key,
                windows: self.snapshot(10).windows,
                creditUsed: used,
                creditResetsAt: reset,
                spendingCredits: true,
                measuredAt: at)
        }
        let later = self.now.addingTimeInterval(60)
        let breaches = FloorBreachDetector.detect(
            previous: [reading(used: 5, reset: self.now, at: self.now)],
            current: [reading(used: 3, reset: self.now.addingTimeInterval(30000), at: later)],
            policy: AccountPolicy(switchFloorPercent: 25),
            latches: [:],
            now: later)
        #expect(breaches.count == 1)
        #expect(breaches.first?.window == .credits)
        #expect(breaches.first?.after == 3)
        #expect(breaches.first?.creditsAfter == nil)
    }

    @Test func `reported credit spending alarms and unknown snapshots are harmless`() {
        #expect(FloorBreachDetector.detect(
            previous: [],
            current: [self.snapshot(nil, spending: true)],
            policy: AccountPolicy(switchFloorPercent: 25),
            latches: [:],
            now: self.now).count == 1)
        #expect(FloorBreachDetector.detect(
            previous: [self.snapshot(90)],
            current: [self.snapshot(nil)],
            policy: AccountPolicy(switchFloorPercent: 25),
            latches: [:],
            now: self.now).isEmpty)
        #expect(FloorBreachDetector.detect(
            previous: [],
            current: [],
            policy: AccountPolicy(switchFloorPercent: 25),
            latches: [:],
            now: self.now)
            .isEmpty)
    }

    @Test func `alarm config defaults to observation only and round trips extra homes`() throws {
        #expect(!AccountPolicy.default.enforceOnBreach)
        #expect(AccountPolicy.default.observedHomes.isEmpty)
        let data = Data(#"{"observedHomes":[{"path":"~/fixture/codex","accountKey":"codex-1"}],"enforceOnBreach":true}"#
            .utf8)
        let policy = try JSONDecoder().decode(AccountPolicy.self, from: data)
        #expect(policy.enforceOnBreach)
        #expect(policy.observedHomes.first?.accountKey == self.key)
        let restored = try JSONDecoder().decode(AccountPolicy.self, from: JSONEncoder().encode(policy))
        #expect(restored.observedHomes == policy.observedHomes)
        #expect(restored.enforceOnBreach)
    }
}

struct FloorBreachRefreshTests {
    @Test func `account requests feed raw measurements and cooldowns to the injected alarm`() async throws {
        let config = Fixtures.standardConfig
        let mapping = config.accounts[0]
        let observation = AccountUsageObservation(
            ref: mapping.ref,
            windows: [WindowSample(
                kind: .session,
                usedPercent: 101,
                resetsAt: Fixtures.now.addingTimeInterval(600),
                windowMinutes: 300)],
            measuredAt: Fixtures.now)
        let recorder = RefreshAlarmRecorder()
        let clock = ManualClock()
        let service = AgentBarService(config: config, dependencies: AgentBarServiceDependencies(
            usage: StubUsageSource([observation]),
            registry: InMemoryAgentRegistryStore(
                machine: config.machine.id,
                policy: config.accountPolicy.agents,
                clock: clock),
            clock: clock,
            floorAlarm: recorder))
        _ = try await service.accounts()
        #expect(await recorder.snapshots.first?.windows.first?.usedPercent == 101)
        #expect(await recorder.snapshots.first?.accountKey == mapping.accountKey)
        #expect(await recorder.latches[mapping.accountKey] != nil)
    }
}

private actor RefreshAlarmRecorder: FloorBreachChecking {
    var snapshots: [FloorUsageSnapshot] = []
    var latches: [AccountKey: FloorLatch] = [:]
    func check(
        snapshots: [FloorUsageSnapshot],
        config _: AgentBarConfig,
        latches: [AccountKey: FloorLatch],
        now _: Date) -> [FloorBreach]
    {
        self.snapshots = snapshots
        self.latches = latches
        return []
    }
}
