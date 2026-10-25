import AgentBarKit
import Foundation
import Testing

extension SwitchApplyFlowTests {
    @Test(arguments: [false, true])
    func `applied same provider switches update the registered current only when authorized`(
        _ impliedHeartbeat: Bool) async throws
    {
        let fixture = ImpliedHeartbeatFixture()
        let original = try await fixture.register()
        fixture.clock.advance(by: 120)
        let result = try await fixture.service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent, apply: true),
            impliedHeartbeat: impliedHeartbeat)
        #expect(result.applied)
        #expect(!result.handoffRequired)
        #expect(result.refusal == nil)
        #expect(result.warnings.isEmpty)
        #expect(await fixture.switcher.plans.count == 1)
        #expect(await fixture.registry.heartbeats.count == (impliedHeartbeat ? 1 : 0))
        let stored = try #require(await fixture.registry.agent(ServiceFixture.id))
        if impliedHeartbeat {
            let target = try #require(Fixtures.standardConfig.accounts.first { $0.accountKey == key("codex-2") })
            #expect(stored.current == CurrentAccount(
                provider: .codex, accountKey: key("codex-2"), accountId: target.ref.accountId))
            #expect(stored.lastHeartbeat == fixture.clock.now())
            #expect(stored.expiresAt == fixture.clock.now().addingTimeInterval(600))
            #expect(stored.registeredAt == original.registeredAt)
            #expect(stored.currentTask == original.currentTask)
            #expect(stored.planner == original.planner)
            #expect(stored.executor == original.executor)
        } else {
            #expect(stored == original)
        }
    }

    @Test(arguments: [false, true])
    func `dry runs renew registration lifetime only when authorized without changing the current account`(
        _ impliedHeartbeat: Bool) async throws
    {
        let fixture = ImpliedHeartbeatFixture()
        let original = try await fixture.register()
        fixture.clock.advance(by: 120)
        let result = try await fixture.service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent, apply: false),
            impliedHeartbeat: impliedHeartbeat)
        #expect(!result.applied)
        #expect(result.refusal == nil)
        #expect(result.env == nil)
        #expect(result.lease == nil)
        #expect(result.to == key("codex-2"))
        let stored = try #require(await fixture.registry.agent(ServiceFixture.id))
        var expected = original
        if impliedHeartbeat {
            expected.lastHeartbeat = fixture.clock.now()
            expected.expiresAt = fixture.clock.now().addingTimeInterval(600)
        }
        #expect(stored == expected)
        #expect(await fixture.leases.leases(now: fixture.clock.now()).isEmpty)
    }

    @Test(arguments: ["no-op", "refusal", "handoff"])
    func `no ops refusals and handoffs leave the registration untouched`(_ scenario: String) async throws {
        let fixture = ImpliedHeartbeatFixture()
        let original = try await fixture.register()
        fixture.clock.advance(by: 120)
        let target = scenario == "refusal" ? "missing-account" : (scenario == "handoff" ? "opencodego" : "codex-2")
        let result = try await fixture.service.switchAccount(
            SwitchRequest(
                agentId: ServiceFixture.id.rawValue, target: target, scope: .agent, apply: true),
            current: scenario == "no-op" ? key("codex-2") : nil,
            impliedHeartbeat: true)
        #expect(result.applied == (scenario == "handoff"))
        #expect(result.handoffRequired == (scenario == "handoff"))
        if scenario == "refusal" { #expect(result.refusal?.code == .unknownTarget) }
        #expect(await fixture.registry.agent(ServiceFixture.id) == original)
        #expect(await fixture.registry.heartbeats.isEmpty)
        #expect(await fixture.switcher.plans.count == (scenario == "handoff" ? 1 : 0))
    }

    @Test
    func `adapter refusals do not imply a heartbeat`() async throws {
        let fixture = ImpliedHeartbeatFixture(refusal: SwitchRefusal(code: .adapterFailed, detail: "Fixture refusal"))
        let original = try await fixture.register()
        fixture.clock.advance(by: 120)
        let result = try await fixture.service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent, apply: true),
            impliedHeartbeat: true)
        #expect(!result.applied)
        #expect(result.refusal?.code == .adapterFailed)
        #expect(await fixture.switcher.plans.count == 1)
        #expect(await fixture.registry.heartbeats.isEmpty)
        #expect(await fixture.registry.agent(ServiceFixture.id) == original)
    }

    @Test(arguments: [RegistryError.busy, .unavailable])
    func `an implied registry write failure keeps the applied switch and granted lease`(
        _ error: RegistryError) async throws
    {
        let fixture = ImpliedHeartbeatFixture(error: error)
        let original = try await fixture.register()
        fixture.clock.advance(by: 120)
        let result = try await fixture.service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent, apply: true),
            impliedHeartbeat: true)
        #expect(result.applied)
        #expect(result.refusal == nil)
        #expect(result.to == key("codex-2"))
        #expect(result.warnings == ["registry-update-failed"])
        #expect(await fixture.switcher.plans.count == 1)
        #expect(await fixture.registry.heartbeats.count == 1)
        #expect(await fixture.registry.agent(ServiceFixture.id) == original)
        let lease = try #require(await fixture.leases.leases(now: fixture.clock.now()).first)
        #expect(lease.accountKey == key("codex-2"))
        #expect(lease.agentId == ServiceFixture.id)
        #expect(result.lease?.leaseId == lease.leaseId.rawValue)
    }

    @Test
    func `an applied switch with an unknown caller does not register it implicitly`() async throws {
        let fixture = ImpliedHeartbeatFixture()
        let result = try await fixture.service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent, apply: true),
            current: key("codex-1"),
            impliedHeartbeat: true)
        #expect(result.applied)
        #expect(result.warnings.isEmpty)
        #expect(await fixture.registry.heartbeats.isEmpty)
        #expect(await fixture.registry.agent(ServiceFixture.id) == nil)
    }
}
