import AgentBarBridge
import AgentBarKit
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

@Suite(.serialized)
struct CLIStepRunTests {
    @Test
    func `child receives the explicit default home and step identity and propagates its exit`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let result = await fixture.run("""
        printf '%s\\n%s\\n%s\\n%s\\n%s' "$CODEX_HOME" "$AGENTBAR_STEP_ACCOUNT" \
        "$AGENTBAR_STEP_AGENT" "$AGENTBAR_STEP_PROVIDER" "${OPENAI_API_KEY-unset}" > "$HOME/seen"
        exit 23
        """)
        #expect(result.exitCode == 23)
        #expect(try String(
            contentsOf: fixture.root.appendingPathComponent("seen"),
            encoding: .utf8) ==
            fixture.home.path + "\ncodex-1\nfixture-agent\ncodex\nunset")
        try await fixture.expectReleased()
        let records = try await FileStepRunStore(paths: fixture.paths).list(
            agent: nil,
            limit: 10)
        #expect(records.count == 1)
        #expect(records.first?.exitCode == 23)
        #expect(records.first?.durationSeconds ?? -1 >= 0)
    }

    @Test
    func `missing home refuses before launching and releases ownership`() async throws {
        let fixture = try StepFixture(hasHome: false)
        defer { fixture.cleanup() }
        let result = await fixture.run("touch \"$HOME/launched\"")
        #expect(result.exitCode == 78)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("launched").path))
        try await fixture.expectReleased()
    }

    @Test
    func `no eligible account reports resets without launching`() async throws {
        let fixture = try StepFixture(remaining: 10)
        defer { fixture.cleanup() }
        let result = await fixture.run("touch \"$HOME/launched\"")
        #expect(result.exitCode == 77)
        #expect(result.stderr.contains("codex-1"))
        #expect(result.stderr.contains("reset"))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("launched").path))
        try await fixture.expectReleased()
    }

    @Test(arguments: [false, true])
    func `floor handoff signals the group escalates and records usage`(ignoreInterrupt: Bool) async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let readings = StepReadings([80, 15])
        let script = """
        trap '\(ignoreInterrupt ? ":" : "echo INT > \"$HOME/signal\"; exit 0")' INT
        trap 'echo TERM > "$HOME/signal"; exit 0' TERM
        /bin/sh -c '
        trap "echo group > $HOME/group; exit 0" INT TERM
        touch "$HOME/group-ready"
        while :; do sleep 0.01; done
        ' &
        while :; do sleep 0.01; done
        """
        let result = await fixture.run(
            script,
            usage: { await readings.next() })
        #expect(result.exitCode == 76)
        let handoff = try #require(result.handoffPath)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: handoff)))
            as? [String: Any])
        #expect(object["account"] as? String == "codex-1")
        #expect(object["task"] as? String == "fixture task")
        #expect(object["cwd"] as? String == fixture.root.path)
        #expect(try String(
            contentsOf: fixture.root.appendingPathComponent("signal"),
            encoding: .utf8)
            .contains(ignoreInterrupt ? "TERM" : "INT"))
        #expect(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("group").path))
        let rows = try await FileStepRunStore(paths: fixture.paths).list(
            agent: "fixture-agent",
            limit: 10)
        #expect(rows.count == 1)
        #expect(rows.first?.handoff == true)
        #expect(rows.first?.remainingStart == 80)
        #expect(rows.first?.remainingEnd == 15)
        #expect(rows.first?.usageDelta == 65)
        let text = try await CodexBarCLI.runsListOutput(
            arguments: ["list", "--json", "--agent", "fixture-agent", "--limit", "1"],
            paths: fixture.paths)
        #expect(try AgentBarJSON.decoder().decode(
            [StepRunRecord].self,
            from: Data(text.utf8)).count == 1)
        let audit = try String(
            contentsOf: fixture.paths.audit,
            encoding: .utf8)
        #expect(audit.contains("floor-handoff"))
        try await fixture.expectReleased()
    }

    @Test
    func `spawn failure releases the claim and writes one ledger record`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let result = await fixture.execute(command: ["/nonexistent-fixture-command"])
        #expect(result.exitCode == 78)
        try await fixture.expectReleased()
        #expect(try await FileStepRunStore(paths: fixture.paths).list(
            agent: nil,
            limit: 10).count == 1)
    }

    @Test
    func `override runs through the floor and is audited`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let result = await fixture.run(
            "sleep 0.12; exit 7",
            override: true,
            usage: { .init(remaining: 0) })
        #expect(result.exitCode == 7)
        #expect(result.handoffPath == nil)
        #expect(try String(
            contentsOf: fixture.paths.audit,
            encoding: .utf8).contains("floor-override"))
        try await fixture.expectReleased()
    }

    @Test
    func `heartbeat retains ownership while running and cancellation releases it`() async throws {
        let clock = StepFixtureClock()
        let fixture = try StepFixture(clock: clock)
        defer { fixture.cleanup() }
        let task = Task { await fixture.run("while :; do sleep 0.01; done") }
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await fixture.runtime.leases.leases(now: Date()).count == 1)
        clock.advance()
        try await Task.sleep(for: .milliseconds(50))
        let agent = try await fixture.runtime.registry.agent(#require(AgentID(rawValue: "fixture-agent")))
        #expect(agent?.current?.accountKey?.rawValue == "codex-1")
        #expect((agent?.lastHeartbeat ?? .distantPast) > (agent?.registeredAt ?? .distantFuture))
        task.cancel()
        #expect(await task.value.exitCode == 130)
        try await fixture.expectReleased()
    }

    @Test
    func `a child ignoring both grace signals is killed and ownership is released`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let readings = StepReadings([80, 15])
        let result = await fixture.run(
            "trap '' INT TERM; while :; do sleep 0.01; done",
            usage: { await readings.next() })
        #expect(result.exitCode == 76)
        #expect(try await FileStepRunStore(paths: fixture.paths).list(
            agent: nil,
            limit: 1)
            .first?.durationSeconds ?? 10 < 2)
        try await fixture.expectReleased()
    }

    @Test
    func `three unknown polls produce a handoff and release ownership`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let result = await fixture.run(
            "while :; do sleep 0.01; done",
            usage: { nil })
        #expect(result.exitCode == 76)
        let rows = try await FileStepRunStore(paths: fixture.paths).list(
            agent: nil,
            limit: 1)
        #expect(rows.first?.reason == "usage-unknown")
        try await fixture.expectReleased()
    }

    @Test
    func `launcher interrupt is forwarded and releases ownership`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let task = Task {
            await fixture.run("trap 'echo received > \"$HOME/forwarded\"; exit 0' INT; while :; do sleep 0.01; done")
        }
        try await Task.sleep(for: .milliseconds(100))
        CLITerminationSignalMonitor.simulateTerminationForTesting()
        #expect(await task.value.exitCode == 130)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("forwarded").path))
        try await fixture.expectReleased()
    }

    @Test
    func `an existing agent is busy and its ownership is preserved`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        _ = try await fixture.runtime.service.register(.init(
            name: "fixture",
            origin: "fixture",
            role: .executor,
            executor: nil,
            id: "fixture-agent"))
        let result = await fixture.run("touch \"$HOME/launched\"")
        #expect(result.exitCode == 75)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("launched").path))
        #expect(try await fixture.runtime.registry.list(includeStale: true).count == 1)
        _ = try await fixture.runtime.service.unregister(.init(agentId: "fixture-agent"))
    }

    @Test
    func `runs list is read only filters agents and orders equal timestamp entries newest first`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let store = FileStepRunStore(paths: fixture.paths)
        #expect(try await CodexBarCLI.runsListOutput(
            arguments: ["list", "--json"],
            paths: fixture.paths) == "[]")
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.root.path))
        for (agent, code) in [("fixture-agent", Int32(7)), ("other-agent", 3), ("fixture-agent", 9)] {
            var record = StepRunRecord(
                id: UUID().uuidString,
                agent: agent,
                role: .executor,
                task: "fixture",
                start: Date(timeIntervalSince1970: 1000))
            record.exitCode = code
            _ = try await store.finish(
                record,
                handoff: nil)
        }
        let text = try await CodexBarCLI.runsListOutput(
            arguments: ["list", "--json", "--agent", "fixture-agent", "--limit", "1"],
            paths: fixture.paths)
        #expect(try AgentBarJSON.decoder().decode(
            [StepRunRecord].self,
            from: Data(text.utf8)).first?.exitCode == 9)
    }

    @Test
    func `arguments keep child flags verbatim and reject unsafe options`() throws {
        let request = try StepRunRequest(arguments: [
            "--agent", "fixture-agent", "--role", "executor", "--task", "fixture task", "--", "/bin/sh", "--help",
        ])
        #expect(request.command == ["/bin/sh", "--help"])
        for options in [
            ["--poll-seconds", "0"],
            ["--margin-percent", "nan"],
            ["--override-floor"],
            ["--provider", "grok"],
            ["--poll-seconds", "-1"],
        ] {
            #expect(throws: (any Error).self) {
                try StepRunRequest(arguments: ["--agent", "fixture-agent", "--role", "executor", "--task", "task"]
                    + options + ["--", "/bin/true"])
            }
        }
    }

    @Test(arguments: [false, true])
    func `rollout reader uses only fresh token count limits and preserves the session id`(
        largeMetadata: Bool) throws
    {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let sessions = fixture.home.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(
            at: sessions,
            withIntermediateDirectories: true)
        let quotaEvent = """
        {"timestamp":"2026-10-27T10:00:01Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{
        "primary":{"used_percent":82,"resets_at":1793100000},
        "secondary":{"used_percent":20,"resets_at":1793200000},
        "credits":{"has_credits":true,"unlimited":false,"balance":"12"}}}}
        """.replacingOccurrences(
            of: "\n",
            with: "")
        let ignoredEvent = """
        {"timestamp":"2026-10-27T10:00:02Z","type":"event_msg","payload":{
        "type":"other","rate_limits":{"primary":{"used_percent":99}}}}
        """.replacingOccurrences(
            of: "\n",
            with: "")
        let metadata: [String: Any] = [
            "timestamp": "2026-10-27T10:00:00Z",
            "type": "session_meta",
            "payload": [
                "id": "fixture-session",
                "cwd": fixture.root.path,
                "base_instructions": String(repeating: "x", count: largeMetadata ? 20000 : 0),
            ],
        ]
        let metadataLine = try #require(String(
            bytes: JSONSerialization.data(withJSONObject: metadata),
            encoding: .utf8))
        let jsonl = """
        \(metadataLine)
        \(quotaEvent)
        \(ignoredEvent)
        {"timestamp":
        """
        try Data(jsonl.utf8).write(to: sessions.appendingPathComponent("fixture.jsonl"))
        let reader = CodexStepRolloutReader(home: fixture.home, cwd: fixture.root.path)
        let reading = try #require(reader.latest(since: Date(timeIntervalSince1970: 1_793_088_000)))
        #expect(reading.remaining == 18)
        #expect(reading.sessionID == "fixture-session")
        #expect(reading.resetsAt == Date(timeIntervalSince1970: 1_793_100_000))
        #expect(!reading.spendingCredits)
        #expect(reader.latest(since: Date(timeIntervalSince1970: 1_800_000_000)) == nil)
    }
}

private actor StepReadings {
    var values: [Double]
    init(_ values: [Double]) { self.values = values }
    func next() -> StepUsageReading? {
        .init(remaining: self.values.count > 1 ? self.values.removeFirst() : self.values.first)
    }
}

private struct StepFixture: Sendable {
    let root: URL
    let home: URL
    let paths: AgentBarStatePaths
    let runtime: AgentBarCLIRuntime

    init(
        hasHome: Bool = true,
        remaining: Double = 80,
        clock: any AgentBarClock = SystemClock()) throws
    {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent("step-tests-\(UUID().uuidString)")
        self.home = self.root.appendingPathComponent(".codex")
        self.paths = AgentBarStatePaths(root: self.root.appendingPathComponent("state"))
        try FileManager.default.createDirectory(
            at: self.root,
            withIntermediateDirectories: true)
        if hasHome {
            try FileManager.default.createDirectory(
                at: self.home,
                withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: self.home.appendingPathComponent("auth.json"))
        }
        let mapping = AccountMapping(
            accountKey: AccountKey(rawValue: "codex-1")!,
            provider: .codex,
            label: "fixture",
            source: AccountSourceRef(
                kind: .codexSystem,
                id: "live"))
        let config = AgentBarConfig(accounts: [mapping])
        let configURL = self.root.appendingPathComponent("config.json")
        try AgentBarJSON.encoder().encode(config).write(to: configURL)
        try AgentBarConfigFile(url: configURL).update {
            $0["version"] = Data("1".utf8)
            $0["providers"] = Data("[]".utf8)
        }
        self.runtime = try AgentBarCLIRuntime.make(
            paths: self.paths,
            homes: AgentBarHomes(
                baseEnvironment: [:],
                userHome: self.root),
            configURL: configURL,
            usage: StepFixtureUsage(
                ref: mapping.ref,
                remaining: remaining),
            clock: clock,
            inUse: NoInUseProcesses())
    }

    func run(
        _ script: String,
        override: Bool = false,
        usage: @escaping @Sendable () async -> StepUsageReading? = { .init(remaining: 80) }) async -> StepRunOutput
    {
        await self.execute(
            command: ["/bin/sh", "-c", script],
            override: override,
            usage: usage)
    }

    func execute(
        command: [String],
        override: Bool = false,
        usage: @escaping @Sendable () async -> StepUsageReading? = { .init(remaining: 80) }) async -> StepRunOutput
    {
        guard let request = try? StepRunRequest(arguments: [
            "--agent", "fixture-agent", "--role", "executor", "--task", "fixture task",
            "--poll-seconds", "0.04",
        ] + (override ? ["--override-floor", "--reason", "fixture exception"] : []) + ["--"] + command) else {
            Issue.record("Fixture request was rejected")
            return StepRunOutput(exitCode: 78)
        }
        return await CodexBarCLI.stepRun(
            request: request,
            runtime: self.runtime,
            environment: [
                "HOME": self.root.path,
                "PATH": "/usr/bin:/bin",
                "CODEX_HOME": "/wrong-fixture-home",
                "OPENAI_API_KEY": "synthetic",
            ],
            cwd: self.root,
            tuning: .init(
                interruptGrace: 0.05,
                terminateGrace: 0.15,
                heartbeatSeconds: 0.02),
            usage: usage)
    }

    func waitForFile(_ name: String) async -> Bool {
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: self.root.appendingPathComponent(name).path) { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    func cleanup() { try? FileManager.default.removeItem(at: self.root) }

    func expectReleased() async throws {
        #expect(try await self.runtime.leases.leases(now: Date()).isEmpty)
        #expect(try await self.runtime.registry.list(includeStale: true).isEmpty)
    }
}

private struct StepFixtureUsage: UsageSource {
    let ref: AccountRef
    let remaining: Double
    func observations() async throws -> [AccountUsageObservation] {
        [.init(
            ref: self.ref,
            isActive: true,
            canSwitchTo: true,
            credentialState: .ok,
            windows: [.init(
                kind: .session,
                usedPercent: 100 - self.remaining,
                resetsAt: Date().addingTimeInterval(3600),
                windowMinutes: 300)],
            dataConfidence: .exact,
            measuredAt: Date())]
    }
}

private final class StepFixtureClock: AgentBarClock, @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date()
    func now() -> Date { self.lock.withLock { self.date } }
    func advance() { self.lock.withLock { self.date = self.date.addingTimeInterval(2) } }
}
