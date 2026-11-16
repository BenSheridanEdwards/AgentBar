import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

@Suite(.serialized, CodexCredentialFixtures())
@MainActor
struct SwitchPostCheckFlowTests {
    @Test
    func `status detects a reverted machine switch across runtimes and audits it only once`() async throws {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        try await fixture.promote()
        try fixture.previousData.write(to: fixture.container.liveHomeURL.appendingPathComponent("auth.json"))

        let early = try await fixture.status(json: true)
        #expect(!early.contains("switch-reverted"))
        fixture.clock.advance(by: 601)
        let json = try await fixture.status(json: true)
        let document = try AgentBarJSON.decoder().decode(UsageDocument.self, from: Data(json.utf8))
        #expect(document.warnings?.contains(PolicyWarning("switch-reverted")) == true)
        #expect(try await fixture.status(json: false).contains("switch-reverted"))

        let records = try fixture.auditRecords()
        #expect(records.count == 2)
        #expect(records[0].applied)
        #expect(records[0].result == .ok)
        #expect(records[1].action == .postCheck)
        #expect(records[1].result == .reverted)
        #expect(records[1].from?.rawValue == "codex-1")
        #expect(records[1].to?.rawValue == "codex-2")
        #expect(!records[1].applied)
        let text = try String(contentsOf: fixture.paths.audit, encoding: .utf8)
        #expect(!text.contains("@"))
        #expect(!text.contains(fixture.container.rootURL.path))
        #expect(!text.contains("sk-"))
    }

    @Test
    func `status clears a persisted post check when the promoted account remains live`() async throws {
        let fixture = try Fixture()
        defer { fixture.container.tearDown() }
        try await fixture.promote()
        fixture.clock.advance(by: 601)

        let output = try await fixture.status(json: true)
        #expect(!output.contains("switch-reverted"))
        #expect(!output.contains("switch-diverged"))
        #expect(await FilePostCheckStore(fileURL: fixture.paths.postChecks).load().isEmpty)
        #expect(try fixture.auditRecords().count == 1)
    }
}

@MainActor
private struct Fixture {
    let container: CodexAccountPromotionTestContainer
    let paths: AgentBarStatePaths
    let configURL: URL
    let previousData: Data
    let targetData: Data
    let mappings: [AccountMapping]
    let clock = MutableClock()

    init() throws {
        self.container = try CodexAccountPromotionTestContainer(
            suiteName: "agentbar-post-check-\(UUID().uuidString)",
            liveHomeName: ".codex")
        self.paths = AgentBarStatePaths(root: self.container.rootURL)
        self.configURL = self.container.rootURL.appendingPathComponent("config.json")
        self.previousData = try self.container.writeLiveOAuthAuthFile(
            email: "original@example.com", accountID: "acct-original")
        let original = try self.container.createManagedAccount(
            persistedEmail: "original@example.com", authAccountID: "acct-original")
        let target = try self.container.createManagedAccount(
            persistedEmail: "target@example.com", authAccountID: "acct-target")
        self.targetData = try self.container.managedAuthData(for: target)
        try self.container.persistAccounts([original, target])
        self.mappings = zip(["codex-1", "codex-2"], [original, target]).map { key, account in
            AccountMapping(
                accountKey: AccountKey(rawValue: key)!,
                provider: .codex,
                label: key,
                source: AccountSourceRef(kind: .codexManaged, id: account.id.uuidString))
        }
        let config = AgentBarConfig(
            machine: MachineConfig(id: MachineID(rawValue: "fixture-mac")!), accounts: self.mappings)
        try AgentBarJSON.encoder().encode(config).write(to: self.configURL)
        try AgentBarConfigFile(url: self.configURL).update {
            $0["version"] = Data("1".utf8)
            $0["providers"] = Data("[]".utf8)
        }
    }

    func runtime() throws -> AgentBarCLIRuntime {
        try AgentBarCLIRuntime.make(
            paths: self.paths,
            homes: AgentBarHomes(
                baseEnvironment: [
                    "HOME": self.container.rootURL.path,
                    "CODEX_HOME": self.container.liveHomeURL.path,
                    "GROK_HOME": self.container.rootURL.appendingPathComponent("grok-home").path,
                ],
                userHome: self.container.rootURL),
            configURL: self.configURL,
            usage: FixtureUsage(mappings: self.mappings, clock: self.clock),
            clock: self.clock,
            inUse: NoInUseProcesses())
    }

    func promote() async throws {
        let runtime = try self.runtime()
        let result = try await runtime.service.switchAccount(
            SwitchRequest(agentId: "fixture-agent", target: "codex-2", scope: .machine, apply: true),
            current: AccountKey(rawValue: "codex-1")!)
        #expect(result.applied)
        #expect(result.refusal == nil)
        #expect(try self.container.liveAuthData() == self.targetData)
        let checks = await FilePostCheckStore(fileURL: self.paths.postChecks).load()
        #expect(checks.count == 1)
        #expect(checks.first?.previous?.rawValue == "codex-1")
        #expect(checks.first?.expected.rawValue == "codex-2")
    }

    func status(json: Bool) async throws -> String {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["accounts", "status"] + (json ? ["--json"] : []))
        return try await CodexBarCLI.accountsOutput(
            request: AccountsCommandRequest(path: invocation.path, values: invocation.parsedValues),
            runtime: self.runtime(),
            output: CLIOutputPreferences.from(values: invocation.parsedValues))
    }

    func auditRecords() throws -> [SwitchAuditRecord] {
        try String(contentsOf: self.paths.audit, encoding: .utf8).split(separator: "\n").map {
            try AgentBarJSON.decoder().decode(SwitchAuditRecord.self, from: Data($0.utf8))
        }
    }
}

private struct FixtureUsage: UsageSource {
    let mappings: [AccountMapping]
    let clock: MutableClock

    func observations() async throws -> [AccountUsageObservation] {
        self.mappings.map {
            AccountUsageObservation(
                ref: $0.ref,
                isActive: false,
                canSwitchTo: true,
                credentialState: .ok,
                windows: [.session, .weekly].map {
                    WindowSample(kind: $0, usedPercent: 20, resetsAt: nil, windowMinutes: 300)
                },
                measuredAt: self.clock.now())
        }
    }
}

private final class MutableClock: AgentBarClock, @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_792_842_000)

    func now() -> Date { self.lock.withLock { self.date } }
    func advance(by seconds: TimeInterval) { self.lock.withLock { self.date.addTimeInterval(seconds) } }
}
