import AgentBarKit
import Foundation
import Testing

extension AgentBarServiceTests {
    @Test(arguments: [false, true], [ServiceOperation.recommend, .guardCheck])
    func `authorized read heartbeats refresh only the registered lifetime`(
        _ impliedHeartbeat: Bool, _ operation: ServiceOperation) async throws
    {
        let fixture = ImpliedHeartbeatFixture()
        let original = try await fixture.register()
        fixture.clock.advance(by: 120)
        switch operation {
        case .recommend:
            let result = try await fixture.service.recommend(
                agentID: ServiceFixture.id, current: key("codex-2"), impliedHeartbeat: impliedHeartbeat)
            #expect(result.recommendedNext.action == .stay)
            #expect(result.warnings.isEmpty)
        case .guardCheck:
            let result = try await fixture.service.guardCheck(
                agentID: ServiceFixture.id, current: key("codex-2"), impliedHeartbeat: impliedHeartbeat)
            #expect(result.ok)
            #expect(result.warnings.isEmpty)
        default: Issue.record("Unexpected operation")
        }
        let stored = try #require(await fixture.registry.agent(ServiceFixture.id))
        #expect(await fixture.registry.heartbeats.count == (impliedHeartbeat ? 1 : 0))
        #expect(stored.lastHeartbeat == (impliedHeartbeat ? fixture.clock.now() : original.lastHeartbeat))
        #expect(stored
            .expiresAt == (impliedHeartbeat ? fixture.clock.now().addingTimeInterval(600) : original.expiresAt))
        #expect(stored.current == original.current)
        #expect(stored.currentTask == original.currentTask)
        #expect(stored.planner == original.planner)
        #expect(stored.executor == original.executor)
        #expect(stored.registeredAt == original.registeredAt)
        #expect(stored.pid == original.pid)
    }

    @Test(arguments: [ServiceOperation.recommend, .guardCheck])
    func `authorized reads never register an unknown caller`(_ operation: ServiceOperation) async throws {
        let fixture = ImpliedHeartbeatFixture()
        switch operation {
        case .recommend:
            let result = try await fixture.service.recommend(
                agentID: ServiceFixture.id, current: key("codex-2"), impliedHeartbeat: true)
            #expect(result.recommendedNext.action == .stay)
            #expect(result.warnings.isEmpty)
        case .guardCheck:
            let result = try await fixture.service.guardCheck(
                agentID: ServiceFixture.id, current: key("codex-2"), impliedHeartbeat: true)
            #expect(result.ok)
            #expect(result.warnings.isEmpty)
        default: Issue.record("Unexpected operation")
        }
        #expect(await fixture.registry.heartbeats.isEmpty)
        #expect(await fixture.registry.agent(ServiceFixture.id) == nil)
    }

    @Test(arguments: [RegistryError.busy, .unavailable], [ServiceOperation.recommend, .guardCheck])
    func `implied read heartbeat failures warn without losing the recommendation`(
        _ error: RegistryError, _ operation: ServiceOperation) async throws
    {
        let fixture = ImpliedHeartbeatFixture(error: error)
        let original = try await fixture.register()
        fixture.clock.advance(by: 120)
        switch operation {
        case .recommend:
            let result = try await fixture.service.recommend(agentID: ServiceFixture.id, impliedHeartbeat: true)
            #expect(result.recommendedNext.action == .switchAccount)
            #expect(result.recommendedNext.accountKey == key("codex-2"))
            #expect(result.warnings == [PolicyWarning("registry-update-failed")])
        case .guardCheck:
            let result = try await fixture.service.guardCheck(agentID: ServiceFixture.id, impliedHeartbeat: true)
            #expect(result.action == .switchAccount)
            #expect(result.target?.accountKey == key("codex-2"))
            #expect(result.warnings == [PolicyWarning("registry-update-failed")])
        default: Issue.record("Unexpected operation")
        }
        #expect(await fixture.registry.heartbeats.count == 1)
        #expect(await fixture.registry.agent(ServiceFixture.id) == original)
    }
}
