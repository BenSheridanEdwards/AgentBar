import AgentBarBridge
import AgentBarKit
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIAgentsCommandTests {
    @Test(arguments: [
        ["register", "--origin", "GrokBot", "--role", "executor"],
        ["register", "--name", "Worker", "--role", "executor"],
        ["register", "--name", "Worker", "--origin", "GrokBot"],
        ["register", "--name", "Worker", "--origin", "GrokBot", "--role", "invalid"],
        ["heartbeat"],
        ["unregister"],
        ["heartbeat", "--agent", "worker", "--planner-provider", "claude"],
        ["heartbeat", "--agent", "worker", "--executor-model", "fixture-model"],
        ["heartbeat", "--agent", "worker", "--executor-account", "grok-1"],
        ["heartbeat", "--agent", "worker", "--current", "unmapped"],
        ["register", "--stdin", "--name", "Worker"],
        ["heartbeat", "--stdin", "--agent", "worker"],
        ["heartbeat", "--agent", "worker", "--task", "Task", "--clear-task"],
        ["heartbeat", "--agent", "worker", "--current", "grok-1", "--clear-current"],
        [
            "heartbeat",
            "--agent",
            "worker",
            "--planner-provider",
            "claude",
            "--planner-model",
            "fixture-model",
            "--clear-planner",
        ],
        [
            "heartbeat",
            "--agent",
            "worker",
            "--executor-provider",
            "grok",
            "--executor-model",
            "fixture-model",
            "--clear-executor",
        ],
        ["list", "--format", "unknown"],
        ["list", "--format", "sh"],
        ["list", "--task", "Task"],
        ["list", "--stdin"],
    ])
    func `invalid command arguments return usage errors without changing the registry`(
        _ arguments: [String]) async throws
    {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        let output = try await fixture.run(arguments)
        #expect(output.exitCode == 64)
        let error = try Self.decode(ErrorDTO.self, output)
        #expect(error.error == "invalid-request")
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.agentRegistry.path))
    }

    @Test
    func `path avatars are rejected as references without reading files`() async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        let output = try await fixture.run(Self.registration() + ["--avatar", "/etc/passwd"])
        #expect(output.exitCode == 64)
        #expect(try Self.decode(ErrorDTO.self, output).detail == "avatar: avatar-url")
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.agentRegistry.path))
    }

    @Test
    func `register JSON preserves an emoji origin slots and config derived identity`() async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        let output = try await fixture.run(Self.registration() + [
            "--avatar", "🤖", "--task", "Review the fixture",
            "--planner-provider", "codex", "--planner-model", "fixture-planner", "--planner-account", "codex-1",
            "--executor-provider", "grok", "--executor-model", "fixture-executor", "--executor-account", "grok-1",
            "--current", "grok-1", "--handoff-from", "peer/previous-worker", "--pretty",
        ])
        #expect(output.exitCode == 0)
        #expect(output.stderr.isEmpty)
        let agent = try Self.decode(AgentDTO.self, output)
        #expect(agent.id.rawValue == "worker")
        #expect(agent.name == "Worker")
        #expect(agent.origin == "GrokBot")
        #expect(agent.avatar == "🤖")
        #expect(agent.machine == fixture.machine)
        #expect(agent.role == .executor)
        #expect(agent.tier == .offChain)
        #expect(agent.preferenceRank == nil)
        #expect(agent.plannerTier == .codex)
        #expect(agent.currentTask == "Review the fixture")
        #expect(agent.planner?.accountKey?.rawValue == "codex-1")
        #expect(agent.executor?.accountKey?.rawValue == "grok-1")
        #expect(agent.current?.provider == .grok)
        #expect(agent.current?.accountKey?.rawValue == "grok-1")
        #expect(agent.current?.accountId == "grok-system:live")
        #expect(agent.handoffFrom == "peer/previous-worker")
        #expect(agent.registeredAt == fixture.now)
        #expect(agent.expiresAt == fixture.now.addingTimeInterval(600))
        #expect(output.stdout.contains("\n"))
        let object = try #require(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
        #expect(object["pid"] == nil)
        #expect(object["agents"] == nil)
        #expect(!output.stdout.contains(fixture.root.path))
    }

    @Test
    func `heartbeat JSON keeps absent fields and clear flags erase only requested fields`() async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        let registration = try await fixture.run(Self.registration() + [
            "--task", "Keep task", "--current", "grok-1",
            "--planner-provider", "codex", "--planner-model", "fixture-planner",
            "--executor-provider", "grok", "--executor-model", "fixture-executor",
        ])
        let agent = try Self.decode(AgentDTO.self, registration)
        let unchanged = try await fixture.run(["heartbeat", "--agent", "worker"], after: 60)
        #expect(unchanged.exitCode == 0)
        let heartbeat = try Self.decode(HeartbeatResult.self, unchanged)
        #expect(heartbeat.schemaVersion == 1)
        #expect(heartbeat.ok)
        #expect(heartbeat.tier == .offChain)
        #expect(heartbeat.preferenceRank == nil)
        #expect(heartbeat.expiresAt == fixture.now.addingTimeInterval(660))
        let runtime = try fixture.runtime(after: 60)
        let kept = try #require(try await runtime.registry.agent(agent.id))
        #expect(kept.currentTask == "Keep task")
        #expect(kept.current == agent.current)
        #expect(kept.planner == agent.planner)
        #expect(kept.executor == agent.executor)
        let changed = try await fixture.run([
            "heartbeat", "--agent", "worker", "--task", "Updated task", "--current", "codex-2",
            "--planner-provider", "grok", "--planner-model", "fixture-updated-planner",
            "--planner-account", "grok-1", "--executor-provider", "codex",
            "--executor-model", "fixture-updated-executor", "--executor-account", "codex-2",
        ], after: 90)
        #expect(changed.exitCode == 0)
        #expect(try Self.decode(HeartbeatResult.self, changed).tier == .codex)
        let updated = try #require(try await runtime.registry.agent(agent.id))
        #expect(updated.currentTask == "Updated task")
        #expect(updated.current?.provider == .codex)
        #expect(updated.current?.accountKey?.rawValue == "codex-2")
        #expect(updated.planner == ModelSlot(
            model: "fixture-updated-planner", provider: .grok, accountKey: AccountKey(rawValue: "grok-1")))
        #expect(updated.executor == ModelSlot(
            model: "fixture-updated-executor", provider: .codex, accountKey: AccountKey(rawValue: "codex-2")))
        #expect(updated.lastHeartbeat == fixture.now.addingTimeInterval(90))
        let cleared = try await fixture.run([
            "heartbeat", "--agent", "worker", "--clear-task", "--clear-current", "--clear-planner", "--clear-executor",
        ], after: 120)
        #expect(cleared.exitCode == 0)
        let record = try #require(try await runtime.registry.agent(agent.id))
        #expect(record.currentTask == nil)
        #expect(record.current == nil)
        #expect(record.planner == nil)
        #expect(record.executor == nil)
        #expect(record.lastHeartbeat == fixture.now.addingTimeInterval(120))
        #expect(cleared.stderr.contains("usage-unknown"))
        #expect(!cleared.stdout.contains("Agent Bar warning"))
    }

    @Test
    func `list JSON sorts persisted agents and only includes stale agents when requested`() async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        #expect(try await fixture.run(Self.registration(id: "z-worker")).exitCode == 0)
        #expect(try await fixture.run(Self.registration(id: "a-worker"), after: 300).exitCode == 0)
        let live = try await Self.decode(AgentsDocument.self, fixture.run(["list"], after: 600))
        #expect(live.schemaVersion == 1)
        #expect(live.machine == fixture.machine)
        #expect(live.agents.map(\.id.rawValue) == ["a-worker"])
        let all = try await Self.decode(
            AgentsDocument.self, fixture.run(["list", "--include-stale"], after: 600))
        #expect(all.agents.map(\.id.rawValue) == ["a-worker", "z-worker"])
        #expect(all.agents.map(\.stale) == [false, true])
        let text = try await fixture.run(["list", "--include-stale", "--format", "text"], after: 600)
        #expect(text.stdout.split(separator: "\n").count == 2)
        #expect(text.stdout.split(separator: "\n").last?.contains("[stale]") == true)
    }

    @Test
    func `agent JSON redacts task identity while persisted fields and text rows remain unchanged`() async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        let email = "fixture.person@example.test"
        let task = "Review \(email) at /Users/fixture-user/project"
        let request = RegisterAgentRequest(
            name: email,
            origin: "Fixture",
            role: .executor,
            executor: ModelSlotRequest(model: "fixture-model", provider: .grok),
            id: "worker",
            currentTask: task,
            current: CurrentAccountRequest(provider: .grok, accountKey: "grok-1", accountId: "grok-system:live"))
        let registered = try await fixture.run(
            ["register", "--stdin"], stdin: AgentBarJSON.encoder().encode(request))
        #expect(registered.exitCode == 0)
        #expect(try Self.decode(AgentDTO.self, registered).name == "[redacted-email]")
        let listed = try await fixture.run(["list"])
        let document = try Self.decode(AgentsDocument.self, listed)
        let agent = try #require(document.agents.first)
        #expect(agent.currentTask == "Review [redacted-email] at ~/project")
        #expect(agent.current?.accountId == "grok-system:live")
        #expect(!listed.stdout.contains(email))
        #expect(!listed.stdout.contains("/Users/fixture-user"))
        let text = try await fixture.run(["list", "--format", "text"])
        #expect(text.stdout == "worker executor off-chain - grok-1 \(email) (Fixture)")
        let runtime = try fixture.runtime()
        let stored = try #require(try await runtime.registry.agent(agent.id))
        #expect(stored.name == email)
        #expect(stored.currentTask == task)
    }

    @Test
    func `agent JSON errors redact details and preserve the exit code`() throws {
        let error = AgentBarServiceError.usageUnavailable(detail: "fixture.person@example.test at /home/fixture-user")
        let output = CodexBarCLI.agentsError(error, output: .from(argv: ["--json", "--pretty"]))
        #expect(output.exitCode == 69)
        #expect(output.stderr.isEmpty)
        #expect(output.stdout.contains("\n"))
        #expect(try Self.decode(ErrorDTO.self, output).detail == "[redacted-email] at ~")
        let text = CodexBarCLI.agentsError(error, output: .from(argv: []))
        #expect(text.stderr == error.dto.detail)
    }

    @Test
    func `unregister JSON reports the removed record and released local lease`() async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        #expect(try await fixture.run(Self.registration()).exitCode == 0)
        let runtime = try fixture.runtime()
        let lease = try Lease(
            leaseId: #require(LeaseID(rawValue: "lse_000001")),
            accountKey: #require(AccountKey(rawValue: "grok-1")),
            machine: fixture.machine,
            agentId: #require(AgentID(rawValue: "worker")),
            scope: .agent,
            claimedAt: fixture.now,
            expiresAt: fixture.now.addingTimeInterval(300))
        try await runtime.leases.mutate { _ in ([lease], ()) }
        let output = try await fixture.run(["unregister", "--agent", "worker"])
        #expect(output.exitCode == 0)
        let result = try Self.decode(UnregisterAgentResult.self, output)
        #expect(result.schemaVersion == 1)
        #expect(result.ok)
        #expect(result.registered)
        #expect(result.agentId == lease.agentId)
        #expect(result.releasedLeases == [lease.leaseId])
        #expect(try await runtime.registry.agent(lease.agentId) == nil)
        #expect(try await runtime.leases.leases(now: fixture.now).isEmpty)
    }

    @Test(arguments: ["heartbeat", "unregister"])
    func `unknown agents return exit one with ErrorDTO on JSON stdout`(_ command: String) async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        let output = try await fixture.run([command, "--agent", "missing"])
        #expect(output.exitCode == 1)
        #expect(output.stderr.isEmpty)
        #expect(try Self.decode(ErrorDTO.self, output).error == "unknown-agent")
    }

    @Test
    func `registry capacity returns retryable exit seventy five`() async throws {
        let fixture = try AgentCLIFixture(maxAgents: 1)
        defer { fixture.remove() }
        #expect(try await fixture.run(Self.registration()).exitCode == 0)
        let output = try await fixture.run(Self.registration(id: "other-worker"))
        #expect(output.exitCode == 75)
        #expect(try Self.decode(ErrorDTO.self, output).error == "registry-full")
        let document = try await Self.decode(AgentsDocument.self, fixture.run(["list"]))
        #expect(document.agents.map(\.id.rawValue) == ["worker"])
    }

    @Test
    func `held registry lock returns retryable busy without changing the registry`() async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        #expect(try await fixture.run(Self.registration()).exitCode == 0)
        let before = try Data(contentsOf: fixture.paths.agentRegistry)
        let (entered, signal) = AsyncStream.makeStream(of: Bool.self)
        let owner = Task {
            defer { signal.finish() }
            try await FileSwitchLock(fileURL: fixture.paths.agentRegistryLock).withLock(timeout: .seconds(1)) {
                signal.yield(true)
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        for await _ in entered {
            break
        }
        let output = try await fixture.run(Self.registration(id: "other-worker"), lockTimeout: .milliseconds(30))
        try await owner.value
        #expect(output.exitCode == 75)
        #expect(try Self.decode(ErrorDTO.self, output).error == "registry-busy")
        #expect(try Data(contentsOf: fixture.paths.agentRegistry) == before)
    }

    @Test
    func `symlinked registry returns unavailable without touching the symlink target`() async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        let target = fixture.root.appendingPathComponent("untouched.json")
        let bytes = Data("fixture target".utf8)
        try bytes.write(to: target)
        try FileManager.default.createDirectory(
            at: fixture.paths.agentsDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(at: fixture.paths.agentRegistry, withDestinationURL: target)
        let output = try await fixture.run(["list"])
        #expect(output.exitCode == 69)
        #expect(try Self.decode(ErrorDTO.self, output).error == "registry-unavailable")
        #expect(try Data(contentsOf: target) == bytes)
        #expect(!output.stdout.contains(fixture.root.path))
    }

    @Test
    func `saved usage is the default and live opts into exactly one fetch`() async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        #expect(try await fixture.run(Self.registration()).exitCode == 0)
        #expect(try await fixture.run(["heartbeat", "--agent", "worker"]).exitCode == 0)
        #expect(try await fixture.run(["list"]).exitCode == 0)
        #expect(await fixture.usage.cachedReads == 3)
        #expect(await fixture.usage.liveFetches == 0)
        #expect(try await fixture.run(["list", "--live"]).exitCode == 0)
        #expect(await fixture.usage.cachedReads == 3)
        #expect(await fixture.usage.liveFetches == 1)
    }

    @Test(arguments: [["--json"], ["--json-only"], ["--format", "json"]])
    func `every JSON output option returns the shared agents document`(_ options: [String]) async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["agents", "list"] + options)
        let output = await CodexBarCLI.agentsOutput(
            path: invocation.path,
            values: invocation.parsedValues,
            makeRuntime: { try fixture.runtime(cached: $0) })
        #expect(output.exitCode == 0)
        #expect(output.stderr.isEmpty)
        let document = try Self.decode(AgentsDocument.self, output)
        #expect(document.agents.isEmpty)
        #expect(document.machine == fixture.machine)
    }

    @Test
    func `text output contains one sanitized row per agent and never prints avatars`() async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        let arguments = [
            "register", "--id", "worker", "--name", "  Work\ner\u{001B}\u{2028}One ",
            "--origin", "Grok\tBot\u{202E}\u{2029}CLI", "--role", "executor", "--avatar", "🤖",
            "--executor-provider", "grok", "--executor-model", "fixture-model", "--current", "grok-1",
            "--format", "text",
        ]
        let registered = try await fixture.run(arguments)
        #expect(registered.exitCode == 0)
        #expect(registered.stdout.split(separator: "\n").count == 1)
        #expect(registered.stdout.contains("worker executor off-chain - grok-1 Worker One (GrokBot CLI)"))
        #expect(!registered.stdout.contains("🤖"))
        #expect(!registered.stdout.contains("\u{001B}"))
        #expect(!registered.stdout.contains("\u{202E}"))
        #expect(!registered.stdout.contains("\u{2028}"))
        #expect(!registered.stdout.contains("\u{2029}"))
        let listed = try await fixture.run(["list", "--format", "text"])
        #expect(listed.stdout == registered.stdout)
    }

    @Test
    func `stdin registration accepts the exact cap and heartbeat distinguishes absent from null`() async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        let request = RegisterAgentRequest(
            name: "Worker",
            origin: "GrokBot",
            role: .executor,
            executor: ModelSlotRequest(model: "fixture-model", provider: .grok),
            id: "worker",
            avatar: "🤖",
            currentTask: "Keep until clear",
            current: CurrentAccountRequest(provider: .grok, accountKey: "grok-1"))
        var input = try AgentBarJSON.encoder().encode(request)
        input.append(Data(repeating: 0x20, count: AgentRegistryLimits.maxStdinRequestBytes - input.count))
        let registered = try await fixture.run(["register", "--stdin"], stdin: input)
        #expect(registered.exitCode == 0)
        let agent = try Self.decode(AgentDTO.self, registered)
        #expect(agent.avatar == "🤖")
        let heartbeat = Data(#"{"agentId":"worker","currentTask":null}"#.utf8)
        let updated = try await fixture.run(["heartbeat", "--stdin"], stdin: heartbeat)
        #expect(updated.exitCode == 0)
        #expect(try Self.decode(HeartbeatResult.self, updated).ok)
        let runtime = try fixture.runtime()
        let record = try #require(try await runtime.registry.agent(agent.id))
        #expect(record.currentTask == nil)
        #expect(record.executor == agent.executor)
        #expect(record.current == agent.current)
    }

    @Test(arguments: [
        Data(repeating: 0x20, count: AgentRegistryLimits.maxStdinRequestBytes + 1),
        Data("not JSON".utf8),
        Data(#"{"name":"Worker","origin":"GrokBot","role":"executor"}"#.utf8),
    ])
    func `invalid or oversized stdin returns usage error before registry writes`(_ input: Data) async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        let output = try await fixture.run(["register", "--stdin"], stdin: input)
        #expect(output.exitCode == 64)
        #expect(try Self.decode(ErrorDTO.self, output).error == "invalid-request")
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.agentRegistry.path))
    }

    @Test(arguments: ["register", "heartbeat"])
    func `unknown stdin keys return invalid request before changing the registry`(_ command: String) async throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        #expect(try await fixture.run(Self.registration()).exitCode == 0)
        let before = try Data(contentsOf: fixture.paths.agentRegistry)
        let input = command == "register"
            ? #"{"name":"Worker","origin":"Fixture","role":"executor","executor":null,"foo":true}"#
            : #"{"agentId":"worker","currentTask":"Changed","foo":true}"#
        let output = try await fixture.run([command, "--stdin"], stdin: Data(input.utf8), after: 60)
        #expect(output.exitCode == 64)
        let error = try Self.decode(ErrorDTO.self, output)
        #expect(error.error == "invalid-request")
        #expect(error.detail == "foo: unknown-key")
        #expect(try Data(contentsOf: fixture.paths.agentRegistry) == before)
    }

    @Test
    func `stdin reader stops at the size limit plus one byte`() throws {
        let fixture = try AgentCLIFixture()
        defer { fixture.remove() }
        let file = fixture.root.appendingPathComponent("stdin.json")
        try Data(repeating: 0x20, count: AgentRegistryLimits.maxStdinRequestBytes + 4096).write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        #expect(throws: (any Error).self) { try CodexBarCLI.readAgentStdin(from: handle) }
        #expect(try handle.offset() <= UInt64(AgentRegistryLimits.maxStdinRequestBytes + 1))
    }

    private static func registration(id: String = "worker") -> [String] {
        ["register", "--id", id, "--name", "Worker", "--origin", "GrokBot", "--role", "executor"]
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ output: AgentsCommandOutput) throws -> T {
        try AgentBarJSON.decoder().decode(type, from: Data(output.stdout.utf8))
    }
}

private struct AgentCLIFixture: Sendable {
    let root: URL
    let paths: AgentBarStatePaths
    let configURL: URL
    let config: AgentBarConfig
    let now = Date(timeIntervalSince1970: 1_792_842_000)
    let machine = MachineID(rawValue: "fixture-mac")!
    let usage = AgentCLIUsageRecorder()

    init(maxAgents: Int = 64) throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.paths = AgentBarStatePaths(root: self.root.appendingPathComponent("state"))
        self.configURL = self.root.appendingPathComponent("config.json")
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        let mappings = zip(["codex-1", "codex-2", "grok-1"], Self.refs).map { key, ref in
            AccountMapping(
                accountKey: AccountKey(rawValue: key)!,
                provider: ref.provider,
                label: key,
                source: AccountSourceRef(kind: ref.source, id: ref.opaqueID))
        }
        var config = AgentBarConfig(machine: MachineConfig(id: self.machine), accounts: mappings)
        config.accountPolicy.agents.maxAgents = maxAgents
        self.config = config
        try AgentBarJSON.encoder().encode(config).write(to: self.configURL)
        try AgentBarConfigFile(url: self.configURL).update {
            $0["version"] = Data("1".utf8)
            $0["providers"] = Data("[]".utf8)
        }
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }

    func runtime(
        cached: Bool = true,
        after: TimeInterval = 0,
        lockTimeout: Duration = .milliseconds(500)) throws -> AgentBarCLIRuntime
    {
        let clock = AgentCLIClock(date: self.now.addingTimeInterval(after))
        return try AgentBarCLIRuntime.make(
            paths: self.paths,
            homes: AgentBarHomes(baseEnvironment: [
                "HOME": self.root.path,
                "CODEX_HOME": self.root.appendingPathComponent("codex-home").path,
                "GROK_HOME": self.root.appendingPathComponent("grok-home").path,
            ], userHome: self.root),
            configURL: self.configURL,
            cached: cached,
            usage: AgentCLIUsage(cached: cached, recorder: self.usage, now: clock.now(), refs: Self.refs),
            clock: clock,
            registry: FileAgentRegistryStore(
                fileURL: self.paths.agentRegistry,
                machine: self.machine,
                policy: self.config.accountPolicy.agents,
                clock: clock,
                liveness: NoPIDLiveness(),
                lockTimeout: lockTimeout),
            inUse: NoInUseProcesses())
    }

    func run(
        _ arguments: [String],
        stdin: Data? = nil,
        after: TimeInterval = 0,
        lockTimeout: Duration = .milliseconds(500)) async throws -> AgentsCommandOutput
    {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["agents"] + arguments + ["--json"])
        return await CodexBarCLI.agentsOutput(
            path: invocation.path,
            values: invocation.parsedValues,
            stdin: stdin,
            makeRuntime: { cached in
                try self.runtime(cached: cached, after: after, lockTimeout: lockTimeout)
            })
    }

    private static let refs = [
        AccountRef(provider: .codex, source: .codexManaged, opaqueID: "00000000-0000-4000-8000-000000000001"),
        AccountRef(provider: .codex, source: .codexManaged, opaqueID: "00000000-0000-4000-8000-000000000002"),
        AccountRef(provider: .grok, source: .grokSystem, opaqueID: "live"),
    ]
}

private actor AgentCLIUsageRecorder {
    private(set) var cachedReads = 0
    private(set) var liveFetches = 0

    func record(cached: Bool) {
        if cached { self.cachedReads += 1 } else { self.liveFetches += 1 }
    }
}

private struct AgentCLIUsage: UsageSource {
    let cached: Bool
    let recorder: AgentCLIUsageRecorder
    let now: Date
    let refs: [AccountRef]

    func observations() async throws -> [AccountUsageObservation] {
        await self.recorder.record(cached: self.cached)
        return self.refs.map { ref in
            AccountUsageObservation(
                ref: ref,
                isActive: true,
                canSwitchTo: true,
                credentialState: .ok,
                windows: [WindowSample(
                    kind: ref.provider == .grok ? .credits : .session,
                    usedPercent: 10,
                    resetsAt: self.now.addingTimeInterval(3600),
                    windowMinutes: 300)],
                measuredAt: self.now)
        }
    }
}

private struct AgentCLIClock: AgentBarClock {
    let date: Date
    func now() -> Date { self.date }
}
