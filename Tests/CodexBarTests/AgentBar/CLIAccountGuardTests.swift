import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIAccountGuardTests {
    @Test
    func `guard accepts an explicit account key`() throws {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors()).resolve(
            argv: ["guard", "--provider", "codex", "--account", "codex-1"])
        #expect(invocation.parsedValues.options["account"]?.last == "codex-1")
    }

    @Test(arguments: ["codex-1", "codex-2"])
    func `production guard routing selects a named account from encoded config`(key: String) throws {
        let fixture = try AccountGuardFixture()
        defer { fixture.tearDown() }
        let route = try CodexBarCLI.guardAccountRoute(
            values: AccountGuardFixture.values(["--account", key]), config: fixture.runtime.switchAdapters.config)
        #expect(route?.rawValue == key)
    }

    @Test
    func `production guard routing rejects ambiguous config before fetching`() async throws {
        let fixture = try AccountGuardFixture()
        defer { fixture.tearDown() }
        let values = try AccountGuardFixture.values([])
        #expect(throws: CLIArgumentError.self) {
            try CodexBarCLI.guardAccountRoute(values: values, config: fixture.runtime.switchAdapters.config)
        }
        #expect(await fixture.usage.calls == 0)
    }

    @Test
    func `production guard routing preserves the single account and unconfigured provider paths`() throws {
        let fixture = try AccountGuardFixture(singleAccount: true)
        defer { fixture.tearDown() }
        let values = try AccountGuardFixture.values([])
        #expect(try CodexBarCLI.guardAccountRoute(values: values, config: fixture.runtime.switchAdapters.config) == nil)
        #expect(try CodexBarCLI.guardAccountRoute(values: values, config: CodexBarConfig(providers: [])) == nil)
    }

    @Test
    func `guard help describes account selection and ambiguity`() {
        let help = CodexBarCLI.guardHelp(version: "fixture")
        #expect(help.contains("--account <key>"))
        #expect(help.contains("binding window"))
        #expect(help.contains("multiple configured accounts"))
    }

    @Test(arguments: ["codex-1", "codex-2"])
    func `guard account reads exactly the named accounts binding window`(key: String) async throws {
        let fixture = try AccountGuardFixture()
        defer { fixture.tearDown() }
        let output = try #require(await CodexBarCLI.accountGuardOutput(
            values: AccountGuardFixture.values(["--account", key]), runtime: fixture.runtime))
        let payload = try #require(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
        #expect(output.exitCode == (key == "codex-1" ? 1 : 0))
        #expect(payload["accountKey"] as? String == key)
        #expect(payload["remainingPercent"] as? Double == (key == "codex-1" ? 0 : 61))
        #expect(payload["window"] as? String == "binding")
    }

    @Test
    func `ambiguous provider exits sixty four and lists keys without fetching`() async throws {
        let fixture = try AccountGuardFixture()
        defer { fixture.tearDown() }
        let output = try #require(await CodexBarCLI.accountGuardOutput(
            values: AccountGuardFixture.values([]), runtime: fixture.runtime))
        #expect(output.exitCode == 64)
        #expect(output.stderr.contains("codex-1"))
        #expect(output.stderr.contains("codex-2"))
        #expect(await fixture.usage.calls == 0)
    }

    @Test(arguments: [false, true])
    func `named account unknown usage preserves the fail open contract`(failOpen: Bool) async throws {
        let fixture = try AccountGuardFixture()
        defer { fixture.tearDown() }
        await fixture.usage.setRemaining(nil)
        let output = try #require(await CodexBarCLI.accountGuardOutput(
            values: AccountGuardFixture.values(["--account", "codex-1"] + (failOpen ? ["--fail-open"] : [])),
            runtime: fixture.runtime))
        #expect(output.exitCode == (failOpen ? 0 : 69))
        #expect(output.stdout.contains("unknown"))
    }

    @Test
    func `named guard cools down until reset despite recovered usage`() async throws {
        let fixture = try AccountGuardFixture()
        defer { fixture.tearDown() }
        for remaining in [14.0, 16.0] {
            await fixture.usage.setRemaining(remaining)
            let output = try #require(await CodexBarCLI.accountGuardOutput(
                values: AccountGuardFixture.values(["--account", "codex-1", "--min-remaining", "0", "--fail-open"]),
                runtime: fixture.runtime))
            #expect(output.exitCode == 1)
        }
        await fixture.usage.setRemaining(61)
        let recovered = try #require(await CodexBarCLI.accountGuardOutput(
            values: AccountGuardFixture.values(["--account", "codex-1"]), runtime: fixture.runtime))
        #expect(recovered.exitCode == 1)
        await fixture.usage.rollOverWindow()
        let reset = try #require(await CodexBarCLI.accountGuardOutput(
            values: AccountGuardFixture.values(["--account", "codex-1"]), runtime: fixture.runtime))
        #expect(reset.exitCode == 0)
    }

    @Test
    func `one hundred percent used blocks even with no floor and a zero minimum`() async throws {
        let fixture = try AccountGuardFixture(floor: .none)
        defer { fixture.tearDown() }
        let output = try #require(await CodexBarCLI.accountGuardOutput(
            values: AccountGuardFixture.values(["--account", "codex-1", "--min-remaining", "0"]),
            runtime: fixture.runtime))
        #expect(output.exitCode == 1)
    }

    @Test(arguments: [AccountStatus.exhausted, .disabled])
    func `manual restrictions block a named guard despite healthy quota`(status: AccountStatus) async throws {
        let fixture = try AccountGuardFixture(status: status)
        defer { fixture.tearDown() }
        await fixture.usage.setRemaining(80)
        let output = try #require(await CodexBarCLI.accountGuardOutput(
            values: AccountGuardFixture.values(["--account", "codex-1", "--fail-open"]), runtime: fixture.runtime))
        #expect(output.exitCode == 1)
        #expect(output.stdout.contains("blocked"))
    }

    @Test
    func `expired account blocks a named guard despite healthy quota`() async throws {
        let fixture = try AccountGuardFixture(expiresAt: AccountExpiry(parsing: "2020-01-01"))
        defer { fixture.tearDown() }
        await fixture.usage.setRemaining(80)
        let output = try #require(await CodexBarCLI.accountGuardOutput(
            values: AccountGuardFixture.values(["--account", "codex-1", "--fail-open"]), runtime: fixture.runtime))
        #expect(output.exitCode == 1)
    }

    @Test(arguments: [false, true])
    func `credential failures preserve unavailable and fail open exits`(failOpen: Bool) async throws {
        let fixture = try AccountGuardFixture()
        defer { fixture.tearDown() }
        await fixture.usage.setRemaining(80)
        await fixture.usage.setCredentialState(.needsReauth)
        let output = try #require(await CodexBarCLI.accountGuardOutput(
            values: AccountGuardFixture.values(["--account", "codex-1"] + (failOpen ? ["--fail-open"] : [])),
            runtime: fixture.runtime))
        #expect(output.exitCode == (failOpen ? 0 : 69))
        #expect(output.stdout.contains("unknown"))
    }

    @Test
    func `named guard formats whole percentages like the provider guard`() async throws {
        let fixture = try AccountGuardFixture()
        defer { fixture.tearDown() }
        var values = try AccountGuardFixture.values(["--account", "codex-2"])
        values.flags.remove("json")
        let output = try #require(await CodexBarCLI.accountGuardOutput(values: values, runtime: fixture.runtime))
        #expect(output.stdout.contains("61% remaining"))
        #expect(!output.stdout.contains("61.0%"))
    }

    @Test
    func `named guard also enforces the requested minimum`() async throws {
        let fixture = try AccountGuardFixture()
        defer { fixture.tearDown() }
        let output = try #require(await CodexBarCLI.accountGuardOutput(
            values: AccountGuardFixture.values(["--account", "codex-2", "--min-remaining", "70"]),
            runtime: fixture.runtime))
        #expect(output.exitCode == 1)
    }

    @Test(arguments: ["missing", "claude-1"])
    func `unknown or mismatched account keys exit sixty four`(key: String) async throws {
        let fixture = try AccountGuardFixture()
        defer { fixture.tearDown() }
        let output = try #require(await CodexBarCLI.accountGuardOutput(
            values: AccountGuardFixture.values(["--account", key]), runtime: fixture.runtime))
        #expect(output.exitCode == 64)
        #expect(await fixture.usage.calls == 0)
    }

    @Test
    func `unqualified single account guard keeps the existing provider path`() async throws {
        let fixture = try AccountGuardFixture(singleAccount: true)
        defer { fixture.tearDown() }
        let output = try await CodexBarCLI.accountGuardOutput(
            values: AccountGuardFixture.values([]), runtime: fixture.runtime)
        #expect(output == nil)
        #expect(await fixture.usage.calls == 0)
    }
}

private struct AccountGuardFixture {
    let root: URL
    let runtime: AgentBarCLIRuntime
    let usage: AccountGuardUsage

    init(
        singleAccount: Bool = false,
        floor: FloorSetting = .percent(15),
        status: AccountStatus? = nil,
        expiresAt: AccountExpiry? = nil) throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var mappings = try ["codex-1", "codex-2"].prefix(singleAccount ? 1 : 2).map { raw in
            try AccountMapping(
                accountKey: #require(AccountKey(rawValue: raw)),
                provider: .codex,
                label: raw,
                source: .init(
                    kind: raw == "codex-1" ? .codexSystem : .codexManaged,
                    id: raw == "codex-1" ? "live" : "11111111-2222-4333-8444-555555555555"))
        }
        try mappings.append(AccountMapping(
            accountKey: #require(AccountKey(rawValue: "claude-1")),
            provider: .claude,
            label: "Claude fixture",
            source: .init(kind: .claudeSwap, id: "1")))
        mappings[0].status = status
        mappings[0].expiresAt = expiresAt
        var policy = AccountPolicy.default
        policy.providers[.codex] = ProviderPolicy(floor: floor, bindingWindows: [.session, .weekly])
        let config = AgentBarConfig(accounts: mappings, accountPolicy: policy)
        let configURL = root.appendingPathComponent("config.json")
        try AgentBarJSON.encoder().encode(config).write(to: configURL)
        try AgentBarConfigFile(url: configURL).update {
            $0["version"] = Data("1".utf8)
            $0["providers"] = Data("[]".utf8)
        }
        let usage = AccountGuardUsage(mappings: mappings)
        self.usage = usage
        self.runtime = try AgentBarCLIRuntime.make(
            paths: AgentBarStatePaths(root: root.appendingPathComponent("state")),
            homes: AgentBarHomes(baseEnvironment: [:], userHome: root),
            configURL: configURL,
            usage: usage,
            clock: AccountGuardClock(),
            inUse: NoInUseProcesses())
    }

    func tearDown() { try? FileManager.default.removeItem(at: self.root) }

    static func values(_ arguments: [String]) throws -> ParsedValues {
        try Program(descriptors: CodexBarCLI.commandDescriptors()).resolve(
            argv: ["guard", "--provider", "codex", "--json"] + arguments).parsedValues
    }
}

private struct AccountGuardClock: AgentBarClock {
    func now() -> Date { Date(timeIntervalSince1970: 1_800_000_000) }
}

private actor AccountGuardUsage: UsageSource {
    let mappings: [AccountMapping]
    var remaining: Double? = 0
    var credentialState: CredentialState = .ok
    private(set) var calls = 0
    private var resetOffset: TimeInterval = 3600

    init(mappings: [AccountMapping]) { self.mappings = mappings }
    func setRemaining(_ remaining: Double?) { self.remaining = remaining }
    func setCredentialState(_ state: CredentialState) { self.credentialState = state }
    func rollOverWindow() { self.resetOffset += 3600 }

    func observations() async throws -> [AccountUsageObservation] {
        self.calls += 1
        return self.mappings.map { mapping in
            let remaining = mapping.accountKey.rawValue == "codex-1" ? self.remaining : 61
            return AccountUsageObservation(
                ref: mapping.ref,
                credentialState: self.credentialState,
                windows: [
                    WindowSample(kind: .session, usedPercent: 20, resetsAt: nil, windowMinutes: 300),
                    WindowSample(
                        kind: .weekly,
                        usedPercent: remaining.map { 100 - $0 },
                        resetsAt: AccountGuardClock().now().addingTimeInterval(self.resetOffset),
                        windowMinutes: 10080),
                ].filter { remaining != nil || $0.kind != .session },
                measuredAt: AccountGuardClock().now())
        }
    }
}
