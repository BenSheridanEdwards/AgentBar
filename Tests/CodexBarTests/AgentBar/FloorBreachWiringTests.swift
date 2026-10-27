import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct FloorBreachWiringTests {
    private let now = Date(timeIntervalSince1970: 10000)

    @Test(arguments: [[], ["--json"]])
    func `floor check request forwards valid arguments and returns clean JSON`(arguments: [String]) async throws {
        let output = await CodexBarCLI.runFloorCheckIfRequested(
            argv: ["floor-check"] + arguments,
            perform: { received in
                #expect(received == arguments)
                return try CodexBarCLI.floorCheckOutput(
                    arguments: received,
                    breaches: [])
            })
        #expect(output?.exitCode == 0)
        if arguments == ["--json"] {
            #expect(try JSONSerialization.jsonObject(with: Data(#require(output).stdout.utf8)) is [Any])
        }
    }

    @Test(arguments: [["--bad"], ["--json", "--json"], ["extra"], ["--json", "extra"]])
    func `floor check rejects malformed arguments before accessing state`(arguments: [String]) async {
        let output = await CodexBarCLI.runFloorCheckIfRequested(
            argv: ["floor-check"] + arguments,
            perform: { _ in
                Issue
                    .record(
                        "Invalid arguments must not access config or state")
                return .init(
                    exitCode: 0,
                    stdout: "")
            })
        #expect(output?.exitCode == 64)
        #expect(output?.stdout.isEmpty == true)
        #expect(output?.stderr.contains("Invalid floor-check arguments") == true)
    }

    @Test(arguments: [
        [],
        ["usage"],
        ["floor-check", "--help"],
        ["floor-check", "-h"],
        ["floor-check", "--version"],
        ["floor-check", "-V"]
    ])
    func `unrelated commands help and version bypass floor check state`(argv: [String]) async {
        let output = await CodexBarCLI.runFloorCheckIfRequested(
            argv: argv,
            perform: { _ in
                Issue
                    .record(
                        "Help and unrelated commands must not read alarm state")
                return .init(
                    exitCode: 0,
                    stdout: "")
            })
        #expect(output == nil)
    }

    @Test func `floor check reports unavailable state without leaking its contents`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true)
        try Data("{broken-private-fixture".utf8).write(to: root.appendingPathComponent("floor-breach-state.json"))
        let monitor = FloorBreachMonitor(
            paths: AgentBarStatePaths(root: root),
            scan: { [] })
        let output = await CodexBarCLI.runFloorCheckIfRequested(
            argv: ["floor-check", "--json"],
            perform: { args in
                try await CodexBarCLI.floorCheck(
                    arguments: args,
                    monitor: monitor,
                    config: .default,
                    latches: [:],
                    now: self.now)
            })
        #expect(output?.exitCode == 78)
        #expect(output?.stdout.isEmpty == true)
        #expect(output?.stderr == "Floor alarm state is unavailable.\n")
    }

    @Test func `relay accepts only recent breach timestamps`() throws {
        let ref = AccountRef(
            provider: .codex,
            source: .codexSystem,
            opaqueID: "live")
        func breach(at time: Date) throws -> FloorBreach {
            try #require(FloorBreachDetector.detect(
                previous: [],
                current: [.init(
                    ref: ref,
                    accountKey: nil,
                    windows: [],
                    spendingCredits: true,
                    measuredAt: time)],
                policy: .default,
                latches: [:],
                now: time).first)
        }
        #expect(try FloorBreachNotificationRelay.isRecent(
            breach(at: self.now),
            now: self.now))
        #expect(try !FloorBreachNotificationRelay.isRecent(
            breach(at: self.now.addingTimeInterval(-61)),
            now: self.now))
        #expect(try !FloorBreachNotificationRelay.isRecent(
            breach(at: self.now.addingTimeInterval(61)),
            now: self.now))
    }

    @Test(arguments: [SwitchSurface.menu, .http, .cli])
    func `alarm audit uses the caller actor and surface`(surface: SwitchSurface) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let audit = InMemorySwitchAuditLog()
        let actor = SwitchAuditActor(kind: surface == .menu ? .user : .cli)
        let monitor = FloorBreachMonitor(
            paths: AgentBarStatePaths(root: root),
            audit: audit,
            actor: actor,
            surface: surface,
            scan: { [] })
        _ = try await monitor.check(
            snapshots: [.init(
                ref: AccountRef(
                    provider: .codex,
                    source: .codexSystem,
                    opaqueID: "live"),
                accountKey: nil,
                windows: [],
                spendingCredits: true,
                measuredAt: self.now)],
            config: .default,
            latches: [:],
            now: self.now)
        #expect(await audit.records.first?.actor == actor)
        #expect(await audit.records.first?.surface == surface)
    }

    @Test func `concurrent alarm refreshes retain cooldowns written by another instance`() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let mappings = ["one", "two"].map { name in AccountMapping(
            accountKey: AccountKey(rawValue: name)!,
            provider: .codex,
            label: name,
            source: AccountSourceRef(
                kind: .codexManaged,
                id: UUID().uuidString)) }
        let config = AgentBarConfig(accounts: mappings)
        let url = root.appendingPathComponent("latches.json")
        await withTaskGroup(of: Bool.self) { group in
            for mapping in mappings {
                group.addTask {
                    let observation = AccountUsageObservation(
                        ref: mapping.ref,
                        windows: [.init(
                            kind: .session,
                            usedPercent: 99,
                            resetsAt: self.now.addingTimeInterval(600),
                            windowMinutes: 300)],
                        measuredAt: self.now)
                    let result = await FloorBreachMonitor.refreshLatches(
                        observations: [observation],
                        config: config,
                        store: FileFloorLatchStore(fileURL: url),
                        now: self.now)
                    return result.persisted
                }
            }
            for await persisted in group {
                #expect(persisted)
            }
        }
        let latches = await FileFloorLatchStore(fileURL: url).load()
        #expect(Set(latches.keys) == Set(mappings.map(\.accountKey)))
    }

    @Test func `alarm latch writes report persistence failure`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("blocked".utf8).write(to: root)
        let config = try AgentBarConfig(accounts: [AccountMapping(
            accountKey: #require(AccountKey(rawValue: "one")),
            provider: .codex,
            label: "one",
            source: AccountSourceRef(
                kind: .codexSystem,
                id: "live"))])
        let result = await FloorBreachMonitor.refreshLatches(
            observations: [.init(
                ref: config.accounts[0].ref,
                windows: [.init(
                    kind: .session,
                    usedPercent: 99,
                    resetsAt: self.now.addingTimeInterval(600),
                    windowMinutes: 300)],
                measuredAt: self.now)],
            config: config,
            store: FileFloorLatchStore(fileURL: root.appendingPathComponent("latches.json")),
            now: self.now)
        #expect(!result.persisted)
        #expect(result.latches[config.accounts[0].accountKey] != nil)
    }

    @Test func `account annotated Codex observations include their paired credit balance`() {
        let usage = UsageSnapshot(
            primary: nil,
            secondary: nil,
            updatedAt: self.now)
        let credits = CreditsSnapshot(
            remaining: 90,
            events: [],
            updatedAt: self.now)
        let output = CodexBarCLI.usageAccountOutput(
            provider: .codex,
            mappings: [],
            usage: usage,
            credits: credits,
            status: nil,
            format: .json)
        #expect(output.payload.first?.floorObservation?.creditBalance == 90)
        #expect(output.payload.first?.floorObservation?.creditMeasuredAt == self.now)
    }
}
