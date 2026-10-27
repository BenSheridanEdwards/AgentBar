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
    func `active record failure warns and preserves the child exit without enforcement`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        try FileManager.default.createDirectory(at: fixture.paths.root, withIntermediateDirectories: true)
        try Data("blocked".utf8).write(to: fixture.paths.runs)
        let child = AlarmStepChild()
        let result = await fixture.run("fixture child", child: child)
        #expect(child.signals.isEmpty)
        #expect(result.exitCode == 23)
        #expect(result.stderr.contains("Agent Bar warning: active-run-record-unavailable"))
        try await fixture.expectReleased()
    }

    @Test
    func `run publishes its nonce and active pid until the child exits`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let child = AlarmStepChild()
        let result = await fixture.run("fixture child", child: child, usage: {
            let active = try? FileStepRunStore(paths: fixture.paths).active()
            #expect(active?.count == 1)
            #expect(active?.first?.pid == child.processID)
            #expect(active?.first?.id == child.environment["AGENTBAR_RUN_ID"])
            #expect(active?.first?.accountKey.rawValue == "codex-1")
            return .init(remaining: 80)
        })
        #expect(result.exitCode == 23)
        let nonce = try #require(child.environment["AGENTBAR_RUN_ID"])
        #expect(UUID(uuidString: nonce) != nil)
        let records = try await FileStepRunStore(paths: fixture.paths).list(agent: nil, limit: 1)
        #expect(records.first?.id == nonce)
        #expect(try FileStepRunStore(paths: fixture.paths).active().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.runs
                .appendingPathComponent(nonce).appendingPathComponent("active.json").path))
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
            usage: {
                _ = await fixture.waitForFile("group-ready")
                return await readings.next()
            })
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

    @Test(arguments: [false, true])
    func `launch margin refuses before any child spends quota`(override: Bool) async throws {
        let fixture = try StepFixture(remaining: 17)
        defer { fixture.cleanup() }
        let result = await fixture.run("touch \"$HOME/launched\"", override: override)
        #expect(result.exitCode == 77)
        #expect(result.stderr.contains("reset"))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("launched").path))
        try await fixture.expectReleased()
    }

    @Test(arguments: ["projected-floor", "exhausted", "credits"])
    func `quota handoffs latch cooldown even above the floor`(reason: String) async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let result = await fixture.run("while :; do sleep 0.01; done", usage: {
            .init(
                remaining: reason == "credits" ? 80 : reason == "exhausted" ? 0 : 17,
                spendingCredits: reason == "credits")
        })
        #expect(result.exitCode == 76)
        let next = await fixture.run("touch \"$HOME/launched\"")
        #expect(next.exitCode == 77)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("launched").path))
        try await fixture.expectReleased()
        // Reopen the service to prove cooldown survives a launcher restart.
        let reopened = try fixture.reopen()
        let afterRestart = await reopened.run("touch \"$HOME/launched\"")
        #expect(afterRestart.exitCode == 77)
        try await reopened.expectReleased()
    }

    @Test
    func `runs list skips a truncated last ledger line`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        _ = await fixture.run("exit 3")
        let handle = try FileHandle(forWritingTo: fixture.paths.runsLedger)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{partial".utf8))
        try handle.close()
        let text = try await CodexBarCLI.runsListOutput(arguments: ["list", "--json"], paths: fixture.paths)
        let rows = try AgentBarJSON.decoder().decode([StepRunRecord].self, from: Data(text.utf8))
        #expect(rows.count == 1)
        #expect(rows.first?.exitCode == 3)
    }

    @Test
    func `spawn failure releases the claim and writes one ledger record`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let result = await fixture.execute(command: ["/nonexistent-fixture-command"])
        #expect(result.exitCode == 127)
        #expect(result.stderr.contains("not found") || result.stderr.contains("not executable"))
        try await fixture.expectReleased()
        #expect(try await FileStepRunStore(paths: fixture.paths).list(
            agent: nil,
            limit: 10).count == 1)
    }

    @Test
    func `override still hands off at exhaustion`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let result = await fixture.run(
            "sleep 0.12; exit 7",
            override: true,
            usage: { .init(remaining: 0) })
        #expect(result.exitCode == 76)
        #expect(result.handoffPath != nil)
        #expect(try String(
            contentsOf: fixture.paths.audit,
            encoding: .utf8).contains("floor-handoff"))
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
        let unknown = StepUnknownReadings()
        let result = await fixture.run(
            "while :; do sleep 0.01; done",
            usage: { await unknown.next() })
        #expect(await unknown.count == 3)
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
    func `an already registered launcher agent can run and releases ownership`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        _ = try await fixture.runtime.service.register(.init(
            name: "fixture",
            origin: "fixture",
            role: .executor,
            executor: nil,
            id: "fixture-agent"))
        let result = await fixture.run("touch \"$HOME/launched\"")
        #expect(result.exitCode == 0)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("launched").path))
        try await fixture.expectReleased()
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
            ["--reason", "unused"],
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
        floor: Double = 15,
        provider: AccountProvider = .codex,
        claudeFallback: Bool = false,
        live: Bool = true,
        signalDuringSelection: Bool = false,
        clock: any AgentBarClock = SystemClock(),
        usageMeasuredAt: Date? = nil,
        usageReset: Date? = nil,
        latchStore: (any FloorLatchStoring)? = nil) throws
    {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent("step-tests-\(UUID().uuidString)")
        self.home = self.root.appendingPathComponent(provider == .claude ? ".claude" : ".codex")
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
            provider: provider,
            label: "fixture",
            source: AccountSourceRef(
                kind: provider == .claude ? .claudeSwap : .codexSystem,
                id: "live"))
        var policy = AccountPolicy(switchFloorPercent: floor)
        policy.roles[.executor] = RolePolicy(chain: .links([.allAccounts(of: provider)]))
        var mappings = [mapping]
        if claudeFallback {
            try FileManager.default.createDirectory(
                at: self.root.appendingPathComponent(".claude"), withIntermediateDirectories: true)
            mappings.append(AccountMapping(
                accountKey: AccountKey(rawValue: "claude-1")!,
                provider: .claude,
                label: "fixture Claude",
                source: AccountSourceRef(kind: .claudeSwap, id: "live")))
            policy.roles[.executor] = RolePolicy(chain: .links([.allAccounts(of: .codex), .allAccounts(of: .claude)]))
        }
        let config = AgentBarConfig(accounts: mappings, accountPolicy: policy)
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
                remaining: remaining,
                signalDuringSelection: signalDuringSelection,
                fallbackRef: mappings.dropFirst().first?.ref,
                measuredAt: usageMeasuredAt ?? clock.now(),
                reset: usageReset ?? clock.now().addingTimeInterval(3600)),
            clock: clock,
            inUse: NoInUseProcesses(),
            liveAccounts: StepFixtureLiveAccounts(live: live),
            latchStore: latchStore)
    }

    private init(root: URL, home: URL, paths: AgentBarStatePaths, runtime: AgentBarCLIRuntime) {
        self.root = root
        self.home = home
        self.paths = paths
        self.runtime = runtime
    }

    func reopen() throws -> StepFixture {
        let mapping = self.runtime.config.accounts[0]
        return try StepFixture(root: self.root, home: self.home, paths: self.paths, runtime: .make(
            paths: self.paths,
            homes: AgentBarHomes(baseEnvironment: [:], userHome: self.root),
            configURL: self.root.appendingPathComponent("config.json"),
            usage: StepFixtureUsage(
                ref: mapping.ref, remaining: 80, fallbackRef: self.runtime.config.accounts.dropFirst().first?.ref),
            inUse: NoInUseProcesses(),
            liveAccounts: StepFixtureLiveAccounts(live: true)))
    }

    func run(
        _ script: String,
        override: Bool = false,
        child: any StepRunningChild = StepChildProcess(),
        usage: @escaping @Sendable () async -> StepUsageReading? = { .init(remaining: 80) }) async -> StepRunOutput
    {
        await self.execute(
            command: ["/bin/sh", "-c", script],
            override: override,
            child: child,
            usage: usage)
    }

    func execute(
        command: [String],
        override: Bool = false,
        terminal: Bool = false,
        child: any StepRunningChild = StepChildProcess(),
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
                "CLAUDE_CONFIG_DIR": "/wrong-fixture-home",
                "ANTHROPIC_API_KEY": "synthetic",
                "ANTHROPIC_AUTH_TOKEN": "synthetic",
                "CLAUDE_CODE_OAUTH_TOKEN": "synthetic",
            ],
            cwd: self.root,
            tuning: .init(
                interruptGrace: 0.05,
                terminateGrace: 0.15,
                heartbeatSeconds: 0.02,
                stdinIsTerminal: { terminal }),
            child: child,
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
    var signalDuringSelection = false
    var fallbackRef: AccountRef?
    var measuredAt: Date = .init()
    var reset: Date = .init().addingTimeInterval(3600)
    func observations() async throws -> [AccountUsageObservation] {
        if self.signalDuringSelection { CLITerminationSignalMonitor.simulateTerminationForTesting() }
        let refs = [self.ref] + (self.fallbackRef.map { [$0] } ?? [])
        return refs.map { ref in .init(
            ref: ref,
            isActive: true,
            canSwitchTo: true,
            credentialState: .ok,
            windows: [.init(
                kind: .session,
                usedPercent: 100 - (ref == self.ref ? self.remaining : 90),
                resetsAt: self.reset,
                windowMinutes: 300)],
            dataConfidence: .exact,
            measuredAt: self.measuredAt) }
    }
}

private final class StepFixtureClock: AgentBarClock, @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(date: Date = Date()) { self.date = date }
    func now() -> Date { self.lock.withLock { self.date } }
    func advance() { self.lock.withLock { self.date = self.date.addingTimeInterval(2) } }
}

private struct StepFixtureLiveAccounts: LiveAccountSource {
    let live: Bool
    func liveAccounts(mappings: [AccountMapping]) async -> [AccountProvider: AccountKey] {
        self.live ? Dictionary(uniqueKeysWithValues: mappings.map { ($0.provider, $0.accountKey) }) : [:]
    }
}

extension CLIStepRunTests {
    @Test
    func `separate services preserve both accounts when recording quota handoffs`() async throws {
        let fixture = try StepFixture(claudeFallback: true)
        defer { fixture.cleanup() }
        let other = try fixture.reopen()
        _ = try await fixture.runtime.service.usage()
        _ = try await other.runtime.service.usage()
        let codex = try #require(AccountKey(rawValue: "codex-1"))
        let claude = try #require(AccountKey(rawValue: "claude-1"))
        var reading = StepUsageReading(remaining: 17)
        reading.resetsAt = Date().addingTimeInterval(3600)
        await fixture.runtime.service.recordStepFloor(
            account: codex,
            reading: reading,
            handoffReason: "projected-floor")
        await other.runtime.service.recordStepFloor(account: claude, reading: reading, handoffReason: "projected-floor")
        let latches = await FileFloorLatchStore(fileURL: fixture.paths.latches).load()
        #expect(Set(latches.keys) == [codex, claude])
        _ = try await fixture.runtime.service.usage()
        _ = try await other.runtime.service.usage()
        #expect(await FileFloorLatchStore(fileURL: fixture.paths.latches).load() == latches)
    }

    @Test(arguments: [false, true])
    func `rollout relative resets use the event timestamp for either binding window`(weekly: Bool) throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let sessions = fixture.home.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let metadata = #"{"type":"session_meta","payload":{"id":"relative-reset"}}"#
        let event = """
        {"timestamp":"2026-10-27T10:00:01Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{
        "primary":{"used_percent":\(weekly ? 20 : 82),"resets_in_seconds":60},
        "secondary":{"used_percent":\(weekly ? 82 : 20),"resets_in_seconds":3600}}}}
        """.replacingOccurrences(of: "\n", with: "")
        try Data((metadata + "\n" + event + "\n").utf8).write(to: sessions.appendingPathComponent("fixture.jsonl"))
        let since = try #require(ISO8601DateFormatter().date(from: "2026-10-27T10:00:00Z"))
        let reading = try #require(CodexStepRolloutReader(home: fixture.home).latest(since: since))
        #expect(reading.resetsAt == since.addingTimeInterval(1 + (weekly ? 3600 : 60)))
        #expect(reading.window == (weekly ? .weekly : .session))
    }

    @Test
    func `launch margin skips Codex and runs on the next live Claude account`() async throws {
        let fixture = try StepFixture(remaining: 17, claudeFallback: true)
        defer { fixture.cleanup() }
        let result = await fixture
            .run("printf '%s|%s' \"$AGENTBAR_STEP_PROVIDER\" \"$AGENTBAR_STEP_ACCOUNT\" > \"$HOME/seen\"")
        #expect(result.exitCode == 0)
        #expect(try String(contentsOf: fixture.root.appendingPathComponent("seen"), encoding: .utf8) ==
            "claude|claude-1")
        try await fixture.expectReleased()
    }

    @Test
    func `handoff without a rollout reset uses the current account window reset`() async throws {
        let now = Date(timeIntervalSince1970: 1_793_088_000)
        let reset = now.addingTimeInterval(3600)
        let fixture = try StepFixture(clock: StepFixtureClock(date: now), usageReset: reset)
        defer { fixture.cleanup() }
        _ = try await fixture.runtime.service.usage()
        let account = try #require(AccountKey(rawValue: "codex-1"))
        await fixture.runtime.service.recordStepFloor(
            account: account, reading: .init(remaining: 17), handoffReason: "projected-floor")
        let latches = await FileFloorLatchStore(fileURL: fixture.paths.latches).load()
        #expect(latches[account]?.releaseAt == reset)
    }

    @Test
    func `another service refresh cannot erase a projected floor cooldown`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let other = try fixture.reopen()
        _ = try await fixture.runtime.service.usage()
        _ = try await other.runtime.service.usage()
        let account = try #require(AccountKey(rawValue: "codex-1"))
        var reading = StepUsageReading(remaining: 17)
        reading.resetsAt = Date().addingTimeInterval(3600)
        await other.runtime.service.recordStepFloor(
            account: account,
            reading: reading,
            handoffReason: "projected-floor")
        let store = FileFloorLatchStore(fileURL: fixture.paths.latches)
        let saved = await store.load()
        #expect(saved[account]?.releaseAt != nil)

        _ = try await fixture.runtime.service.usage()
        let latches = await store.load()
        #expect(latches[account]?.requiresReset == true)
        #expect(latches == saved)
        let result = await fixture.run("touch \"$HOME/launched\"")
        #expect(result.exitCode == 77)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("launched").path))
        try await fixture.expectReleased()
    }

    @Test
    func `terminal stdin is refused before launch`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let result = await fixture.execute(command: ["/bin/sh", "-c", "touch \"$HOME/launched\""], terminal: true)
        #expect(result.exitCode == 78)
        #expect(result.stderr.contains("non-interactive"))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("launched").path))
        try await fixture.expectReleased()
    }

    @Test
    func `interrupt during selection skips launching`() async throws {
        let fixture = try StepFixture(signalDuringSelection: true)
        defer { fixture.cleanup() }
        let result = await fixture.run("touch \"$HOME/launched\"")
        #expect(result.exitCode == 130)
        #expect(result.stderr.contains("before launch"))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("launched").path))
        try await fixture.expectReleased()
    }

    @Test
    func `lost claim stops the group and records the reason`() async throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let task = Task { await fixture.run("touch \"$HOME/ready\"; while :; do sleep 0.01; done") }
        #expect(await fixture.waitForFile("ready"))
        try await fixture.runtime.leases.mutate { _ throws(SwitchRefusal) in ([], ()) }
        let result = await task.value
        #expect(result.exitCode == 143)
        #expect(result.stderr.contains("Run claim lost"))
        let rows = try await FileStepRunStore(paths: fixture.paths).list(agent: nil, limit: 1)
        #expect(rows.first?.reason == "claim-lost")
        #expect(try String(contentsOf: fixture.paths.audit, encoding: .utf8).contains("claim-lost"))
        try await fixture.expectReleased()
    }

    @Test
    func `first suppressed floor stop is audited once with the configured floor`() async throws {
        let fixture = try StepFixture(floor: 35)
        defer { fixture.cleanup() }
        let result = await fixture.run("sleep 0.16; exit 7", override: true, usage: { .init(remaining: 36) })
        #expect(result.exitCode == 7)
        let audit = try String(contentsOf: fixture.paths.audit, encoding: .utf8).split(separator: "\n")
            .map { try AgentBarJSON.decoder().decode(SwitchAuditRecord.self, from: Data($0.utf8)) }
            .filter { $0.action == .floorOverride }
        #expect(audit.count == 1)
        #expect(audit.first?.policy.floor == 35)
        #expect(audit.first?.policy.fromBinding == 36)
        #expect(audit.first?.warnings.contains("projected-floor") == true)
        let text = try await CodexBarCLI.runsListOutput(arguments: ["list", "--json"], paths: fixture.paths)
        let rows = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
        #expect(rows.first?["suppressedReason"] as? String == "projected-floor")
        try await fixture.expectReleased()
    }

    @Test(arguments: [false, true])
    func `Claude refuses an unverified live account or a missing home`(missingHome: Bool) async throws {
        let fixture = try StepFixture(hasHome: !missingHome, provider: .claude, live: missingHome)
        defer { fixture.cleanup() }
        let result = await fixture.run("touch \"$HOME/launched\"")
        #expect(result.exitCode == 78)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("launched").path))
        try await fixture.expectReleased()
    }

    @Test
    func `Claude live child receives only its verified home without inherited overrides`() async throws {
        let fixture = try StepFixture(provider: .claude)
        defer { fixture.cleanup() }
        let result = await fixture.run("""
        printf '%s|%s|%s|%s|%s|%s' "$HOME" "${CLAUDE_CONFIG_DIR-unset}" "${ANTHROPIC_API_KEY-unset}" \
        "${ANTHROPIC_AUTH_TOKEN-unset}" "${CLAUDE_CODE_OAUTH_TOKEN-unset}" "$AGENTBAR_STEP_PROVIDER" > "$HOME/seen"
        """)
        #expect(result.exitCode == 0)
        #expect(try String(contentsOf: fixture.root.appendingPathComponent("seen"), encoding: .utf8)
            == fixture.root.path + "|unset|unset|unset|unset|claude")
        try await fixture.expectReleased()
    }
}

private actor StepUnknownReadings {
    var count = 0
    func next() -> StepUsageReading? { self.count += 1; return nil }
}

extension CLIStepRunTests {
    @Test(arguments: ["subdir", "../sibling"])
    func `rollout subdirectories match on path boundaries and falling credits are spending`(directory: String) throws {
        let fixture = try StepFixture()
        defer { fixture.cleanup() }
        let sessions = fixture.home.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let childCwd = fixture.root.appendingPathComponent(directory).standardizedFileURL.path
        let metadata = try JSONSerialization.data(withJSONObject: ["type": "session_meta", "payload": [
            "id": "fixture-session", "cwd": childCwd,
        ]])
        let events = [12, 11].enumerated().map { index, balance in
            """
            {"timestamp":"2026-10-27T10:00:0\(index + 1)Z","type":"event_msg","payload":{
            "type":"token_count","rate_limits":{"primary":{"used_percent":20},
            "credits":{"has_credits":true,"unlimited":false,"balance":"\(balance)"}}}}
            """.replacingOccurrences(of: "\n", with: "")
        }.joined(separator: "\n")
        try (metadata + Data(("\n" + events + "\n").utf8)).write(to: sessions.appendingPathComponent("fixture.jsonl"))
        let reading = CodexStepRolloutReader(home: fixture.home, cwd: fixture.root.path)
            .latest(since: Date(timeIntervalSince1970: 1_793_088_000))
        if directory == "subdir" {
            #expect(reading?.creditBalance == 11)
            #expect(reading?.spendingCredits == true)
        } else {
            #expect(reading == nil)
        }
    }
}

private actor FailingStepLatchStore: FloorLatchStoring {
    private var latches: [AccountKey: FloorLatch] = [:]
    private var failures: Int
    init(failures: Int) { self.failures = failures }
    func load() -> [AccountKey: FloorLatch] { self.latches }
    func save(_ latches: [AccountKey: FloorLatch]) { self.latches = latches }
    func mutate(
        timeout: Duration,
        _ body: @Sendable ([AccountKey: FloorLatch]) -> [AccountKey: FloorLatch]) -> FloorLatchMutation
    {
        let updated = body(self.latches)
        if !updated.isEmpty, self.failures > 0 {
            self.failures -= 1
            return FloorLatchMutation(latches: updated, persisted: false)
        }
        self.latches = updated
        return FloorLatchMutation(latches: updated, persisted: true)
    }
}

extension CLIStepRunTests {
    @Test(arguments: [false, true])
    func `recording a handoff ignores expired resets from stale or fresh account usage`(fresh: Bool) async throws {
        let now = Date(timeIntervalSince1970: 1_793_088_000)
        let fixture = try StepFixture(
            clock: StepFixtureClock(date: now),
            usageMeasuredAt: now.addingTimeInterval(fresh ? 0 : -86400),
            usageReset: now.addingTimeInterval(-86400))
        defer { fixture.cleanup() }
        let account = try #require(AccountKey(rawValue: "codex-1"))
        await fixture.runtime.service.recordStepFloor(
            account: account, reading: .init(remaining: 17), handoffReason: "projected-floor")
        let store = FileFloorLatchStore(fileURL: fixture.paths.latches)
        #expect(try #require(await store.load()[account]).releaseAt == nil)
        _ = try await fixture.runtime.service.usage()
        _ = try await fixture.runtime.service.usage()
        #expect(try #require(await store.load()[account]).requiresReset == true)
    }

    @Test
    func `handoff retries a failed cooldown write before returning`() async throws {
        let store = FailingStepLatchStore(failures: 1)
        let fixture = try StepFixture(latchStore: store)
        defer { fixture.cleanup() }
        let result = await fixture.run("while :; do sleep 0.01; done", usage: { .init(remaining: 17) })
        #expect(result.exitCode == 76)
        let account = try #require(AccountKey(rawValue: "codex-1"))
        #expect(await store.load()[account]?.requiresReset == true)
        #expect(!result.stderr.contains("cooldown could not be saved"))
        try await fixture.expectReleased()
    }

    @Test
    func `unsaved handoff cooldown warns the launcher and is recorded in handoff and audit`() async throws {
        let store = FailingStepLatchStore(failures: 100)
        let fixture = try StepFixture(latchStore: store)
        defer { fixture.cleanup() }
        let result = await fixture.run("while :; do sleep 0.01; done", usage: { .init(remaining: 17) })
        #expect(result.exitCode == 76)
        #expect(result.stderr.contains("cooldown could not be saved"))
        let path = try #require(result.handoffPath)
        let handoff = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))
            as? [String: Any])
        #expect((handoff["warnings"] as? [String])?.contains("floor-cooldown-not-persisted") == true)
        let audit = try String(contentsOf: fixture.paths.audit, encoding: .utf8).split(separator: "\n")
            .map { try AgentBarJSON.decoder().decode(SwitchAuditRecord.self, from: Data($0.utf8)) }
        #expect(audit.first { $0.action == .floorHandoff }?.warnings.contains("floor-cooldown-not-persisted") == true)
        #expect(await store.load().isEmpty)
        try await fixture.expectReleased()
    }
}

/// A completed synthetic child. No PID lookup, process launch or signal is performed.
private final class AlarmStepChild: StepRunningChild, @unchecked Sendable {
    private let lock = NSLock()
    private var capturedEnvironment: [String: String] = [:]
    private var received: [Int32] = []
    let processID: Int32 = 4199
    var environment: [String: String] {
        self.lock.withLock { self.capturedEnvironment }
    }

    var signals: [Int32] {
        self.lock.withLock { self.received }
    }

    var forwardedSignal: Int32? {
        self.signals.first
    }

    var terminationReason: String? {
        nil
    }

    var groupExists: Bool {
        false
    }

    func start(command: [String], environment: [String: String], cwd: URL) {
        self.lock.withLock { self.capturedEnvironment = environment }
    }

    func forward(_ number: Int32, reason: String?) {
        self.lock.withLock { self.received.append(number) }
    }

    func send(_ number: Int32) { self.forward(number, reason: nil) }
    func pollExit() -> Int32? { self.forwardedSignal.map { 128 + $0 } ?? 23 }
}
