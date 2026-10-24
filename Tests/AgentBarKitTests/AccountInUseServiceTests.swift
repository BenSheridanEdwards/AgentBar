import AgentBarKit
import Foundation
import Testing

struct AccountInUseServiceTests {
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
