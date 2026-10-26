import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Darwin
import Foundation
import Testing
@testable import CodexBarCLI

@Suite(.serialized, CodexCredentialFixtures())
@MainActor
struct CLIAccountsSwitchCommandTests {
    @Test(arguments: [
        (AgentBarServiceError.registryBusy, Int32(75), "registry-busy"),
        (AgentBarServiceError.registryUnavailable, Int32(69), "registry-unavailable"),
    ])
    func `registry failures use distinct retryable and unavailable exit codes`(
        error: AgentBarServiceError, exitCode: Int32, wireCode: String) throws
    {
        let output = CodexBarCLI.accountsSwitchError(error, format: .json, pretty: false)
        let dto = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: Data(output.stdout.utf8))
        #expect(output.exitCode == exitCode)
        #expect(output.stderr.isEmpty)
        #expect(dto.error == wireCode)
        #expect(dto.detail == error.dto.detail)
    }

    @Test
    func `switch JSON errors redact details without changing text or shell errors`() throws {
        let detail = "fixture.person@example.test at /Users/fixture-user/project"
        let error = AgentBarServiceError.usageUnavailable(detail: detail)
        let output = CodexBarCLI.accountsSwitchError(error, format: .json, pretty: true)
        let dto = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: Data(output.stdout.utf8))
        #expect(output.exitCode == 69)
        #expect(output.stderr.isEmpty)
        #expect(output.stdout.contains("\n"))
        #expect(dto.detail == "[redacted-email] at ~/project")
        #expect(CodexBarCLI.accountsSwitchError(error, format: .text, pretty: false).stderr == detail)
        #expect(CodexBarCLI.accountsSwitchError(error, format: .sh, pretty: false).stderr == "# " + detail)
    }

    @Test
    func `switch arguments preserve the service request and separate current account`() throws {
        let request = try Self.request([
            "--agent", "fixture-agent", "--target", "codex-2", "--current", "codex-1",
            "--scope", "machine", "--role", "executor", "--override-floor", "--reason", "Fixture exception",
            "--allow-in-use", "--apply", "--cached", "--format", "json", "--pretty",
        ])
        #expect(request.request.agentId == "fixture-agent")
        #expect(request.request.target == "codex-2")
        #expect(request.current?.rawValue == "codex-1")
        #expect(request.request.scope == .machine)
        #expect(request.request.role == .executor)
        #expect(request.request.overrideFloor)
        #expect(request.request.reason == "Fixture exception")
        #expect(request.request.allowInUse)
        #expect(request.request.apply == true)
        #expect(request.cached)
        #expect(request.pretty)
        #expect(request.format == .json)
        let json = try AgentBarJSON.encoder().encode(request.request)
        let object = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(object["current"] == nil)
    }

    @Test(arguments: [
        [],
        ["--agent", "bad/id"],
        ["--agent", "fixture-agent", "--target", "Bad Key"],
        ["--agent", "fixture-agent", "--current", "Bad Key"],
        ["--agent", "fixture-agent", "--scope", "invalid"],
        ["--agent", "fixture-agent", "--role", "invalid"],
        ["--agent", "fixture-agent", "--format", "toon"],
        ["--agent", "fixture-agent", "--reason", String(repeating: "x", count: 201)],
    ])
    func `invalid switch arguments fail before constructing the runtime`(_ arguments: [String]) {
        #expect(throws: (any Error).self) { try Self.request(arguments) }
    }

    @Test
    func `dry run has no lease or audit and leaves both credential files unchanged`() async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        let output = try await fixture.run([])
        let result = try Self.result(output)

        #expect(output.exitCode == 0)
        #expect(!result.applied)
        #expect(result.refusal == nil)
        #expect(result.to?.rawValue == "codex-2")
        #expect(result.scope == .agent)
        #expect(result.env?.CODEX_HOME == fixture.target.managedHomePath)
        #expect(result.lease == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.leases.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.audit.path))
        #expect(try fixture.container.liveAuthData() == fixture.liveData)
        #expect(try fixture.container.managedAuthData(for: fixture.target) == fixture.targetData)
    }

    @Test
    func `applied agent switch persists a lease and one opaque audit record`() async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        let output = try await fixture.run(["--apply"])
        let result = try Self.result(output)

        #expect(output.exitCode == 0)
        #expect(result.applied)
        #expect(result.refusal == nil)
        #expect(result.env?.CODEX_HOME == fixture.target.managedHomePath)
        #expect(result.env?.unset == ["OPENAI_API_KEY"])
        let leases = try await fixture.leases()
        #expect(leases.count == 1)
        #expect(leases.first?.leaseId.rawValue == result.lease?.leaseId)
        #expect(leases.first?.accountKey.rawValue == "codex-2")
        #expect(leases.first?.agentId.rawValue == "fixture-agent")
        #expect(leases.first?.scope == .agent)
        #expect(leases.first?.expiresAt == SwitchCommandFixture.now.addingTimeInterval(600))
        let audit = try fixture.audit()
        #expect(audit.count == 1)
        #expect(audit.first?.action == .switch)
        #expect(audit.first?.surface == .cli)
        #expect(audit.first?.applied == true)
        #expect(audit.first?.result == .ok)
        #expect(audit.first?.from?.rawValue == "codex-1")
        #expect(audit.first?.to?.rawValue == "codex-2")
        let text = try String(contentsOf: fixture.paths.audit, encoding: .utf8)
        #expect(!text.contains("@"))
        #expect(!text.contains("/Users/"))
        #expect(!text.contains("sk-"))
        #expect(!text.contains(fixture.container.rootURL.path))
        #expect(try fixture.container.liveAuthData() == fixture.liveData)
        #expect(try fixture.container.managedAuthData(for: fixture.target) == fixture.targetData)
    }

    @Test
    func `another caller gets exit seventy five while the switch lock is held`() async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        let first = try await fixture.run(["--apply"])
        #expect(first.exitCode == 0)
        let descriptor = open(fixture.paths.switchLock.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        try #require(descriptor >= 0)
        defer { _ = flock(descriptor, LOCK_UN); _ = close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)

        let output = try await fixture.run(["--apply"], agent: "second-agent")
        let result = try Self.result(output)
        #expect(output.exitCode == 75)
        #expect(!result.applied)
        #expect(result.refusal?.code == .lockBusy)
        #expect(try await fixture.leases().count == 1)
        #expect(try fixture.container.liveAuthData() == fixture.liveData)
    }

    @Test
    func `third caller cannot exceed the floored account lease cap`() async throws {
        let fixture = try SwitchCommandFixture(maxClaimsPerAccount: 2)
        defer { fixture.tearDown() }
        #expect(try await fixture.run(["--apply"], agent: "first-agent").exitCode == 0)
        #expect(try await fixture.run(["--apply"], agent: "second-agent").exitCode == 0)
        let output = try await fixture.run(["--apply"], agent: "third-agent")
        let result = try Self.result(output)

        #expect(output.exitCode == 75)
        #expect(result.refusal?.code == .leaseCap)
        #expect(!result.applied)
        #expect(try await fixture.leases().count == 2)
        #expect(try fixture.audit().last?.result == .refused(.leaseCap))
    }

    @Test
    func `floor refusal exits one and an explicit override applies with an opaque audit flag`() async throws {
        let fixture = try SwitchCommandFixture(targetRemaining: 25)
        defer { fixture.tearDown() }
        let refusal = try await fixture.run(["--apply"])
        #expect(refusal.exitCode == 1)
        #expect(try Self.result(refusal).refusal?.code == .atFloor)
        #expect(try await fixture.leases().isEmpty)

        let output = try await fixture.run(["--apply", "--override-floor", "--reason", "x"])
        #expect(output.exitCode == 0)
        #expect(try Self.result(output).applied)
        let audit = try fixture.audit()
        #expect(audit.count == 2)
        #expect(audit.first?.policy.override == false)
        #expect(audit.last?.policy.override == true)
        #expect(audit.last?.applied == true)
    }

    @Test
    func `shell output evaluates to the managed home and scrubs the API key`() async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        let output = try await fixture.run(["--apply", "--format", "sh"])
        #expect(output.exitCode == 0)
        #expect(!output.stdout.isEmpty)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "eval \"$1\"; printf '%s\\n%s' \"$CODEX_HOME\" \"${OPENAI_API_KEY-unset}\"",
            "sh",
            output.stdout,
        ]
        process.environment = ["HOME": fixture.container.rootURL.path, "OPENAI_API_KEY": "synthetic-key"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(String(bytes: bytes, encoding: .utf8) == fixture.target.managedHomePath + "\nunset")
    }

    @Test(arguments: [false, true])
    func `shell dry runs emit env while refusals have empty stdout`(refused: Bool) async throws {
        let fixture = try SwitchCommandFixture(targetRemaining: refused ? 25 : 80)
        defer { fixture.tearDown() }
        let output = try await fixture.run(["--format", "sh"] + (refused ? ["--apply"] : []))
        #expect(output.stdout.isEmpty == refused)
        #expect(output.stderr.hasPrefix("#"))
        #expect(output.exitCode == (refused ? 1 : 0))
        #expect(!output.stderr.contains(fixture.container.rootURL.path))
    }

    @Test(arguments: ["sh", "json"])
    func `already on target emits the complete account environment`(format: String) async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        let runtime = try fixture.runtime(inheritedHome: fixture.target.managedHomePath)
        _ = try await runtime.service.register(RegisterAgentRequest(
            name: "Worker",
            origin: "Fixture",
            role: .executor,
            executor: ModelSlotRequest(model: "fixture-model", provider: .codex),
            id: "worker-1",
            current: CurrentAccountRequest(provider: .codex, accountKey: "codex-2")))
        let request = try Self.request([
            "--agent", "worker-1", "--target", "codex-2", "--apply", "--format", format,
        ])
        let output = await CodexBarCLI.accountsSwitchOutput(request: request, runtime: runtime)
        #expect(output.exitCode == 0)
        if format == "sh" {
            #expect(output.stdout.contains("export CODEX_HOME='\(fixture.target.managedHomePath)'"))
            #expect(output.stdout.contains("unset OPENAI_API_KEY"))
        } else {
            #expect(try Self.result(output).env?.CODEX_HOME == fixture.target.managedHomePath)
        }
        #expect(try await fixture.leases().isEmpty)
    }

    @Test(arguments: ["codex-1", "codex-2"], ["sh", "json"])
    func `inherited managed home cannot redirect either Codex target`(target: String, format: String) async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        let output = try await fixture.run(
            ["--apply", "--format", format],
            target: target,
            current: target == "codex-1" ? "codex-2" : "codex-1",
            usage: SwitchCommandUsage(mappings: fixture.mappings, remaining: 80, systemRemaining: 80),
            inheritedHome: fixture.target.managedHomePath)
        let expected = target == "codex-1" ? fixture.container.liveHomeURL.path : fixture.target.managedHomePath
        #expect(output.exitCode == 0)
        #expect(!output.stdout.contains("unset CODEX_HOME"))
        if format == "sh" {
            #expect(output.stdout.contains("export CODEX_HOME='\(expected)'"))
        } else {
            #expect(try Self.result(output).env?.CODEX_HOME == expected)
            #expect(try Self.result(output).env?.unset.contains("CODEX_HOME") == false)
        }
    }

    @Test(arguments: ["sh", "json"])
    func `Claude launcher refuses with manual login before any adapter runs`(format: String) async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        try fixture.installClaudeSwitcher()
        let output = try await fixture.run(
            ["--apply", "--format", format], target: "claude-2", current: "claude-1")
        #expect(output.exitCode == 69)
        if format == "sh" {
            #expect(output.stderr.contains("manual-login-required"))
            #expect(output.stdout.isEmpty)
        } else {
            #expect(try Self.result(output).refusal?.code == .manualLoginRequired)
            #expect(output.stderr.isEmpty)
        }
        #expect(!FileManager.default
            .fileExists(atPath: fixture.container.rootURL.appendingPathComponent("switched").path))
        #expect(try await fixture.leases().isEmpty)
    }

    @Test
    func `stay recommendation emits env on every launcher invocation`() async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        for _ in 0..<2 {
            let output = try await fixture.run(
                ["--apply", "--format", "sh"], target: "recommended", current: "codex-2")
            #expect(output.exitCode == 0)
            #expect(output.stdout.contains("export CODEX_HOME='\(fixture.target.managedHomePath)'"))
        }
    }

    @Test
    func `system target emits its explicit absolute home`() async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        let output = try await fixture.run(
            ["--apply", "--format", "sh"],
            target: "codex-1",
            current: "codex-1",
            usage: SwitchCommandUsage(mappings: fixture.mappings, remaining: 80, systemRemaining: 80))
        #expect(output.exitCode == 0)
        #expect(output.stdout.contains("export CODEX_HOME='\(fixture.container.liveHomeURL.path)'"))
        #expect(!output.stdout.contains("unset CODEX_HOME"))
    }

    @Test(arguments: ["sh", "json"])
    func `managed live target emits the explicit live home`(format: String) async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        try fixture.targetData.write(to: fixture.container.liveHomeURL.appendingPathComponent("auth.json"))
        let output = try await fixture.run(["--apply", "--format", format], current: "codex-2")
        #expect(output.exitCode == 0)
        if format == "sh" {
            #expect(output.stdout.contains("export CODEX_HOME='\(fixture.container.liveHomeURL.path)'"))
        } else {
            #expect(try Self.result(output).env?.CODEX_HOME == fixture.container.liveHomeURL.path)
        }
    }

    @Test(arguments: ["sh", "json"])
    func `Claude launcher requires manual login even when already on target`(format: String) async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        try fixture.installClaudeSwitcher()
        let output = try await fixture.run(
            ["--apply", "--format", format], target: "claude-1", current: "claude-1")
        #expect(output.exitCode == 69)
        if format == "sh" {
            #expect(output.stderr.contains("manual-login-required"))
            #expect(output.stdout.isEmpty)
        } else {
            #expect(try Self.result(output).refusal?.code == .manualLoginRequired)
            #expect(output.stderr.isEmpty)
        }
        if format == "sh" { #expect(output.stdout.isEmpty) }
    }

    @Test(arguments: ["sh", "json"])
    func `unresolvable target environment fails closed`(format: String) async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        try fixture.container.persistAccounts([])
        let output = try await fixture.run(["--apply", "--format", format], current: "codex-2")
        #expect(output.exitCode != 0)
        #expect(output.stderr.localizedCaseInsensitiveContains("environment"))
        #expect(!output.stdout.contains("export "))
    }

    @Test
    func `usage failures return unavailable without leaking provider errors into shell output`() async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        let output = try await fixture.run(["--apply", "--format", "sh"], usage: UnavailableSwitchUsage())
        #expect(output.exitCode == 69)
        #expect(output.stdout.isEmpty)
        #expect(output.stderr.hasPrefix("#"))
        #expect(!output.stderr.contains("private@example.com"))
        #expect(!output.stderr.contains("sk-synthetic"))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.leases.path))
    }

    @Test
    func `configured policy can apply by default while recommended uses the supplied current account`() async throws {
        let fixture = try SwitchCommandFixture(dryRunByDefault: false)
        defer { fixture.tearDown() }
        let output = try await fixture.run([], target: "recommended")
        let result = try Self.result(output)
        #expect(output.exitCode == 0)
        #expect(result.applied)
        #expect(result.from?.rawValue == "codex-1")
        #expect(result.to?.rawValue == "codex-2")
    }

    @Test
    func `configured fake cswap switches only the injected HOME and records a post check`() async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        try fixture.installClaudeSwitcher()
        let output = try await fixture.run(
            ["--apply", "--format", "text"], target: "claude-2", current: "claude-1")

        #expect(output.exitCode == 0)
        #expect(output.stdout.contains("Applied claude-2 (scope: machine)"))
        #expect(!output.stdout.contains("switch-not-observed"))
        let argv = try String(
            contentsOf: fixture.container.rootURL.appendingPathComponent("switch-argv"), encoding: .utf8)
        #expect(argv == "--switch-to\n2\n--json\n")
        let home = try String(
            contentsOf: fixture.container.rootURL.appendingPathComponent("observed-home"), encoding: .utf8)
        #expect(home == fixture.container.rootURL.path)
        let checks = await FilePostCheckStore(fileURL: fixture.paths.postChecks).load()
        #expect(checks.count == 1)
        #expect(checks.first?.previous?.rawValue == "claude-1")
        #expect(checks.first?.expected.rawValue == "claude-2")
        #expect(try fixture.container.liveAuthData() == fixture.liveData)
    }

    @Test(arguments: [false, true])
    func `persisted agents block machine switches until unregister or explicit override`(allowInUse: Bool) async throws
    {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        let first = try fixture.runtime()
        _ = try await first.service.register(RegisterAgentRequest(
            name: "Worker 2",
            origin: "Fixture",
            role: .executor,
            executor: ModelSlotRequest(model: "fixture-model", provider: .codex),
            id: "worker-2",
            current: CurrentAccountRequest(provider: .codex, accountKey: "codex-1")))

        let second = try fixture.runtime()
        #expect(try await second.registry.agent(#require(AgentID(rawValue: "worker-2"))) != nil)
        let arguments = ["--agent", "worker-1", "--target", "codex-2", "--scope", "machine", "--apply", "--json"]
        let refusal = try await CodexBarCLI.accountsSwitchOutput(request: Self.request(arguments), runtime: second)
        #expect(refusal.exitCode == 75)
        #expect(try Self.result(refusal).refusal?.code == .liveAccountInUse)
        #expect(try fixture.container.liveAuthData() == fixture.liveData)

        if !allowInUse {
            let removed = try await first.service.unregister(UnregisterAgentRequest(agentId: "worker-2"))
            #expect(removed.registered)
        }
        let request = try Self.request(arguments + (allowInUse ? ["--allow-in-use"] : []))
        let applied = await CodexBarCLI.accountsSwitchOutput(request: request, runtime: second)
        #expect(applied.exitCode == 0)
        #expect(try Self.result(applied).applied)
        #expect(try Self.result(applied).refusal == nil)
        #expect(try fixture.container.liveAuthData() == fixture.targetData)
    }

    @Test
    func `CLI switch uses registered current and persists its implied heartbeat`() async throws {
        let fixture = try SwitchCommandFixture()
        defer { fixture.tearDown() }
        let first = try fixture.runtime()
        let registered = try await first.service.register(RegisterAgentRequest(
            name: "Worker",
            origin: "Fixture",
            role: .executor,
            executor: ModelSlotRequest(model: "fixture-model", provider: .codex),
            id: "worker-1",
            current: CurrentAccountRequest(provider: .codex, accountKey: "codex-1")))
        let now = SwitchCommandFixture.now.addingTimeInterval(60)
        let second = try fixture.runtime(clock: SwitchCommandClock(date: now))
        let request = try Self.request(["--agent", "worker-1", "--target", "codex-2", "--apply", "--json"])
        let output = await CodexBarCLI.accountsSwitchOutput(request: request, runtime: second)
        let result = try Self.result(output)
        #expect(output.exitCode == 0)
        #expect(result.applied)
        #expect(result.from?.rawValue == "codex-1")
        let updated = try #require(try await first.registry.agent(registered.id))
        #expect(updated.current?.accountKey?.rawValue == "codex-2")
        #expect(updated.lastHeartbeat == now)
        #expect(updated.registeredAt == registered.registeredAt)
    }

    fileprivate static func request(_ arguments: [String]) throws -> AccountsSwitchCommandRequest {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(argv: ["accounts", "switch"] + arguments)
        return try AccountsSwitchCommandRequest(path: invocation.path, values: invocation.parsedValues)
    }

    private static func result(_ output: AccountsSwitchOutput) throws -> SwitchResult {
        try AgentBarJSON.decoder().decode(SwitchResult.self, from: Data(output.stdout.utf8))
    }
}

@MainActor
private struct SwitchCommandFixture {
    static let now = Date(timeIntervalSince1970: 1_792_842_000)
    let container: CodexAccountPromotionTestContainer
    let target: ManagedCodexAccount
    let liveData: Data
    let targetData: Data
    let configURL: URL
    let paths: AgentBarStatePaths
    let mappings: [AccountMapping]
    let targetRemaining: Double

    init(
        targetRemaining: Double = 80,
        dryRunByDefault: Bool = true,
        maxClaimsPerAccount: Int? = nil) throws
    {
        let container = try CodexAccountPromotionTestContainer(
            suiteName: "agentbar-cli-switch-\(UUID().uuidString)",
            liveHomeName: ".codex")
        self.container = container
        self.targetRemaining = targetRemaining
        self.liveData = try container.writeLiveOAuthAuthFile(email: "original@example.com", accountID: "acct-original")
        self.target = try container.createManagedAccount(
            persistedEmail: "target@example.com",
            authAccountID: "acct-target")
        self.targetData = try container.managedAuthData(for: self.target)
        try container.persistAccounts([self.target])
        self.paths = AgentBarStatePaths(root: container.rootURL)
        self.configURL = container.rootURL.appendingPathComponent("config.json")
        self.mappings = [
            Self.mapping("codex-1", provider: .codex, source: .codexSystem, id: "live"),
            Self.mapping("codex-2", provider: .codex, source: .codexManaged, id: self.target.id.uuidString),
            Self.mapping("claude-1", provider: .claude, source: .claudeSwap, id: "1"),
            Self.mapping("claude-2", provider: .claude, source: .claudeSwap, id: "2"),
        ]
        var policy = AccountPolicy.default
        if let maxClaimsPerAccount { policy.leases.maxClaimsPerAccount = maxClaimsPerAccount }
        policy.switching.lockTimeoutMilliseconds = 25
        policy.switching.dryRunByDefault = dryRunByDefault
        let config = AgentBarConfig(
            machine: MachineConfig(id: MachineID(rawValue: "fixture-mac")!),
            accounts: self.mappings,
            accountPolicy: policy)
        try AgentBarJSON.encoder().encode(config).write(to: self.configURL)
        try AgentBarConfigFile(url: self.configURL).update {
            $0["version"] = Data("1".utf8)
            $0["providers"] = Data("[]".utf8)
        }
    }

    func tearDown() { self.container.tearDown() }

    func run(
        _ arguments: [String],
        agent: String = "fixture-agent",
        target: String = "codex-2",
        current: String = "codex-1",
        usage: (any UsageSource)? = nil,
        inheritedHome: String? = nil) async throws -> AccountsSwitchOutput
    {
        let request = try CLIAccountsSwitchCommandTests.request([
            "--agent", agent, "--target", target, "--current", current, "--json",
        ] + arguments)
        let runtime = try self.runtime(usage: usage, inheritedHome: inheritedHome)
        return await CodexBarCLI.accountsSwitchOutput(request: request, runtime: runtime)
    }

    func runtime(
        usage: (any UsageSource)? = nil,
        clock: any AgentBarClock = SwitchCommandClock(),
        inheritedHome: String? = nil) throws -> AgentBarCLIRuntime
    {
        try AgentBarCLIRuntime.make(
            paths: self.paths,
            homes: AgentBarHomes(baseEnvironment: [
                "HOME": self.container.rootURL.path,
                "CODEX_HOME": inheritedHome ?? self.container.liveHomeURL.path,
                "GROK_HOME": self.container.rootURL.appendingPathComponent("grok-home").path,
                "PATH": "/usr/bin:/bin",
                "OPENAI_API_KEY": "synthetic-key",
            ], userHome: self.container.rootURL),
            configURL: self.configURL,
            usage: usage ?? SwitchCommandUsage(mappings: self.mappings, remaining: self.targetRemaining),
            clock: clock,
            inUse: NoInUseProcesses())
    }

    func leases() async throws -> [Lease] {
        try await FileLeaseStore(fileURL: self.paths.leases, clock: SwitchCommandClock())
            .leases(now: Self.now)
    }

    func audit() throws -> [SwitchAuditRecord] {
        try String(contentsOf: self.paths.audit, encoding: .utf8).split(separator: "\n").map {
            try AgentBarJSON.decoder().decode(SwitchAuditRecord.self, from: Data($0.utf8))
        }
    }

    func installClaudeSwitcher() throws {
        let executable = self.container.rootURL.appendingPathComponent("fake-cswap")
        let script = """
        #!/bin/sh
        umask 077
        if [ "$1" = "--switch-to" ]; then
          printf '%s\\n' "$@" > "$HOME/switch-argv"
          printf '%s' "$HOME" > "$HOME/observed-home"
          [ "$#" -eq 3 ] && [ "$2" = "2" ] && [ "$3" = "--json" ] || exit 2
          : > "$HOME/switched"
          printf '%s\\n' '{"schemaVersion":1,"switched":true,"from":{"number":1},"to":{"number":2},"reason":"ok"}'
          exit 0
        fi
        [ "$#" -eq 2 ] && [ "$1" = "--list" ] && [ "$2" = "--json" ] || exit 2
        active=1
        first=true
        second=false
        if [ -f "$HOME/switched" ]; then active=2; first=false; second=true; fi
        printf '{"schemaVersion":1,"activeAccountNumber":%s,"accounts":[
          {"number":1,"active":%s,"usageStatus":"ok"},
          {"number":2,"active":%s,"usageStatus":"ok"}]}\\n' "$active" "$first" "$second"
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        var provider = ProviderConfig(id: .claude)
        provider.claudeSwapEnabled = true
        provider.claudeSwapExecutablePath = executable.path
        try AgentBarConfigFile(url: self.configURL).update {
            $0["providers"] = try JSONEncoder().encode([provider])
        }
    }

    private static func mapping(
        _ key: String, provider: AccountProvider, source: AccountSourceKind, id: String) -> AccountMapping
    {
        AccountMapping(
            accountKey: AccountKey(rawValue: key)!,
            provider: provider,
            label: key,
            source: AccountSourceRef(kind: source, id: id))
    }
}

private struct SwitchCommandClock: AgentBarClock {
    var date = Date(timeIntervalSince1970: 1_792_842_000)
    func now() -> Date { self.date }
}

private struct SwitchCommandUsage: UsageSource {
    let mappings: [AccountMapping]
    let remaining: Double
    var systemRemaining: Double = 22

    func observations() async throws -> [AccountUsageObservation] {
        self.mappings.map { mapping in
            let remaining = mapping.accountKey.rawValue == "codex-1" ? self.systemRemaining : self.remaining
            return AccountUsageObservation(
                ref: mapping.ref,
                canSwitchTo: true,
                credentialState: .ok,
                windows: [.session, .weekly].map {
                    WindowSample(kind: $0, usedPercent: 100 - remaining, resetsAt: nil, windowMinutes: 300)
                },
                measuredAt: SwitchCommandClock().now())
        }
    }
}

private struct UnavailableSwitchUsage: UsageSource {
    func observations() async throws -> [AccountUsageObservation] {
        throw NSError(domain: "private@example.com sk-synthetic", code: 1)
    }
}
