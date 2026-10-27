import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct FloorBreachAlarmTests {
    private let key = AccountKey(rawValue: "codex-1")!
    private var config: AgentBarConfig {
        var config = AgentBarConfig.default
        config.accountPolicy.switchFloorPercent = 25
        return config
    }

    private let now = Date(timeIntervalSince1970: 10000)

    private func snapshot(_ used: Double, at: Date) -> FloorUsageSnapshot {
        FloorUsageSnapshot(
            ref: AccountRef(provider: .codex, source: .codexSystem, opaqueID: "live"),
            accountKey: self.key,
            windows: [WindowSample(
                kind: .session,
                usedPercent: used,
                resetsAt: Date(timeIntervalSince1970: 30000),
                windowMinutes: 300)],
            measuredAt: at)
    }

    @Test func `process attribution accepts explicit homes and Codex default homes without ambient fallback`() {
        let explicit = FloorProcess(
            pid: 41,
            selectors: ["CODEX_HOME": "/fixture/t3", "HOME": "/fixture/user"],
            isCodex: false)
        #expect(explicit?.codexHome == "/fixture/t3")
        let system = FloorProcess(pid: 42, selectors: ["HOME": "/fixture/user"], isCodex: true)
        #expect(system?.codexHome == "/fixture/user/.codex")
        #expect(FloorProcess(pid: 43, selectors: ["HOME": "/fixture/user"], isCodex: false) == nil)
        #expect(FloorProcess(pid: 44, selectors: [:], isCodex: true) == nil)
    }

    @Test func `attribution recognizes processes using a symlink to a known home`() throws {
        let fixture = AlarmFixture()
        defer { fixture.cleanup() }
        let home = fixture.root.appendingPathComponent("account")
        let alias = fixture.root.appendingPathComponent("account-link")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home)
        let suspects = FloorBreachAttribution.suspects(
            snapshot: self.snapshot(81, at: self.now),
            homes: [home],
            processes: [FloorProcess(pid: 41, codexHome: alias.path)],
            since: self.now)
        #expect(suspects.compactMap(\.pid) == [41])
    }

    @Test func `attribution uses injected home processes and matching recent rollout limits only`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let matching = sessions.appendingPathComponent("rollout-match.jsonl")
        let wrong = sessions.appendingPathComponent("rollout-other.jsonl")
        let old = sessions.appendingPathComponent("rollout-old.jsonl")
        func rollout(_ reset: Int) -> String {
            """
            {"type":"event_msg","payload":{"type":"token_count","rate_limits":{
            "primary":{"used_percent":81,"resets_at":\(reset)}}}}
            """.replacingOccurrences(of: "\n", with: "")
        }
        try Data(rollout(30000).utf8).write(to: matching)
        try Data(rollout(40000).utf8).write(to: wrong)
        try Data(rollout(30000).utf8).write(to: old)
        try FileManager.default.setAttributes([.modificationDate: self.now], ofItemAtPath: matching.path)
        try FileManager.default.setAttributes([.modificationDate: self.now], ofItemAtPath: wrong.path)
        try FileManager.default.setAttributes(
            [.modificationDate: self.now.addingTimeInterval(-600)],
            ofItemAtPath: old.path)
        let processes = [
            FloorProcess(pid: 41, codexHome: root.path),
            FloorProcess(pid: 42, codexHome: root.path + "-other"),
        ]
        let result = FloorBreachAttribution.suspects(
            snapshot: self.snapshot(81, at: self.now),
            homes: [root],
            processes: processes,
            since: self.now.addingTimeInterval(-60))
        #expect(result.compactMap(\.pid) == [41])
        #expect(result.compactMap(\.rolloutPath) == [matching.resolvingSymlinksInPath().path])
    }

    @Test func `hourly notification limit survives another monitor and audit retains each breach`() async throws {
        let fixture = AlarmFixture()
        defer { fixture.cleanup() }
        let audit = InMemorySwitchAuditLog()
        let effects = AlarmEffects()
        let monitor = FloorBreachMonitor(
            paths: fixture.paths,
            audit: audit,
            scan: { [] },
            notify: { await effects.notify($0) })
        _ = try await monitor.check(
            snapshots: [self.snapshot(80, at: self.now)],
            config: self.config,
            latches: [:],
            now: self.now)
        let later = self.now.addingTimeInterval(60)
        #expect(try await monitor.check(
            snapshots: [self.snapshot(81, at: later)],
            config: self.config,
            latches: [:],
            now: later).count == 1)
        let second = FloorBreachMonitor(
            paths: fixture.paths,
            audit: audit,
            scan: { [] },
            notify: { await effects.notify($0) })
        _ = try await second.check(
            snapshots: [self.snapshot(82, at: later.addingTimeInterval(60))],
            config: self.config,
            latches: [:],
            now: later.addingTimeInterval(60))
        #expect(await effects.notices.count == 1)
        #expect(await audit.records.filter { $0.action.rawValue == "floor-breach" }.count == 2)
        #expect(await audit.records.first?.breach?.before == 80)
        #expect(await audit.records.first?.breach?.after == 81)
        let hourLater = later.addingTimeInterval(3600)
        _ = try await second.check(
            snapshots: [self.snapshot(83, at: hourLater)],
            config: self.config,
            latches: [:],
            now: hourLater)
        #expect(await effects.notices.count == 2)
    }

    @Test(arguments: [false, true])
    func `enforcement only terminates a matching live run child when opted in`(enabled: Bool) async throws {
        let fixture = AlarmFixture()
        defer { fixture.cleanup() }
        let effects = AlarmEffects()
        let id = UUID().uuidString
        let home = fixture.root.appendingPathComponent("home").path
        let processes = [
            FloorProcess(pid: 41, codexHome: home, runID: id),
            FloorProcess(pid: 42, codexHome: home),
            FloorProcess(pid: 43, codexHome: home, runID: "reused-pid"),
        ]
        let store = FileStepRunStore(paths: fixture.paths)
        try await store.saveActive(.init(id: id, pid: 41, accountKey: self.key, provider: .codex))
        try await store.saveActive(.init(id: UUID().uuidString, pid: 43, accountKey: self.key, provider: .codex))
        var config = self.config
        config.accountPolicy.enforceOnBreach = enabled
        config.accountPolicy.observedHomes = [.init(path: home, accountKey: self.key)]
        let monitor = FloorBreachMonitor(
            paths: fixture.paths,
            scan: { processes },
            terminate: { await effects.terminate($0) })
        _ = try await monitor.check(
            snapshots: [self.snapshot(80, at: self.now)],
            config: config,
            latches: [:],
            now: self.now)
        let later = self.now.addingTimeInterval(60)
        _ = try await monitor.check(snapshots: [self.snapshot(81, at: later)], config: config, latches: [:], now: later)
        #expect(await effects.terminated == (enabled ? [41] : []))
        try await store.removeActive(id: id)
        _ = try await monitor.check(
            snapshots: [self.snapshot(82, at: later.addingTimeInterval(60))],
            config: config,
            latches: [:],
            now: later.addingTimeInterval(60))
        #expect(await effects.terminated == (enabled ? [41] : []))
    }

    @Test func `saved floor check keeps its own baseline and never inspects processes on a clean pass`() async throws {
        let fixture = AlarmFixture()
        defer { fixture.cleanup() }
        let effects = AlarmEffects()
        let monitor = FloorBreachMonitor(paths: fixture.paths, scan: { await effects.scan() })
        _ = try await monitor.check(
            snapshots: [self.snapshot(80, at: self.now)],
            config: self.config,
            latches: [:],
            now: self.now)
        #expect(try await monitor.checkSaved(config: self.config, latches: [:], now: self.now).isEmpty)
        #expect(await effects.scans == 0)
        let later = self.now.addingTimeInterval(60)
        _ = try await monitor.check(
            snapshots: [self.snapshot(81, at: later)],
            config: self.config,
            latches: [:],
            now: later)
        let result = try await CodexBarCLI.floorCheck(
            arguments: ["--json"],
            monitor: monitor,
            config: self.config,
            latches: [:],
            now: later)
        #expect(result.exitCode == 1)
        let breaches = try AgentBarJSON.decoder().decode([FloorBreach].self, from: Data(result.stdout.utf8))
        #expect(breaches.count == 1)
        #expect(await effects.scans == 2)
        #expect(try await monitor.checkSaved(config: self.config, latches: [:], now: later).isEmpty)
        #expect(await effects.scans == 2)
    }

    @Test func `mapped Codex credit spend reports a credits breach without a prior balance`() throws {
        let usage = UsageSnapshot(
            primary: nil,
            secondary: nil,
            providerCost: ProviderCostSnapshot(
                used: 5,
                limit: 100,
                currencyCode: "Credits",
                resetsAt: self.now.addingTimeInterval(600),
                updatedAt: self.now),
            updatedAt: self.now)
        let observation = try #require(AccountObservationMapper.map(
            provider: .codex,
            snapshot: usage))
        let breaches = FloorBreachDetector.detect(
            previous: [],
            current: FloorUsageSnapshot.from(
                observations: [observation],
                mappings: []),
            policy: self.config.accountPolicy,
            latches: [:],
            now: self.now)
        #expect(breaches.first?.window == .credits)
        #expect(breaches.first?.after == 5)
    }

    @Test(arguments: [false, true])
    func `missing credit cap data does not repeat an unchanged spending alarm`(balanceOnly: Bool) async throws {
        let fixture = AlarmFixture()
        defer { fixture.cleanup() }
        let audit = InMemorySwitchAuditLog()
        let effects = AlarmEffects()
        func snapshots(spending: Bool, at: Date) throws -> [FloorUsageSnapshot] {
            let cost: ProviderCostSnapshot? = if spending {
                ProviderCostSnapshot(
                    used: 5,
                    limit: 100,
                    currencyCode: "Credits",
                    resetsAt: self.now.addingTimeInterval(30000),
                    updatedAt: at)
            } else if balanceOnly {
                ProviderCostSnapshot(
                    used: 0,
                    limit: 0,
                    currencyCode: "Credits",
                    balance: 40,
                    balanceUpdatedAt: at,
                    updatedAt: at)
            } else {
                nil
            }
            let usage = UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 10,
                    windowMinutes: 300,
                    resetsAt: self.now.addingTimeInterval(600),
                    resetDescription: nil),
                secondary: nil,
                providerCost: cost,
                updatedAt: at)
            let observation = try #require(AccountObservationMapper.map(provider: .codex, snapshot: usage))
            return FloorUsageSnapshot.from(observations: [observation], mappings: [])
        }
        // Recreate the monitor each pass to exercise the persisted comparator.
        for (index, spending) in [true, false, true].enumerated() {
            let at = self.now.addingTimeInterval(Double(index) * 60)
            let monitor = FloorBreachMonitor(
                paths: fixture.paths,
                audit: audit,
                scan: { [] },
                notify: { await effects.notify($0) })
            let breaches = try await monitor.check(
                snapshots: snapshots(spending: spending, at: at),
                config: self.config,
                latches: [:],
                now: at)
            #expect(breaches.filter { $0.window == .credits }.count == (index == 0 ? 1 : 0))
        }
        #expect(await audit.records.filter { $0.action == .floorBreach }.count == 1)
        #expect(await effects.notices.count == 1)
    }

    @Test func `credit only refreshes are observed when quota time has not changed`() async throws {
        let fixture = AlarmFixture()
        defer { fixture.cleanup() }
        let monitor = FloorBreachMonitor(paths: fixture.paths, scan: { [] })
        func snapshots(_ balance: Double, at: Date) -> [FloorUsageSnapshot] {
            let cost = ProviderCostSnapshot(
                used: 0,
                limit: 0,
                currencyCode: "Credits",
                balance: balance,
                balanceUpdatedAt: at,
                updatedAt: at)
            let usage = UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 10,
                    windowMinutes: 300,
                    resetsAt: self.now.addingTimeInterval(600),
                    resetDescription: nil),
                secondary: nil,
                providerCost: cost,
                updatedAt: self.now)
            let observation = AccountObservationMapper.map(provider: .codex, snapshot: usage)!
            return FloorUsageSnapshot.from(observations: [observation], mappings: [])
        }
        _ = try await monitor.check(
            snapshots: snapshots(100, at: self.now),
            config: self.config,
            latches: [:],
            now: self.now)
        let later = self.now.addingTimeInterval(60)
        let breaches = try await monitor.check(
            snapshots: snapshots(90, at: later),
            config: self.config,
            latches: [:],
            now: later)
        #expect(breaches.first?.creditsBefore == 100)
        #expect(breaches.first?.creditsAfter == 90)
    }

    @Test func `a partially unknown reading preserves the comparable window baseline`() async throws {
        let fixture = AlarmFixture()
        defer { fixture.cleanup() }
        let monitor = FloorBreachMonitor(paths: fixture.paths, scan: { [] })
        func snapshots(_ session: Double?, weekly: Double, at: Date) -> [FloorUsageSnapshot] {
            [FloorUsageSnapshot(
                ref: self.snapshot(80, at: at).ref,
                accountKey: self.key,
                windows: [
                    WindowSample(
                        kind: .session,
                        usedPercent: session,
                        resetsAt: Date(timeIntervalSince1970: 30000),
                        windowMinutes: 300),
                    WindowSample(
                        kind: .weekly,
                        usedPercent: weekly,
                        resetsAt: Date(timeIntervalSince1970: 40000),
                        windowMinutes: 10080),
                ],
                measuredAt: at)]
        }
        _ = try await monitor.check(
            snapshots: snapshots(80, weekly: 10, at: self.now),
            config: self.config,
            latches: [:],
            now: self.now)
        let later = self.now.addingTimeInterval(60)
        _ = try await monitor.check(
            snapshots: snapshots(nil, weekly: 10, at: later),
            config: self.config,
            latches: [:],
            now: later)
        let end = later.addingTimeInterval(60)
        let breaches = try await monitor.check(
            snapshots: snapshots(82, weekly: 10, at: end),
            config: self.config,
            latches: [:],
            now: end)
        #expect(breaches.first?.window == .session)
        #expect(breaches.first?.before == 80)
    }

    @Test func `repeated fractional time credit reports are not new spending`() async throws {
        let fixture = AlarmFixture()
        defer { fixture.cleanup() }
        let monitor = FloorBreachMonitor(paths: fixture.paths, scan: { [] })
        let instant = self.now.addingTimeInterval(0.25)
        let snapshot = FloorUsageSnapshot(
            ref: self.snapshot(90, at: instant).ref,
            accountKey: self.key,
            windows: [],
            spendingCredits: true,
            measuredAt: instant)
        #expect(try await monitor.check(snapshots: [snapshot], config: self.config, latches: [:], now: instant)
            .count == 1)
        #expect(try await monitor.check(snapshots: [snapshot], config: self.config, latches: [:], now: instant).isEmpty)
    }

    @Test func `floor check returns clean and breach exit codes with JSON and suspects`() throws {
        let clean = try CodexBarCLI.floorCheckOutput(arguments: ["--json"], breaches: [])
        #expect(clean.exitCode == 0)
        #expect(try JSONSerialization.jsonObject(with: Data(clean.stdout.utf8)) is [Any])
        let breaches = FloorBreachDetector.detect(
            previous: [self.snapshot(80, at: self.now)],
            current: [self.snapshot(81, at: self.now)],
            policy: self.config.accountPolicy,
            latches: [:],
            now: self.now)
        let output = try CodexBarCLI.floorCheckOutput(arguments: ["--json"], breaches: breaches)
        #expect(output.exitCode == 1)
        let decoded = try AgentBarJSON.decoder().decode([FloorBreach].self, from: Data(output.stdout.utf8))
        #expect(decoded.first?.accountKey == self.key)
        #expect(decoded.first?.before == 80)
        #expect(decoded.first?.after == 81)
        #expect(decoded.first?.suspects == [])
        #expect(throws: (any Error).self) { try CodexBarCLI.floorCheckOutput(arguments: ["--apply"], breaches: []) }
    }
}

private struct AlarmFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var paths: AgentBarStatePaths {
        AgentBarStatePaths(root: self.root)
    }

    func cleanup() { try? FileManager.default.removeItem(at: self.root) }
}

private actor AlarmEffects {
    var scans = 0
    func scan() -> [FloorProcess] {
        self.scans += 1
        return []
    }

    var notices: [FloorBreach] = []
    var terminated: [Int32] = []
    func notify(_ breach: FloorBreach) { self.notices.append(breach) }
    func terminate(_ pid: Int32) { self.terminated.append(pid) }
}
