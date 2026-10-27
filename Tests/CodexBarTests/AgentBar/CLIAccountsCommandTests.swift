import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIAccountsCommandTests {
    @Test(arguments: ["status", "recommend"])
    func `account commands expose spending credits in JSON and text`(_ command: String) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let usage = CreditsCommandUsage(now: fixture.now)
        let runtime = try fixture.runtime(usage: usage)
        _ = try await runtime.service.usage()
        await usage.spend()
        let args = [command] + (command == "recommend" ? ["--current", "codex-1"] : [])
        let request = try Self.request(args)
        let json = try await CodexBarCLI.accountsOutput(
            request: request,
            runtime: runtime,
            output: CLIOutputPreferences(format: .json, jsonOnly: false, pretty: false))
        #expect(json.contains("\"reason\":\"credits\""))
        let text = try await CodexBarCLI.accountsOutput(
            request: request, runtime: runtime, output: CLIOutputPreferences.from(argv: []))
        #expect(text.contains("spending credits"))
    }

    @Test(arguments: [false, true])
    func `account management JSON errors redact identity in the legacy payload envelope`(pretty: Bool) throws {
        let message = "fixture.person@example.test at /Users/fixture-user/project with Bearer fixture-secret"
        let preferences = CLIOutputPreferences(format: .json, jsonOnly: false, pretty: pretty)
        let output = CodexBarCLI.accountManagementError(
            code: .usage, message: message, output: preferences, kind: .args)
        #expect(output.exitCode == 64)
        #expect(output.stderr.isEmpty)
        #expect(output.stdout.contains("\n") == pretty)
        let rows = try #require(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [[String: Any]])
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row["provider"] as? String == "cli")
        #expect(row["source"] as? String == "cli")
        let error = try #require(row["error"] as? [String: Any])
        #expect(error["code"] as? Int == 64)
        #expect(error["kind"] as? String == "args")
        #expect(error["message"] as? String == "[redacted-email] at ~/project with [redacted-token]")
        let legacyJSON = try #require(CodexBarCLI.makeCLIErrorPayload(
            message: message, code: .usage, kind: .args, pretty: pretty))
        let legacy = try #require(
            JSONSerialization.jsonObject(with: Data(legacyJSON.utf8)) as? [[String: Any]])
        let legacyRow = try #require(legacy.first)
        #expect(Set(row.keys) == Set(legacyRow.keys))
        #expect(Set(error.keys) == ["code", "kind", "message"])
        #expect(!output.stdout.contains("fixture.person@example.test"))
        #expect(!output.stdout.contains("fixture-secret"))
    }

    @Test
    func `account management error text and suppressed errors retain their existing behavior`() {
        let message = "fixture.person@example.test at /Users/fixture-user/project"
        let preferences = CLIOutputPreferences.from(argv: [])
        let output = CodexBarCLI.accountManagementError(
            code: .temporaryFailure, message: message, output: preferences)
        #expect(output.exitCode == 75)
        #expect(output.stdout.isEmpty)
        #expect(output.stderr == message)
        let success = CodexBarCLI.accountManagementError(code: .success, message: message, output: preferences)
        #expect(success.exitCode == 0)
        #expect(success.stdout.isEmpty)
        #expect(success.stderr.isEmpty)
        let missing = CodexBarCLI.accountManagementError(code: .failure, message: nil, output: preferences)
        #expect(missing.exitCode == 1)
        #expect(missing.stdout.isEmpty)
        #expect(missing.stderr.isEmpty)
    }

    @Test
    func `accounts defaults to list and parses read and mapping flags`() throws {
        let program = Program(descriptors: CodexBarCLI.commandDescriptors())
        let list = try program.resolve(argv: ["accounts", "--json", "--cached"])
        #expect(list.path == ["accounts", "list"])
        let request = try AccountsCommandRequest(path: list.path, values: list.parsedValues)
        #expect(request.cached)
        #expect(!request.apply)
        #expect(CLIOutputPreferences.from(values: list.parsedValues).format == .json)
        let recommend = try Self.request([
            "recommend", "--role", "executor", "--agent", "fixture-agent", "--current", "codex-1",
        ])
        #expect(recommend.role == .executor)
        #expect(recommend.agentID?.rawValue == "fixture-agent")
        #expect(recommend.current?.rawValue == "codex-1")
        let map = try Self.request(["map", "--key", "claude-2", "--account", "claude-swap:2", "--apply"])
        #expect(map.apply)
        #expect(CodexBarCLI.accountsHelp(version: "fixture").contains("--cached"))
        #expect(CodexBarCLI.rootHelp(version: "fixture")
            .contains("accounts <list|status|chain|recommend|map|annotate|switch>"))
    }

    @Test(arguments: [
        ["recommend", "--role", "invalid"],
        ["status", "--provider", "invalid"],
        ["recommend", "--current", "Bad Key"],
        ["recommend", "--agent", "bad/id"],
        ["list", "--format", "sh"],
        ["map", "--key", "codex-2"],
        ["map", "--key", "Bad Key", "--account", "claude-swap:2"],
        ["recommend", "--provider", "codex"],
        ["status", "--current", "codex-1"],
        ["list", "--role", "executor"],
    ])
    func `invalid and inapplicable arguments fail before runtime creation`(_ arguments: [String]) throws {
        #expect(throws: (any Error).self) { try Self.request(arguments) }
    }

    @Test
    func `list JSON is exactly the account index document without private upstream fields`() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let data = try await fixture.run(["list"])
        let document = try AgentBarJSON.decoder().decode(AccountsDocument.self, from: data)
        #expect(document.schemaVersion == 1)
        #expect(document.machine.rawValue == "fixture-mac")
        #expect(document.accounts.map(\.accountKey?.rawValue) == ["codex-1", "codex-2", "grok-1", "opencodego"])
        #expect(document.accounts.first?.isActive == true)
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(root.keys) == ["schemaVersion", "machine", "accounts"])
        let rows = try #require(root["accounts"] as? [[String: Any]])
        #expect(try Set(#require(rows.first).keys) == [
            "accountKey", "accountId", "provider", "label", "isActive", "credentialState", "canSwitchTo",
            "status", "expiresAt", "note",
        ])
        let text = try #require(String(bytes: data, encoding: .utf8))
        #expect(!text.contains(fixture.root.path))
        #expect(!text.contains("@"))
        #expect(!text.contains("secret"))
    }

    @Test
    func `account JSON redacts mapping labels while text output preserves them`() async throws {
        let label = "fixture.person@example.test at /Users/fixture-user/project"
        let fixture = try Fixture(label: label)
        defer { fixture.remove() }
        let data = try await fixture.run(["list", "--pretty"])
        let document = try AgentBarJSON.decoder().decode(AccountsDocument.self, from: data)
        #expect(document.accounts.first?.label == "[redacted-email] at ~/project")
        #expect(document.accounts.first?.accountId == "codex-managed:00000000-0000-4000-8000-000000000001")
        let output = try await CodexBarCLI.accountsOutput(
            request: Self.request(["list"]), runtime: fixture.runtime(), output: .from(argv: []))
        #expect(output.contains(label))
        #expect(try AgentBarConfigFile.load(url: fixture.configURL).config.accounts.first?.label == label)
    }

    @Test
    func `status JSON preserves policy windows timestamps and provider filtering`() async throws {
        let fixture = try Fixture(policy: AccountPolicy(selection: .priority, switchFloorPercent: 25))
        defer { fixture.remove() }
        let data = try await fixture.run(["status", "--role", "executor", "--provider", "codex"])
        let document = try AgentBarJSON.decoder().decode(UsageDocument.self, from: data)
        #expect(document.generatedAt == fixture.now)
        #expect(document.role == .executor)
        #expect(!document.roleDefaulted)
        #expect(document.accounts.count == 2)
        #expect(document.accounts.allSatisfy { $0.provider == .codex })
        let first = try #require(document.accounts.first)
        #expect(first.windows[.session]?.remainingPercent == 22)
        #expect(first.windows[.weekly]?.remainingPercent == 61)
        #expect(first.remainingPercentBinding == 22)
        #expect(first.floorPercent == 25)
        #expect(first.atOrBelowFloor)
        #expect(!first.allowedNow)
        #expect(first.reason == .atFloor)
        #expect(first.measuredAt == fixture.now)
    }

    @Test
    func `recommend reproduces the executor worked example`() async throws {
        let fixture = try Fixture(policy: AccountPolicy(selection: .priority, switchFloorPercent: 25))
        defer { fixture.remove() }
        let data = try await fixture.run(["recommend", "--role", "executor", "--current", "codex-1"])
        let document = try AgentBarJSON.decoder().decode(RecommendationDocument.self, from: data)
        #expect(document.recommendedNext.action == .switchAccount)
        #expect(document.recommendedNext.accountKey?.rawValue == "codex-2")
        #expect(document.recommendedNext.urgency == .now)
        #expect(!document.recommendedNext.handoffRequired)
        #expect(document.fallbackChain.map(\.accountKey.rawValue) == ["codex-1", "codex-2", "grok-1", "opencodego"])
    }

    @Test
    func `recommend without current chooses first eligible tier and exposes balance scores`() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let data = try await fixture.run(["recommend", "--role", "executor"])
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["selection"] as? String == "balanced")
        let next = try #require(json["recommendedNext"] as? [String: Any])
        #expect(next["accountKey"] as? String == "codex-2")
        let rows = try #require(json["fallbackChain"] as? [[String: Any]])
        #expect(rows[0]["score"] as? Double == 7)
        #expect(rows[1]["score"] as? Double == 25)
        let text = try await CodexBarCLI.accountsOutput(
            request: Self.request(["recommend", "--role", "executor"]),
            runtime: fixture.runtime(),
            output: .from(argv: []))
        #expect(text.contains("Account"))
        #expect(text.contains("Score"))
        #expect(text.contains("balanced: codex-2 25 > codex-1 7"))
    }

    @Test
    func `recommend text labels persisted hysteresis as cooldown while JSON retains its raw value`() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let account = try #require(AccountKey(rawValue: "codex-1"))
        let store = FileFloorLatchStore(fileURL: fixture.paths.latches)
        await store.save([account: FloorLatch(
            accountKey: account,
            window: .session,
            releaseAt: fixture.now.addingTimeInterval(3600),
            latchedAt: fixture.now)])
        let data = try await fixture.run(["recommend", "--role", "executor"])
        let document = try AgentBarJSON.decoder().decode(RecommendationDocument.self, from: data)
        #expect(document.fallbackChain.first?.reason == .hysteresis)
        let text = try await CodexBarCLI.accountsOutput(
            request: Self.request(["recommend", "--role", "executor"]),
            runtime: fixture.runtime(),
            output: .from(argv: []))
        #expect(text.contains("cooldown"))
        #expect(!text.contains("hysteresis"))
    }

    @Test
    func `recommend uses persisted current and refreshes only the registered heartbeat`() async throws {
        let fixture = try Fixture(policy: AccountPolicy(selection: .priority, switchFloorPercent: 25))
        defer { fixture.remove() }
        let first = try fixture.runtime()
        let registered = try await first.service.register(RegisterAgentRequest(
            name: "Worker 2",
            origin: "Fixture",
            role: .executor,
            executor: ModelSlotRequest(model: "fixture-model", provider: .codex),
            id: "worker-2",
            currentTask: "Keep this task",
            current: CurrentAccountRequest(provider: .codex, accountKey: "codex-1")))
        let now = fixture.now.addingTimeInterval(60)
        let second = try fixture.runtime(clock: FixtureClock(date: now))
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(argv: ["accounts", "recommend", "--agent", "worker-2", "--json"])
        let output = try await CodexBarCLI.accountsOutput(
            request: AccountsCommandRequest(path: invocation.path, values: invocation.parsedValues),
            runtime: second,
            output: CLIOutputPreferences.from(values: invocation.parsedValues))
        let document = try AgentBarJSON.decoder().decode(RecommendationDocument.self, from: Data(output.utf8))
        #expect(document.recommendedNext.action == .switchAccount)
        #expect(document.recommendedNext.accountKey?.rawValue == "codex-2")
        #expect(document.recommendedNext.urgency == .now)
        let updated = try #require(try await first.registry.agent(registered.id))
        #expect(updated.lastHeartbeat == now)
        #expect(updated.current?.accountKey?.rawValue == "codex-1")
        #expect(updated.currentTask == "Keep this task")
        #expect(updated.executor == ModelSlot(model: "fixture-model", provider: .codex))
        #expect(updated.registeredAt == registered.registeredAt)
    }

    @Test
    func `runtime reports recovered registry exactly once without exposing paths`() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let runtime = try fixture.runtime()
        _ = try await runtime.service.register(RegisterAgentRequest(
            name: "Worker", origin: "Fixture", role: .executor, executor: nil, id: "worker"))
        try Data("invalid registry JSON".utf8).write(to: fixture.paths.agentRegistry)
        let buffer = CLIStderrBuffer()
        try await CodexBarCLI.$stderrBuffer.withValue(buffer) {
            () async throws in
            #expect(try await runtime.registry.list(includeStale: true).isEmpty)
            #expect(try await runtime.registry.list(includeStale: true).isEmpty)
        }
        #expect(buffer.contents == "Agent Bar warning: registry-recovered (0 unreadable agent record(s) "
            + "quarantined; affected agents must re-register)\n")
        #expect(buffer.contents.split(separator: "\n").count == 1)
        #expect(!buffer.contents.contains(fixture.root.path))
    }

    @Test
    func `chain JSON contains one requested role or every role`() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let one = try await AgentBarJSON.decoder().decode(
            ChainDocument.self, from: fixture.run(["chain", "--role", "executor"]))
        #expect(one.role == .executor)
        #expect(one.fallbackChain?.map(\.accountKey.rawValue) == ["codex-1", "codex-2", "grok-1", "opencodego"])
        #expect(one.fallbackChains == nil)
        let all = try await AgentBarJSON.decoder().decode(ChainDocument.self, from: fixture.run(["chain"]))
        #expect(all.role == nil)
        #expect(Set(all.fallbackChains?.keys.map(\.rawValue) ?? []) == Set(AgentRole.allCases.map(\.rawValue)))
    }

    @Test
    func `map previews without writes then applies preserving providers and unrelated exact values`() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let before = try Data(contentsOf: fixture.configURL)
        let arguments = ["map", "--key", "claude-2", "--account", "claude-swap:2", "--label", "Claude 2"]
        let preview = try await AgentBarJSON.decoder().decode(AccountMapping.self, from: fixture.run(arguments))
        #expect(preview.accountKey.rawValue == "claude-2")
        #expect(preview.provider == .claude)
        #expect(preview.source.id == "2")
        #expect(try Data(contentsOf: fixture.configURL) == before)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.root.path))
        _ = try await fixture.run(arguments + ["--apply"])
        let saved = try String(contentsOf: fixture.configURL, encoding: .utf8)
        #expect(saved.contains(#"[{"id":"opencodego","apiKey":"fixture-secret","enabled":true}]"#))
        #expect(saved.contains(#"{"number":1.000000000000000001,"nested":[true,null]}"#))
        let config = try AgentBarConfigFile.load(url: fixture.configURL).config
        #expect(config.accounts.count == 5)
        #expect(config.accounts.last?.label == "Claude 2")
    }

    @Test
    func `mapping apply reloads the account array and rejects duplicate sources`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = AgentBarConfigFile(url: fixture.configURL)
        let request = try Self.request(["map", "--key", "claude-2", "--account", "claude-swap:2"])
        let planned = try request.mapping(in: file)
        let concurrent = try Self.request(["map", "--key", "claude-1", "--account", "claude-swap:1"])
        try concurrent.apply(concurrent.mapping(in: file), to: file)
        try request.apply(planned, to: file)
        #expect(try file.load().config.accounts.count == 6)
        let duplicate = try Self.request(["map", "--key", "another-key", "--account", "claude-swap:2"])
        #expect(throws: AccountsCommandError.duplicateMapping) { try duplicate.mapping(in: file) }
    }

    @Test(arguments: ["claude-swap:0", "codex-managed:email@example.com", "codex-system:other", "token-account:bad"])
    func `map rejects invalid identities without changing config`(_ account: String) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let before = try Data(contentsOf: fixture.configURL)
        let request = try Self.request(["map", "--key", "new-key", "--account", account])
        #expect(throws: AccountsCommandError.invalidAccount) {
            try request.mapping(in: AgentBarConfigFile(url: fixture.configURL))
        }
        #expect(try Data(contentsOf: fixture.configURL) == before)
    }

    @Test
    func `production runtime is unavailable in test processes`() {
        #expect(throws: AgentBarStatePathsError.testContext) { try AgentBarCLIRuntime.production(cached: true) }
    }

    @Test
    func `map canonicalizes UUIDs and rejects a duplicate with different casing`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = AgentBarConfigFile(url: fixture.configURL)
        let id = "ABCDEF12-0000-4000-8000-ABCDEF123456"
        let request = try Self.request(["map", "--key", "codex-3", "--account", "codex-managed:\(id)"])
        let mapping = try request.mapping(in: file)
        #expect(mapping.source.id == id.lowercased())
        try request.apply(mapping, to: file)
        let duplicate = try Self.request([
            "map", "--key", "codex-4", "--account", "codex-managed:\(id.lowercased())",
        ])
        #expect(throws: AccountsCommandError.duplicateMapping) { try duplicate.mapping(in: file) }
    }

    @Test
    func `map resolves token provider from injected config without exposing its token`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = AgentBarConfigFile(url: fixture.configURL)
        let id = UUID()
        let token = ProviderTokenAccount(
            id: id, label: "private@example.com", token: "fixture-secret", addedAt: 0, lastUsed: nil)
        let provider = ProviderConfig(
            id: .opencodego,
            tokenAccounts: ProviderTokenAccountData(version: 1, accounts: [token], activeIndex: 0))
        try file.update { $0["providers"] = try JSONEncoder().encode([provider]) }
        let request = try Self.request(["map", "--key", "opencodego", "--account", "token-account:\(id.uuidString)"])
        let mapping = try request.mapping(in: file)
        #expect(mapping.provider == .opencodego)
        #expect(mapping.ref.opaqueID == id.uuidString.lowercased())
        let json = try #require(String(bytes: AgentBarJSON.encoder().encode(mapping), encoding: .utf8))
        #expect(!json.contains("fixture-secret"))
        #expect(!json.contains("private@example.com"))
    }

    private static func request(_ arguments: [String]) throws -> AccountsCommandRequest {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(argv: ["accounts"] + arguments)
        return try AccountsCommandRequest(path: invocation.path, values: invocation.parsedValues)
    }
}

private struct Fixture {
    let root: URL
    let configURL: URL
    let paths: AgentBarStatePaths
    let now = Date(timeIntervalSince1970: 1_792_842_000)

    init(label: String? = nil, policy: AccountPolicy = .default) throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.configURL = self.root.appendingPathComponent("config.json")
        self.paths = AgentBarStatePaths(root: self.root.appendingPathComponent("state"))
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        let mappings = zip(Self.keys, Self.refs).map { key, ref in
            AccountMapping(
                accountKey: AccountKey(rawValue: key)!,
                provider: ref.provider,
                label: label ?? key,
                source: AccountSourceRef(kind: ref.source, id: ref.opaqueID))
        }
        let config = AgentBarConfig(
            machine: MachineConfig(id: MachineID(rawValue: "fixture-mac")!),
            accounts: mappings,
            accountPolicy: policy)
        try AgentBarJSON.encoder().encode(config).write(to: self.configURL)
        try AgentBarConfigFile(url: self.configURL).update {
            $0["version"] = Data("1".utf8)
            $0["providers"] = Data(#"[{"id":"opencodego","apiKey":"fixture-secret","enabled":true}]"#.utf8)
            $0["unrelated"] = Data(#"{"number":1.000000000000000001,"nested":[true,null]}"#.utf8)
        }
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }

    func run(_ arguments: [String]) async throws -> Data {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(argv: ["accounts"] + arguments + ["--json"])
        let runtime = try self.runtime()
        let output = try await CodexBarCLI.accountsOutput(
            request: AccountsCommandRequest(path: invocation.path, values: invocation.parsedValues),
            runtime: runtime,
            output: CLIOutputPreferences.from(values: invocation.parsedValues))
        return Data(output.utf8)
    }

    func runtime(clock: (any AgentBarClock)? = nil, usage: (any UsageSource)? = nil) throws -> AgentBarCLIRuntime {
        try AgentBarCLIRuntime.make(
            paths: self.paths,
            homes: AgentBarHomes(baseEnvironment: ["HOME": self.root.path], userHome: self.root),
            configURL: self.configURL,
            usage: usage ?? FixtureUsage(rows: self.observations),
            clock: clock ?? FixtureClock(date: self.now),
            inUse: NoInUseProcesses())
    }

    private var observations: [AccountUsageObservation] {
        let windows: [[(QuotaWindowKind, Double)]] = [
            [(.session, 78), (.weekly, 39)], [(.session, 36), (.weekly, 60)],
            [(.credits, 20)], [(.session, 9), (.weekly, 30), (.monthly, 12)],
        ]
        return zip(Self.refs, windows).enumerated().map { index, entry in
            AccountUsageObservation(
                ref: entry.0,
                isActive: index == 0,
                canSwitchTo: true,
                credentialState: .ok,
                windows: entry.1.map { WindowSample(
                    kind: $0.0,
                    usedPercent: $0.1,
                    resetsAt: self.now.addingTimeInterval(3600),
                    windowMinutes: 300) },
                measuredAt: self.now)
        }
    }

    private static let keys = ["codex-1", "codex-2", "grok-1", "opencodego"]
    private static let refs = [
        AccountRef(provider: .codex, source: .codexManaged, opaqueID: "00000000-0000-4000-8000-000000000001"),
        AccountRef(provider: .codex, source: .codexManaged, opaqueID: "00000000-0000-4000-8000-000000000002"),
        AccountRef(provider: .grok, source: .grokSystem, opaqueID: "live"),
        AccountRef(provider: .opencodego, source: .opencodegoAmbient, opaqueID: "default"),
    ]
}

private struct FixtureUsage: UsageSource {
    let rows: [AccountUsageObservation]
    func observations() async throws -> [AccountUsageObservation] { self.rows }
}

private struct FixtureClock: AgentBarClock {
    let date: Date
    func now() -> Date { self.date }
}

private actor CreditsCommandUsage: UsageSource {
    let now: Date
    var spent = false

    init(now: Date) { self.now = now }
    func spend() { self.spent = true }

    func observations() throws -> [AccountUsageObservation] {
        let base = AccountUsageObservation(
            ref: AccountRef(
                provider: .codex,
                source: .codexManaged,
                opaqueID: "00000000-0000-4000-8000-000000000001"),
            canSwitchTo: true,
            credentialState: .ok,
            windows: [WindowSample(
                kind: .session,
                usedPercent: 20,
                resetsAt: self.now.addingTimeInterval(3600),
                windowMinutes: 300)],
            measuredAt: self.now.addingTimeInterval(self.spent ? 1 : 0))
        var json = try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(base))
            as? [String: Any])
        json["credits"] = ["balance": self.spent ? 90 : 100]
        return try [AgentBarJSON.decoder().decode(
            AccountUsageObservation.self, from: JSONSerialization.data(withJSONObject: json))]
    }
}
