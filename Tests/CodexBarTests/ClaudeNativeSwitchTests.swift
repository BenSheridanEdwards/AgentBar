import AgentBarBridge
import CodexBarCore
import Foundation
import Testing
@testable import AgentBarKit

struct ClaudeNativeSwitchTests {
    @Test(arguments: 0..<16)
    func `explicit recommended dry run applied and forced Claude switches refuse before side effects`(
        mode: Int) async throws
    {
        let apply = mode & 1 != 0
        let force = mode & 2 != 0
        let recommended = mode & 4 != 0
        let mappings = ClaudeNativeAccountBindingTests.mappings
        let clock = ClaudeNativeSwitchClock()
        let registry = try InMemoryAgentRegistryStore(
            machine: #require(.init(rawValue: "fixture")),
            policy: .init(),
            clock: clock)
        let leases = ClaudeNativeRecordingLeases()
        let audit = InMemorySwitchAuditLog()
        let checks = InMemoryPostCheckStore()
        let service = AgentBarService(config: .init(accounts: mappings), dependencies: .init(
            usage: ClaudeNativeSwitchUsage(mappings: mappings),
            registry: registry,
            clock: clock,
            leases: leases,
            audit: audit,
            postChecks: checks))
        let result = try await service.switchAccount(.init(
            agentId: "fixture-agent",
            target: recommended ? "recommended" : "claude-2",
            role: .planner,
            scope: mode & 8 != 0 ? .agent : .machine,
            apply: apply,
            overrideFloor: force,
            reason: force ? "fixture" : nil,
            allowInUse: force))
        #expect(result.refusal?.code == .manualLoginRequired)
        #expect(result.refusal?.code.exitCode == 69)
        #expect(result.refusal?.code.httpStatus == 422)
        #expect(!result.applied)
        #expect(await leases.reads == 0)
        #expect(await leases.mutations == 0)
        #expect(await audit.records.isEmpty)
        #expect(await checks.load().isEmpty)
        #expect(try await registry.list(includeStale: true).isEmpty)
    }

    @Test func `direct adapter refuses even when legacy settings enable switching`() async throws {
        var config = ProviderConfig(id: .claude)
        config.claudeSwapEnabled = true
        config.claudeSwapExecutablePath = "/fixture/never-execute"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let adapter = ClaudeSwapSwitcher(
            config: config,
            homes: .init(baseEnvironment: ["HOME": root.path], userHome: root))
        let key = try #require(AccountKey(rawValue: "claude-2"))
        let plan = try SwitchPlan(
            agentID: #require(.init(rawValue: "fixture-agent")),
            from: nil,
            to: key,
            provider: .claude,
            targetRef: .init(provider: .claude, source: .claudeSwap, opaqueID: "2"),
            scope: .machine,
            scopeSource: .default,
            handoffRequired: false,
            allowInUse: false,
            overrideFloor: false,
            reason: nil,
            targetRemainingBinding: 80,
            floorPercent: 25,
            warnings: [])
        do {
            _ = try await adapter.perform(plan)
            Issue.record("Direct Claude activation must be refused")
        } catch { #expect(error.code == .manualLoginRequired) }
    }

    @Test func `planner refuses before quota or credential eligibility checks`() throws {
        let mapping = ClaudeNativeAccountBindingTests.mappings[1]
        let accounts = AccountInventoryBuilder.build(mappings: [mapping], observations: [])
        let policy = AccountPolicy.default
        let outcome = AccountPolicyEngine(policy: policy).recommend(.init(
            accounts: accounts,
            now: ClaudeNativeSwitchClock().now()))
        let intent = try SwitchIntent(
            agentID: #require(.init(rawValue: "fixture-agent")),
            target: .account(mapping.accountKey))
        switch SwitchPlanner.plan(intent, outcome: outcome, policy: policy) {
        case let .failure(refusal): #expect(refusal.code == .manualLoginRequired)
        case .success: Issue.record("Claude cannot be switched")
        }
    }
}

struct ClaudeNativeSwitchClock: AgentBarClock {
    func now() -> Date { Date(timeIntervalSince1970: 1_900_000_000) }
}

private struct ClaudeNativeSwitchUsage: UsageSource {
    let mappings: [AccountMapping]
    func observations() -> [AccountUsageObservation] {
        self.mappings.map {
            .init(
                ref: $0.ref,
                isActive: $0.source.id == "2",
                canSwitchTo: true,
                credentialState: .ok,
                windows: [
                    .init(kind: .session, usedPercent: 20, resetsAt: nil, windowMinutes: 300),
                    .init(kind: .weekly, usedPercent: 20, resetsAt: nil, windowMinutes: 10080),
                ],
                measuredAt: ClaudeNativeSwitchClock().now())
        }
    }
}

private actor ClaudeNativeRecordingLeases: LeaseStoring {
    private(set) var reads = 0
    private(set) var mutations = 0
    private var stored: [Lease] = []
    func leases(now: Date) -> [Lease] { self.reads += 1; return self.stored }
    func readOnlyLeases(now: Date) -> [Lease] { LeaseLedger.live(self.stored, now: now) }
    func mutate<T: Sendable>(_ body: @Sendable ([Lease]) throws(SwitchRefusal) -> ([Lease], T)) throws(SwitchRefusal)
    -> T {
        self.mutations += 1
        let (next, result) = try body(self.stored)
        self.stored = next
        return result
    }
}

extension ClaudeNativeSwitchTests {
    @Test func `registered planner recommendation refuses before audit claims or implied heartbeat`() async throws {
        let clock = ClaudeNativeMutableSwitchClock()
        let registry = try InMemoryAgentRegistryStore(
            machine: #require(.init(rawValue: "fixture")),
            policy: .init(),
            clock: clock)
        let id = try #require(AgentID(rawValue: "fixture-agent"))
        let before = try await registry.register(.init(
            name: "Fixture planner",
            origin: "Fixture",
            role: .planner,
            id: id,
            planner: .init(
                model: "fixture-model",
                provider: .claude),
            current: .init(
                provider: .claude,
                accountKey: .init(rawValue: "claude-2"))))
        clock.advance()
        let leases = ClaudeNativeRecordingLeases()
        let audit = InMemorySwitchAuditLog()
        let mappings = ClaudeNativeAccountBindingTests.mappings
        let service = AgentBarService(config: .init(accounts: mappings), dependencies: .init(
            usage: ClaudeNativeSwitchUsage(mappings: mappings),
            registry: registry,
            clock: clock,
            leases: leases,
            audit: audit))
        let result = try await service.switchAccount(
            .init(agentId: id.rawValue, target: "recommended", apply: true),
            impliedHeartbeat: true)
        #expect(result.refusal?.code == .manualLoginRequired)
        #expect(await leases.reads == 0)
        #expect(await leases.mutations == 0)
        #expect(await audit.records.isEmpty)
        let after = await registry.agent(id)
        #expect(after?.lastHeartbeat == before.lastHeartbeat)
        #expect(after?.current == before.current)
    }
}

private final class ClaudeNativeMutableSwitchClock: AgentBarClock, @unchecked Sendable {
    private let value = ClaudeNativeFixtureBox(ClaudeNativeSwitchClock().now())
    func now() -> Date { self.value.read() }
    func advance() { self.value.update { $0 = $0.addingTimeInterval(1) } }
}

private struct ClaudeNativeClaimedCodex: ClaimSource {
    func claims(now: Date, caller: AgentID?) -> ClaimSnapshot {
        .init(
            counts: [AccountKey(rawValue: "codex-1")!: AccountPolicy.default.leases.maxClaimsPerAccount],
            heldByCaller: [])
    }
}

extension ClaudeNativeSwitchTests {
    @Test(arguments: [false, true])
    func `recommendation changes cannot run maintenance before a Claude refusal`(usageChanges: Bool) async throws {
        let codex = try AccountMapping(
            accountKey: #require(.init(rawValue: "codex-1")),
            provider: .codex,
            label: "Codex",
            source: .init(kind: .codexSystem, id: "live"))
        let mappings = [codex, ClaudeNativeAccountBindingTests.mappings[1]]
        var policy = AccountPolicy.default
        policy.roles[.planner] = .init(chain: .links(mappings.map { .account($0.accountKey) }))
        let clock = ClaudeNativeSwitchClock()
        let registry = try InMemoryAgentRegistryStore(
            machine: #require(.init(rawValue: "fixture")), policy: .init(), clock: clock)
        let leases = ClaudeNativeRecordingLeases()
        let audit = InMemorySwitchAuditLog()
        let check = PendingPostCheck(
            id: "fixture-check",
            provider: .codex,
            expected: codex.accountKey,
            previous: nil,
            dueAt: clock.now().addingTimeInterval(-2),
            expiresAt: clock.now().addingTimeInterval(-1))
        let checks = InMemoryPostCheckStore(checks: [check])
        let usage: any UsageSource = usageChanges ? ClaudeNativeMovingSwitchUsage(mappings: mappings)
            : ClaudeNativeSwitchUsage(mappings: mappings)
        let claims: any ClaimSource = usageChanges ? NoClaims() : ClaudeNativeClaimedCodex()
        let service = AgentBarService(config: .init(accounts: mappings, accountPolicy: policy), dependencies: .init(
            usage: usage,
            registry: registry,
            claims: claims,
            clock: clock,
            leases: leases,
            audit: audit,
            postChecks: checks))
        let result = try await service.switchAccount(.init(
            agentId: "fixture-agent", target: "recommended", role: .planner, apply: true))
        #expect(result.refusal?.code == .manualLoginRequired)
        #expect(await audit.records.isEmpty)
        #expect(await checks.load() == [check])
        #expect(await leases.mutations == 0)
        #expect(try await registry.list(includeStale: true).isEmpty)
    }
}

private actor ClaudeNativeMovingSwitchUsage: UsageSource {
    let mappings: [AccountMapping]
    var calls = 0
    init(mappings: [AccountMapping]) { self.mappings = mappings }
    func observations() -> [AccountUsageObservation] {
        self.calls += 1
        let rows = ClaudeNativeSwitchUsage(mappings: self.mappings).observations()
        return self.calls == 1 ? rows : rows.filter { $0.ref.provider == .claude }
    }
}

struct ClaudeNativeLeasePlanningTests {
    @Test func `read only lease planning never creates locks or recovers corrupt state`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let file = root.appendingPathComponent("leases.json")
        let original = Data("invalid fixture".utf8)
        try original.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let recoveries = ClaudeNativeFixtureBox(0)
        let store = FileLeaseStore(fileURL: file, onRecovery: { _ in recoveries.update { $0 += 1 } })
        await #expect(throws: (any Error).self) {
            try await store.readOnlyLeases(now: ClaudeNativeSwitchClock().now())
        }
        #expect(try Data(contentsOf: file) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["leases.json"])
        #expect(recoveries.read() == 0)
        let missing = FileLeaseStore(fileURL: root.appendingPathComponent("missing/leases.json"))
        _ = try? await missing.readOnlyLeases(now: ClaudeNativeSwitchClock().now())
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["leases.json"])
    }
}

struct ClaudeNativeRegistryPlanningTests {
    @Test func `read only registry planning preserves records and never recovers corrupt data`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let clock = ClaudeNativeSwitchClock()
        let machine = try #require(MachineID(rawValue: "fixture"))
        let id = try #require(AgentID(rawValue: "fixture-agent"))
        let memory = InMemoryAgentRegistryStore(machine: machine, policy: .init(), clock: clock)
        let record = try await memory.register(.init(
            name: "Fixture planner",
            origin: "Fixture",
            role: .planner,
            id: id,
            planner: .init(model: "fixture-model", provider: .claude)))
        let encodedRecord = try JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(record))
        let valid = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "kind": "agentbar.agent-registry", "revision": 0, "agents": [encodedRecord],
        ])
        let file = root.appendingPathComponent("registry.json")
        let recoveries = ClaudeNativeFixtureBox(0)
        let store = FileAgentRegistryStore(
            fileURL: file,
            machine: machine,
            policy: .init(),
            clock: clock,
            onRecovery: { _ in recoveries.update { $0 += 1 } })
        for (index, original) in [valid, Data("invalid fixture".utf8)].enumerated() {
            try original.write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            if index == 0 {
                let observed = try await store.readOnlyAgent(id)
                #expect(observed?.role == .planner)
                #expect(observed?.lastHeartbeat == record.lastHeartbeat)
            } else {
                await #expect(throws: RegistryError.self) { try await store.readOnlyAgent(id) }
            }
            #expect(try Data(contentsOf: file) == original)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["registry.json"])
            #expect(recoveries.read() == 0)
        }
    }
}
