import Foundation
import Testing
@testable import AgentBarKit

struct AccountInUseServiceTests {
    enum RecordState: CaseIterable, Sendable {
        case live, stale, processExited, foreign
    }

    @Test
    func `usage reports current and both slot accounts once per local agent`() async throws {
        let fixture = ServiceFixture()
        _ = try await fixture.service.register(RegisterAgentRequest(
            name: "Synthetic slot agent",
            origin: "Test runner",
            role: .executor,
            executor: ModelSlotRequest(model: "fixture-executor", provider: .codex, accountKey: "codex-1"),
            id: ServiceFixture.id.rawValue,
            planner: ModelSlotRequest(model: "fixture-planner", provider: .claude, accountKey: "claude-1"),
            current: CurrentAccountRequest(provider: .codex, accountKey: "codex-1")))
        let usage = try await fixture.service.usage()
        let expected = "\(Fixtures.mini.rawValue)/\(ServiceFixture.id.rawValue)"
        for rawKey in ["codex-1", "claude-1"] {
            let account = try #require(usage.accounts.first { $0.accountKey == key(rawKey) })
            #expect(account.inUseBy == [expected])
        }
        let unused = try #require(usage.accounts.first { $0.accountKey == key("codex-2") })
        #expect(unused.inUseBy.isEmpty)
    }

    @Test(arguments: [false, true])
    func `unmapped usage matches the current account identity instead of every missing key`(
        _ hasAccountID: Bool) async throws
    {
        let refs = ["third", "fourth"].map {
            AccountRef(provider: .codex, source: .codexManaged, opaqueID: $0)
        }
        let usage = StubUsageSource(Fixtures.observations + refs.map {
            AccountUsageObservation(ref: $0, measuredAt: Fixtures.now)
        })
        let fixture = ServiceFixture(usage: usage)
        _ = try await fixture.service.register(RegisterAgentRequest(
            name: "Synthetic current agent",
            origin: "Test runner",
            role: .executor,
            executor: nil,
            id: ServiceFixture.id.rawValue,
            current: CurrentAccountRequest(provider: .codex, accountId: hasAccountID ? refs[0].accountId : nil)))
        let document = try await fixture.service.usage()
        let expected = hasAccountID ? ["mini/\(ServiceFixture.id.rawValue)"] : []
        let current = try #require(document.accounts.first { $0.accountId == refs[0].accountId })
        let other = try #require(document.accounts.first { $0.accountId == refs[1].accountId })
        #expect(current.accountKey == nil)
        #expect(other.accountKey == nil)
        #expect(current.inUseBy == expected)
        #expect(other.inUseBy.isEmpty)
        let mappedUses = document.accounts.filter { $0.accountKey != nil }.flatMap(\.inUseBy)
        #expect(mappedUses.isEmpty)
    }

    @Test(arguments: RecordState.allCases)
    func `in use snapshots exclude stale exited and foreign slot records`(_ state: RecordState) throws {
        let clock = ManualClock()
        let snapshot = AgentBarService.Snapshot(
            config: Fixtures.standardConfig,
            accounts: Fixtures.workedInventory,
            claims: .none,
            latches: [:],
            now: clock.now(),
            engine: Fixtures.policyEngine())
        var record = try AgentRecord(
            id: #require(AgentID(rawValue: "other-agent")),
            registration: AgentRegistration(
                name: "Synthetic slot agent",
                origin: "Test runner",
                role: .executor,
                planner: ModelSlot(model: "fixture-planner", provider: .claude, accountKey: key("claude-1")),
                executor: ModelSlot(model: "fixture-executor", provider: .codex, accountKey: key("codex-1"))),
            machine: state == .foreign ? MachineID(rawValue: "studio")! : Fixtures.mini,
            now: state == .stale ? clock.now().addingTimeInterval(-600) : clock.now(),
            ttlSeconds: 600)
        if state == .processExited { record.processExited = true }
        let records = snapshot.localInUseRecords([record])
        #expect(records.count == (state == .live ? 1 : 0))
        let expected = state == .live ? ["mini/other-agent"] : []
        for rawKey in ["codex-1", "claude-1"] {
            let account = try #require(snapshot.evaluate(role: .executor).evaluation(for: key(rawKey)))
            #expect(snapshot.inUseBy(account, records: [record]) == expected)
        }
        let outcome = snapshot.recommend(role: .executor, current: key("codex-1"))
        let plan = try SwitchPlanner.plan(
            SwitchIntent(
                agentID: ServiceFixture.id,
                target: .account(key("codex-2")),
                scope: .machine,
                from: key("codex-1")),
            outcome: outcome,
            policy: .default).get()
        let verdict = AccountInUseDetector.verdict(
            plan: plan,
            caller: ServiceFixture.id,
            inputs: InUseInputs(liveAccount: [.codex: key("codex-1")], agents: records))
        #expect(verdict.blocking == (state == .live))
        #expect(verdict.reasons == (state == .live ? ["live-account-in-use"] : []))
    }

    @Test(arguments: [false, true])
    func `account id only registry records block other callers but not their owner`(_ ownRecord: Bool) async throws {
        let config = Fixtures.standardConfig
        let clock = ManualClock()
        let registry = InMemoryAgentRegistryStore(
            machine: config.machine.id,
            policy: config.accountPolicy.agents,
            clock: clock)
        let switcher = RecordingSwitcher()
        let service = AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: StubUsageSource(),
                registry: registry,
                switcher: switcher,
                clock: clock,
                liveAccounts: InUseServiceLiveAccounts()))
        let liveMapping = try #require(config.accounts.first { $0.accountKey == key("codex-1") })
        let id = ownRecord ? ServiceFixture.id.rawValue : "other-agent"
        _ = try await service.register(RegisterAgentRequest(
            name: "Synthetic agent",
            origin: "Test runner",
            role: .executor,
            executor: ModelSlotRequest(model: "fixture-model", provider: .codex),
            id: id,
            current: CurrentAccountRequest(provider: .codex, accountId: liveMapping.ref.accountId)))
        let agentID = try #require(AgentID(rawValue: id))
        let stored = try #require(await registry.agent(agentID))
        #expect(stored.current?.accountKey == nil)
        #expect(stored.current?.accountId == liveMapping.ref.accountId)

        let result = try await service.switchAccount(
            SwitchRequest(
                agentId: ServiceFixture.id.rawValue,
                target: "codex-2",
                scope: .machine,
                apply: true),
            current: key("codex-1"))
        #expect(result.applied == ownRecord)
        #expect(result.refusal?.code == (ownRecord ? nil : .liveAccountInUse))
        #expect(await switcher.plans.count == (ownRecord ? 1 : 0))
    }
}

private struct InUseServiceLiveAccounts: LiveAccountSource {
    func liveAccounts(mappings _: [AccountMapping]) async -> [AccountProvider: AccountKey] {
        [.codex: key("codex-1")]
    }
}
