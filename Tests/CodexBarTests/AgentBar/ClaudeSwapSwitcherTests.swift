import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing

struct ClaudeSwapSwitcherTests {
    @Test
    func `successful switch stays verified when usage collection is backed off`() async throws {
        let fixture = try ClaudeSwitchFixture()
        defer { fixture.tearDown() }
        let backoff = ClaudeUsageBackoffStore(root: fixture.root.appendingPathComponent("backoff"))
        let now = Date()
        try backoff.record(
            accountID: "email:limited@example.test", retryAt: now.addingTimeInterval(2975), now: now)
        let result = try await ClaudeUsageBackoffStore.$overrideForTesting.withValue(backoff) {
            try await fixture.apply()
        }

        #expect(result.applied)
        #expect(result.warnings.isEmpty)
        #expect(fixture.exists("switch-argv"))
        #expect(!fixture.exists("list-argv"))
        #expect(await fixture.postChecks.load().count == 1)
    }

    @Test
    func `backoff never substitutes a retained slot for live handoff evidence`() async throws {
        let fixture = try ClaudeSwitchFixture()
        defer { fixture.tearDown() }
        let backoff = ClaudeUsageBackoffStore(root: fixture.root.appendingPathComponent("backoff"))
        let now = Date()
        try backoff.record(
            accountID: "email:limited@example.test", retryAt: now.addingTimeInterval(2975), now: now)
        let result = try await ClaudeUsageBackoffStore.$overrideForTesting.withValue(backoff) {
            try await fixture.apply(current: "codex-1")
        }

        try await fixture.expectRefusal(result, code: .handoffTargetNotLive)
        #expect(!fixture.exists("launched"))
    }

    @Test
    func `machine switch uses exact argv and injected HOME then observes the target`() async throws {
        let fixture = try ClaudeSwitchFixture()
        defer { fixture.tearDown() }
        let result = try await fixture.apply()

        #expect(result.applied)
        #expect(result.scope == .machine)
        #expect(!result.handoffRequired)
        #expect(result.env == nil)
        #expect(result.warnings.isEmpty)
        #expect(try fixture.text("switch-argv") == "--switch-to\n2\n--json\n")
        #expect(try fixture.text("list-argv") == "--list\n--json\n")
        #expect(try fixture.text("observed-home") == fixture.root.path)
        let checks = await fixture.postChecks.load()
        #expect(checks.count == 1)
        #expect(checks.first?.expected.rawValue == "claude-2")
        #expect(checks.first?.previous?.rawValue == "claude-1")
    }

    @Test(arguments: [false, true])
    func `unobserved completed switches keep the claim and record a post check`(failsList: Bool) async throws {
        let fixture = try ClaudeSwitchFixture(activeSlot: 1, failsList: failsList)
        defer { fixture.tearDown() }
        let result = try await fixture.apply()

        #expect(result.applied)
        #expect(result.refusal == nil)
        #expect(result.warnings == ["switch-not-observed"])
        #expect(await fixture.leases.leases(now: ClaudeSwitchFixture.now).count == 1)
        #expect(await fixture.postChecks.load().count == 1)
    }

    @Test
    func `error envelopes are generic and do not expose external details`() async throws {
        let fixture = try ClaudeSwitchFixture(
            switchReply: """
            {"schemaVersion":1,"error":{"type":"SwitchError","message":"private@example.test sk-synthetic"}}
            """,
            exitCode: 1)
        defer { fixture.tearDown() }
        let result = try await fixture.apply()

        try await fixture.expectRefusal(result, code: .adapterFailed)
        #expect(result.refusal?.detail == "claude-swap reported an error")
        #expect(!fixture.exists("list-argv"))
    }

    @Test
    func `mismatched target slots refuse without verification`() async throws {
        let fixture = try ClaudeSwitchFixture(switchReply: """
        {"schemaVersion":1,"switched":true,"from":{"number":1},"to":{"number":3},"reason":"ok"}
        """)
        defer { fixture.tearDown() }
        let result = try await fixture.apply()

        try await fixture.expectRefusal(result, code: .adapterFailed)
        #expect(!fixture.exists("list-argv"))
    }

    @Test(arguments: ["disabled", "tcr", "empty-path"])
    func `unavailable adapters never launch the configured executable`(_ mode: String) async throws {
        let fixture = try ClaudeSwitchFixture()
        defer { fixture.tearDown() }
        var config = fixture.config
        switch mode {
        case "disabled": config.claudeSwapEnabled = false
        case "tcr": config.claudeSwapSource = "tcr"
        default: config.claudeSwapExecutablePath = "  "
        }
        let result = try await fixture.apply(config: config)

        try await fixture.expectRefusal(result, code: .switcherUnavailable)
        #expect(!fixture.exists("launched"))
    }

    @Test(arguments: ["SSH_CONNECTION", "SSH_TTY"])
    func `SSH sessions are refused before launching cswap`(_ key: String) async throws {
        let fixture = try ClaudeSwitchFixture()
        defer { fixture.tearDown() }
        let result = try await fixture.apply(extraEnvironment: [key: ""], useLiveResolver: true)

        try await fixture.expectRefusal(result, code: .guiSessionRequired)
        #expect(!fixture.exists("launched"))
    }

    @Test
    func `failed live lookup still blocks another registered Claude process`() async throws {
        let fixture = try ClaudeSwitchFixture(failsList: true)
        defer { fixture.tearDown() }
        let process = AgentProcessRecord(
            pid: 42, ppid: 1, startedAt: ClaudeSwitchFixture.now, command: "claude", arguments: ["claude"])
        let processes = ProcessInUseSource(
            environment: ["HOME": fixture.root.path],
            callerPID: 99,
            registeredPIDs: { [42] },
            scan: { _ in [process] })
        #expect(await processes.unclaimedProcesses().isEmpty)

        let result = try await fixture.apply(useLiveResolver: true, registeredPID: 42, inUse: processes)

        try await fixture.expectRefusal(result, code: .liveAccountInUse)
        #expect(try fixture.text("list-argv") == "--list\n--json\n")
        #expect(!fixture.exists("switch-argv"))
    }

    @Test
    func `agent scope is refused by planning before launching cswap`() async throws {
        let fixture = try ClaudeSwitchFixture()
        defer { fixture.tearDown() }
        let result = try await fixture.apply(scope: .agent)

        try await fixture.expectRefusal(result, code: .scopeUnsupported)
        #expect(!fixture.exists("launched"))
    }

    @Test
    func `provider handoff does not mutate Claude credentials`() async throws {
        let fixture = try ClaudeSwitchFixture()
        defer { fixture.tearDown() }
        let result = try await fixture.apply(current: "codex-1")

        #expect(result.applied)
        #expect(result.handoffRequired)
        #expect(result.scope == .agent)
        #expect(result.env == nil)
        #expect(try fixture.text("list-argv") == "--list\n--json\n")
        #expect(try fixture.text("observed-home") == fixture.root.path)
        #expect(!fixture.exists("switch-argv"))
        #expect(await fixture.leases.leases(now: ClaudeSwitchFixture.now).first?.accountKey.rawValue == "claude-2")
        #expect(await fixture.postChecks.load().isEmpty)
    }

    @Test(arguments: [(1 as Int?, false), (nil, false), (2, true)])
    func `provider handoff refuses a different or unresolved live Claude slot`(
        activeSlot: Int?, failsList: Bool) async throws
    {
        let fixture = try ClaudeSwitchFixture(activeSlot: activeSlot, failsList: failsList)
        defer { fixture.tearDown() }
        let result = try await fixture.apply(current: "codex-1")

        try await fixture.expectRefusal(result, code: .handoffTargetNotLive)
        #expect(result.refusal?.code.exitCode == 75)
        #expect(result.handoffRequired)
        #expect(result.scope == .agent)
        #expect(try fixture.text("list-argv") == "--list\n--json\n")
        #expect(!fixture.exists("switch-argv"))
    }

    @Test(arguments: ["disabled", "SSH_CONNECTION", "SSH_TTY"])
    func `provider handoff fails closed when live lookup is unavailable`(_ mode: String) async throws {
        let fixture = try ClaudeSwitchFixture()
        defer { fixture.tearDown() }
        var config = fixture.config
        config.claudeSwapEnabled = mode != "disabled"
        let result = try await fixture.apply(
            config: config,
            extraEnvironment: mode == "disabled" ? [:] : [mode: ""],
            current: "codex-1")

        try await fixture.expectRefusal(result, code: .handoffTargetNotLive)
        #expect(!fixture.exists("launched"))
    }

    @Test
    func `configured tilde executable uses the injected home`() async throws {
        let fixture = try ClaudeSwitchFixture()
        defer { fixture.tearDown() }
        var config = fixture.config
        config.claudeSwapExecutablePath = "~/cswap"
        let result = try await fixture.apply(config: config)

        #expect(result.applied)
        #expect(result.warnings.isEmpty)
        #expect(try fixture.text("observed-home") == fixture.root.path)
    }

    @Test(arguments: ["cswap", "~another-user/cswap"])
    func `injected executable paths never discover other homes or the working directory`(_ path: String) throws {
        let fixture = try ClaudeSwitchFixture()
        defer { fixture.tearDown() }

        #expect(throws: CocoaError.self) {
            try ClaudeSwapAccountReader.resolvedExecutablePath(path, environment: ["HOME": fixture.root.path])
        }
        #expect(!fixture.exists("launched"))
    }
}

private struct ClaudeSwitchFixture {
    static let now = Date(timeIntervalSince1970: 1_792_842_000)
    let root: URL
    let config: ProviderConfig
    let leases = InMemoryLeaseStore()
    let postChecks = InMemoryPostCheckStore()

    init(activeSlot: Int? = 2, failsList: Bool = false, switchReply: String? = nil, exitCode: Int = 0) throws {
        self.root = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentbar-claude-switch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: self.root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let executable = self.root.appendingPathComponent("cswap")
        let reply = switchReply ?? """
        {"schemaVersion":1,"switched":true,"from":{"number":1},"to":{"number":2},"reason":"ok"}
        """
        let script = """
        #!/bin/sh
        umask 077
        : > "$HOME/launched"
        printf '%s' "$HOME" > "$HOME/observed-home"
        if [ "$1" = "--switch-to" ]; then
          printf '%s\\n' "$@" > "$HOME/switch-argv"
          [ "$#" -eq 3 ] && [ "$2" = "2" ] && [ "$3" = "--json" ] || exit 2
          printf '%s\\n' '\(reply)'
          exit \(exitCode)
        fi
        printf '%s\\n' "$@" > "$HOME/list-argv"
        [ "$#" -eq 2 ] && [ "$1" = "--list" ] && [ "$2" = "--json" ] || exit 2
        \(failsList ? "exit 1" : "")
        printf '%s\\n' '{"schemaVersion":1,"activeAccountNumber":\(activeSlot.map(String.init) ?? "null"),"accounts":[
          {"number":1,"active":\(activeSlot == 1),"usageStatus":"ok"},
          {"number":2,"active":\(activeSlot == 2),"usageStatus":"ok"}]}'
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        var config = ProviderConfig(id: .claude)
        config.claudeSwapEnabled = true
        config.claudeSwapExecutablePath = executable.path
        self.config = config
    }

    func tearDown() { try? FileManager.default.removeItem(at: self.root) }
    func text(_ name: String) throws -> String {
        try String(contentsOf: self.root.appendingPathComponent(name), encoding: .utf8)
    }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: self.root.appendingPathComponent(name).path)
    }

    func apply(
        config: ProviderConfig? = nil,
        extraEnvironment: [String: String] = [:],
        scope: SwitchScope? = nil,
        current: String = "claude-1",
        useLiveResolver: Bool = false,
        registeredPID: Int32? = nil,
        inUse: any InUseSource = NoInUseProcesses()) async throws -> SwitchResult
    {
        let machine = MachineID(rawValue: "fixture-mac")!
        let clock = ClaudeSwitchClock()
        let mappings = Self.mappings.filter { !useLiveResolver || $0.provider == .claude }
        let config = config ?? self.config
        let homes = AgentBarHomes(
            baseEnvironment: ["HOME": self.root.path, "PATH": "/usr/bin:/bin"]
                .merging(extraEnvironment) { _, new in new },
            userHome: self.root)
        let liveAccounts = await self.liveSource(config: config, homes: homes, useLiveResolver: useLiveResolver)
        let service = try await AgentBarService(
            config: AgentBarConfig(machine: MachineConfig(id: machine), accounts: mappings),
            dependencies: AgentBarServiceDependencies(
                usage: ClaudeSwitchUsage(mappings: mappings),
                registry: self.registry(machine: machine, registeredPID: registeredPID),
                switcher: ClaudeSwapSwitcher(config: config, homes: homes),
                clock: clock,
                leases: self.leases,
                postChecks: self.postChecks,
                liveAccounts: liveAccounts,
                inUse: inUse))
        return try await service.switchAccount(
            SwitchRequest(agentId: "fixture-agent", target: "claude-2", scope: scope, apply: true),
            current: AccountKey(rawValue: current)!)
    }

    @MainActor
    private func liveSource(
        config: ProviderConfig,
        homes: AgentBarHomes,
        useLiveResolver: Bool) -> any LiveAccountSource
    {
        guard useLiveResolver else { return ClaudeSwitchLiveAccounts() }
        return LiveAccountResolver(
            codexStore: FileManagedCodexAccountStore(
                fileURL: self.root.appendingPathComponent("managed-codex-accounts.json")),
            grokStore: FileManagedGrokAccountStore(
                fileURL: self.root.appendingPathComponent("managed-grok-accounts.json")),
            claudeConfig: config,
            homes: homes)
    }

    private func registry(
        machine: MachineID,
        registeredPID: Int32?) async throws -> InMemoryAgentRegistryStore
    {
        let registry = InMemoryAgentRegistryStore(
            machine: machine, policy: AccountPolicy.default.agents, clock: ClaudeSwitchClock())
        if let registeredPID {
            _ = try await registry.register(AgentRegistration(
                name: "Fixture planner",
                origin: "Test runner",
                role: .planner,
                id: AgentID(rawValue: "other-agent"),
                planner: ModelSlot(model: "fixture-model", provider: .claude),
                current: CurrentAccount(provider: .claude, accountKey: AccountKey(rawValue: "claude-1")),
                pid: registeredPID))
        }
        return registry
    }

    func expectRefusal(_ result: SwitchResult, code: SwitchRefusalCode) async throws {
        #expect(!result.applied)
        #expect(result.refusal?.code == code)
        #expect(result.refusal?.detail.contains("private@example.test") == false)
        #expect(result.refusal?.detail.contains("sk-synthetic") == false)
        #expect(result.refusal?.detail.contains(self.root.path) == false)
        #expect(result.env == nil)
        #expect(result.lease == nil)
        #expect(await self.leases.leases(now: Self.now).isEmpty)
        #expect(await self.postChecks.load().isEmpty)
    }

    private static var mappings: [AccountMapping] {
        [1, 2].map {
            AccountMapping(
                accountKey: AccountKey(rawValue: "claude-\($0)")!,
                provider: .claude,
                label: "Claude \($0)",
                source: AccountSourceRef(kind: .claudeSwap, id: "\($0)"))
        } + [AccountMapping(
            accountKey: AccountKey(rawValue: "codex-1")!,
            provider: .codex,
            label: "Codex 1",
            source: AccountSourceRef(kind: .codexSystem, id: "live"))]
    }
}

private struct ClaudeSwitchUsage: UsageSource {
    let mappings: [AccountMapping]

    func observations() async throws -> [AccountUsageObservation] {
        self.mappings.map {
            AccountUsageObservation(
                ref: $0.ref,
                canSwitchTo: true,
                credentialState: .ok,
                windows: [.session, .weekly].map {
                    WindowSample(kind: $0, usedPercent: 20, resetsAt: nil, windowMinutes: 300)
                },
                measuredAt: ClaudeSwitchFixture.now)
        }
    }
}

private struct ClaudeSwitchClock: AgentBarClock {
    func now() -> Date { ClaudeSwitchFixture.now }
}

private struct ClaudeSwitchLiveAccounts: LiveAccountSource {
    func liveAccounts(mappings _: [AccountMapping]) async -> [AccountProvider: AccountKey] {
        [.claude: AccountKey(rawValue: "claude-1")!]
    }
}
